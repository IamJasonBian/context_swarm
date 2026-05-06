# context_swarm

Distributed Telegram-bot fleet supervised by launchd, mirrored to a central
gist, monitored end-to-end by Healthchecks.io, and reachable over Tailscale.

All swarm-specific values (display name, gist ID, alert chat, workdir glob,
healthcheck URL) live in one file: `~/.config/swarm/swarm.conf`. Scripts and
plists pick them up at runtime / install time. Multiple Macs in the fleet
each have their own copy of the config, with a distinct `SWARM_HOST` so the
central gist accumulates per-host log files instead of clobbering them.

## Install on a new Mac

```bash
brew install gh jq tailscale

# 1. Clone (anywhere)
git clone <this repo url> ~/context_swarm

# 2. Central config — copy the example, edit in your gist ID, owner, alert chat
mkdir -p ~/.config/swarm
cp ~/context_swarm/config/swarm.conf.example ~/.config/swarm/swarm.conf
chmod 600 ~/.config/swarm/swarm.conf
$EDITOR ~/.config/swarm/swarm.conf   # set SWARM_GIST_ID, SWARM_GIST_OWNER, SWARM_ALERT_CHAT_ID

# 3. Drop scripts into ~/bin
mkdir -p ~/bin ~/Library/LaunchAgents
install -m 755 ~/context_swarm/bin/swarm-uptime.sh             ~/bin/
install -m 755 ~/context_swarm/bin/swarm-uptime-gist-push.sh   ~/bin/
install -m 755 ~/context_swarm/bin/swarm-mapping-push.sh       ~/bin/
install -m 755 ~/context_swarm/bin/swarm-bot-launcher.sh       ~/bin/
install -m 755 ~/context_swarm/bin/swarm-bots-plists-install.sh ~/bin/

# 4. Authenticate gh as the gist owner (so `gh auth token -u $SWARM_GIST_OWNER` works)
gh auth login --hostname github.com --git-protocol https --web --scopes gist
```

If `SWARM_NAME` is renamed in the config, also rename the script files in
`~/bin/` to match (`<SWARM_NAME>-uptime.sh`, etc.) — the launchd templates
reference them by name.

## Per-bot setup (one time, per bot you want to run on this Mac)

```bash
BOT=mybot_X
mkdir -p ~/claude-code-telegram-$BOT/data
cat > ~/claude-code-telegram-$BOT/.env <<EOF
TELEGRAM_BOT_TOKEN=<from BotFather>
TELEGRAM_BOT_USERNAME=<bot username>
APPROVED_DIRECTORY=$HOME
ALLOWED_USERS=
CLAUDE_CONFIG_DIR=$HOME/.claude-<account-slot>
EOF
chmod 600 ~/claude-code-telegram-$BOT/.env

# One-time Claude login for the per-bot account dir
CLAUDE_CONFIG_DIR=$HOME/.claude-<account-slot> claude  # then /login
```

Token affinity: a Telegram bot token can only be long-polled by one process at
a time. If you're spreading bots across multiple Macs, make sure each token
lives on exactly one host's `claude-code-telegram-*` dir.

## MCP servers

```bash
mkdir -p ~/.config/swarm-network ~/mcp-servers/swarm-network
cp ~/context_swarm/config/mcp.json ~/.config/swarm-network/mcp.json
cp ~/context_swarm/mcp-servers/swarm-network/server.py ~/mcp-servers/swarm-network/server.py
```

`mcp.json` paths assume the upstream `claude-code-telegram` source repo is at
`$HOME/claude-code-telegram/` and its Poetry venv exists. Edit the venv path
in `~/.config/swarm-network/mcp.json` if yours differs.

## Tailscale (remote ops)

```bash
sudo brew services start tailscale
sudo tailscale up --ssh --operator=$USER
tailscale status
```

## Tier 1 uptime config

```bash
sudo pmset -a sleep 0 disksleep 0 powernap 0 autorestart 1
sudo pmset repeat wakeorpoweron MTWRFSU 03:00:00
```

Also enable Automatic Login (System Settings → Users & Groups → Login Options)
and disable forced macOS updates (System Settings → Software Update → Advanced).

## Start the stack (rerun-safe)

```bash
~/bin/swarm-bots-plists-install.sh
SWARM_LABEL_PREFIX=$(. ~/.config/swarm/swarm.conf; echo "${SWARM_LABEL_PREFIX:-com.${USER}.${SWARM_NAME:-swarm}}")
for plist in ~/Library/LaunchAgents/${SWARM_LABEL_PREFIX}-{uptime,uptime-gist,bot.*}.plist; do
  launchctl load -w "$plist" 2>/dev/null
done
```

## Multi-Mac notes

- Each Mac runs the same monitor against its own `SWARM_WORKDIR_GLOB`. The
  central gist accumulates per-host files (`<swarm>-uptime-<host>.log`,
  `<swarm>-mapping-<host>.md`, `<swarm>-launchd-<host>.log`).
- Healthchecks UUIDs should be distinct per host; one shared URL would mask
  single-host outages behind another host's heartbeat.
- The auditor (a Claude routine, or you) reads all files in the gist to get
  fleet-wide visibility. No leader, no central daemon.
- Cross-bot RPC (`roundtable`, `dispatch`) currently expects co-located
  workdirs. Going cross-host requires routing through Tailscale SSH or a
  small RPC service — not in this repo yet.
