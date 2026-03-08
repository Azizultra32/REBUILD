#!/bin/bash
# plan-j-last-mile-hook.sh — PostToolUse hook: auto-commits source files as milestones
# Uses git worktree (not branch switching) to avoid corrupting the main working tree.
# Uses flock to prevent race conditions from concurrent hook invocations.
set -uo pipefail

INPUT=$(cat)
TOOL_NAME=$(echo "$INPUT" | python3 -c "
import json,sys
try: print(json.load(sys.stdin).get('tool_name',''))
except: print('')
" 2>/dev/null || echo "")

[[ "$TOOL_NAME" != "Write" && "$TOOL_NAME" != "Edit" ]] && exit 0

CHANGED_FILE=$(echo "$INPUT" | python3 -c "
import json,sys
try:
  d=json.load(sys.stdin)
  p=d.get('tool_input',{})
  print(p.get('file_path', p.get('path','')))
except: print('')
" 2>/dev/null || echo "")

[[ -z "$CHANGED_FILE" ]] && exit 0
[[ ! "$CHANGED_FILE" =~ \.(py|ts|tsx|js|sh|bash|json|md)$ ]] && exit 0
[[ ! -f "$CHANGED_FILE" ]] && exit 0

WORKDIR=$(git -C "${PWD}" rev-parse --show-toplevel 2>/dev/null || echo "${PWD}")
SESSION_ID="${CLAUDE_SESSION_ID:-$(date +%Y%m%d-%H%M%S)}"
MILESTONE_BRANCH="wip/auto-milestone-${SESSION_ID}"
MILESTONE_WORKTREE="/tmp/auto-milestone-worktree-${SESSION_ID}"
LOCKFILE="/tmp/plan-j-${SESSION_ID}.lock"

# Serialize concurrent hook invocations — only one at a time
(
  flock -w 30 9 || { echo "[Plan J] Lock timeout — skipping milestone for $CHANGED_FILE" >&2; exit 0; }

  cd "$WORKDIR" || exit 0

  # Create worktree on milestone branch if it doesn't exist
  if [[ ! -d "$MILESTONE_WORKTREE" ]]; then
    # Create the branch if needed
    if ! git show-ref --quiet "refs/heads/${MILESTONE_BRANCH}" 2>/dev/null; then
      git branch "$MILESTONE_BRANCH" 2>/dev/null || true
    fi
    git worktree add "$MILESTONE_WORKTREE" "$MILESTONE_BRANCH" 2>/dev/null || {
      echo "[Plan J] Could not create worktree — skipping" >&2
      exit 0
    }
  fi

  # Copy changed file into worktree (preserving relative path)
  REL_PATH=$(realpath --relative-to="$WORKDIR" "$CHANGED_FILE" 2>/dev/null || echo "$CHANGED_FILE")
  DEST="$MILESTONE_WORKTREE/$REL_PATH"
  mkdir -p "$(dirname "$DEST")" 2>/dev/null || true
  cp "$CHANGED_FILE" "$DEST" 2>/dev/null || { echo "[Plan J] Copy failed for $CHANGED_FILE" >&2; exit 0; }

  # Commit in worktree — MAIN WORKING TREE NEVER CHANGES BRANCH
  git -C "$MILESTONE_WORKTREE" add "$REL_PATH" 2>/dev/null || true

  if git -C "$MILESTONE_WORKTREE" diff --cached --quiet 2>/dev/null; then
    echo "[Plan J] No changes to commit for $CHANGED_FILE" >&2
    exit 0
  fi

  git -C "$MILESTONE_WORKTREE" commit \
    -m "[auto-milestone] $(basename "$CHANGED_FILE") @ $(date '+%H:%M:%S')" \
    --no-verify 2>/dev/null || true

  echo "[Plan J] Milestone committed: $CHANGED_FILE (branch: $MILESTONE_BRANCH)" >&2

) 9>"$LOCKFILE"
