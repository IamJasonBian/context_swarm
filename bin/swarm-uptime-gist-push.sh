#!/bin/bash
# Push the latest swarm uptime log to a central gist so a remote agent can
# audit it. Owner of the gist comes from $SWARM_GIST_OWNER (used as the gh
# keyring username) and ID from $SWARM_GIST_ID.
#
# Per-host filenames (${SWARM_NAME}-uptime-${SWARM_HOST}.log) so multiple
# Macs in the fleet can PATCH the same gist without clobbering each other.

set -u

SWARM_CONF="${SWARM_CONF:-$HOME/.config/swarm/swarm.conf}"
if [[ -f "$SWARM_CONF" ]]; then
  # shellcheck disable=SC1090
  source "$SWARM_CONF"
else
  echo "swarm config not found at $SWARM_CONF" >&2
  exit 2
fi

: "${SWARM_NAME:=swarm}"
: "${SWARM_HOST:=$(hostname -s)}"
: "${SWARM_GIST_ID:?set SWARM_GIST_ID in $SWARM_CONF}"
: "${SWARM_GIST_OWNER:?set SWARM_GIST_OWNER in $SWARM_CONF}"
: "${SWARM_JQ:=$(command -v jq)}"
: "${SWARM_GH:=$(command -v gh)}"

LOG="$HOME/Library/Logs/${SWARM_NAME}-uptime.log"
LAUNCHD_LOG="$HOME/Library/Logs/${SWARM_NAME}-launchd.log"
PUSH_LOG="$HOME/Library/Logs/${SWARM_NAME}-uptime-gist.log"

GIST_FILENAME="${SWARM_NAME}-uptime-${SWARM_HOST}.log"
LAUNCHD_FILENAME="${SWARM_NAME}-launchd-${SWARM_HOST}.log"

ts() { date "+%Y-%m-%dT%H:%M:%S%z"; }
plog() { printf '%s %s\n' "$(ts)" "$*" >> "$PUSH_LOG"; }

[[ -f "$LOG" ]] || { plog "no log file"; exit 0; }

# Cap at 5000 lines to keep gist size reasonable. ~80 days at 1/min, well
# under GitHub's 1MB/file gist limit.
CONTENT=$(/usr/bin/tail -n 5000 "$LOG")
TOKEN=$("$SWARM_GH" auth token -u "$SWARM_GIST_OWNER" 2>/dev/null) || { plog "no token for $SWARM_GIST_OWNER"; exit 1; }

PAYLOAD=$("$SWARM_JQ" -n --arg name "$GIST_FILENAME" --arg content "$CONTENT" \
  '{files: {($name): {content: $content}}}')

HTTP=$(/usr/bin/curl -sS -o /tmp/swarm-gist-push.out -w '%{http_code}' \
  -X PATCH "https://api.github.com/gists/${SWARM_GIST_ID}" \
  -H "Authorization: Bearer ${TOKEN}" \
  -H "Accept: application/vnd.github+json" \
  -H "X-GitHub-Api-Version: 2022-11-28" \
  --data-binary "$PAYLOAD" 2>&1) || { plog "curl failed"; exit 1; }

if [[ "$HTTP" == "200" ]]; then
  plog "OK pushed $(echo "$CONTENT" | wc -l | tr -d ' ') lines as $GIST_FILENAME"
else
  plog "FAIL http=$HTTP body=$(/usr/bin/head -c 400 /tmp/swarm-gist-push.out)"
  exit 1
fi

# Refresh the topology mapping in the same gist (cheap, keeps it in sync as
# bots come/go).
if [[ -x "$HOME/bin/${SWARM_NAME}-mapping-push.sh" ]]; then
  if ! "$HOME/bin/${SWARM_NAME}-mapping-push.sh" >/tmp/swarm-mapping-out 2>&1; then
    plog "MAPPING-FAIL $(head -c 200 /tmp/swarm-mapping-out)"
  fi
fi

# Push the launchd-restart log too (cheap, lets the audit count KeepAlive
# restarts). Per-host filename, same reason as the uptime log.
if [[ -f "$LAUNCHD_LOG" ]]; then
  LD_CONTENT=$(/usr/bin/tail -n 5000 "$LAUNCHD_LOG")
  LD_PAYLOAD=$("$SWARM_JQ" -n --arg name "$LAUNCHD_FILENAME" --arg content "$LD_CONTENT" \
    '{files: {($name): {content: $content}}}')
  LD_HTTP=$(/usr/bin/curl -sS -o /tmp/swarm-launchd-push.out -w '%{http_code}' \
    -X PATCH "https://api.github.com/gists/${SWARM_GIST_ID}" \
    -H "Authorization: Bearer ${TOKEN}" \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    --data-binary "$LD_PAYLOAD" 2>&1)
  [[ "$LD_HTTP" != "200" ]] && plog "LAUNCHD-PUSH-FAIL http=$LD_HTTP"
fi
