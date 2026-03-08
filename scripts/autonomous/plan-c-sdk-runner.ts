#!/usr/bin/env npx tsx
/**
 * Plan C: Agent SDK Runner
 *
 * Autonomous Claude Code runner using the Agent SDK.
 * Handles crash recovery, rate limits, and session resume.
 *
 * Install:
 *   npm install @anthropic-ai/claude-agent-sdk tsx
 *
 * Usage:
 *   npx tsx plan-c-sdk-runner.ts your-prompt.md
 *   npx tsx plan-c-sdk-runner.ts your-prompt.md --max-retries 10 --max-turns 100
 *
 * Completion signal:
 *   Claude must output "AUTONOMOUS_COMPLETE" anywhere in its final message to exit 0.
 *   Otherwise the runner treats the session as incomplete and retries.
 *
 * Session resume:
 *   Session ID is written to /tmp/autonomous-sdk-session.txt after each attempt.
 *   On restart, the runner reads this file and resumes from the last session.
 */

import { readFileSync, writeFileSync, existsSync } from "fs";
import { join } from "path";

// ─── Config ──────────────────────────────────────────────────────────────────

const SESSION_ID_FILE = "/tmp/autonomous-sdk-session.txt";
const COMPLETION_SIGNAL = "AUTONOMOUS_COMPLETE";
const DEFAULT_MAX_RETRIES = 5;
const DEFAULT_MAX_TURNS = 50;
const BASE_BACKOFF_MS = 2_000;
const MAX_BACKOFF_MS = 60_000;
const RATE_LIMIT_BACKOFF_MS = 90_000;

// ─── Types ───────────────────────────────────────────────────────────────────

interface RunnerOptions {
  promptFile: string;
  maxRetries: number;
  maxTurns: number;
  sessionIdFile: string;
}

interface AttemptResult {
  completed: boolean;
  sessionId?: string;
  error?: Error;
  isRateLimit?: boolean;
}

// ─── Helpers ─────────────────────────────────────────────────────────────────

