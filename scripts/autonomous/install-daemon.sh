#!/bin/bash
# install-daemon.sh — Install or remove the Claude autonomous daemon

PLIST_SRC="$(cd "$(dirname "$0")" && pwd)/launchd-daemon.plist"
PLIST_DEST="$HOME/Library/LaunchAgents/com.claude.autonomous.plist"

case "${1:-}" in
  install)
    cp "$PLIST_SRC" "$PLIST_DEST"
    launchctl load "$PLIST_DEST"
    echo "Daemon installed. Runs every 5 min."
    echo "Logs: tail -f /tmp/claude-daemon.log"
    echo "To run now: launchctl start com.claude.autonomous"
    echo "To set task: echo 'your task' > scripts/autonomous/active-prompt.txt"
    ;;
  uninstall)
    launchctl unload "$PLIST_DEST" 2>/dev/null || true
    rm -f "$PLIST_DEST"
    echo "Daemon removed."
    ;;
  start)
    launchctl start com.claude.autonomous
    echo "Started. tail -f /tmp/claude-daemon.log"
    ;;
  stop)
    launchctl stop com.claude.autonomous
    echo "Stopped."
    ;;
  status)
    launchctl list | grep claude.autonomous || echo "Not running"
    echo "Lock: $([ -d /tmp/claude-daemon.lock ] && echo 'LOCKED' || echo 'free')"
    echo "Checkpoint: $(cat /tmp/claude-daemon-checkpoint.txt 2>/dev/null || echo 'none')"
    ;;
  *)
    echo "Usage: $0 install|uninstall|start|stop|status"
    exit 1
    ;;
esac
