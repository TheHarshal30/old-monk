# agent-sidecar

A Node bridge between the old-monk macOS app and the Claude Agent SDK. The app
(`AgentSession.swift`) spawns `agent-sidecar.mjs` with `node`, one process per
Claude Code chat session, and exchanges line-delimited JSON over stdin/stdout.
The protocol is documented at the top of `agent-sidecar.mjs`.

## Setup (required before building the app)

`node_modules/` is git-ignored. Install the dependencies before building so they
can be bundled into the app:

```sh
cd macos/Resources/agent-sidecar
npm ci --omit=optional
```

`--omit=optional` skips the SDK's ~200MB bundled `claude` binary — the sidecar is
launched with `--claude <path>` pointing at the system `claude` install instead
(resolved by `AgentToolchain`).

## Xcode bundling

`agent-sidecar.mjs` and `node_modules/` must be copied into the app bundle
(e.g. a "Copy Bundle Resources" / folder-reference build phase that produces
`Ghostty.app/Contents/Resources/agent-sidecar/`). `AgentToolchain.sidecarURL`
looks for it there first, then falls back to this source location for local
development.

## Requirements on the user's machine

- `node` on `PATH` (or set via the `WorkspaceNodePath` UserDefault).
- `claude` (Claude Code CLI) installed and logged in, or `ANTHROPIC_API_KEY` set.