function log(msg: string): void {
  const ts = new Date().toISOString();
  console.error(`[plan-c] ${ts} ${msg}`);
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function backoffMs(attempt: number, isRateLimit: boolean): number {
  if (isRateLimit) return RATE_LIMIT_BACKOFF_MS;
  const jitter = Math.random() * 1_000;
  return Math.min(BASE_BACKOFF_MS * Math.pow(2, attempt) + jitter, MAX_BACKOFF_MS);
}

function loadSessionId(file: string): string | undefined {
  try {
    if (existsSync(file)) {
      const id = readFileSync(file, "utf8").trim();
      if (id) {
        log(`Resuming session: ${id}`);
        return id;
      }
    }
  } catch {
    // ignore — fresh start
  }
  return undefined;
}

function saveSessionId(file: string, id: string): void {
  try {
    writeFileSync(file, id + "\n", "utf8");
  } catch (err) {
    log(`WARN: could not write session ID: ${err}`);
  }
}

function clearSessionId(file: string): void {
  try {
    writeFileSync(file, "", "utf8");
  } catch {
    // ignore
  }
}

function parseArgs(): RunnerOptions {
  const args = process.argv.slice(2);
  if (args.length === 0 || args[0] === "--help" || args[0] === "-h") {
    console.error("Usage: npx tsx plan-c-sdk-runner.ts <prompt-file> [--max-retries N] [--max-turns N]");
    process.exit(1);
  }

  const promptFile = args[0];
  let maxRetries = DEFAULT_MAX_RETRIES;
  let maxTurns = DEFAULT_MAX_TURNS;

  for (let i = 1; i < args.length; i++) {
    if (args[i] === "--max-retries" && args[i + 1]) {
      maxRetries = parseInt(args[++i], 10);
    } else if (args[i] === "--max-turns" && args[i + 1]) {
      maxTurns = parseInt(args[++i], 10);
    }
  }

  return { promptFile, maxRetries, maxTurns, sessionIdFile: SESSION_ID_FILE };
}

// ─── Core SDK runner ─────────────────────────────────────────────────────────

async function runAttempt(
  taskPrompt: string,
  opts: RunnerOptions,
  resumeSessionId?: string
): Promise<AttemptResult> {
  // Dynamic import so the file is parseable even if the SDK isn't installed yet.
  // If the SDK is missing, this will throw with a clear module-not-found error.
  let query: typeof import("@anthropic-ai/claude-agent-sdk").query;
  try {
    const sdk = await import("@anthropic-ai/claude-agent-sdk");
    query = sdk.query;
  } catch (err) {
    throw new Error(
      "SDK not installed. Run: npm install @anthropic-ai/claude-agent-sdk tsx\n" +
      String(err)
    );
  }

  let sessionId: string | undefined = resumeSessionId;
  let completionDetected = false;
  let lastAssistantText = "";

  const queryOpts: Record<string, unknown> = {
    prompt: taskPrompt,
    options: {
      allowedTools: ["Bash", "Read", "Edit", "Write", "Glob", "Grep"],
      permissionMode: "bypassPermissions",
      maxTurns: opts.maxTurns,
    },
  };

  // Resume from prior session if available
  if (resumeSessionId) {
    (queryOpts.options as Record<string, unknown>).resume = resumeSessionId;
  }

  try {
    for await (const message of query(queryOpts as Parameters<typeof query>[0])) {
      // Capture session ID from first message
      if (!sessionId && (message as Record<string, unknown>).session_id) {
        sessionId = (message as Record<string, unknown>).session_id as string;
        saveSessionId(opts.sessionIdFile, sessionId);
        log(`Session ID: ${sessionId}`);
      }

      // Log message type
      const msgType = (message as Record<string, unknown>).type ?? "unknown";
      log(`Message: ${msgType}`);

      // Capture assistant text for completion detection
      if (msgType === "assistant") {
        const content = (message as Record<string, unknown>).content;
        if (Array.isArray(content)) {
          for (const block of content) {
            if (
              typeof block === "object" &&
              block !== null &&
              (block as Record<string, unknown>).type === "text"
            ) {
              const text = (block as Record<string, unknown>).text as string;
              lastAssistantText += text;
              if (text.includes(COMPLETION_SIGNAL)) {
                completionDetected = true;
                log(`COMPLETION SIGNAL detected`);
              }
            }
          }
        }
      }

      // Also check result messages
      if (msgType === "result") {
        const resultText = JSON.stringify(message);
        if (resultText.includes(COMPLETION_SIGNAL)) {
          completionDetected = true;
          log(`COMPLETION SIGNAL in result`);
        }
      }
    }
  } catch (err) {
    const error = err as Error;
    const isRateLimit =
      error.message?.includes("rate_limit") ||
      error.message?.includes("429") ||
      error.message?.includes("overloaded");

    return { completed: false, sessionId, error, isRateLimit };
  }

  return { completed: completionDetected, sessionId };
}

// ─── Main ─────────────────────────────────────────────────────────────────────

async function main(): Promise<void> {
  const opts = parseArgs();

  // Read prompt file
  let taskPrompt: string;
  try {
    taskPrompt = readFileSync(opts.promptFile, "utf8");
    log(`Loaded prompt from ${opts.promptFile} (${taskPrompt.length} chars)`);
  } catch (err) {
    console.error(`ERROR: Cannot read prompt file: ${opts.promptFile}`);
    console.error(err);
    process.exit(1);
  }

  // Load prior session for resume
  let resumeSessionId = loadSessionId(opts.sessionIdFile);

  log(`Starting autonomous run. Max retries: ${opts.maxRetries}, Max turns: ${opts.maxTurns}`);

  for (let attempt = 0; attempt <= opts.maxRetries; attempt++) {
    if (attempt > 0) {
      log(`Attempt ${attempt}/${opts.maxRetries}`);
    }

    const result = await runAttempt(taskPrompt, opts, resumeSessionId);

    // Persist session ID for next attempt
    if (result.sessionId) {
      resumeSessionId = result.sessionId;
    }

    if (result.completed) {
      log(`SUCCESS — AUTONOMOUS_COMPLETE detected after ${attempt + 1} attempt(s)`);
      clearSessionId(opts.sessionIdFile);
      process.exit(0);
    }

    if (result.error) {
      log(`ERROR: ${result.error.message}`);
    }

    // Check if we've exhausted retries
    if (attempt >= opts.maxRetries) {
      break;
    }

    // Backoff before next attempt
    const wait = backoffMs(attempt, result.isRateLimit ?? false);
    const reason = result.isRateLimit ? "rate limit" : "crash/incomplete";
    log(`Backing off ${Math.round(wait / 1000)}s (${reason}) before retry...`);
    await sleep(wait);
  }

  log(`FAILED — max retries (${opts.maxRetries}) exhausted without AUTONOMOUS_COMPLETE`);
  log(`Last session ID: ${resumeSessionId ?? "none"}`);
  process.exit(1);
}

main().catch((err) => {
  console.error("[plan-c] Fatal:", err);
  process.exit(1);
});
