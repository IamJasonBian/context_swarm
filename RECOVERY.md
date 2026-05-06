# Swarm Bot Stack — Recovery Handbook

When something breaks, this is the playbook. Find the symptom, run the
diagnosis, apply the fix. All examples assume the swarm config is at
`~/.config/swarm/swarm.conf` and `SWARM_NAME=swarm`. If you renamed the
swarm, substitute the new name into commands.

```bash
. ~/.config/swarm/swarm.conf
: "${SWARM_NAME:=swarm}"
: "${SWARM_LABEL_PREFIX:=com.${USER}.${SWARM_NAME}}"
```

## What "healthy" looks like

```bash
launchctl list | grep "$SWARM_LABEL_PREFIX"
# expect: N bot jobs + ${SWARM_LABEL_PREFIX}-uptime + ${SWARM_LABEL_PREFIX}-uptime-gist

for d in $SWARM_WORKDIR_GLOB/; do
  pid=$(lsof -t "${d}data/bot.db" 2>/dev/null | head -1)
  printf '%s pid=%s\n' "$d" "${pid:-NONE}"
done
# expect: every dir has a non-empty pid

tail -8 ~/Library/Logs/${SWARM_NAME}-uptime.log
# expect: N OK lines per minute, no DOWN/STILL-DOWN/HEARTBEAT-FAIL
```

If `HEALTHCHECKS_URL` is set, your dashboard at healthchecks.io should be
green. The gist at `https://gist.github.com/$SWARM_GIST_OWNER/$SWARM_GIST_ID`
should show recent log files for this host.

---

## Get into the Mac when off-site

```bash
# from phone or any other tailnet device:
ssh $USER@<this-mac-tailscale-host>
```

If Tailscale SSH is down (Mac frozen, network out): power-cycle via the smart
plug from your phone, then SSH back in once the Mac is up again. `pmset
autorestart 1` brings the Mac up automatically when power returns.

---

## Symptom → Fix

### "[host] 🔴 @<bot> down: Telegram API unreachable"

Network blip. Almost always self-heals within 1-2 ticks → expect a
"✅ recovered" within 2 minutes. If it persists >5 minutes:

```bash
curl -sS https://api.telegram.org/bot<TOKEN>/getMe   # use a token from any bot's .env
ping -c 3 1.1.1.1                                    # is internet up at all?
tailscale status                                     # is tailnet up?
```

### "[host] 🔴 @<bot> down: process not running"

KeepAlive should restart it within ~30s (ThrottleInterval). If "✅ recovered"
doesn't follow within 1 minute:

```bash
WORKDIR=$HOME/claude-code-telegram-<name>
launchctl kickstart -k gui/$(id -u)/${SWARM_LABEL_PREFIX}-bot.$(basename "$WORKDIR")
sleep 5
lsof -t "$WORKDIR/data/bot.db"                       # should print a PID
tail -50 "$WORKDIR/bot.log"                          # diagnose what killed it
```

### Healthchecks alert (red on dashboard / pings stopped)

Means this Mac is off, network is dead, OR the monitor itself crashed. SSH in:

```bash
launchctl list | grep "${SWARM_LABEL_PREFIX}-uptime"
# if missing:
launchctl load -w ~/Library/LaunchAgents/${SWARM_LABEL_PREFIX}-uptime.plist

# manual single tick to send a heartbeat now:
~/bin/${SWARM_NAME}-uptime.sh
```

### Mac frozen, Tailscale SSH unresponsive

1. Power-cycle via smart plug from your phone.
2. Wait ~2 min for boot + Tailscale daemon + launchd jobs.
3. SSH in. Verify with the "what healthy looks like" block.

If no smart plug, hard reboot in person (power button 10s).

### Mac rebooted, things look weird after

```bash
launchctl list | grep "$SWARM_LABEL_PREFIX"
# if any missing, run the rerun-safe restart block:
~/bin/${SWARM_NAME}-bots-plists-install.sh
for plist in ~/Library/LaunchAgents/${SWARM_LABEL_PREFIX}-{uptime,uptime-gist,bot.*}.plist; do
  launchctl load -w "$plist" 2>/dev/null
done
```

### Bot crash-looping (lots of DOWN/RECOVER cycles, or many STARTEDs in launchd log)

```bash
NAME=<workdir-basename>
tail -200 $HOME/$NAME/bot.log
launchctl print gui/$(id -u)/${SWARM_LABEL_PREFIX}-bot.$NAME | head -40
```

Common causes:
- Malformed `.env` (recently edited, syntax issue)
- Telegram token revoked at BotFather
- `CLAUDE_CONFIG_DIR` points at a deleted/unauth'd config dir
- Disk full (`df -h ~`)

