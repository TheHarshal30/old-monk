#!/usr/bin/env node
// agent-sidecar.mjs
//
// A thin bridge between the old-monk macOS app and the Claude Agent SDK.
//
// The Swift side (`AgentSession`) spawns this script with `node`, one process
// per Claude Code chat session, and talks to it over a line-delimited JSON
// (NDJSON) protocol on stdin/stdout. One JSON object per line.
//
//   Swift -> sidecar (stdin):
//     {"type":"user","text":"..."}                      a user turn
//     {"type":"permission_response","id":"..","decision":"allow"|"deny",
//        "updatedInput":{..}?, "message":".."?, "remember":bool}
//     {"type":"interrupt"}                               stop the current turn
//
//   sidecar -> Swift (stdout):
//     {"type":"ready","session_id":"..","model":".."}
//     {"type":"assistant","text":".."}                  a finalized text block
//     {"type":"assistant_delta","text":".."}            streamed token (opt-in)
//     {"type":"tool_use","id":"..","name":"..","input":{..}}
//     {"type":"tool_result","tool_use_id":"..","content":"..","is_error":bool}
//     {"type":"permission_request","id":"..","tool":"..","input":{..},"suggestions":[..]}
//     {"type":"result","subtype":"..","cost_usd":..,"num_turns":..,"is_error":bool,"session_id":".."}
//     {"type":"error","message":".."}
//     {"type":"exit"}
//
// Auth: the SDK drives a bundled `claude` binary which uses whatever auth the
// machine already has (keychain/OAuth login or ANTHROPIC_API_KEY). We add no
// auth of our own.

import { query } from "@anthropic-ai/claude-agent-sdk";
import readline from "node:readline";
import fs from "node:fs";

// Optional debug log (set WORKSPACE_SIDECAR_LOG to a file path).
const logPath = process.env.WORKSPACE_SIDECAR_LOG;
function dlog(dir, obj) {
  if (!logPath) return;
  try { fs.appendFileSync(logPath, `${dir} ${JSON.stringify(obj).slice(0, 300)}\n`); } catch {}
}

// --- arg parsing -----------------------------------------------------------

function argVal(name, fallback) {
  const i = process.argv.indexOf(name);
  return i >= 0 && i + 1 < process.argv.length ? process.argv[i + 1] : fallback;
}

const cwd = argVal("--cwd", process.cwd());
const resume = argVal("--resume", undefined);
const permissionMode = argVal("--permission-mode", "default");
const model = argVal("--model", undefined);
// Path to the system `claude` binary. We point the SDK at the already-installed
// CLI rather than shipping the SDK's ~200MB bundled copy.
const claudePath = argVal("--claude", undefined);

// --- output ----------------------------------------------------------------

function emit(obj) {
  dlog("OUT", obj);
  process.stdout.write(JSON.stringify(obj) + "\n");
}

// --- user-message queue (the SDK's streaming-input prompt) ------------------
//
// A push-based async iterator. The SDK pulls the next user message; if none is
// queued we hand back a pending promise that resolves when stdin delivers one.
// The stream only ends when stdin closes, which keeps the session open for
// multi-turn conversation.

const pendingMessages = [];
let waiting = null;
let closed = false;

function pushUser(text) {
  const msg = {
    type: "user",
    message: { role: "user", content: text },
    parent_tool_use_id: null,
  };
  if (waiting) {
    const resolve = waiting;
    waiting = null;
    resolve({ value: msg, done: false });
  } else {
    pendingMessages.push(msg);
  }
}

function closeQueue() {
  closed = true;
  if (waiting) {
    const resolve = waiting;
    waiting = null;
    resolve({ value: undefined, done: true });
  }
}

const promptStream = {
  [Symbol.asyncIterator]() {
    return {
      next() {
        if (pendingMessages.length) {
          return Promise.resolve({ value: pendingMessages.shift(), done: false });
        }
        if (closed) return Promise.resolve({ value: undefined, done: true });
        return new Promise((resolve) => { waiting = resolve; });
      },
    };
  },
};

// --- permission requests ----------------------------------------------------
//
// The SDK calls `canUseTool` for every tool the agent wants to run. We forward
// it to Swift as a `permission_request` and block until Swift writes back a
// matching `permission_response`.

const pendingPermissions = new Map(); // id -> { resolve, suggestions }
let permissionSeq = 0;

