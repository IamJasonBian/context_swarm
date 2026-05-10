# PRD: Swarm Monitoring & Dispatch Optimization

**Status:** Draft
**Owner:** TBD
**Last updated:** 2026-05-10
**Branch:** `claude/monitoring-prd-lfM9d`

## 1. Background

`context_swarm` runs a fleet of Telegram bots, each backed by an isolated
Claude Code account (`CLAUDE_CONFIG_DIR` per bot), supervised by `launchd`,
optionally spread across several Macs, with a central GitHub gist as the
fleet-wide audit log and Healthchecks.io as a dead-man's switch.

Today's observability is "tail the gist": humans (or a Claude auditor) read
`<swarm>-uptime-<host>.log`, `<swarm>-mapping-<host>.md`, and
`<swarm>-launchd-<host>.log`. That works for "is the bot up?" but is too
coarse for two questions the operator is now asking:

1. **Claude usage:** which accounts are being burned, how much, when do we
   hit rate limits, where is spend going?
2. **Telegram dispatch & scheduling:** are roundtables / fan-outs / background
   tasks actually completing on time, and where is queue/latency being lost?

This PRD scopes a monitoring layer on top of the existing infrastructure —
no rewrite, additive only.

## 2. Goals

- Operator can answer "is bot X healthy and how much Claude budget did it
  burn today?" from either a CLI or a web dashboard, in under 5 seconds.
- Operator can see scheduling/dispatch performance (roundtable latency,
  background-task success rate, recipient delivery success) per bot and
  per swarm.
- Optimization signals are surfaced automatically: noisy bots,
  rate-limit-prone accounts, idle bots, mis-scheduled tasks.
- Zero impact on the existing supervision stack: if the new monitor stops,
  bots and `launchd`-managed alerts keep working.

## 3. Non-goals

- Replacing Healthchecks.io. It stays as the independent dead-man's switch.
- Multi-tenant SaaS. Single-operator, possibly multi-host fleet.
- Real-time streaming dashboards. 30–60s refresh is fine.
- Building a new bot framework. We instrument the bots that already exist.

## 4. Personas & top user stories

- **Operator (you, on phone or laptop)**
  - "Show me fleet status right now." (CLI: `swarmctl status`)
  - "Which bot is closest to its hourly Claude limit?"
  - "Did last night's roundtable actually post to all recipients?"
  - "Are any bots idle for >24h — should I retire them?"
- **Auditor Claude (running headlessly off the central gist)**
  - "Summarise the last 24h of swarm activity, flag anything anomalous."
- **On-call (you, off-site, only phone)**
  - "Page me when a bot is down >5 min OR an account hits rate-limit."
  - "Let me ack/snooze without opening a laptop."

## 5. Functional requirements

### 5.1 Claude usage monitoring (PRD requirement #1)

Per-bot, per-account, per-day:

- Total tokens (input/output/cache-read/cache-write) consumed.
- Estimated USD cost.
- Successful vs rate-limited requests.
- Time-to-first-token p50/p95.
- Last seen rate-limit timestamp + reset prediction.

Source of truth: parse the per-bot Claude SDK transcripts that already live
under `$HOME/claude-code-telegram-*/data/` (and the Claude config dir's
`projects/*.jsonl` event logs). No new SDK hooks required for v1.

Surfaces:

- **CLI:** `swarmctl usage [--bot @x] [--account slot] [--since 24h]`
- **Web:** `/usage` page with a stacked bar (per account, per day),
  drilldown to per-bot.
- **Alert:** push to the existing alert chat when an account is within
  10 % of its hourly cap.

### 5.2 Bot uptime & efficiency analytics (PRD requirement #1)

Beyond "is the process up?" already covered by `swarm-uptime.sh`:

- Per-bot uptime % over rolling 1h / 24h / 7d.
- Crash count from `<swarm>-launchd-<host>.log`, with cause buckets
  (env error, OOM, Telegram-token revoked, Claude auth expired, other).
- Mean Time To Recover (MTTR) — gap between DOWN and RECOVER lines in the
  uptime log.
- Throughput: messages handled per bot per hour (parsed from `bot.log`).
- Efficiency: avg Claude tokens per Telegram message (cost / value proxy).

Surfaces:

- **CLI:** `swarmctl health` (one-screen table, colour-coded), `swarmctl
  top` (live, htop-style).
- **Web:** `/fleet` page, sortable table, click-through to per-bot
  timeline.

### 5.3 Telegram & dispatch/scheduling monitoring (PRD requirement #2)

We already expose `roundtable`, `dispatch`, `background_task` via the
`swarm-network` MCP server. We need to know how those are *performing*:

- Per-invocation record: tool, caller bot, prompt hash, start, end, cost,
  outcome (ok / partial / fail).
- Recipient delivery: did each recipient in `recipients.txt` actually
  receive the resulting Telegram message? (verify via `getUpdates` echoes
  or local send-receipt log).
- Background-task lifecycle: queued → running → posted-result, with TTL
  and a stuck-job watchdog.
- Scheduler view: any cron-style scheduled prompts (weekly check-ins,
  etc.) — next-run time, last-run outcome, drift.

Surfaces:

- **CLI:** `swarmctl dispatch ls` / `swarmctl dispatch tail <id>`.
- **Web:** `/dispatch` page — chronological feed of roundtables and
  fan-outs, expandable per turn.
- **Alert:** "background task <id> stuck >N min" / "recipient X missed
  last 3 fan-outs".

### 5.4 Optimization recommendations

Pull together the above into nudges. The system suggests, the operator
decides; nothing is auto-applied.

- "Bot @x and @y share `CLAUDE_CONFIG_DIR=cloud@optimchain.org` and both
  hit limit at 14:00 UTC — consider moving @y to a less-busy account."
- "Bot @z has handled 0 messages in 7 days — archive?"
- "Roundtable cost spiked 3× this week vs trailing 4-week median —
  topic length increased, consider truncating prompt."
- "Background tasks queued at >5 concurrently for >10 min on host
  `mac-mini-1` — bottleneck."

## 6. Non-functional requirements

- Single binary or single Python entrypoint, installable via the existing
  `~/bin/` convention. No new daemons beyond what `launchd` already runs.
- Web UI reachable only over Tailscale (no public exposure). Read-only by
  default; mutations (snooze, archive) require explicit auth token.
- Storage: SQLite file per host under `~/Library/Application
  Support/<swarm>/monitor.db`. Synced to the central gist as a compressed
  snapshot every 10 min (alongside the existing uptime/mapping push).
- Survives gist outages — local DB is the source of truth, gist is the
  mirror.
- Footprint budget: <50 MB RAM, <2 % CPU on an M1 mini at idle.

## 7. Architecture sketch

```
┌────────────────────────────────────────────────────────────────────┐
│  per host                                                          │
│                                                                    │
│  bot logs ──┐                                                      │
│  bot.db    ─┤        ┌──────────────────────┐                      │
│  uptime    ─┼──▶ swarmd (collector)  ──▶ monitor.db (SQLite)       │
│  launchd   ─┤        └──────────────────────┘     │                │
│  Claude     │                  │                  │                │
│  transcripts┘                  ▼                  ▼                │
│                          swarmctl (CLI)    swarm-web (FastAPI)     │
│                                                   │                │
│                                                   ▼                │
│                                       Tailscale-only port 0.0.0.0  │
│                                                                    │
│  Every 10 min: push monitor.db snapshot + JSON summary to gist     │
└────────────────────────────────────────────────────────────────────┘
```

Components, all new, all additive:

- `bin/swarm-collector.sh` (or `swarmd.py`) — tails logs, writes
  `monitor.db`. Runs under a new `${SWARM_LABEL_PREFIX}-collector.plist`.
- `bin/swarmctl` — Python click app. Reads `monitor.db`. Optionally
  proxies to other hosts in the fleet via Tailscale SSH for fleet-wide
  views.
- `mcp-servers/swarm-monitor/server.py` — exposes the same data as MCP
  tools so the auditor Claude can query without shelling out.
- `web/` — small FastAPI + HTMX app. One process. Tailscale-bound.

## 8. Suggested features (prioritised)

### Must-have (v1 — ships with the PRD)

1. **`swarmctl status`** — single-screen fleet snapshot: bots, hosts,
   accounts, last-tick, current alert state.
2. **Claude usage parser** — daily roll-up per `CLAUDE_CONFIG_DIR` from
   transcript files. Cost estimation table is configurable.
