#!/bin/bash
# plan-b-restart-loop.sh — Headless Claude with auto-restart on failure
# Usage: ./plan-b-restart-loop.sh "your task prompt" [max_retries]
set -uo pipefail
PROMPT="${1:?Usage: $0 'prompt' [max_retries]}"
MAX_RETRIES="${2:-20}"
WORKDIR="$(pwd)"
LOG_DIR="$WORKDIR/.autonomous-logs"
SESSION_FILE="/tmp/autonomous-session-id.txt"
RETRY=0
COOLDOWN=15
mkdir -p "$LOG_DIR"
LOGFILE="$LOG_DIR/plan-b-$(date +%Y%m%d-%H%M%S).log"
echo "[Plan B] Starting at $(date)" | tee -a "$LOGFILE"
LOCKFILE="/tmp/autonomous-claude.lock.d"
mkdir "$LOCKFILE" 2>/dev/null || { echo "[Plan B] Another session running. Aborting." | tee -a "$LOGFILE"; exit 1; }
trap "rmdir "$LOCKFILE" 2>/dev/null" EXIT
run_claude() {
  local resume_flag=""
  if [[ -f "$SESSION_FILE" ]] && [[ -s "$SESSION_FILE" ]]; then
    local sid
    sid=$(tr -d '[:space:]' < "$SESSION_FILE")
    if [[ -n "$sid" ]]; then
      resume_flag="--resume $sid"
      echo "[Plan B] Resuming session: $sid" | tee -a "$LOGFILE"
    fi
  fi

  local run_log="/tmp/autonomous-run-$$.log"
  unset CLAUDECODE
  claude -p \
    --dangerously-skip-permissions \
    --output-format json \
    --max-turns 50 \
    ${resume_flag:+$resume_flag} \
    "$PROMPT" 2>&1 | tee -a "$LOGFILE" | tee "$run_log"

  # Extract and persist session ID for next resume
  python3 -c "
import json, sys
for line in open('$run_log'):
    try:
        d = json.loads(line.strip())
        sid = d.get('session_id', '')
        if sid:
            open('$SESSION_FILE', 'w').write(sid)
            break
    except: pass
" 2>/dev/null || true

  # Return path so caller can check it
  echo "$run_log"
}
while [[ $RETRY -lt $MAX_RETRIES ]]; do
  echo "[Plan B] Attempt $((RETRY+1))/$MAX_RETRIES at $(date)" | tee -a "$LOGFILE"
  run_log=$(run_claude)

  if grep -q "^AUTONOMOUS_COMPLETE$" "$run_log" 2>/dev/null; then
    rm -f "$run_log"
    echo "[Plan B] COMPLETE at $(date)" | tee -a "$LOGFILE"
    rm -f "$SESSION_FILE"
    exit 0
  fi
  rm -f "$run_log"
  if tail -20 "$LOGFILE" | grep -qi "rate.limit\|429\|overloaded"; then
    echo "[Plan B] Rate limited. Waiting ${COOLDOWN}s..." | tee -a "$LOGFILE"
    sleep $COOLDOWN
    COOLDOWN=$((COOLDOWN * 2))
    [[ $COOLDOWN -gt 300 ]] && COOLDOWN=300
  else
    sleep 5
    COOLDOWN=15
  fi
  RETRY=$((RETRY + 1))
done
echo "[Plan B] Max retries exhausted." | tee -a "$LOGFILE"
exit 1
