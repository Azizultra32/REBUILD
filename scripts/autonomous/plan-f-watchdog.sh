#!/bin/bash
# plan-f-watchdog.sh — Kills and restarts Claude on silent hangs
# Usage: ./plan-f-watchdog.sh "prompt" [hang_timeout_seconds]
set -uo pipefail
PROMPT="${1:?Usage: $0 'prompt' [hang_timeout]}"
HANG_TIMEOUT="${2:-120}"
POLL_INTERVAL=10
MAX_RESTARTS=5
WORKDIR="$(pwd)"
LOG_DIR="$WORKDIR/.autonomous-logs"
LOGFILE="$LOG_DIR/plan-f-$(date +%Y%m%d-%H%M%S).log"
mkdir -p "$LOG_DIR"

LOCKFILE="/tmp/autonomous-claude.lock"
exec 9>"$LOCKFILE"
flock -n 9 || { echo "[Plan F] Another autonomous session is already running. Aborting." | tee -a "$LOGFILE"; exit 1; }

echo "[Plan F] Watchdog starting. Hang timeout: ${HANG_TIMEOUT}s" | tee -a "$LOGFILE"
RESTART_COUNT=0
CLAUDE_PID=""
start_claude() {
  env -i HOME="$HOME" PATH="$PATH" ANTHROPIC_API_KEY="${ANTHROPIC_API_KEY:-}" \
    claude -p --dangerously-skip-permissions --max-turns 50 "$PROMPT" >> "$LOGFILE" 2>&1 &
  CLAUDE_PID=$!
  echo "[Plan F] Started Claude PID: $CLAUDE_PID" | tee -a "$LOGFILE"
}
get_size() { local f="${1:-}"; [[ -f "$f" ]] && wc -c < "$f" | tr -d ' ' || echo "0"; }
get_jsonl_size() {
  find "$HOME/.claude/projects" -name "*.jsonl" -newer "$LOGFILE" 2>/dev/null \
    | xargs ls -t 2>/dev/null \
    | head -1 \
    | xargs wc -c 2>/dev/null \
    | awk '{print $1}' \
    || echo "0"
}
start_claude
LAST_SIZE=$(get_size "$LOGFILE")
LAST_JSONL=0
LAST_CHANGE=$(date +%s)
while true; do
  sleep $POLL_INTERVAL
  if [[ -n "$CLAUDE_PID" ]] && ! kill -0 "$CLAUDE_PID" 2>/dev/null; then
    grep -q "AUTONOMOUS_COMPLETE" "$LOGFILE" 2>/dev/null && { echo "[Plan F] Complete."; exit 0; }
    RESTART_COUNT=$((RESTART_COUNT + 1))
    [[ $RESTART_COUNT -ge $MAX_RESTARTS ]] && { echo "[Plan F] Max restarts. Giving up."; exit 1; }
    echo "[Plan F] Process died. Restarting ($RESTART_COUNT/$MAX_RESTARTS)..." | tee -a "$LOGFILE"
    start_claude; LAST_CHANGE=$(date +%s); continue
  fi
  CURRENT_SIZE=$(get_size "$LOGFILE")
  CURRENT_JSONL=$(get_jsonl_size)
  if [[ "$CURRENT_SIZE" -gt "$LAST_SIZE" ]] || [[ "$CURRENT_JSONL" -gt "$LAST_JSONL" ]]; then
    LAST_SIZE=$CURRENT_SIZE
    LAST_JSONL=$CURRENT_JSONL
    LAST_CHANGE=$(date +%s)
  else
    NOW=$(date +%s); IDLE=$((NOW - LAST_CHANGE))
    if [[ $IDLE -ge $HANG_TIMEOUT ]]; then
      echo "[Plan F] HANG: no output for ${IDLE}s. Killing $CLAUDE_PID" | tee -a "$LOGFILE"
      kill -KILL "$CLAUDE_PID" 2>/dev/null || true
      RESTART_COUNT=$((RESTART_COUNT + 1))
      [[ $RESTART_COUNT -ge $MAX_RESTARTS ]] && { echo "[Plan F] Max restarts after hang."; exit 1; }
      sleep 10; start_claude; LAST_SIZE=0; LAST_JSONL=0; LAST_CHANGE=$(date +%s)
    fi
  fi
  grep -q "AUTONOMOUS_COMPLETE" "$LOGFILE" 2>/dev/null && { echo "[Plan F] Complete."; kill "$CLAUDE_PID" 2>/dev/null; exit 0; }
done