### Claude rate-limit errors in a bot's log

Multiple bots may share a Claude account. Check the topology mapping in the
central gist (`${SWARM_NAME}-mapping-<host>.md`), under the
`CLAUDE_CONFIG_DIR` column. Mitigations:

- Move the bot to a less-busy Claude account: edit its `.env` `CLAUDE_CONFIG_DIR=...`,
  restart the bot, ensure that config dir has been `/login`'d.
- Wait for rate limit reset (usually hourly).

### Lots of `Telegram API unreachable` over a short window

Network issue. Check WiFi → ethernet path:

```bash
networksetup -listallhardwareports
ifconfig en0 | grep inet         # primary network IP
ping -c 3 api.telegram.org
```

If you have a USB-C ethernet dongle, plug it in — wired removes most of these.

### `HEARTBEAT-FAIL` lines in the uptime log

Healthchecks.io is unreachable from the Mac (rare) OR the URL is wrong:

```bash
grep HEALTHCHECKS_URL ~/.config/swarm/swarm.conf
curl -fsS "$HEALTHCHECKS_URL"
# should print "OK"
```

### Same bot showing "process running" on two different hosts

Token-affinity violation — only one host should poll a given Telegram token.
You'll see message-loss before you see explicit errors. Decide which host
owns the bot, then on the LOSER host:

```bash
NAME=<workdir-basename>
launchctl bootout gui/$(id -u)/${SWARM_LABEL_PREFIX}-bot.$NAME
mv $HOME/$NAME $HOME/_archived-$NAME    # rename so glob skips
```

### Adding a new bot

See [README.md](README.md) "Per-bot setup". After:

```bash
~/bin/${SWARM_NAME}-bots-plists-install.sh
launchctl load -w ~/Library/LaunchAgents/${SWARM_LABEL_PREFIX}-bot.<name>.plist
```

Monitor + mapping pick it up automatically on next tick / next 10-min push.

### Removing a bot

```bash
NAME=<workdir-basename>
launchctl bootout gui/$(id -u)/${SWARM_LABEL_PREFIX}-bot.$NAME
rm ~/Library/LaunchAgents/${SWARM_LABEL_PREFIX}-bot.$NAME.plist
mv $HOME/$NAME $HOME/_archived-$NAME    # rename so glob skips
# optional: /revoke the bot token via @BotFather
```

### Rotating a Telegram token

```bash
NAME=<workdir-basename>
# 1. /revoke via @BotFather, copy new token
# 2. edit .env:
sed -i '' "s|^TELEGRAM_BOT_TOKEN=.*|TELEGRAM_BOT_TOKEN=<new-token>|" $HOME/$NAME/.env
# 3. restart bot
launchctl kickstart -k gui/$(id -u)/${SWARM_LABEL_PREFIX}-bot.$NAME
```

### Re-authenticating a Claude account

```bash
CLAUDE_CONFIG_DIR=$HOME/.claude-<slot> claude
# /login → finish OAuth in browser → /quit
```

All bots sharing that `CLAUDE_CONFIG_DIR` pick up the new auth on their next
Claude subprocess call. No bot restart needed.

---

## "I have no idea what's wrong" — full reset

```bash
# 1. SSH in via Tailscale
ssh $USER@<this-mac-tailscale-host>

# 2. Pause everything on THIS host (other hosts in the fleet keep running)
launchctl unload ~/Library/LaunchAgents/${SWARM_LABEL_PREFIX}-uptime.plist 2>/dev/null
for plist in ~/Library/LaunchAgents/${SWARM_LABEL_PREFIX}-bot.*.plist; do
  launchctl bootout gui/$(id -u)/$(basename "$plist" .plist) 2>/dev/null
done

# 3. Verify everything is dead on this host
lsof $HOME/claude-code-telegram*/data/bot.db 2>/dev/null
launchctl list | grep "$SWARM_LABEL_PREFIX"

# 4. Bring it all back
~/bin/${SWARM_NAME}-bots-plists-install.sh
for plist in ~/Library/LaunchAgents/${SWARM_LABEL_PREFIX}-{uptime,uptime-gist,bot.*}.plist; do
  launchctl load -w "$plist"
done
sleep 10

# 5. Verify healthy
launchctl list | grep "$SWARM_LABEL_PREFIX"
~/bin/${SWARM_NAME}-uptime.sh           # should log N OK lines
```

---

## Reference

- Repo: this directory
- Central gist (logs + mapping, all hosts): `https://gist.github.com/$SWARM_GIST_OWNER/$SWARM_GIST_ID`
- Healthchecks dashboard: per-host UUID in `~/.config/swarm/swarm.conf`
