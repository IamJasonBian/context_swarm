#!/bin/bash
# Generate one launchd plist per discovered swarm bot working dir, plus the
# two singleton plists (uptime monitor + gist push) rendered from templates
# in the repo. Idempotent: re-run when bots are added/removed, or after
# editing the swarm config.

set -eu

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
: "${SWARM_LABEL_PREFIX:=com.${USER}.${SWARM_NAME}}"
: "${SWARM_WORKDIR_GLOB:=$HOME/claude-code-telegram*}"
: "${SWARM_BOT_BINARY:=$HOME/.local/bin/claude-telegram-bot}"

LAUNCHER="$HOME/bin/${SWARM_NAME}-bot-launcher.sh"
LA="$HOME/Library/LaunchAgents"
# Repo root (this script lives in <repo>/bin/), used to find plist templates.
REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
TEMPLATE_DIR="$REPO_ROOT/LaunchAgents"

mkdir -p "$LA"

# 1. Per-bot plists (one per discovered workdir).
for d in $SWARM_WORKDIR_GLOB; do
  [[ -d "$d" && -f "$d/.env" ]] || continue
  name=$(basename "$d")
  label="${SWARM_LABEL_PREFIX}-bot.${name}"
  plist="$LA/${label}.plist"

  cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>${label}</string>
    <key>WorkingDirectory</key><string>${d}</string>
    <key>ProgramArguments</key>
    <array>
        <string>${LAUNCHER}</string>
        <string>${d}</string>
    </array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>ThrottleInterval</key><integer>30</integer>
    <key>StandardOutPath</key><string>${d}/bot.log</string>
    <key>StandardErrorPath</key><string>${d}/bot.log</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key><string>${HOME}/.local/bin:/opt/homebrew/bin:/opt/anaconda3/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
        <key>SWARM_NAME</key><string>${SWARM_NAME}</string>
        <key>SWARM_BOT_BINARY</key><string>${SWARM_BOT_BINARY}</string>
    </dict>
</dict>
</plist>
EOF
  echo "wrote $plist"
done

# 2. Singleton plists (uptime + gist-push), rendered from templates if present.
render_template() {
  local template="$1" out="$2"
  [[ -f "$template" ]] || { echo "template missing: $template" >&2; return 1; }
  # Substitute the small set of vars we care about. Anything else passes through.
  /usr/bin/sed \
    -e "s|@@SWARM_NAME@@|${SWARM_NAME}|g" \
    -e "s|@@SWARM_LABEL_PREFIX@@|${SWARM_LABEL_PREFIX}|g" \
    -e "s|@@HOME@@|${HOME}|g" \
    -e "s|@@USER@@|${USER}|g" \
    "$template" > "$out"
  echo "wrote $out"
}

render_template \
  "$TEMPLATE_DIR/swarm-uptime.plist.template" \
  "$LA/${SWARM_LABEL_PREFIX}-uptime.plist"

render_template \
  "$TEMPLATE_DIR/swarm-uptime-gist.plist.template" \
  "$LA/${SWARM_LABEL_PREFIX}-uptime-gist.plist"
