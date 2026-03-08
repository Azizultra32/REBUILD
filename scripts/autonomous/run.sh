#!/bin/bash
# run.sh — Master autonomous launcher. Tries Plan B first, then Plan F.
# Usage: ./run.sh "your task prompt"
PROMPT="${1:?Usage: $0 'prompt'}"
DIR="$(cd "$(dirname "$0")" && pwd)"
echo "================================================"
echo "  AUTONOMOUS CLAUDE CODE LAUNCHER"
echo "  $(date)"
echo "================================================"
echo "[MASTER] Starting Plan B (headless restart loop)..."
if "$DIR/plan-b-restart-loop.sh" "$PROMPT" 20; then
  echo "[MASTER] Completed via Plan B."
  exit 0
fi
echo "[MASTER] Plan B exhausted. Starting Plan F (heartbeat watchdog)..."
CONTINUATION_PROMPT="$PROMPT

IMPORTANT: A previous autonomous attempt (Plan B) ran multiple retries and may have partially completed this task.
Before doing anything: run 'git log --oneline -20' to see what was already committed.
Only perform work not yet completed. Do not redo, reverse, or duplicate work that already exists in git history."

if "$DIR/plan-f-watchdog.sh" "$CONTINUATION_PROMPT" 120; then
  echo "[MASTER] Completed via Plan F."
  exit 0
fi
echo "[MASTER] All plans exhausted. Check .autonomous-logs/ for details."
exit 1
