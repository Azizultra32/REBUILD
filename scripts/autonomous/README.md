# Autonomous Claude Code Execution Stack

A set of complementary strategies for running Claude Code headlessly until a task completes.

## Plans

### Plan A — Stop Hook (plan-a-stop-hook.json)
A Claude Code hook config that prevents Claude from stopping until it outputs `AUTONOMOUS_COMPLETE` on its own line. Install by referencing this JSON in your `.claude/settings.json` hooks array.

### Plan B — Restart Loop (plan-b-restart-loop.sh)
Headless `claude -p` with auto-restart on failure or early exit. Resumes sessions when possible. Backs off exponentially on rate limits. Stops when `AUTONOMOUS_COMPLETE` appears in the log.

### Plan F — Heartbeat Watchdog (plan-f-watchdog.sh)
Runs Claude as a background process and watches for silent hangs. If no log output is produced for `HANG_TIMEOUT` seconds, kills and restarts. Stops when `AUTONOMOUS_COMPLETE` appears.

### Plan J — Last-Mile Hook (plan-j-last-mile-hook.sh)
A `PostToolUse` hook that auto-commits source file changes to a `wip/auto-milestone-<session>` branch after every Write/Edit tool call. Provides a safety net of incremental snapshots during long autonomous runs.

## Master Launcher (run.sh)
Tries Plan B first; if exhausted, falls through to Plan F.

```bash
./run.sh "your task prompt here"
```

## Completion Signal
All plans look for the string `AUTONOMOUS_COMPLETE` in Claude's output. Your task prompt should instruct Claude to output this string on its own line when done.
