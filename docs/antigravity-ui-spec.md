# Codex Worker Audit UI — Frontend & Antigravity MCP App Spec

> **Purpose**: Hand-off specification for designing and iterating on the modernized Audit UI (e.g., with Claude Code) while keeping it 100% compatible with **Antigravity MCP Apps** (`aux_pane` + `global`), standalone **`audit_codex --serve`** HTTP mode, and offline **`file://`** mode.

---

## 1. Repository & Ownership Boundaries

| Path | Owner / Role | Notes |
| :--- | :--- | :--- |
| `audit-app/ui/src/**` | **Primary frontend workspace** | Edit/replace freely (`App.tsx` is intentionally a blank connectivity stub with no preset layout): React 19 + TypeScript + Tailwind CSS v4 + `lucide-react`. |
| `audit-app/ui/index.html` | App HTML entry | Keep `<title>Codex Worker Audit</title>` (asserted by `--serve` tests once unified). |
| `audit-app/shared/types.ts` | Shared data contract | Keep MCP server (`mcp/`) and UI (`ui/`) strictly type-synced. |
| `audit-app/ui/src/lib/host.ts` | Antigravity MCP Apps bridge | Handles `App.connect()`, host theme sync, capabilities, and Antigravity host extensions. |
| `audit-app/ui/src/lib/adapter.ts` | Unified `AuditDataSource` | Abstracts `mcp-app`, `http` (`--serve`), and `file` (offline drop) behind one API. |
| `audit-app/mcp/**` | MCP Server source (currently read-only) | Change when adding/changing app-only tools, data fields, or future persisted UI preferences/actions (follow Section 2.3). |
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

### 2.1 Auto-Refresh / Polling Architecture (Preferred Over Manual Refresh Controls)

When redesigning the UI to auto-refresh seamlessly without manual refresh buttons or refresh-interval settings, follow these Antigravity MCP App constraints:

