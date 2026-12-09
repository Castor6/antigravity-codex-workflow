# Codex Worker Audit UI — Frontend & Antigravity MCP App Spec

> **Purpose**: Hand-off specification for designing and iterating on the modernized Audit UI (e.g., with Claude Code) while keeping it 100% compatible with **Antigravity MCP Apps** (`aux_pane` + `global`), standalone **`audit_codex --serve`** HTTP mode, and offline **`file://`** mode.

---

## 1. Repository & Ownership Boundaries

| Path | Owner / Role | Notes |
| :--- | :--- | :--- |
| `audit-app/ui/src/**` | **Primary frontend workspace** | Edit freely: React 19 + TypeScript + Tailwind CSS v4 + `lucide-react`. |
| `audit-app/ui/index.html` | App HTML entry | Keep `<title>Codex Worker Audit</title>` (asserted by `--serve` tests once unified). |
| `audit-app/shared/types.ts` | Shared data contract | Keep MCP server (`mcp/`) and UI (`ui/`) strictly type-synced. |
| `audit-app/ui/src/lib/host.ts` | Antigravity MCP Apps bridge | Handles `App.connect()`, host theme sync, capabilities, and Antigravity host extensions. |
| `audit-app/ui/src/lib/adapter.ts` | Unified `AuditDataSource` | Abstracts `mcp-app`, `http` (`--serve`), and `file` (offline drop) behind one API. |
| `audit-app/mcp/**` | Read-only MCP Server source | Only change when adding/changing app-only tools or data fields. |
| `scripts/audit-app.html` | **Generated single-file UI** | Produced by `npm run build:ui` inside `audit-app/`; served by Antigravity MCP server. |
| `scripts/mcp-server.mjs` | **Generated single-file MCP server** | Produced by `npm run build:mcp` inside `audit-app/`; zero runtime `node_modules`. |
| `.antigravity-plugin/plugin.json` & `mcp_config.json` | Antigravity plugin shell | Do not break manifest schema or `${PLUGIN_ROOT}` paths; version stays synced via `release-please`. |
| `.claude-plugin/**` | Claude Code plugin manifest | **Do not add `.mcp.json`** — Claude Code remains pure on-demand skill, zero MCP. |
| `skills/codex-worker/scripts/audit_viewer.html` | Legacy 3,185-line viewer | Kept intact during UI redesign; replace only when the new React UI reaches feature parity. |

---

## 2. Hard Antigravity MCP App Constraints (Must Follow)

Inside Antigravity, the frontend renders in a **sandboxed, isolated iframe** loaded from the MCP resource `ui://codex-worker/audit-viewer.html` (`text/html;profile=mcp-app`). Violating any rule below causes a blank screen or broken buttons in Antigravity:

1. **Single-File Bundle & Strict CSP (`default-src 'none'`)**
   - Every JS module, CSS stylesheet, SVG, and asset must be bundled inline by `vite-plugin-singlefile` into `scripts/audit-app.html` (hard limit: **10 MiB**; aim to keep `< 1.5 MiB`).
   - **Never** reference external CDN URLs (`<script src="https://...">`, Google Fonts, remote images).
   - **Never** use `eval` / `new Function` or call `fetch()` / `WebSocket` directly in `mcp-app` mode (default CSP blocks all network egress). All data must go through `AuditDataSource` (`app.callServerTool()`).
2. **No Persistent Browser Storage**
   - Each Antigravity view runs on a fresh unique/opaque origin. `localStorage`, `sessionStorage`, `IndexedDB`, and cookies are unavailable or discarded on close/reload.
   - **Never** assume `localStorage` exists or persists; wrap any optional standalone-browser preference access in `try/catch` and treat in-memory React state as the primary state model.
3. **No Teardown Notification**
   - Antigravity does **not** emit `ui/resource-teardown` before removing or reloading the iframe, and aborts in-flight `tools/call` requests on close.
   - Keep views read-only or persist any future user action eagerly via an app-only tool.
