# Autonomous Claude Code — Architecture Final

**Status:** Canonical reference, Mar 8 2026
**Source:** Distilled from TERMINATOR claude.ai session + REBUILD implementation

---

## The Big Picture

The most reliable way to run Claude Code autonomously for hours is a layered system:
- A persistent host process (external to Claude)
- A resumable Claude runner
- Deterministic state on disk
- Hooks/watchdogs for recovery
- Optional multi-agent execution
- Optional remote/mobile monitoring

That is the difference between "cool demo" and "keeps grinding at 3:12 AM."

---

## Layer 1: External Supervisor (mandatory)

A daemon outside Claude that manages:
- Process lifecycle
- Restart policy
- Heartbeat timeout
- Progress timeout
- Retry count / escalation state
- Log paths, session IDs

**Implementation:** launchd (macOS), systemd (Linux), or watchdog process.

`/loop` is NOT a substitute — it dies with the Claude session.

---

## Layer 2: Claude Orchestration Runtime

Two options, in order of preference:

1. **Agent SDK** — TypeScript/Python programmatic loop. Best for serious long-running orchestration. Built-in compaction, resume, error handling.
2. **CLI headless mode** (`claude -p`) — For simpler jobs. Shell script runner with checkpoints.

---

## Durable State Files (anti-amnesia kit)

| File | Purpose |
|------|---------|
| MISSION.md | Overall goal |
| PLAN.md | Current approved plan |
| TASKS.md | Machine-readable work queue |
| DECISIONS.md | Key decisions and why |
| BLOCKERS.md | Open blockers |
| HEALTH.json | Heartbeats / agent status |
| REGISTRY.json | Active agents / sessions |
| SUPERVISOR_DIRECTIVES.md | Intervention channel |

---

## Agent Topology

```
External Daemon (launchd/watchdog)
    │
    ├── Supervisor Session (Claude Sonnet)
    │   • watches HEALTH.json, TASKS.md, BLOCKERS.md
    │   • only intervenes on detected failure
    │   • writes SUPERVISOR_DIRECTIVES.md
    │
    └── Primary Orchestrator (Agent SDK / Claude Opus)
        • reads PLAN.md, TASKS.md
        • spawns Agent Teams or worker sessions
        • writes STATUS, HEALTH, DECISIONS
        • adapts plan when blocked
        │
        ├── Planning Team (2 agents)
        ├── Execution Team A (impl + test)
        └── Execution Team B (impl + test)
```

---

## Hooks

| Hook | Purpose |
|------|---------|
| Stop | Validate completion before exit |
| PostToolUse | Log tool use, emit health signals |
| UserPromptSubmit | Kill stale audio, reset state |
| SessionEnd | Cleanup, final checkpoint |

---

## Fallback Cascade

1. **Agent SDK loop** — primary runtime
2. **CLI bash loop** (`plan-b-restart-loop.sh`) — if SDK fails
3. **Heartbeat watchdog** (`plan-f-watchdog.sh`) — if bash loop stalls
4. **Checkpoint chunker** — if continuous runs unstable (supervisor auto-switches)
5. **Multi-process file coordination** — if Agent Teams flaky
6. **Remote Control** — observation/intervention only, not engine

---

## tmux Layout

tmux is the observability cockpit, not the brain.
External bootstrap script creates it; Claude occupies panes.

```
┌─────────────────┬──────────────────────────────────┐
│   SUPERVISOR    │      PRIMARY ORCHESTRATOR         │
│   (pane 0)      │           (pane 1)                │
├────────┬────────┼────────┬──────────┬──────────────┤
│PLAN-A1 │PLAN-A2 │ EXEC-1 │  EXEC-2  │   LOGS       │
│(pane 2)│(pane 3)│(pane 4)│ (pane 5) │  (pane 6)    │
└────────┴────────┴────────┴──────────┴──────────────┘
```

---

## What NOT to do

- Trust a single Claude session with no external supervisor
- Use `/loop` as a daemon
- Use Remote Control as the engine
- Rely on Agent Teams for deeply nested hierarchy (flat: one lead, N teammates)
- Skip the external watchdog because it "feels like overengineering"

---

## Implementation Files

| File | Purpose |
|------|---------|
| `scripts/autonomous/run.sh` | Master launcher |
| `scripts/autonomous/plan-b-restart-loop.sh` | CLI restart loop |
| `scripts/autonomous/plan-f-watchdog.sh` | Heartbeat watchdog |
| `scripts/autonomous/plan-j-last-mile-hook.sh` | Git milestone committer |
| `scripts/autonomous/plan-a-stop-hook.json` | Stop hook config |
| `scripts/autonomous/plan-c-sdk-runner.ts` | Agent SDK runner (TODO) |
| `scripts/autonomous/launchd-daemon.plist` | macOS daemon (TODO) |