async function canUseTool(toolName, input, { suggestions, signal } = {}) {
  const id = String(++permissionSeq);
  emit({ type: "permission_request", id, tool: toolName, input, suggestions: suggestions ?? [] });
  return new Promise((resolve) => {
    pendingPermissions.set(id, { resolve, suggestions, input });
    if (signal) {
      signal.addEventListener("abort", () => {
        if (pendingPermissions.delete(id)) {
          resolve({ behavior: "deny", message: "Interrupted" });
        }
      });
    }
  });
}

// --- stdin reader -----------------------------------------------------------

let activeQuery = null;

const rl = readline.createInterface({ input: process.stdin });

rl.on("line", (raw) => {
  const line = raw.trim();
  if (!line) return;
  let msg;
  try {
    msg = JSON.parse(line);
  } catch {
    return; // ignore malformed lines
  }
  dlog("IN", msg);

  switch (msg.type) {
    case "user":
      pushUser(String(msg.text ?? ""));
      break;

    case "permission_response": {
      const entry = pendingPermissions.get(msg.id);
      if (!entry) break;
      pendingPermissions.delete(msg.id);
      if (msg.decision === "allow") {
        // The SDK's allow result requires `updatedInput`; default to the
        // original tool input when the UI didn't modify it.
        const result = { behavior: "allow", updatedInput: msg.updatedInput ?? entry.input };
        if (msg.remember && entry.suggestions?.length) {
          result.updatedPermissions = entry.suggestions;
        }
        entry.resolve(result);
      } else {
        entry.resolve({ behavior: "deny", message: msg.message ?? "Denied by user" });
      }
      break;
    }

    case "interrupt":
      if (activeQuery) activeQuery.interrupt().catch(() => {});
      break;
  }
});

rl.on("close", () => closeQueue());

// --- tool-result formatting -------------------------------------------------

function stringifyToolResult(content) {
  if (typeof content === "string") return content;
  if (Array.isArray(content)) {
    return content
      .map((b) => (b?.type === "text" ? b.text : JSON.stringify(b)))
      .join("");
  }
  if (content == null) return "";
  return JSON.stringify(content);
}

// --- SDK message -> NDJSON --------------------------------------------------

function handleMessage(m) {
  switch (m.type) {
    case "system":
      if (m.subtype === "init") {
        emit({ type: "ready", session_id: m.session_id, model: m.model });
      }
      break;

    case "stream_event": {
      const ev = m.event;
      if (ev?.type === "content_block_delta" && ev.delta?.type === "text_delta") {
        emit({ type: "assistant_delta", text: ev.delta.text });
      }
      break;
    }

    case "assistant": {
      if (m.error) emit({ type: "error", message: "assistant error: " + m.error });
      const content = m.message?.content ?? [];
      let text = "";
      for (const block of content) {
        if (block.type === "text") {
          text += block.text;
        } else if (block.type === "tool_use") {
          // Flush accumulated text before the tool card to preserve order.
          if (text) { emit({ type: "assistant", text }); text = ""; }
          emit({ type: "tool_use", id: block.id, name: block.name, input: block.input ?? {} });
        }
      }
      if (text) emit({ type: "assistant", text });
      break;
    }

    case "user": {
      const content = m.message?.content;
      if (Array.isArray(content)) {
        for (const block of content) {
          if (block.type === "tool_result") {
            emit({
              type: "tool_result",
              tool_use_id: block.tool_use_id,
              content: stringifyToolResult(block.content),
              is_error: !!block.is_error,
            });
          }
        }
      }
      break;
    }

    case "result":
      emit({
        type: "result",
        subtype: m.subtype,
        cost_usd: m.total_cost_usd ?? 0,
        num_turns: m.num_turns ?? 0,
        duration_ms: m.duration_ms ?? 0,
        is_error: !!m.is_error,
        session_id: m.session_id,
      });
      break;
  }
}

// --- main loop --------------------------------------------------------------

const options = {
  cwd,
  permissionMode,
  canUseTool,
  // Behave like `claude` run in this folder: honor the user's CLAUDE.md,
  // project config, and any pre-approved tool rules. Anything not pre-approved
  // still surfaces through `canUseTool` for an interactive prompt.
  settingSources: ["user", "project", "local"],
  includePartialMessages: false, // Phase 2 can flip this on for token streaming.
  stderr: (data) => process.stderr.write(data),
};
if (resume) options.resume = resume;
if (model) options.model = model;
if (claudePath) options.pathToClaudeCodeExecutable = claudePath;

(async () => {
  try {
    activeQuery = query({ prompt: promptStream, options });
    for await (const m of activeQuery) {
      handleMessage(m);
    }
  } catch (err) {
    emit({ type: "error", message: String(err?.stack || err?.message || err) });
  } finally {
    emit({ type: "exit" });
    process.exit(0);
  }
})();