1. **Transport**: Under Antigravity's `default-src 'none'` CSP, WebSocket, SSE (`EventSource`), and direct `fetch()` are blocked. Auto-refresh **must** run through `AuditDataSource` (`app.callServerTool()` in `mcp-app` mode; `fetch` in `http` mode; disabled in `file` mode).
2. **Zero Model Token Cost**: `audit_get_overview`, `audit_get_run`, and `audit_get_trace` all declare `_meta: { ui: { visibility: ['app'] } }`, so background polling communicates directly between the iframe and local MCP server without entering conversation history or spending model tokens.
3. **Sequential Adaptive Loop (No Overlapping `setInterval`)**:
   - Always schedule the next poll via `setTimeout` **after** the current `await` settles (never overlap concurrent in-flight requests against Antigravity's concurrency cap).
   - **Active cadence** (`overview.active_runs.length > 0` or selected run has `detail.active && detail.alive`): poll overview every **~2s**, and sequentially poll `getRunDetail(selectedId)` + incremental `getTraceChunk(selectedId, lastOffset)` every **~1.5–2s**.
   - **Idle cadence** (no active runs): back off overview polling to **~5–8s** and stop detail/trace polling for completed runs; automatically speed back up as soon as a new active run appears.
   - **Visibility awareness**: Pause polling while `document.visibilityState === 'hidden'`, and trigger an immediate refresh on `visibilitychange` (visible) / window `focus`.
4. **Silent Abort & Flicker-Free Updates**:
   - Antigravity aborts in-flight `tools/call` calls silently when the panel closes or reloads (with no teardown event). Swallow abort/disconnect errors during background polling rather than flashing transient error banners.
   - Merge updated overview/detail snapshots smoothly without setting a full-pane loading skeleton, resetting scroll position, or dropping the active selection/tab.
   - `AuditStore.readLedgerRecords()` caches parsed `audit.jsonl` entries keyed on file `size + mtimeNs + ctimeNs + ino`, so idle polling incurs near-zero CPU overhead.

### 2.2 Antigravity Plugin Runtime Environment (Empirically Verified)

- Antigravity injects **only `PLUGIN_ROOT` and `PLUGIN_DATA`** into plugin stdio MCP server processes (`scripts/mcp-server.mjs`). It does **not** inject `ANTIGRAVITY_LS_ADDRESS` or `ANTIGRAVITY_CSRF_TOKEN`.
- Consequently, the MCP server **cannot** call Antigravity's `ConversationService` directly at view time.
- Instead, `run_codex.sh` and `run_codex.ps1` (which run in the agent's shell, where `ANTIGRAVITY_LS_ADDRESS` and `ANTIGRAVITY_CSRF_TOKEN` are available) safely query `http://$ANTIGRAVITY_LS_ADDRESS/product.v1.ConversationService/GetConversation` (loopback-only validation, proxies disabled, 1s timeout, fail-open) at start for `active/<run_id>.json`, and retry once before final `audit.jsonl` write if start only observed a fallback `state.summary` instead of an official `annotations.title`.
- On non-Antigravity hosts (Claude Code, manual CLI), the lookup is skipped cleanly with zero network traffic and records `antigravity_conversation_title: ""`.

### 2.3 Guidelines for Future Write-Capable Tools & Persisted UI State

The MCP server is currently read-only, but if future UI iterations add persisted UI preferences (e.g. `ui-prefs.json`) or interactive actions (e.g. stopping an active run, editing config):

1. **Persisted UI Preferences (`ui-prefs.json`)**:
   - Because Antigravity iframes discard `localStorage`, persist preferences eagerly on every change through `visibility: ['app']` tools (e.g. `audit_get_prefs` / `audit_save_prefs`) — never defer saves to unload/teardown.
   - Store shared preferences in `~/.codex-worker/ui-prefs.json` (rather than `${PLUGIN_DATA}`) if standalone `audit_codex --serve` should share the same settings, and wrap optional `localStorage` fallback inside `adapter.ts` for `http`/`file` modes.
2. **Mutating Tool Safety & Antigravity CLI (`agy`) Caveat**:
   - Every UI-only mutating tool **must** set `_meta: { ui: { visibility: ['app'] } }`, honest `annotations` (`readOnlyHint: false`, `destructiveHint: true` for stop/delete actions), and strict server-side input validation.
   - **Important**: Non-UI clients such as Antigravity CLI (`agy`) currently ignore `_meta.ui.visibility` and expose all listed tools to the model. Keep mutating tool names/descriptions explicit and add strict server-side guards:
     - **Future Stop Task**: record and verify wrapper process start-time alongside PID to prevent PID-reuse mis-kills, and support both POSIX process groups and Windows PowerShell process trees.
     - **Future Visual Config**: treat `~/.codex-worker/config.toml` as the single source of truth shared with `run_codex.sh` / `run_codex.ps1`, using atomic temp-file + rename writes.

---

## 3. Data & Host Action Contracts

### 3.1 `AuditDataSource` (`audit-app/ui/src/lib/adapter.ts`)

All UI components should consume data exclusively through `AuditDataSource`:

| Method | Antigravity MCP Tool (`visibility: ["app"]`) | Standalone HTTP (`audit_codex --serve`) | Return Type (`shared/types.ts`) |
| :--- | :--- | :--- | :--- |
| `getOverview(limit?)` | `audit_get_overview` | `GET /api/meta` + `/api/ledger` + `/api/active` | `AuditOverviewResponse` |
| `getRunDetail(runId)` | `audit_get_run` | `GET /api/run?id=<runId>` | `AuditRunDetail` |
| `getTraceChunk(runId, offset?)` | `audit_get_trace` | `GET /api/trace?id=<runId>&offset=<offset>` | `AuditTraceChunk` |

Notes on titles, labels, and incremental polling:
- **Run task label (`record.label`)**: Optional short human-readable task label passed by any host agent via `run_codex --label "..."` (single-line, sanitized, max 120 chars; works across Antigravity, Claude Code, and manual runs). Note that `codex exec` does **not** auto-generate Codex session titles, so `label` is the primary concise task name. Recommended run title fallback: `record.label || record.prompt_preview || record.scene || record.mode || 'exec'`.
- **Antigravity conversation title (`record.antigravity_conversation_title`)**: Captured at run time from Antigravity's `ConversationService/GetConversation` (`annotations.title`, falling back to `state.summary`; single-line, max 120 chars; empty for non-Antigravity or older historical records). When grouping runs by `antigravity_conversation_id`, pick the latest non-empty `antigravity_conversation_title` in the group, falling back to repository basename or `id.slice(0, 8)`.
- **Live / active runs**: `overview.active_runs` lists runs currently executing (`status: "running"`), including `label` and `antigravity_conversation_title` captured at launch. Follow the sequential adaptive auto-refresh pattern in Section 2.1 when polling `getOverview`, `getRunDetail`, and `getTraceChunk`.
- **Trace pagination**: `AuditTraceChunk` returns `{ offset, size, reset, unchanged, has_more, events, usage }`. If `reset === true`, clear cached events before appending; if `has_more === true`, request the next chunk with `offset`.
- **Adding new backend data**: If UI design requires a new read-only query or persisted preference tool, add the types in `audit-app/shared/types.ts`, implement in `audit-app/mcp/audit-store.ts` + `audit-app/mcp/server.ts` (keep `_meta: { ui: { visibility: ['app'] } }`), mirror in `adapter.ts`, and rebuild with `npm run build`.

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
