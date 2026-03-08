#!/bin/bash
# daemon-runner.sh — Called by launchd every 5 minutes
# Checks for pending work and resumes if needed

set -uo pipefail

WORKDIR="/Users/ali/REBUILD"
LOCKFILE="/tmp/claude-daemon.lock"
CHECKPOINT="/tmp/claude-daemon-checkpoint.txt"
LOGFILE="/tmp/claude-daemon.log"

log() { echo "[daemon $(date '+%H:%M:%S')] $*" | tee -a "$LOGFILE"; }

# Prevent concurrent runs
if [ -d "$LOCKFILE" ]; then
  LOCK_AGE=$(( $(date +%s) - $(stat -f %m "$LOCKFILE" 2>/dev/null || echo 0) ))
  if [ "$LOCK_AGE" -lt 3600 ]; then
    log "Already running (lock age: ${LOCK_AGE}s). Exiting."
    exit 0
  fi
  log "Stale lock (${LOCK_AGE}s). Removing."
  rmdir "$LOCKFILE" 2>/dev/null || true
fi

# Check if there's work to do
if [ -f "$CHECKPOINT" ] && grep -q "ALL_COMPLETE" "$CHECKPOINT" 2>/dev/null; then
  log "All work complete. Nothing to do."
  exit 0
fi

# Check for a prompt file
PROMPT_FILE="$WORKDIR/scripts/autonomous/active-prompt.txt"
if [ ! -f "$PROMPT_FILE" ]; then
  log "No active-prompt.txt found. Nothing to do."
  exit 0
fi

# Acquire lock
mkdir "$LOCKFILE" 2>/dev/null || exit 0
trap "rmdir '$LOCKFILE' 2>/dev/null || true" EXIT

log "Starting autonomous run for: $(head -1 "$PROMPT_FILE")"

cd "$WORKDIR"

# Try Plan B (bash restart loop)
CLAUDECODE= bash scripts/autonomous/plan-b-restart-loop.sh "$(cat "$PROMPT_FILE")" 10

EXIT=$?
if [ $EXIT -eq 0 ]; then
  log "Completed successfully via Plan B."
  echo "ALL_COMPLETE" >> "$CHECKPOINT"
else
  log "Plan B exhausted. Will retry next cycle (in 5 min)."
fi