3. **Uptime % calculator** — derives 1h/24h/7d availability from the
   existing uptime log; no new instrumentation needed.
4. **Web `/fleet` page** — read-only mirror of `swarmctl status`.
5. **Dispatch event log** — every `dispatch.sh` / `roundtable.sh` /
   `bg-task.sh` invocation writes one JSON line to
   `~/Library/Logs/<swarm>-events.jsonl`; collector indexes it.

### Should-have (v1.1)

6. **Rate-limit forecasting** — track per-account usage curve, predict
   when next request will 429, alert at 90 %.
7. **`swarmctl top`** — live, refreshing process+throughput view.
8. **Recipient delivery audit** — cross-reference each fan-out's intended
   recipients against actual `sendMessage` 200s.
9. **Stuck-job watchdog** — background tasks that never post a result
   within their declared TTL get flagged.
10. **Severity tiers + snooze** — alerts have P1/P2/P3, operator can
    snooze a category for N hours via Telegram reply.

### Nice-to-have (v1.2+)

11. **Cost dashboard with budgets** — set monthly $ budget per account,
    visualize burn-down.
12. **Anomaly detection** — z-score on per-bot tokens-per-message;
    surface outliers.
13. **Scheduler UI** — see all cron-style scheduled prompts in one place,
    edit cron via web.
14. **Per-bot SLOs** — declare target uptime / latency, page on breach.
15. **Token affinity linter** — detect if two hosts believe they own the
    same Telegram token (today this only surfaces as message-loss).
16. **Mobile-friendly web view** — phone-first responsive layout for
    on-call use.
17. **Dark-launch a "shadow Claude account"** that the system can
    fail-over a hot bot to when its primary hits rate limit.
18. **Audit log → Slack / email** weekly digest.

## 9. Phasing

| Phase | Scope                                                 | Exit criteria                             |
|-------|-------------------------------------------------------|-------------------------------------------|
| 0     | This PRD + collector schema design                    | Schema reviewed, branch merged            |
| 1     | Collector + `monitor.db` + `swarmctl status`/`usage`  | Operator can see fleet state from CLI     |
| 1.1   | Web `/fleet`, `/usage`, `/dispatch`                   | Tailscale-only web UI live on one host    |
| 1.2   | Alerts with severity + snooze, rate-limit forecasting | First useful auto-nudge fires in prod     |
| 2     | Optimization recommendations engine                   | At least 3 actionable nudges land per wk  |

## 10. Open questions

- **Token-cost source.** Hard-code prices per model, or pull from a
  config file? (Recommend config file, ship with sensible defaults.)
- **Cross-host CLI.** Run the CLI per-host and aggregate manually, or
  add an RPC layer over Tailscale SSH? RPC is cleaner but adds a moving
  part — defer to v2 unless trivial.
- **Scheduler ownership.** Today scheduling is implicit via launchd
  `StartCalendarInterval`. Do we add a swarm-level scheduler, or just
  expose what launchd already knows?
- **Auth on the web UI.** Tailscale-only is enough for read; do we want
  a secondary token for mutations, or assume Tailscale ACLs are
  sufficient?
- **Privacy.** Claude transcripts contain prompt content. Does the
  monitor store it, or only token counts + hashes? Default to **counts
  + hashes only**, opt-in flag to retain prompt previews.

## 11. Risks

- **Log-parsing fragility:** Claude SDK transcript format may change.
  Mitigation: pin a parser version, contract-test against fixtures.
- **Gist size limits:** `monitor.db` snapshots could exceed 1 MB. Push
  rolled-up JSON, not the raw DB; cap at 30 days local retention.
- **Alert fatigue:** more signals = more noise. Severity tiers + snooze
  are mandatory before v1.1, not optional.
- **Token-affinity collisions** still a manual fix today; the linter
  in 8/15 helps but doesn't prevent.

## 12. Success metrics

- MTTR drops by 50 % (measured: DOWN→RECOVER gap in uptime log).
- 0 surprise rate-limit incidents per month after v1.2 ships.
- Operator opens the web UI ≥ 1×/day (proxy for "actually useful").
- ≥ 1 retire-this-bot or move-this-account decision per quarter is
  informed by the optimization engine.