4. **Surface-Aware Capabilities (`aux_pane` vs `global`)**
   - The `open_audit_viewer` tool registers two Antigravity entrypoints:
     - **`aux_pane`** (Side panel beside a conversation): supports `serverTools`, `message`, `updateModelContext`, `openLinks`, and `com.google.antigravity/toggle-aux-pane`.
     - **`global`** (Full-width view from **Plugins** in the left sidebar): has **no conversation**, so `message` and `updateModelContext` are absent and `toggle-aux-pane` returns `isError: true`.
   - **Always gate conversation-specific UI controls** on `host.capabilities.updateModelContext` / `host.capabilities.message`.
   - Design responsive layouts that feel great both at **narrow side-panel width (~360–520px)** and **full-page width (1200px+)**!
5. **Concurrency & Payload Budgets**
   - Antigravity limits concurrent in-flight `tools/call` requests per view (**4 concurrent max**). Avoid firing many parallel requests (e.g., never fan out `getRunDetail` across every list item). Fetch `getOverview` once, and fetch `getRunDetail` / `getTraceChunk` only for the active selected run.
   - `open_audit_viewer` returns only a tiny summary + `initial_filter` (trajectory step payloads are capped at **1 MiB**); heavy data always loads through `visibility: ["app"]` tools.
6. **Host Theme Synchronization**
   - Antigravity dynamically pushes `light`/`dark` theme changes and standard CSS variables (`--color-background-*`, `--color-text-*`, `--color-border-*`, `--color-ring-*`, `--font-sans`) via `applyHostStyleVariables` in `host.ts`.
   - Always use the semantic Tailwind tokens defined in `audit-app/ui/src/index.css` (`bg-surface`, `bg-surface-muted`, `bg-surface-subtle`, `text-ink`, `text-ink-muted`, `text-ink-subtle`, `border-line`, `border-line-subtle`, `text-accent`, `bg-accent-soft`, `text-ok`, `text-warn`, `text-err`, etc.) instead of hardcoded light-only hex colors.

---

## 3. Data & Host Action Contracts

### 3.1 `AuditDataSource` (`audit-app/ui/src/lib/adapter.ts`)

All UI components should consume data exclusively through `AuditDataSource`:

| Method | Antigravity MCP Tool (`visibility: ["app"]`) | Standalone HTTP (`audit_codex --serve`) | Return Type (`shared/types.ts`) |
| :--- | :--- | :--- | :--- |
| `getOverview(limit?)` | `audit_get_overview` | `GET /api/meta` + `/api/ledger` + `/api/active` | `AuditOverviewResponse` |
| `getRunDetail(runId)` | `audit_get_run` | `GET /api/run?id=<runId>` | `AuditRunDetail` |
| `getTraceChunk(runId, offset?)` | `audit_get_trace` | `GET /api/trace?id=<runId>&offset=<offset>` | `AuditTraceChunk` |

Notes on incremental polling:
- **Live / active runs**: `overview.active_runs` lists runs currently executing (`status: "running"`). While inspecting an active run (`detail.active && detail.alive`), poll `getRunDetail(runId)` and `getTraceChunk(runId, lastOffset)` sequentially (avoid overlapping in-flight requests).
- **Trace pagination**: `AuditTraceChunk` returns `{ offset, size, reset, unchanged, has_more, events, usage }`. If `reset === true`, clear cached events before appending; if `has_more === true`, request the next chunk with `offset`.
- **Adding new backend data**: If UI design requires a new read-only query (e.g., server-side search/stats aggregation), add the types in `audit-app/shared/types.ts`, implement in `audit-app/mcp/audit-store.ts` + `audit-app/mcp/server.ts` (keep `_meta: { ui: { visibility: ['app'] } }`), mirror in `adapter.ts`, and rebuild with `npm run build`.

### 3.2 Antigravity Host Actions (`audit-app/ui/src/lib/host.ts`)

`useAuditHost()` already exposes typed progressive enhancements:

- `host.initialFilter`: `{ run_id?, repo?, days? }` populated when an agent invokes `open_audit_viewer` with filter arguments.
- `host.attachRunContext(label, text)`: attaches a human-labeled context pill to the user's next chat message (`aux_pane` only; gate on `host.capabilities.updateModelContext`).
- `host.sendFollowupMessage(text, targetNew?)`: posts a follow-up prompt into the current conversation or starts a new background conversation (`aux_pane` only; gate on `host.capabilities.message`).
- `host.openWorkspaceFile(absPath)`: opens a workspace file directly in an Antigravity side-panel tab via `com.google.antigravity/toggle-aux-pane` (returns `false` on `global` or unsupported hosts).

---

## 4. Reference: Feature Inventory of Legacy `audit_viewer.html`

When designing the upgraded frontend, use the legacy viewer (`skills/codex-worker/scripts/audit_viewer.html`) as a baseline reference for what users already rely on:

- **Navigation & Grouping**: Overview/Stats view + projects grouped by `repo_root` + thread grouping by Codex `session_id` (chaining initial run + `resume` runs into one conversation timeline).
- **Live Monitoring**: Real-time indicator for `active_runs` (spinning status, live elapsed timer, live raw log tail, live incremental rollout Trace streaming).
- **Search & Filtering**: Command palette / quick search, multi-facet filters (status, scene, caller host, model, effort, repo, date range).
- **Inspector & Trace Timeline**:
  - Formatted conversation/trace timeline (`turn_ctx`, `turn_start`/`turn_end`, `reasoning`, `msg`, paired `tool_call` + `tool_out`, `turn_abort`).
  - Token usage breakdown (`input`, `cached_input`, `output`, `reasoning_output`, `total`, `ctx_window`).
  - Full `prompt.txt`, `output.md`, and `raw.log` tabs with copy buttons and truncation notices.
  - Host conversation cross-links (Antigravity `conversation://<id>` & Claude Code `claude --resume <id>`).
- **Offline Support**: Drag-and-drop `audit.jsonl` when opened directly as `file://`.

---

## 5. Development & Live Verification Workflow

### Fast UI Iteration in Browser (with Claude Code)

1. Start the local audit HTTP server in a terminal (reads your real `~/.codex-worker/`):
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\skills\codex-worker\scripts\audit_codex.ps1 --serve --no-open
   ```
   *(macOS/Linux: `./skills/codex-worker/scripts/audit_codex.sh --serve --no-open`)*
2. Start Vite HMR dev server (proxies `/api/*` -> `http://127.0.0.1:47815`):
   ```bash
   cd audit-app
   npm run dev
   ```
   Open `http://localhost:5179` to iterate with instant HMR.

### Live Verification in Antigravity

1. One-time local plugin install (Antigravity ignores Windows junctions under `~/.gemini/config/plugins/`, so use the sync script with `--dev-html` to point the local plugin directly at this repo's `scripts/audit-app.html`):
   ```bash
   cd audit-app
   npm run sync:local -- --dev-html
   ```
2. Build the single-file bundle after editing `audit-app/ui/src/**`:
   ```bash
   cd audit-app
   npm run typecheck
   npm run build:ui
   ```
   *(Run `npm run build && npm run sync:local -- --dev-html` if you also changed `audit-app/mcp/**`.)*
3. **Close and reopen the `Codex Worker` view in Antigravity** (from the left sidebar **Plugins** or side panel **`+`** menu).
   - Because `scripts/mcp-server.mjs` reads `CODEX_WORKER_APP_HTML` / `scripts/audit-app.html` fresh from disk on every `resources/read`, **UI edits take effect immediately without restarting the MCP server**.
   - Only restart the `codex-worker_audit` MCP server when `scripts/mcp-server.mjs` itself changes.

### Tests & Verification Commands

```bash
# Inside audit-app/
npm run typecheck
npm run build
npm run test:mcp
```

### Future Cutover to Unify `--serve` and Antigravity

Once the new React UI reaches full parity with the legacy dashboard:
1. Update `audit-app/ui/vite.config.ts` (or copy step) to also output/sync `skills/codex-worker/scripts/audit_viewer.html` (ensuring `<title>Codex Worker Audit</title>` stays present for `tests/audit_codex.test.*`).
2. Run all repository test suites (`tests/audit_codex.test.*`, `tests/plugin.test.sh`, `tests/install.test.*`, `audit-app` tests).
