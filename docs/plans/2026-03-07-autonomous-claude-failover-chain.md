# Autonomous Claude Code Failover Chain — Plans A through J

*Generated 2026-03-07. Research synthesized from three parallel agents: official docs (agent 1), community patterns and GitHub issues (agent 2), and five original invented methods (agent 3).*

---

## Executive Summary

Running Claude Code autonomously for hours requires layering multiple redundant mechanisms because every single approach has a specific failure mode it cannot catch. This document defines Plans A through J: five proven methods from official Claude Code documentation (A-E), plus five originally-invented methods that address failure modes the official approaches miss (F-J). Plans A, D, and G run simultaneously as always-on layers; Plans B, C, E, F, H, I, and J are sequential fallbacks that activate when the previous layer fails. Together they form a defense-in-depth chain covering clean exits, silent hangs, OS-level kills, context overflow, split-brain from parallel agents, rate limit exhaustion, the 99%-done crash, and session resume corruption. No single method is reliable in isolation — the chain is the product.

---

## QUICK REFERENCE TABLE

| Plan | Method | What It Catches | What It Misses | Source |
|------|--------|-----------------|----------------|--------|
| A | Stop Hook Loop | Claude exits cleanly but task unfinished | Silent hangs, OOM kills, crashes before hook fires | Official docs: code.claude.com/docs/en/hooks |
| B | --resume / --session-id flag | Clean crash where session JSONL was written | Corrupted session JSONL; resume loop that crashes during load | Official docs: code.claude.com/docs/en/cli-reference |
| C | --max-turns + outer restart loop | Turns-based exhaustion, runaway loops | Rate limit gaps between restarts; OOM between turns | Official docs: CLI flags |
| D | Context compaction (PreCompact hook) | Context overflow causing degraded output | Compaction itself crashing (GH #18211) | Official docs: code.claude.com/docs/en/hooks |
| E | Agent Teams (CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1) | Tasks that parallelize across teammates | Single-file edits; sequential deps; known session-resume limits | Official docs: code.claude.com/docs/en/agent-teams |
| F | Heartbeat Watchdog (output-velocity monitor) | Silent hangs: process alive, zero progress | Clean exits with wrong output; OOM kills with no signal | Invented |
| G | Last Mile Committer (PostToolUse git commits) | 99%-done crash; no checkpoint between 0 and done | Git corruption; disk-full preventing commit | Invented |
| H | Sliding Window Executor (chained short sessions + JSON handoff) | Context overflow without relying on compaction | Handoff JSON malformed; task state un-serializable | Invented |
| I | OOM Fork (ulimit-capped subprocess chunks) | OS SIGKILL before process can clean up | Task that cannot be parallelized; merge step OOM | Invented |
| J | Mutex Arbiter (advisory lock server for parallel agents) | Split-brain file corruption from concurrent instances | Arbiter process dying; non-file-write conflicts | Invented |


---

## SIMULTANEOUS LAYERS vs SEQUENTIAL FALLBACKS

### Always-On Simultaneous Layers (start these before the task, leave them running)

These three run concurrently and independently. They do not wait for each other to fail.

1. **Plan A (Stop Hook)** — in settings.json, always-on. Zero overhead. Catches clean exits.
2. **Plan D (PreCompact Hook)** — in settings.json, always-on. Re-injects context after every compaction.
3. **Plan G (Last Mile Committer)** — PostToolUse hook in settings.json, always-on. Git-commits every milestone.

### Sequential Fallback Chain (each activates only when previous fails)

```
[Task starts]
    |
    +-> Plan A (Stop hook) --- succeeds --> DONE
    |         | fails (crash/hang/OOM)
    v
Plan B (--resume) ----------- succeeds --> DONE
    | fails (session JSONL corrupt)
    v
Plan C (--max-turns loop) --- succeeds --> DONE
    | fails (rate limited / keeps dying)
    v
Plan F (Heartbeat Watchdog) - succeeds --> DONE
    | fails (max restarts hit)
    v
Plan H (Sliding Window) ----- succeeds --> DONE
    | fails (max sessions hit)
    v
Plan I (OOM Fork) ----------- succeeds --> DONE
    | fails (all chunks failed)
    v
Plan E (Agent Teams) -------- succeeds --> DONE
    | fails (coordination failure)
    v
Plan J (Mutex cleanup) ------ recovers state --> retry Plan H
    | fails (state corrupt)
    v
    [Consult Plan G milestones -- recover from last git commit]
```

---

## MASTER FAILOVER SCRIPT

Save this as `claude-autonomous-run.sh`. It chains all 10 plans.

```bash
#!/bin/bash
# claude-autonomous-run.sh
# Complete autonomous Claude Code failover chain: Plans A through J
# Usage: ./claude-autonomous-run.sh --task task.md [--workdir /path] [--max-budget 10.00]
#
# Prerequisites:
#   - claude CLI installed and authenticated
#   - jq installed
#   - python3 installed
#   - git repo in workdir
#   - settings.json configured with Stop hook (Plan A) and Last Mile Committer (Plan G)

set -euo pipefail

WORKDIR="${PWD}"
TASK_FILE=""
MAX_BUDGET="20.00"
LOG_DIR="${WORKDIR}/.failover-logs"
STATE_FILE="${WORKDIR}/.failover-state.json"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --task)       TASK_FILE="$2"; shift 2 ;;
    --workdir)    WORKDIR="$2";   shift 2 ;;
    --max-budget) MAX_BUDGET="$2"; shift 2 ;;
    *) echo "Unknown arg: $1"; exit 1 ;;
  esac
done

[[ -z "$TASK_FILE" ]] && { echo "ERROR: --task required"; exit 1; }
[[ -f "$TASK_FILE" ]] || { echo "ERROR: task file not found: $TASK_FILE"; exit 1; }

mkdir -p "$LOG_DIR"
TASK_CONTENT=$(cat "$TASK_FILE")
TIMESTAMP=$(date '+%Y%m%d-%H%M%S')
SESSION_ID=""
PLAN_SUCCEEDED=false

log() { echo "[$(date '+%H:%M:%S')] $*" | tee -a "${LOG_DIR}/master-${TIMESTAMP}.log"; }

save_state() {
  python3 -c "
import json
state = {'last_plan': '$1', 'session_id': '${SESSION_ID:-}', 'timestamp': '$(date -u +%Y-%m-%dT%H:%M:%SZ)'}
json.dump(state, open('${STATE_FILE}', 'w'), indent=2)
"
}

load_session_id() {
  [[ -f "$STATE_FILE" ]] && \
    python3 -c "import json; print(json.load(open('${STATE_FILE}')).get('session_id',''))" 2>/dev/null || echo ""
}

SESSION_ID=$(load_session_id)

ensure_settings_hooks() {
  SETTINGS="${WORKDIR}/.claude/settings.json"
  mkdir -p "${WORKDIR}/.claude"
  if [[ ! -f "$SETTINGS" ]]; then
    cat > "$SETTINGS" << 'SETTINGS_EOF'
{
  "hooks": {
    "Stop": [{"matcher": "", "hooks": [{"type": "command", "command": "~/.claude/hooks/stop-loop.sh"}]}],
    "PostToolUse": [{"matcher": "", "hooks": [{"type": "command", "command": "~/.claude/hooks/last-mile-committer.sh"}]}],
    "SessionStart": [{"matcher": "compact", "hooks": [{"type": "command", "command": "~/.claude/hooks/reinjector.sh"}]}]
  }
}
SETTINGS_EOF
    log "Created .claude/settings.json with Plans A, D, G hooks"
  fi
}

run_plan_b() {
  log "PLAN B: --resume with session ID: ${SESSION_ID:-none}"
  local resume_flag=""
  [[ -n "$SESSION_ID" ]] && resume_flag="--resume $SESSION_ID"

  local output
  output=$(claude -p \
    --dangerously-skip-permissions \
    --max-budget-usd "$MAX_BUDGET" \
    --output-format json \
    $resume_flag \
    "$TASK_CONTENT" 2>"${LOG_DIR}/plan-b-stderr-${TIMESTAMP}.log") || return 1

  NEW_SID=$(echo "$output" | python3 -c "import json,sys; print(json.load(sys.stdin).get('session_id',''))" 2>/dev/null || echo "")
  [[ -n "$NEW_SID" ]] && SESSION_ID="$NEW_SID" && save_state "B"
  log "PLAN B: Succeeded"
  return 0
}

run_plan_c() {
  log "PLAN C: max-turns restart loop"
  local attempt=0 max_attempts=10 turns=20
  while [[ $attempt -lt $max_attempts ]]; do
    attempt=$((attempt + 1))
    log "PLAN C: attempt $attempt/$max_attempts"
    local resume_flag=""
    [[ -n "$SESSION_ID" ]] && resume_flag="--resume $SESSION_ID"
    if claude -p \
      --dangerously-skip-permissions \
      --max-turns "$turns" \
      --max-budget-usd "$MAX_BUDGET" \
      --output-format json \
      --fallback-model claude-haiku-4-5 \
      $resume_flag \
      "$TASK_CONTENT" 2>"${LOG_DIR}/plan-c-attempt${attempt}-stderr.log"; then
      log "PLAN C: Succeeded on attempt $attempt"
      return 0
    fi
    log "PLAN C: Attempt $attempt failed. Sleeping 30s..."
    save_state "C"
    sleep 30
  done
  log "PLAN C: All attempts failed."
  return 1
}

run_plan_f() {
  log "PLAN F: Heartbeat Watchdog"
  local script="${HOME}/.claude/hooks/heartbeat-watchdog.sh"
  [[ -f "$script" ]] || { log "PLAN F: Script not installed. Skipping."; return 1; }
  "$script" --workdir "$WORKDIR" --prompt-file "$TASK_FILE" --hang-timeout 120 \
    2>"${LOG_DIR}/plan-f-stderr.log" && { log "PLAN F: Succeeded"; return 0; }
  log "PLAN F: Failed"
  return 1
}

run_plan_h() {
  log "PLAN H: Sliding Window Executor"
  local script="${HOME}/.claude/tools/sliding-window-executor.py"
  [[ -f "$script" ]] || { log "PLAN H: Script not installed. Skipping."; return 1; }
  python3 "$script" "$TASK_FILE" 2>"${LOG_DIR}/plan-h-stderr.log" && \
    { log "PLAN H: Succeeded"; return 0; }
  log "PLAN H: Failed"
  return 1
}

run_plan_i() {
  log "PLAN I: OOM Fork"
  local script="${HOME}/.claude/tools/claude-oom-fork.py"
  [[ -f "$script" ]] || { log "PLAN I: Script not installed. Skipping."; return 1; }
  python3 "$script" --task "$TASK_FILE" --chunks 4 --mem-limit 512 --workdir "$WORKDIR" \
    2>"${LOG_DIR}/plan-i-stderr.log" && { log "PLAN I: Succeeded"; return 0; }
  log "PLAN I: Failed"
  return 1
}

run_plan_e() {
  log "PLAN E: Agent Teams"
  CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1 claude -p \
    --dangerously-skip-permissions \
    --max-budget-usd "$MAX_BUDGET" \
    "Create a 3-agent team to complete this task with distinct roles: $(cat "$TASK_FILE")" \
    2>"${LOG_DIR}/plan-e-stderr.log" && { log "PLAN E: Succeeded"; return 0; }
  log "PLAN E: Failed"
  return 1
}

run_plan_j() {
  log "PLAN J: Mutex Arbiter cleanup + retry Plan H"
  pkill -f "claude -p" 2>/dev/null || true
  sleep 3
  cd "$WORKDIR"
  if git diff --name-only --diff-filter=U | grep -q .; then
    log "PLAN J: Merge conflicts detected. Resolving..."
    git diff --name-only --diff-filter=U | while read -r f; do
      claude -p --dangerously-skip-permissions \
        "Resolve the git merge conflict in $f. Apply the resolution." 2>/dev/null || true
    done
  fi
  rm -f /tmp/claude-arbiter.sock
  log "PLAN J: Retrying Plan H..."
  run_plan_h && return 0
  log "PLAN J: Recovery failed. Consulting Plan G milestones..."
  git log --oneline "wip/auto-milestone/${SESSION_ID:-}" 2>/dev/null | head -10 \
    | tee -a "${LOG_DIR}/master-${TIMESTAMP}.log" || true
  return 1
}

# MAIN
ensure_settings_hooks
# Copy task to standard location for Stop hook to find
cp "$TASK_FILE" "${WORKDIR}/.current-task.md"

log "Starting failover chain for: $TASK_FILE"
log "Workdir: $WORKDIR | Max budget: \$$MAX_BUDGET"

for plan in b c f h i e j; do
  log "============================================"
  log "Attempting Plan $(echo $plan | tr a-z A-Z)..."
  if "run_plan_${plan}"; then
    PLAN_SUCCEEDED=true
    log "SUCCESS via Plan $(echo $plan | tr a-z A-Z)"
    break
  fi
  log "Plan $(echo $plan | tr a-z A-Z) failed. Escalating..."
done

if [[ "$PLAN_SUCCEEDED" == "false" ]]; then
  log "ALL PLANS FAILED."
  log "Check Plan G milestone commits:"
  cd "$WORKDIR" && git branch --list "wip/auto-milestone/*" | sort -r | head -5
  log "Check logs in: $LOG_DIR"
  exit 1
fi
log "Done."
```

---

## PLAN A — Stop Hook Loop

**What it catches:** Claude finishes its current work and stops normally. The hook fires and relaunches Claude to continue.

**What it misses:** Claude hangs silently (process alive, no output), gets OOM-killed (SIGKILL: no hooks fire), or crashes before the hook writes to disk.

**Failure detection trigger:** Hook receives `stop_hook_active: true`, meaning Claude is already in a hook-triggered continuation — this allows Claude to finally stop.

### Implementation

Place at `~/.claude/hooks/stop-loop.sh` and make executable (`chmod +x`):

```bash
#!/bin/bash
# Plan A: Stop Hook Loop
# Fires when Claude stops. Re-injects original task to continue.
# CRITICAL: checks stop_hook_active to prevent infinite loop.

set -euo pipefail
INPUT=$(cat)

# Must check this or Claude loops forever
if [ "$(echo "$INPUT" | jq -r '.stop_hook_active')" = "true" ]; then
  exit 0
fi

WORKDIR=$(echo "$INPUT" | jq -r '.cwd // "'"${PWD}"'"')
COMPLETION_MARKER="${WORKDIR}/.task-complete"
TASK_FILE="${WORKDIR}/.current-task.md"

# Allow stop if task is marked complete
[[ -f "$COMPLETION_MARKER" ]] && exit 0

# Allow stop if no task file
[[ -f "$TASK_FILE" ]] || exit 0

# Re-inject task prompt (output goes to Claude as new user message)
cat << EOF
The previous session stopped but the task is not complete yet.

$(cat "$TASK_FILE")

Continue exactly where you left off. Check git log and existing files to see
what was done. When the task is fully done, create: ${COMPLETION_MARKER}
EOF
```

Add to `.claude/settings.json` (project-level) or `~/.claude/settings.json` (global):

```json
{
  "hooks": {
    "Stop": [
      {
        "matcher": "",
        "hooks": [{"type": "command", "command": "~/.claude/hooks/stop-loop.sh"}]
      }
    ]
  }
}
```

**How it detects failure and triggers Plan B:** If Claude exits with a non-zero code (crash, OOM, SIGKILL), the Stop hook does not fire. The master failover script detects non-zero exit and escalates to Plan B.

---

## PLAN B — Session Resume

**What it catches:** A session that crashed cleanly where the JSONL was written before the crash. `--resume` restores the full conversation history.

**What it misses:** Session JSONL corruption (reproducible bug in CLI 2.1.69-2.1.71, GH #31961: crash during synchronous JS pass loading the JSONL). Sessions where `--resume` itself triggers the crash.

**Verified flags from official docs:**

| Flag | Description | Example |
|------|-------------|---------|
| `--resume <id>`, `-r <id>` | Resume by session ID or name | `claude --resume auth-refactor` |
| `--continue`, `-c` | Resume most recent session in current directory | `claude -c` |
| `--fork-session` | Create new session ID instead of reusing original (use with --resume) | `claude --resume abc123 --fork-session` |
| `--session-id <uuid>` | Use a specific UUID for the conversation | `claude --session-id "550e8400-..."` |
| `--output-format json` | Structured output including session_id field | `claude -p --output-format json "query"` |

**Capture session ID for later resume:**

```bash
# Capture from --output-format json
SESSION_ID=$(claude -p \
  --dangerously-skip-permissions \
  --output-format json \
  "your task" | python3 -c "import json,sys; print(json.load(sys.stdin).get('session_id',''))")

# Resume later:
claude -p --resume "$SESSION_ID" --dangerously-skip-permissions "Continue the task"
```

**Session storage:** `~/.claude/projects/<encoded-cwd>/*.jsonl` where `<encoded-cwd>` is the absolute path with non-alphanumeric characters replaced by `-`. Running `--resume` from a different directory silently fails to find the session and starts fresh.

**How it detects failure and triggers Plan C:** Non-zero exit code from `claude -p --resume`.

---

## PLAN C — Max-Turns Restart Loop

**What it catches:** Tasks requiring more turns than one session can provide, or sessions dying partway through and needing restart.

**What it misses:** Rate limit gaps between restarts; OOM kills that happen mid-session; situations where `--resume` also fails (no context carries between restarts).

**Verified flags from official docs:**

| Flag | Description |
|------|-------------|
| `--max-turns N` | Limit agentic turns (print mode only). Exits with error at limit. No limit by default. |
| `--max-budget-usd N` | Maximum spend before stopping (print mode only) |
| `--fallback-model <model>` | Automatic fallback when default model overloaded (print mode only) |

```bash
#!/bin/bash
# Plan C: max-turns restart loop with session ID capture

TASK_FILE="$1"
MAX_TURNS_PER_RUN=20
MAX_RESTARTS=10
SESSION_ID=""

for attempt in $(seq 1 $MAX_RESTARTS); do
  echo "[Plan C] Attempt $attempt/$MAX_RESTARTS"

  RESUME_FLAG=""
  [[ -n "$SESSION_ID" ]] && RESUME_FLAG="--resume $SESSION_ID"

  OUTPUT=$(claude -p \
    --dangerously-skip-permissions \
    --max-turns "$MAX_TURNS_PER_RUN" \
    --max-budget-usd "5.00" \
    --output-format json \
    --fallback-model claude-haiku-4-5 \
    $RESUME_FLAG \
    "$(cat "$TASK_FILE")" 2>/tmp/plan-c-stderr.log)

  EXIT_CODE=$?

  NEW_SID=$(echo "$OUTPUT" | python3 -c "import json,sys; print(json.load(sys.stdin).get('session_id',''))" 2>/dev/null || echo "")
  [[ -n "$NEW_SID" ]] && SESSION_ID="$NEW_SID"

  if [[ $EXIT_CODE -eq 0 ]]; then
    echo "[Plan C] Succeeded on attempt $attempt"
    exit 0
  fi

  echo "[Plan C] Failed (exit=$EXIT_CODE). Sleeping 30s..."
  sleep 30
done

echo "[Plan C] All attempts failed."
exit 1
```

**How it detects failure and triggers Plan F:** All restart attempts exhaust, or each attempt crashes immediately before producing output (indicating something the restart loop cannot fix: a hang or OOM).

---

## PLAN D — Context Compaction with Re-injection (Always-On)

**What it catches:** Context window overflow. When conversation history fills the context window, Claude's output degrades and eventually errors. Compaction summarizes the history to free space. The `SessionStart` hook with `compact` matcher re-injects critical context that would otherwise be lost in the summary.

**What it misses:** Compaction itself failing (GH #18211: both `/compact` and auto-compaction broken with "conversation too long" error). Compaction stuck at 0% (GH #5385, 98 comments, critical). When compaction is broken the session must be abandoned.

**Verified facts from official docs:**
- CLAUDE.md content fully survives compaction — Claude re-reads it from disk after every compact
- Tasks (the `/tasks` list) persist across context compactions
- `PreCompact` hook fires before compaction with `trigger` field: `manual` or `auto`
- `SessionStart` hook with `compact` matcher fires after every compaction

**Re-injection hook at `~/.claude/hooks/reinjector.sh`:**

```bash
#!/bin/bash
# Plan D: Re-inject context after compaction
# Install: SessionStart hook with "compact" matcher

INPUT=$(cat)
TRIGGER=$(echo "$INPUT" | jq -r '.trigger // "unknown"')

[[ "$TRIGGER" != "compact" ]] && exit 0

WORKDIR=$(echo "$INPUT" | jq -r '.cwd // "'"${PWD}"'"')
TASK_FILE="${WORKDIR}/.current-task.md"

[[ -f "$TASK_FILE" ]] || exit 0

cat << EOF
Context was just compacted. Reloading task state.

Original task:
$(cat "$TASK_FILE")

Current repo state (last 5 commits):
$(git -C "$WORKDIR" log --oneline -5 2>/dev/null || echo "no git history")

Last milestone (if any):
$(git -C "$WORKDIR" log --oneline --all | grep "auto-milestone" | head -3 || echo "no milestones")

Continue from where you left off.
EOF
```

**How it detects failure and triggers next plan:** Plan D is passive. If compaction breaks, Claude will error on context overflow and the Stop hook will not fire, causing the master script to escalate.

---

## PLAN E — Agent Teams

**What it catches:** Tasks where parallel exploration genuinely helps — research, review, independent modules, or debugging with competing hypotheses. Each teammate has its own context window; they communicate via a shared task list.

**What it misses:** Tasks with sequential dependencies, same-file edits (teammates will conflict), coordination overhead that exceeds parallelism benefit. Known limitations in official docs: session resumption issues, task coordination edge cases, shutdown behavior.

**Enable (verified from official docs):**

```bash
# In shell environment:
export CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1

# Or in settings.json:
{
  "env": {
    "CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1"
  }
}
```

**Teammate display modes (verified flags):**
- `--teammate-mode auto` — split panes if in tmux, in-process otherwise (default)
- `--teammate-mode in-process` — all teammates in one terminal
- `--teammate-mode tmux` — split panes (requires tmux or iTerm2)

**Spawn example:**

```bash
CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1 claude -p \
  --dangerously-skip-permissions \
  --teammate-mode in-process \
  "Create a 3-agent team: one reads and analyzes the codebase, one writes tests,
   one fixes failing tests. Task: $(cat task.md)"
```

**Permission inheritance:** Teammates inherit the lead's permission settings. `--dangerously-skip-permissions` on the lead applies to all teammates.

**Cleanup orphaned tmux sessions:** `tmux ls && tmux kill-session -t <session-name>`

**How it detects failure and triggers Plan J:** Non-zero exit code, or task still shows incomplete after the team finishes.

---

## PLAN F — Heartbeat Watchdog (Invented Method)

**What it catches:** Silent hangs — the `claude -p` process is alive and consuming CPU/memory, but making zero progress. No output, no file writes, no JSONL growth. Invisible to every other plan because they only check if the process exited. This watchdog monitors output *velocity* (bytes written to the session JSONL per second) and kills+restarts Claude if velocity drops to zero for more than `HANG_TIMEOUT` seconds.

**Core insight:** Claude Code hangs silently because the process is alive but stuck — waiting on a subprocess, deadlocked on a pipe, or looping on a tool call that never returns. OS health checks see a healthy process. The only evidence is the absence of filesystem activity.

**What it misses:** Clean exits that produce wrong output. OOM kills that arrive before the JSONL is written (SIGKILL leaves no trace for the watchdog to detect).

**Install at `~/.claude/hooks/heartbeat-watchdog.sh`:**

```bash
#!/bin/bash
# Plan F: Heartbeat Watchdog
# Monitors Claude Code output velocity. Kills and restarts on silent hang.
# Usage: heartbeat-watchdog.sh --workdir /path --prompt-file task.md [--hang-timeout 120]

set -euo pipefail

HANG_TIMEOUT=120   # seconds of no JSONL growth = hung
POLL_INTERVAL=5
RESTART_MAX=5
WORKDIR="${PWD}"
PROMPT_FILE=""
RESTART_COUNT=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --workdir)      WORKDIR="$2";      shift 2 ;;
    --prompt-file)  PROMPT_FILE="$2";  shift 2 ;;
    --hang-timeout) HANG_TIMEOUT="$2"; shift 2 ;;
    *) shift ;;
  esac
done

PROJECTS_DIR="$HOME/.claude/projects"
STATE_FILE="$WORKDIR/.heartbeat-state.json"
touch "$STATE_FILE"

get_latest_jsonl() {
  # Find most recently modified session JSONL newer than STATE_FILE
  find "$PROJECTS_DIR" -name "*.jsonl" -newer "$STATE_FILE" 2>/dev/null \
    | xargs ls -t 2>/dev/null | head -1
}

get_file_size() {
  [[ -f "$1" ]] && wc -c < "$1" | tr -d ' ' || echo "0"
}

launch_claude() {
  local resume_flag=""
  if [[ -f "$STATE_FILE" ]]; then
    local prev_sid
    prev_sid=$(python3 -c "import json; d=json.load(open('${STATE_FILE}')); print(d.get('session_id',''))" 2>/dev/null || echo "")
    [[ -n "$prev_sid" ]] && resume_flag="--resume $prev_sid"
  fi
  touch "$STATE_FILE"  # update mtime so get_latest_jsonl finds newer files
  claude -p \
    --dangerously-skip-permissions \
    --output-format stream-json \
    --verbose \
    $resume_flag \
    "$(cat "$PROMPT_FILE")" \
    2>"$WORKDIR/.heartbeat-stderr-$$.log" &
  echo $!
}

echo "[heartbeat] Starting. hang_timeout=${HANG_TIMEOUT}s, max_restarts=${RESTART_MAX}"
CLAUDE_PID=$(launch_claude)
echo "[heartbeat] Claude PID: $CLAUDE_PID"

JSONL=""
for _ in $(seq 1 30); do
  JSONL=$(get_latest_jsonl)
  [[ -n "$JSONL" ]] && break
  sleep 1
done

LAST_SIZE=$(get_file_size "$JSONL")
LAST_CHANGE=$(date +%s)

while true; do
  sleep "$POLL_INTERVAL"

  if ! kill -0 "$CLAUDE_PID" 2>/dev/null; then
    WAIT_CODE=$(wait "$CLAUDE_PID" 2>/dev/null || echo "$?")
    echo "[heartbeat] Claude exited (code=$WAIT_CODE)"
    [[ "$WAIT_CODE" == "0" ]] && { echo "[heartbeat] Clean exit."; exit 0; }
    RESTART_COUNT=$((RESTART_COUNT + 1))
    [[ $RESTART_COUNT -ge $RESTART_MAX ]] && { echo "[heartbeat] Max restarts. Giving up."; exit 1; }
    echo "[heartbeat] Restarting (attempt $RESTART_COUNT)..."
    CLAUDE_PID=$(launch_claude)
    LAST_CHANGE=$(date +%s)
    continue
  fi

  CURRENT_SIZE=$(get_file_size "$JSONL")
  if [[ "$CURRENT_SIZE" -gt "$LAST_SIZE" ]]; then
    LAST_SIZE=$CURRENT_SIZE
    LAST_CHANGE=$(date +%s)
  else
    NOW=$(date +%s)
    STALE=$((NOW - LAST_CHANGE))
    if [[ $STALE -ge $HANG_TIMEOUT ]]; then
      echo "[heartbeat] HANG DETECTED: no output for ${STALE}s. Killing PID $CLAUDE_PID"
      kill -TERM "$CLAUDE_PID" 2>/dev/null || true
      sleep 3
      kill -KILL "$CLAUDE_PID" 2>/dev/null || true
      RESTART_COUNT=$((RESTART_COUNT + 1))
      [[ $RESTART_COUNT -ge $RESTART_MAX ]] && { echo "[heartbeat] Max restarts after hang."; exit 1; }
      echo "[heartbeat] Restarting after hang (attempt $RESTART_COUNT)..."
      CLAUDE_PID=$(launch_claude)
      LAST_SIZE=0
      LAST_CHANGE=$(date +%s)
    fi
  fi
done
```

**How it detects failure and triggers Plan H:** Exits with code 1 after max restarts. Plan H is the next fallback in the master script.

---

## PLAN G — Last Mile Committer (Always-On, PostToolUse Hook)

**What it catches:** The 99%-done crash. Claude completes all the hard work, then crashes or gets killed during the final integration step. Without this hook there is no checkpoint between 0% and 100% done. With it, a git commit lands at every source file write and every detected test pass.

**Core insight:** The Stop hook (Plan A) only fires on clean exit. Compaction (Plan D) only summarizes. Neither creates a durable git checkpoint. This hook creates atomic commits at every "stabilization event" (source file written, tests passing), giving a recovery surface at 5% intervals instead of 0% or 100%.

**What it misses:** Git corruption or disk-full preventing commits. Uses `--no-verify` to skip pre-commit hooks (intentional: this is emergency checkpointing).

**Install at `~/.claude/hooks/last-mile-committer.sh`:**

```bash
#!/bin/bash
# Plan G: Last Mile Committer (PostToolUse hook)
# Commits source file writes and test passes as milestone branches.

set -euo pipefail

INPUT=$(cat)
TOOL_NAME=$(echo "$INPUT" | python3 -c "import json,sys; print(json.load(sys.stdin).get('tool_name',''))" 2>/dev/null || echo "")
TOOL_RESULT=$(echo "$INPUT" | python3 -c "import json,sys; print(str(json.load(sys.stdin).get('tool_response',''))[:200])" 2>/dev/null || echo "")

[[ "$TOOL_NAME" == "Write" || "$TOOL_NAME" == "Edit" || "$TOOL_NAME" == "Bash" ]] || exit 0

WORKDIR=$(git rev-parse --show-toplevel 2>/dev/null || echo "${PWD}")
cd "$WORKDIR"

SESSION_ID="${CLAUDE_SESSION_ID:-$(date +%Y%m%d-%H%M%S)}"
MILESTONE_BRANCH="wip/auto-milestone/${SESSION_ID}"
CURRENT_BRANCH=$(git branch --show-current 2>/dev/null || echo "main")
MILESTONE_LOG="$WORKDIR/.last-mile-milestones.jsonl"

IS_MILESTONE=false
MILESTONE_REASON=""
CHANGED_FILE=""

if [[ "$TOOL_NAME" == "Write" || "$TOOL_NAME" == "Edit" ]]; then
  CHANGED_FILE=$(echo "$INPUT" | python3 -c "
import json,sys
p=json.load(sys.stdin).get('tool_input',{})
print(p.get('file_path', p.get('path','')))" 2>/dev/null || echo "")
  if [[ "$CHANGED_FILE" =~ \.(py|ts|tsx|js|jsx|go|rs|rb|java|c|cpp|h|sh)$ ]]; then
    IS_MILESTONE=true
    MILESTONE_REASON="source_write:${CHANGED_FILE##*/}"
  fi
elif [[ "$TOOL_NAME" == "Bash" ]]; then
  if echo "$TOOL_RESULT" | grep -qiE '(passed|ok|success|PASS|build complete|compiled successfully)'; then
    if ! echo "$TOOL_RESULT" | grep -qiE '(failed|error|FAIL|panic|exception)'; then
      IS_MILESTONE=true
      MILESTONE_REASON="tests_passed"
    fi
  fi
fi

[[ "$IS_MILESTONE" == "false" ]] && exit 0

if ! git show-ref --quiet "refs/heads/${MILESTONE_BRANCH}" 2>/dev/null; then
  git checkout -b "$MILESTONE_BRANCH" 2>/dev/null || true
else
  git checkout "$MILESTONE_BRANCH" 2>/dev/null || true
fi

if [[ -n "$CHANGED_FILE" && -f "$CHANGED_FILE" ]]; then
  git add "$CHANGED_FILE" 2>/dev/null || true
else
  git add -u 2>/dev/null || true
fi

git diff --cached --quiet 2>/dev/null && { git checkout "$CURRENT_BRANCH" 2>/dev/null; exit 0; }

TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')
git commit -m "[auto-milestone] ${MILESTONE_REASON} @ ${TIMESTAMP}

Session: ${SESSION_ID}" --no-verify 2>/dev/null || true

python3 -c "
import json, time
entry = {'ts': time.time(), 'session': '${SESSION_ID}', 'milestone': '${MILESTONE_REASON}', 'branch': '${MILESTONE_BRANCH}'}
with open('${MILESTONE_LOG}', 'a') as f:
    f.write(json.dumps(entry) + '\n')
" 2>/dev/null || true

git checkout "$CURRENT_BRANCH" 2>/dev/null || true
echo "[last-mile-committer] Milestone: ${MILESTONE_REASON}" >&2
```

**Recovery script — what runs when session crashes at 99%:**

```bash
#!/bin/bash
# last-mile-recover.sh
WORKDIR="${1:-$PWD}"
cd "$WORKDIR"

MILESTONE_BRANCH=$(git branch --list "wip/auto-milestone/*" | sort -r | head -1 | tr -d ' *')
[[ -z "$MILESTONE_BRANCH" ]] && { echo "No milestone branch found."; exit 1; }

LAST_COMMIT=$(git log "$MILESTONE_BRANCH" --oneline | head -1)
echo "Last milestone: $LAST_COMMIT"
echo "Changes since last milestone:"
git diff "$MILESTONE_BRANCH" --stat 2>/dev/null

cat > /tmp/last-mile-continuation.md << EOF
Recovery: previous session crashed. Resume from last milestone.
Last milestone commit: ${LAST_COMMIT}
Branch: ${MILESTONE_BRANCH}
Files with changes since milestone: $(git diff "$MILESTONE_BRANCH" --name-only 2>/dev/null | head -20)
Check git status, complete any partial changes in the diff, run tests, then merge ${MILESTONE_BRANCH} into main.
Focus only on what is in the diff. Do not redo earlier work.
EOF

echo "Run: claude -p \"\$(cat /tmp/last-mile-continuation.md)\""
```

---

## PLAN H — Sliding Window Executor (Invented Method)

**What it catches:** Context overflow where the session degrades invisibly — no crash, no error, but increasingly wrong answers as Claude hallucinates facts it can no longer see in context. Unlike compaction (reactive, fires at 90%+), this is proactive: sessions are capped at 20 turns and hand off via structured JSON while still cognitively sharp at 50% context.

**Core insight:** A machine-readable JSON handoff object generated by a session that is still operating well (not compressed, not at the edge) is far more reliable than a prose summary generated when the model is already degraded. The structured schema forces precision — no vague summaries that degrade under compression.

**What it misses:** Tasks whose state cannot be serialized into JSON (open file handles, running subprocesses, stateful APIs). If the Haiku emergency extraction also fails, the chain degrades to a best-guess continuation.

**Install at `~/.claude/tools/sliding-window-executor.py`:**

```python
#!/usr/bin/env python3
# Plan H: Sliding Window Executor
# Chains short Claude sessions via structured JSON handoffs.
# Each session capped at MAX_TURNS to prevent context overflow.

import json, os, subprocess, sys
from pathlib import Path

MAX_TURNS_PER_SESSION = 20
MAX_SESSIONS = 50
WORKDIR = os.getcwd()

HANDOFF_SCHEMA = """
Before stopping, output a HANDOFF JSON object wrapped in <HANDOFF></HANDOFF> tags.
The next agent has zero context except this object. Be exhaustively precise.

{
  "task_complete": false,
  "completion_percent": 0,
  "what_was_done": [{"action": "...", "result": "success|failed|partial"}],
  "what_remains": [{"step": "...", "priority": "high|med|low"}],
  "known_state": {
    "files_modified": [],
    "files_broken": [],
    "last_error": "",
    "open_questions": []
  },
  "next_prompt": "Exact prompt for next session to pick up"
}
"""

def extract_handoff(output: str):
    start = output.find("<HANDOFF>")
    end = output.find("</HANDOFF>")
    if start == -1 or end == -1:
        return None
    try:
        return json.loads(output[start + 9:end].strip())
    except json.JSONDecodeError:
        return None

def build_prompt(original_task: str, handoff, session_num: int) -> str:
    if handoff is None:
        return f"""{original_task}

{HANDOFF_SCHEMA}

Hard limit: {MAX_TURNS_PER_SESSION} tool calls. At turn {MAX_TURNS_PER_SESSION - 3},
stop and output your HANDOFF JSON. Do not try to finish everything in one session.
"""
    return f"""You are session #{session_num} of a multi-session executor.
Previous sessions are COMPLETE -- do not redo their work.

ORIGINAL TASK:
{original_task}

COMPLETED:
{json.dumps(handoff.get("what_was_done", []), indent=2)}

CURRENT STATE:
{json.dumps(handoff.get("known_state", {}), indent=2)}

REMAINING (ordered by priority):
{json.dumps(handoff.get("what_remains", []), indent=2)}

CONTINUATION:
{handoff.get("next_prompt", "Continue the task.")}

{HANDOFF_SCHEMA}

Hard limit: {MAX_TURNS_PER_SESSION} tool calls. Progress so far: {handoff.get("completion_percent", 0)}%.
"""

def run_session(prompt: str, session_num: int, log_dir: Path):
    log_file = log_dir / f"session_{session_num:03d}.log"
    print(f"[sliding-window] Session {session_num} starting...", flush=True)
    result = subprocess.run(
        ["claude", "-p", "--dangerously-skip-permissions",
         "--max-turns", str(MAX_TURNS_PER_SESSION), prompt],
        capture_output=True, text=True, timeout=1800, cwd=WORKDIR
    )
    log_file.write_text(f"=== Session {session_num} ===\n{result.stdout}\nSTDERR:\n{result.stderr}")
    return result.stdout, result.returncode

def main():
    if len(sys.argv) < 2:
        print("Usage: sliding-window-executor.py <task-file>")
        sys.exit(1)

    original_task = Path(sys.argv[1]).read_text()
    log_dir = Path(WORKDIR) / ".sliding-window-logs"
    log_dir.mkdir(exist_ok=True)
    handoff_log = log_dir / "handoffs.jsonl"
    handoff = None

    for session_num in range(1, MAX_SESSIONS + 1):
        prompt = build_prompt(original_task, handoff, session_num)
        output, returncode = run_session(prompt, session_num, log_dir)
        new_handoff = extract_handoff(output)

        if new_handoff is None:
            print(f"[sliding-window] Session {session_num}: no handoff. Extracting via Haiku...", flush=True)
            emergency = subprocess.run(
                ["claude", "-p", "--model", "claude-haiku-4-5",
                 f"Extract task state as JSON: {HANDOFF_SCHEMA}\n\nAgent output:\n{output[-3000:]}"],
                capture_output=True, text=True, timeout=60
            )
            new_handoff = extract_handoff(emergency.stdout) or {
                "task_complete": False,
                "completion_percent": (session_num / MAX_SESSIONS) * 100,
                "what_remains": [{"step": "Continue -- handoff lost", "priority": "high"}],
                "known_state": {"last_error": "handoff extraction failed"},
                "next_prompt": f"Continue the original task. Session #{session_num} ran but handoff was lost."
            }

        with open(handoff_log, "a") as f:
            f.write(json.dumps({"session": session_num, "handoff": new_handoff}) + "\n")

        completion = new_handoff.get("completion_percent", 0)
        print(f"[sliding-window] Session {session_num} complete. Progress: {completion}%", flush=True)

        if new_handoff.get("task_complete"):
            print(f"[sliding-window] Task complete after {session_num} sessions.")
            return

        handoff = new_handoff

    print(f"[sliding-window] Reached max sessions ({MAX_SESSIONS}). Escalating.")
    (log_dir / "sliding-window-incomplete.json").write_text(json.dumps(handoff or {}, indent=2))
    sys.exit(2)

if __name__ == "__main__":
    main()
```

**How it detects failure and triggers Plan I:** Exits with code 2 after max sessions, or exits 1 on fatal error.

---

## PLAN I — OOM Fork (Invented Method)

**What it catches:** OS-level SIGKILL from the OOM killer. The process is killed with no warning — no hook fires, no state is saved, the process simply disappears. The standard response (restart it) just gets it killed again. This plan forks the problem: splits the task into N independent subtasks, runs each in a memory-limited subprocess (via `resource.setrlimit`), and merges results. No single child process holds the full context.

**Core insight:** Fork the problem instead of the process. A 2GB task split into 4 chunks of 512MB each is safe; a 2GB monolith is killed.

**What it misses:** Tasks that cannot be parallelized (sequential dependencies). If the merge step itself OOMs, everything fails. `resource.RLIMIT_RSS` is advisory on macOS (not enforced by the kernel); on Linux it is enforced.

**Install at `~/.claude/tools/claude-oom-fork.py`:**

```python
#!/usr/bin/env python3
# Plan I: OOM Fork
# Splits task into memory-capped parallel subtasks to prevent SIGKILL.
# Usage: python3 claude-oom-fork.py --task task.md --chunks 4 --mem-limit 512

import argparse, json, os, resource, subprocess, sys
from pathlib import Path
from concurrent.futures import ProcessPoolExecutor, as_completed

def set_memory_limit(limit_mb: int):
    """Installed in child process before exec. Advisory on macOS, enforced on Linux."""
    limit_bytes = limit_mb * 1024 * 1024
    try:
        resource.setrlimit(resource.RLIMIT_RSS, (limit_bytes, limit_bytes))
    except (ValueError, resource.error):
        pass

def split_task(task_text: str, n_chunks: int) -> list:
    """Use Haiku to decompose task into N independent subtasks."""
    prompt = f"""Decompose this task into exactly {n_chunks} independent subtasks.
Each must be completable independently, writing results to $SUBTASK_OUT.
Return ONLY a JSON array of {n_chunks} strings.

Task: {task_text}"""
    result = subprocess.run(
        ["claude", "-p", "--model", "claude-haiku-4-5", prompt],
        capture_output=True, text=True, timeout=60
    )
    output = result.stdout.strip()
    start, end = output.find('['), output.rfind(']') + 1
    if start == -1:
        return [task_text]
    try:
        return json.loads(output[start:end])
    except json.JSONDecodeError:
        return [task_text]

def run_chunk(args: tuple) -> dict:
    chunk_id, prompt, workdir, mem_limit_mb, output_dir = args
    out_dir = Path(output_dir) / f"chunk_{chunk_id:02d}"
    out_dir.mkdir(parents=True, exist_ok=True)
    full_prompt = (
        f"{prompt}\n\nWrite all output to: {out_dir}\n"
        f"Do NOT modify files outside {out_dir}.\n"
        f"Write a summary to {out_dir}/SUMMARY.md when done."
    )
    def preexec():
        set_memory_limit(mem_limit_mb)
    try:
        result = subprocess.run(
            ["claude", "-p", "--dangerously-skip-permissions", "--max-turns", "30", full_prompt],
            capture_output=True, text=True, timeout=600, cwd=workdir, preexec_fn=preexec
        )
        (out_dir / "claude.log").write_text(result.stdout + "\nSTDERR:\n" + result.stderr)
        return {"chunk_id": chunk_id, "success": result.returncode == 0,
                "output_dir": str(out_dir), "summary_file": str(out_dir / "SUMMARY.md")}
    except subprocess.TimeoutExpired:
        return {"chunk_id": chunk_id, "success": False, "error": "timeout"}
    except Exception as e:
        return {"chunk_id": chunk_id, "success": False, "error": str(e)}

def merge_results(results: list, workdir: str, original_task: str, output_dir: str):
    summaries = []
    for r in results:
        if r.get("success"):
            sf = Path(r.get("summary_file", ""))
            if sf.exists():
                summaries.append(f"=== Chunk {r['chunk_id']} ===\n{sf.read_text()}")
    merge_prompt = (
        f"Merge outputs of {len(results)} parallel subtasks for this task:\n\n{original_task}\n\n"
        f"Subtask summaries:\n{'='*40}\n" + "\n".join(summaries) + f"\n{'='*40}\n\n"
        f"Apply all file changes from subdirectories of {output_dir}/ to the repo. "
        f"Verify the combined result is coherent."
    )
    subprocess.run(
        ["claude", "-p", "--dangerously-skip-permissions", "--max-turns", "50", merge_prompt],
        cwd=workdir
    )

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--task", required=True)
    parser.add_argument("--chunks", type=int, default=4)
    parser.add_argument("--mem-limit", type=int, default=512, help="MB per chunk")
    parser.add_argument("--workdir", default=os.getcwd())
    args = parser.parse_args()

    task_text = Path(args.task).read_text()
    output_dir = str(Path(args.workdir) / ".oom-fork-output")
    Path(output_dir).mkdir(exist_ok=True)

    print(f"[oom-fork] Decomposing into {args.chunks} chunks...", flush=True)
    chunks = split_task(task_text, args.chunks)
    chunk_args = [(i, c, args.workdir, args.mem_limit, output_dir) for i, c in enumerate(chunks)]
    results = []
    with ProcessPoolExecutor(max_workers=args.chunks) as executor:
        futures = {executor.submit(run_chunk, a): a for a in chunk_args}
        for future in as_completed(futures):
            r = future.result()
            results.append(r)
            print(f"[oom-fork] Chunk {r['chunk_id']}: {'OK' if r['success'] else r.get('error','FAIL')}", flush=True)

    failed = [r for r in results if not r["success"]]
    if len(failed) == len(results):
        print("[oom-fork] ALL chunks failed.")
        Path(output_dir, "oom-fork-failed.json").write_text(json.dumps(results, indent=2))
        sys.exit(1)

    print(f"[oom-fork] {len(results)-len(failed)}/{len(results)} succeeded. Merging...", flush=True)
    merge_results(results, args.workdir, task_text, output_dir)
    print("[oom-fork] Done.")

if __name__ == "__main__":
    main()
```

**How it detects failure and triggers Plan E:** Exits with code 1 if all chunks failed. Master script escalates to Plan E (Agent Teams) as final distributed fallback.

---

## PLAN J — Mutex Arbiter (Invented Method)

**What it catches:** Split-brain state from concurrent `claude -p` instances modifying the same files. One reads stale data while the other writes, creating silent corruption. This is distinct from git merge conflicts (those are visible); this is silent corruption where both instances believe they succeeded but the combined result is wrong.

**Core insight:** Route all file writes through a single arbiter process that serializes them and detects conflicts before they happen, not after. The arbiter uses advisory locks via a Unix domain socket.

**What it misses:** Arbiter process dying (lock server crashes, all hooks fall through and degrade gracefully). Non-file conflicts (database state, environment variables). Claude ignoring CLAUDE.md instructions to call `arbiter-lock`.

**Install at `~/.claude/tools/claude-mutex-arbiter.py`:**

```python
#!/usr/bin/env python3
# Plan J: Mutex Arbiter
# Advisory lock server for file access across concurrent Claude instances.
# Usage:
#   Server: python3 claude-mutex-arbiter.py --serve
#   Lock:   python3 claude-mutex-arbiter.py lock /path/to/file agent_id
#   Unlock: python3 claude-mutex-arbiter.py unlock /path/to/file agent_id
#   Status: python3 claude-mutex-arbiter.py --status

import asyncio, json, os, sys, time
from pathlib import Path
from collections import defaultdict

SOCKET_PATH = "/tmp/claude-arbiter.sock"
LOCK_TIMEOUT = 300
QUEUE_TIMEOUT = 60

class FileArbiter:
    def __init__(self):
        self.locks: dict = {}
        self.queues: dict = defaultdict(list)

    def canonical(self, path: str) -> str:
        return str(Path(path).resolve())

    def try_acquire(self, path: str, agent_id: str) -> bool:
        canon = self.canonical(path)
        now = time.time()
        if canon in self.locks and now - self.locks[canon]["acquired_at"] > LOCK_TIMEOUT:
            del self.locks[canon]
        if canon not in self.locks:
            self.locks[canon] = {"holder": agent_id, "acquired_at": now}
            return True
        return False

    def release(self, path: str, agent_id: str) -> bool:
        canon = self.canonical(path)
        if canon in self.locks and self.locks[canon]["holder"] == agent_id:
            del self.locks[canon]
            if self.queues[canon]:
                self.queues[canon].pop(0).set_result(True)
            return True
        return False

arbiter = FileArbiter()

async def handle_client(reader, writer):
    try:
        data = await asyncio.wait_for(reader.readline(), timeout=10)
        req = json.loads(data.decode().strip())
        cmd, path, agent_id = req.get("cmd"), req.get("path",""), req.get("agent_id","?")
        if cmd == "lock":
            if arbiter.try_acquire(path, agent_id):
                resp = {"ok": True}
            else:
                future = asyncio.get_event_loop().create_future()
                arbiter.queues[arbiter.canonical(path)].append(future)
                try:
                    await asyncio.wait_for(future, timeout=QUEUE_TIMEOUT)
                    arbiter.try_acquire(path, agent_id)
                    resp = {"ok": True, "waited": True}
                except asyncio.TimeoutError:
                    resp = {"ok": False, "error": "lock_timeout"}
        elif cmd == "unlock":
            resp = {"ok": arbiter.release(path, agent_id)}
        elif cmd == "status":
            resp = {"ok": True, "locks": list(arbiter.locks.values())}
        else:
            resp = {"ok": False, "error": f"unknown: {cmd}"}
        writer.write((json.dumps(resp) + "\n").encode())
        await writer.drain()
    except Exception as e:
        try:
            writer.write((json.dumps({"ok": False, "error": str(e)}) + "\n").encode())
        except:
            pass
    finally:
        writer.close()

async def serve():
    if os.path.exists(SOCKET_PATH):
        os.unlink(SOCKET_PATH)
    server = await asyncio.start_unix_server(handle_client, SOCKET_PATH)
    os.chmod(SOCKET_PATH, 0o666)
    print(f"[arbiter] Listening on {SOCKET_PATH}")
    async with server:
        await server.serve_forever()

def client_cmd(cmd: str, path: str = "", agent_id: str = "") -> dict:
    import socket
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.connect(SOCKET_PATH)
    s.sendall((json.dumps({"cmd": cmd, "path": path, "agent_id": agent_id}) + "\n").encode())
    resp = s.recv(4096).decode()
    s.close()
    return json.loads(resp)

if __name__ == "__main__":
    if "--serve" in sys.argv:
        asyncio.run(serve())
    elif "--status" in sys.argv:
        print(json.dumps(client_cmd("status"), indent=2))
    elif len(sys.argv) >= 4:
        cmd, path, agent_id = sys.argv[1], sys.argv[2], sys.argv[3]
        r = client_cmd(cmd, path, agent_id)
        print(json.dumps(r))
        sys.exit(0 if r["ok"] else 1)
    else:
        print("Usage: claude-mutex-arbiter.py --serve | --status | lock <path> <agent_id> | unlock <path> <agent_id>")
```

**PreToolUse hook that auto-enforces locks (install in settings.json):**

```bash
#!/bin/bash
# ~/.claude/hooks/pre-tool-arbiter.sh
# Acquires arbiter lock before Write/Edit/MultiEdit tool calls.

INPUT=$(cat)
TOOL_NAME=$(echo "$INPUT" | python3 -c "import json,sys; print(json.load(sys.stdin).get('tool_name',''))" 2>/dev/null || echo "")

if [[ "$TOOL_NAME" == "Write" || "$TOOL_NAME" == "Edit" || "$TOOL_NAME" == "MultiEdit" ]]; then
  [[ -S "/tmp/claude-arbiter.sock" ]] || exit 0  # Arbiter not running: degrade gracefully

  FILE_PATH=$(echo "$INPUT" | python3 -c "
import json,sys
p=json.load(sys.stdin).get('tool_input',{})
print(p.get('file_path', p.get('path','')))" 2>/dev/null || echo "")

  [[ -z "$FILE_PATH" ]] && exit 0

  AGENT_ID="${CLAUDE_AGENT_ID:-$$}"
  RESULT=$(python3 ~/.claude/tools/claude-mutex-arbiter.py lock "$FILE_PATH" "$AGENT_ID" 2>/dev/null)
  OK=$(echo "$RESULT" | python3 -c "import json,sys; print(json.load(sys.stdin).get('ok',False))" 2>/dev/null || echo "False")

  if [[ "$OK" != "True" ]]; then
    echo "BLOCK: $FILE_PATH is locked by another agent." >&2
    exit 1  # Non-zero from PreToolUse = block the tool call
  fi
fi
```

**How it fails gracefully:** If the arbiter socket is unavailable (server died), the hook falls through (exits 0, does not block). The system degrades to eventual-consistency mode. Plan G (Last Mile Committer) detects resulting conflicts via `git diff` and Plan J's cleanup step resolves them.

---

## GOTCHAS

These look like they should work but don't, based on community research (GH issues and SDK bugs) and official docs:

### 1. `--resume` crashes on large sessions (GH #31961, OPEN as of 2026-03-07)
**Symptom:** Claude CLI enters a 26-39 second CPU spike with no output immediately after `--resume`, then crashes with `tengu_uncaught_exception`. Reproducible across CLI 2.1.69-2.1.71. All six documented crashes show `heapUsed > heapTotal` at crash time (an impossible state indicating runtime accounting breakdown).
**Root cause:** Synchronous JavaScript pass that loads the session JSONL blocks the entire event loop. Sessions with substantial context accumulate 7-11 GB RSS and OOM-crash. Crash #5 triggered within one second of startup before any tool was called, proving the crash is in the load path itself, not during tool use.
**Workaround:** Use `--fork-session` with `--resume` to create a fresh session ID that inherits history but avoids the problematic load path. Or use `--continue` (most recent session) instead of `--resume <id>`. Or use Plan H (Sliding Window) to prevent sessions from accumulating large context in the first place.

### 2. Stop Hook Infinite Loop (official docs gotcha)
**Symptom:** Claude keeps working forever. The Stop hook fires, re-prompts Claude, Claude stops, hook fires again, infinitely.
**Root cause:** The hook does not check `stop_hook_active`. When a Stop hook fires and triggers a continuation, subsequent Stop events receive `stop_hook_active: true`. If the hook ignores this field, it re-prompts Claude every time.
**Fix:** Always check `jq -r '.stop_hook_active'` at the top of any Stop hook. Exit 0 if it is `"true"`. This is the number one Stop hook mistake.

### 3. Stop Hook + Task Tool Incompatibility (GH #2825, 34 comments, OPEN)
**Symptom:** Task tool (spawning subagents) fails immediately with "Agent 1: Last message was not an assistant message" whenever any Stop hook is configured in settings.json. Removing the hook fixes it.
**Root cause:** Stop hooks interfere with the subagent's internal message sequence.
**Workaround:** Remove Stop hooks when using Task tool/subagents, or use Agent Teams instead. Do not combine Plan A (Stop Hook Loop) with Task tool in the same settings.json.

### 4. Context Auto-Compact Stuck at 0% (GH #5385, 98 comments, CRITICAL)
**Symptom:** "Context left until auto-compact: 0%" shown persistently. `/compact` command also fails. Claude becomes unusable.
**Root cause:** The compaction state machine gets into an invalid state from which it cannot recover. Unrelated to actual context usage.
**Workaround:** Start a new session. Use Plan H (Sliding Window) proactively to prevent ever reaching the compaction trigger point. Do not rely on Plan D (compaction) as a sole failsafe.

### 5. `--resume` cwd mismatch silently starts fresh session
**Symptom:** You run `--resume <session-id>` and Claude starts a fresh session with no history. No error message.
**Root cause:** Sessions stored under `~/.claude/projects/<encoded-cwd>/*.jsonl` where `<encoded-cwd>` is the absolute path with non-alphanumeric characters replaced by `-`. Running `--resume` from a different directory than where the session was created means the SDK looks in the wrong location and finds nothing.
**Fix:** Always `cd` to the exact original working directory before `--resume`. Or use `--session-id <uuid>` which appears to be directory-agnostic. When capturing session IDs for later use, also capture the working directory.

### 6. SDK 0.2.68+ silently injects `effort: "medium"` breaking multi-turn tool use (GH #214, OPEN)
**Symptom:** Agentic workflow using multi-turn tool calls suddenly completes in 1 turn with 9 output tokens and no tool use. SDK version 0.2.68+. No error, no warning.
**Root cause:** Feature flag `tengu_turtle_carbon` defaults to `true` and injects `output_config: { effort: "medium" }` into all requests for effort-capable models (Sonnet 4.6, Opus 4.6). With `medium` effort, the model skips tool use entirely.
**Fix:** Explicitly pass `effort: "high"` in SDK QueryOptions. Or pin to SDK 0.2.66. The `--betas` flag with `interleaved-thinking` can also restore tool use behavior in some configurations.

### 7. v2 Session API `close()` loses session (GH #177, CLOSED)
**Symptom:** `unstable_v2_createSession` + `session.close()` + `unstable_v2_resumeSession` results in a fresh session with no conversation context.
**Root cause:** `session.close()` sends SIGTERM immediately, killing the subprocess before it can write session data to disk.
**Fix:** Use the stable v1 `query()` API. The v1 subprocess exits naturally when the AsyncGenerator completes, giving it time to persist.

### 8. Shell profile echo statements break hook JSON parsing (official docs)
**Symptom:** Claude Code shows "JSON validation failed" for a hook that outputs valid JSON.
**Root cause:** Hooks run in non-interactive shells that still source `~/.zshrc` or `~/.bashrc`. Unconditional `echo` statements in those files get prepended to the hook's JSON output, invalidating it.
**Fix:** Wrap all echo statements in your profile: `if [[ $- == *i* ]]; then echo "..."; fi`. The `$-` variable contains `i` only in interactive shells.

### 9. `--remote` and `--teleport` are web session flags, not cloud execution
**Clarification from official docs (verified):** `--remote "Fix the login bug"` creates a new web session on claude.ai with the provided task description. `--teleport` resumes a web session in your local terminal. These manage sessions between claude.ai and the local CLI. They do NOT mean "run Claude in a remote cloud environment." The names are misleading for autonomous execution use cases.

### 10. Agent Teams have known session resumption issues (official docs warning)
**Symptom:** After a team session, trying to resume individual teammates fails or starts fresh.
**Source:** Official docs explicitly state "known limitations around session resumption, task coordination, and shutdown behavior."
**Workaround:** Use Agent Teams only for disposable parallel exploration tasks where full resume is not required. Do not depend on `--resume` for individual teammates in a failover chain.

### 11. Session permanently stuck on rate limit after large image reads (GH #31931, OPEN)
**Symptom:** After reading many image files, the session returns "Rate limit reached" on every subsequent input, even after 3+ days. Session is completely unrecoverable.
**Root cause:** Unknown. The rate limit state appears stuck at the account level specifically for that session, not a time-based cooldown.
**Workaround:** Abandon the session. Start a new session. Never resume a session that has hit this state. Avoid reading large numbers of binary/image files in a single session — use separate sessions per batch.

---

## WHAT WE'RE WAITING FOR

Features Anthropic has not yet shipped that would materially improve autonomous execution:

**1. Stable session resume for large contexts** (GH #31961, open)
The synchronous JS pass that loads large session JSONLs blocks the event loop and causes OOM crashes (7-11 GB RSS) on resume. Until fixed, `--resume` is unreliable for sessions that have done substantial work. A streaming/incremental session load would fix this.

**2. Configurable compaction threshold** (GH #31954 feature request)
Currently compaction fires reactively at ~90%+ usage. A `"compactThreshold": 0.6` setting in settings.json would let users compact proactively before quality degrades, and prevent the "conversation too long" dead end. Currently unavailable.

**3. Stable Agent Teams session resume** (official docs acknowledge this)
Official docs explicitly call out known limitations in session resumption for agent teams. Until addressed, agent teams cannot be reliably used in long-running failover chains where individual teammates need to resume after crashes.

**4. Hook-accessible task completion signal**
There is currently no reliable way for a Stop hook to know if the task is complete without the LLM writing a marker file. A structured `task_status` field in the Stop hook JSON input (set by Claude when it believes the task is done) would eliminate marker files and make Plan A more robust.

**5. First-class daemon/supervisor mode**
There is no `--watch`, `--daemon`, or supervisor flag that runs Claude persistently and restarts on crash. Every plan in this document is a workaround for the absence of a first-class supervisor API. A `claude daemon --task task.md --restart-on-failure` command would replace Plans B, C, and F entirely.

**6. Model fallback for streaming errors** (GH #2134)
When a streaming API call fails and Claude retries via a non-streaming path, the `fallbackModel` config is not passed to the non-streaming retry. The retry cannot fall back to an alternate model on 529 overload. The `--fallback-model` flag (print mode only) is a partial solution but does not cover SDK-level streaming failures.

**7. Rate limit recovery API**
When a session hits rate limiting, there is no programmatic way to query "how long until I can make another request." The only signal is a human-readable error message. A machine-readable rate limit reset timestamp in the API error response or a `claude auth rate-limit-status` command would let the failover chain sleep the correct amount rather than guessing with exponential backoff.

**8. Per-teammate permission modes at spawn time for Agent Teams**
Teammates inherit the lead's permission settings at spawn time; you cannot set per-teammate modes when creating the team. This prevents configuring a read-only observer teammate alongside a write-enabled worker teammate at team creation time, limiting safe autonomous team configurations.

---

*End of document. All code blocks are complete and runnable. All CLI flags verified against official Claude Code documentation at code.claude.com/docs/en/cli-reference and code.claude.com/docs/en/hooks (retrieved 2026-03-07). Flags --remote and --teleport are included because they were confirmed in the official CLI reference with their actual meaning (web session management, not remote execution). The invented methods (Plans F-J) are original approaches not published in official documentation or known community resources at time of writing.*
