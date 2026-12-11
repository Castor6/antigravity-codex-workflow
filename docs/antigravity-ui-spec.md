# Codex Worker Audit UI — Frontend & Antigravity MCP App Spec

> **Purpose**: Hand-off specification for designing and iterating on the modernized Audit UI (e.g., with Claude Code) while keeping it 100% compatible with **Antigravity MCP Apps** (`aux_pane` + `global`) and standalone **`audit_codex --serve`** HTTP mode. Opening the page directly from disk (`file://`) only shows a notice explaining how to open it; the offline drag-and-drop mode is gone.

---

## 1. Repository & Ownership Boundaries

| Path | Owner / Role | Notes |
| :--- | :--- | :--- |
| `audit-app/ui/src/**` | **Primary frontend workspace** | React 19 + TypeScript + Tailwind CSS v4 + `lucide-react`. `App.tsx` wires host, data, filters and layout; pure logic lives in `lib/` (`model`, `grouping`, `trace`, `polling`, `markdown`, `format`, `i18n`), views in `components/{layout,sessions,inspector,stats,config,palette,common}/`. |
| `audit-app/ui/index.html` | App HTML entry | Keep `<title>Codex Worker Audit</title>` (asserted by `--serve` tests once unified). |
| `audit-app/shared/types.ts` | Shared data contract | Keep MCP server (`mcp/`) and UI (`ui/`) strictly type-synced. |
| `audit-app/shared/worker-config.ts` | Shared config logic | Parser, validator and comment-preserving line editor for `~/.codex-worker/config.toml`, plus effective-value resolution. Must stay semantically identical to the `run_codex.sh` / `run_codex.ps1` parsers. |
| `audit-app/shared/ui-prefs.ts` | Shared viewer preferences | Validation of the per-surface layout stored by `ui_prefs_save` and in `localStorage`; used by both the MCP server and the UI. |
| `audit-app/ui/src/lib/host.ts` | Antigravity MCP Apps bridge | Handles `App.connect()`, host theme sync, capabilities, and Antigravity host extensions. |
| `audit-app/ui/src/lib/adapter.ts` | Unified `AuditDataSource` | Abstracts `mcp-app` and `http` (`--serve`) behind one API. |
| `audit-app/mcp/**` | MCP Server source | Read-only audit tools plus the UI-only `worker_config_save` writer. Follow Section 2.3 for any new mutating tool. |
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

1. **Transport**: Under Antigravity's `default-src 'none'` CSP, WebSocket, SSE (`EventSource`), and direct `fetch()` are blocked. Auto-refresh **must** run through `AuditDataSource` (`app.callServerTool()` in `mcp-app` mode; `fetch` in `http` mode).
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
5. **Implemented policy** (`audit-app/ui/src/lib/polling.ts`, constants in `POLL`). There is no refresh button and no interval setting. The header only shows an amber dot (tooltip: reconnecting) after 3 failed refreshes in a row; the tooltip on the app title says when data was last updated.

   | Target | Condition | Cadence |
   | :--- | :--- | :--- |
   | Overview | any active run | 2s |
   | Overview | idle | 5s; 15s after 10 minutes without changes; back to fast on any change, focus or visibility |
   | Selected run detail + trace | `active && alive` | 1.5s, trace fetched incrementally by offset |
   | Selected run | just finished | one final refresh, then stop |
   | Elapsed timers / relative times | local only | 1s / 30s, no requests |
   | Config page | — | no polling; loads on open and on window focus, etag detects outside edits |
   | Any | page hidden | paused; immediate refresh when visible again |
   | Any | request failed | silent backoff 2s → 4s → … → 30s; "reconnecting" appears after 3 consecutive failures |

   At most two loops run at once (overview + selected run), well under the 4-call limit.
6. **Incremental overview**: `audit_get_overview` accepts `ledger_cursor` (returned by the previous call). The response's `ledger_mode` is `unchanged` (no records, only active runs), `append` (only new records) or `full` (ledger rewritten, e.g. by pruning). In `http` mode the adapter polls `/api/meta` + `/api/active` and re-downloads `/api/ledger` only when `ledger_bytes` changes. Both adapters return the same `records` array instance when nothing changed, so the UI can skip regrouping.

### 2.2 Antigravity Plugin Runtime Environment (Empirically Verified)

- Antigravity injects **only `PLUGIN_ROOT` and `PLUGIN_DATA`** into plugin stdio MCP server processes (`scripts/mcp-server.mjs`). It does **not** inject `ANTIGRAVITY_LS_ADDRESS` or `ANTIGRAVITY_CSRF_TOKEN`.
- Consequently, the MCP server **cannot** call Antigravity's `ConversationService` directly at view time.
- Instead, `run_codex.sh` and `run_codex.ps1` (which run in the agent's shell, where `ANTIGRAVITY_LS_ADDRESS` and `ANTIGRAVITY_CSRF_TOKEN` are available) safely query `http://$ANTIGRAVITY_LS_ADDRESS/product.v1.ConversationService/GetConversation` (loopback-only validation, proxies disabled, 1s timeout, fail-open) at start for `active/<run_id>.json`, and retry once before final `audit.jsonl` write if start only observed a fallback `state.summary` instead of an official `annotations.title`.
- On non-Antigravity hosts (`claude-code` or `other` — including manual terminal runs, Cursor, Gemini CLI, and custom scripts), the Antigravity lookup is skipped cleanly with zero network traffic and records `antigravity_conversation_title: ""`. Any run that is neither Antigravity nor Claude Code is recorded as `caller: "other"`.

### 2.3 Guidelines for Write-Capable Tools & Persisted UI State

The mutating tools today are `worker_config_save` (Section 3.3) and `ui_prefs_save`. Follow these rules for them and for any future persisted UI preferences or interactive actions (e.g. stopping an active run):

1. **Persisted UI Preferences (`ui-prefs.json`, implemented for the layout)**:
   - Because Antigravity iframes discard `localStorage`, preferences are saved shortly after every change (300 ms debounce; once per drag, on release) through the `visibility: ['app']` tools `ui_prefs_get` / `ui_prefs_save` — never deferred to unload/teardown.
   - `ui_prefs_save({ surface, layout })` replaces one surface's layout in `~/.codex-worker/ui-prefs.json` (`--prefs <path>` overrides it for tests). Writes are validated (integer widths in range, booleans, known surface, no extra keys) and atomic (same-directory temp file `0600` + fsync + rename); keys the server does not know are kept. A missing, corrupt or oversized (> 64 KiB) file reads as empty.
   - In `http` mode `adapter.ts` keeps the same structure in `localStorage` (`cw-audit.layout`), so the `--serve` servers need no endpoint. If the tools fail (e.g. an older MCP server), the layout stays in memory.
2. **Mutating Tool Safety & Antigravity CLI (`agy`) Caveat**:
   - Every UI-only mutating tool **must** set `_meta: { ui: { visibility: ['app'] } }`, honest `annotations` (`readOnlyHint: false`, `destructiveHint: true` for stop/delete actions), and strict server-side input validation.
   - **Important**: Non-UI clients such as Antigravity CLI (`agy`) currently ignore `_meta.ui.visibility` and expose all listed tools to the model. Keep mutating tool names/descriptions explicit and add strict server-side guards:
     - **Future Stop Task**: record and verify wrapper process start-time alongside PID to prevent PID-reuse mis-kills, and support both POSIX process groups and Windows PowerShell process trees.
     - **Visual Config (implemented)**: `~/.codex-worker/config.toml` stays the single source of truth shared with `run_codex.sh` / `run_codex.ps1`. Writes are etag-guarded (sha256 of the file bytes), whitelisted per section/key, value-validated, and atomic (same-directory temp file `0600` + fsync + rename).

---

## 3. Data & Host Action Contracts

### 3.1 `AuditDataSource` (`audit-app/ui/src/lib/adapter.ts`)

All UI components should consume data exclusively through `AuditDataSource`:

| Method | Antigravity MCP Tool (`visibility: ["app"]`) | Standalone HTTP (`audit_codex --serve`) | Return Type (`shared/types.ts`) |
| :--- | :--- | :--- | :--- |
| `getOverview()` | `audit_get_overview` (with `ledger_cursor`) | `GET /api/meta` + `/api/active`, `/api/ledger` only when it changed | `AuditOverviewResponse` |
| `getRunDetail(runId)` | `audit_get_run` | `GET /api/run?id=<runId>` | `AuditRunDetail` |
| `getTraceChunk(runId, offset?)` | `audit_get_trace` | `GET /api/trace?id=<runId>&offset=<offset>` | `AuditTraceChunk` |
| `getConfig()` | `worker_config_get` | `GET /api/config` | `WorkerConfigSnapshot` |
| `saveConfig(req)` | `worker_config_save` | `POST /api/config` with `X-CW-Write-Token` | `WorkerConfigSnapshot` |
| `getUiPrefs()` | `ui_prefs_get` | `localStorage` `cw-audit.layout` | `UiPrefs` |
| `saveUiPrefs(surface, layout)` | `ui_prefs_save` | `localStorage` `cw-audit.layout` | `UiPrefs` |

Both the MCP server and `audit_codex --serve` (Python, Node, and PowerShell) set `meta.config_supported: true` so the model config page works identically in Antigravity and in standalone browser mode.

**`POST /api/config` write guards (`audit_codex --serve`)**:
- `/api/meta` exposes a per-process 32-byte hex `write_token` (same-origin readable only; no CORS headers are sent).
- Every `POST /api/config` request must pass the loopback `Host` check plus:
  - `Origin` equal to `http://127.0.0.1:<port>` or `http://localhost:<port>` (`403 FORBIDDEN`).
  - `X-CW-Write-Token` matching `write_token` via constant-time comparison (`403 FORBIDDEN`).
  - `Content-Type` media type `application/json` (optional `charset` parameter; `415 INVALID_ARGUMENT`).
  - Explicit `Content-Length` ≤ 16 KiB with no `Transfer-Encoding` (`411` / `413 INVALID_ARGUMENT`).
- Only `POST /api/config` accepts a body; every other non-`GET`/`HEAD` request (including `OPTIONS`) returns `405` with a per-route `Allow` header (`GET, HEAD, POST` on `/api/config`, `GET, HEAD` elsewhere).
- Config editing mirrors `audit-app/shared/worker-config.ts` and `audit-app/mcp/worker-config-store.ts` (shared fixture suite under `tests/fixtures/config-edit/`), returning `409 CONFLICT` on stale `base_etag`, `403 DISABLED` when `CODEX_WORKER_CONFIG` is empty, `400 INVALID_ARGUMENT` on validation errors, and `500 IO` on filesystem errors.

Notes on titles, labels, and incremental polling:
- **Run task label (`record.label`)**: Optional short human-readable task label passed by any host agent via `run_codex --label "..."` (single-line, sanitized, max 120 chars; works across `antigravity`, `claude-code`, and `other` runs). Note that `codex exec` does **not** auto-generate Codex session titles, so `label` is the primary concise task name. Recommended run title fallback: `record.label || record.prompt_preview || record.scene || record.mode || 'exec'`.
- **Antigravity conversation title (`record.antigravity_conversation_title`)**: Captured at run time from Antigravity's `ConversationService/GetConversation` (`annotations.title`, falling back to `state.summary`; single-line, max 120 chars; empty for non-Antigravity or older historical records).
- **Claude Code session title (`record.claude_session_title`)**: Captured fail-open at start (for `active/<run_id>.json`) and retried once before the final `audit.jsonl` write by scanning the last 2 MiB of `${CLAUDE_CONFIG_DIR:-~/.claude}/projects/*/<claude_session_id>.jsonl` (UUID session IDs only, symlinks outside `projects/` skipped, preferring the last `custom-title` over the last `ai-title`; single-line, max 120 chars).
- **Live / active runs**: `overview.active_runs` lists runs currently executing (`status: "running"`), including `label`, `antigravity_conversation_title`, and `claude_session_title` captured at launch. Follow the sequential adaptive auto-refresh pattern in Section 2.1 when polling `getOverview`, `getRunDetail`, and `getTraceChunk`.
- **Trace pagination**: `AuditTraceChunk` returns `{ offset, size, reset, unchanged, has_more, events, usage }`. If `reset === true`, clear cached events before appending; if `has_more === true`, request the next chunk with `offset`.
- **Adding new backend data**: If UI design requires a new read-only query or persisted preference tool, add the types in `audit-app/shared/types.ts`, implement in `audit-app/mcp/audit-store.ts` + `audit-app/mcp/server.ts` (keep `_meta: { ui: { visibility: ['app'] } }`), mirror in `adapter.ts`, and rebuild with `npm run build`.

### 3.2 Antigravity Host Actions (`audit-app/ui/src/lib/host.ts`)

`useAuditHost()` already exposes typed progressive enhancements:

- `host.initialFilter`: `{ run_id?, repo?, days?, caller?, conversation_id? }` populated when an agent invokes `open_audit_viewer` with filter arguments. `host.initialFilterVersion` increments on every new filter so the UI re-applies it.
- `host.surface`: `aux_pane` (has `message` / `updateModelContext`), `global`, or `standalone`. Layout is driven by container width, not by surface.
- `host.attachRunContext(label, text)`: attaches a human-labeled context pill to the user's next chat message (`aux_pane` only; gate on `host.capabilities.updateModelContext`).
- `host.sendFollowupMessage(text, targetNew?)`: posts a follow-up prompt into the current conversation or starts a new background conversation (`aux_pane` only; gate on `host.capabilities.message`).
- `host.openWorkspaceFile(absPath)`: opens a workspace file directly in an Antigravity side-panel tab via `com.google.antigravity/toggle-aux-pane` (returns `false` on `global` or unsupported hosts).

### 3.3 UI Information Architecture

**Hosts.** `record.caller` is mapped to three kinds: `antigravity`, `claude-code` and `other`. Any other value, including an empty one, counts as `other`. The list always shows one host: the switcher has three segments (Antigravity icon, Claude Code icon, "Other"), each with its run count, and no "All" segment. The counts follow the time range, status, search and scene/model filters but ignore the project filter, so selecting a project never changes them. The switcher defaults to `antigravity` inside Antigravity; in `--serve` it uses the saved host, or else the host of the most recent run. `open_audit_viewer({ caller })` overrides it, and `caller: "all"` is still accepted but keeps the current host. When the chosen host has no runs, the empty state offers to switch to the host with the most runs.

**Hierarchy.** Runs are filtered first (host, project, time range, status, scene/model facets, search) and then grouped, so a conversation that spans projects only shows the runs of the selected project.
- **Host conversation card**: Antigravity runs group by `antigravity_conversation_id`, Claude Code runs by `claude_session_id`. The title is the latest non-empty host title in the group, then the first run's label or prompt preview, then `<project> · <id prefix>`.
- **Codex thread** inside a card: `session_id || resumed_session_id`, so an exec and its resumes form one thread. Threads show a scene chain such as `plan → backend → review.l1`.
- **Run**: one wrapper invocation.
- A card with one thread lists its runs directly, and a thread with one run is shown as a run row.
- `other` runs are not grouped by conversation: each Codex thread becomes its own card.
- A Claude Code run that also carries an `antigravity_conversation_id` (CC launched from inside Antigravity) gets a "via Antigravity" badge.
- Running cards sort first, then by latest activity. Cards start collapsed; only a card with a running task, or the card holding the selected or deep-linked run, starts expanded. Cards load 30 at a time.

**Icons and status.** The leading icon says what a row is, and status only appears when it needs attention.
- A host conversation card shows the host's icon. A standalone thread card shows the Codex icon.
- Codex runs and multi-run thread headers show the Codex icon on a tinted area under the card header.
- A running row replaces its icon with a spinner (`LoaderCircle`) and shows an elapsed timer. A failed row shows a red ⊗ and an interrupted row an amber ⚠. A successful row shows no status mark.
- A card or thread header repeats the status (spinner and timer, or the failure icon) only while it is collapsed.
- Besides the rows, a running task is marked in two places: a pulsing dot on its host in the host switcher (the tooltip gives the count) and a small spinner on its project. Both are drawn without changing any width, so the header never shifts or wraps when runs start or finish, even in the narrow side panel.

**Projects.** `normPath(repo_root || effective_cwd || cwd)`. The project list is a sidebar on wide layouts and a dropdown on narrow ones. Its counts respect the host filter but not the project filter. The sidebar has no "All projects" entry: when no project is selected, every project is shown. Clicking the selected project again, or the "Clear" button next to the heading, removes the project filter. The narrow dropdown keeps an "All projects" option because a select needs an empty choice.

**Layout** (`ui/src/lib/layout.ts`, driven by container width). Antigravity decides how wide the side panel is; the viewer only divides that width. The run inspector takes priority over the session list: once a run is open, the user is there to read it.
- <720px: compact top bar and list. Opening a run shows the inspector in place of the list, with a back button.
- ≥720px: sidebar, then the list, then the inspector.
  - The sidebar is 200–400px wide (default 240) and resizable. Dragging it below 140px, or using its collapse button, turns it into a 48px icon rail with the logo, host switch, search, navigation, theme and language. Projects need the full sidebar.
  - The inspector is resizable from its left edge (default 520px, at least 380px), and the list keeps at least 360px beside it.
  - When the list does not fit beside the inspector at its chosen width, the list hides and the inspector fills the area right of the sidebar. The user can also maximize it on purpose.
  - A maximized inspector offers "Show the list alongside" when the list could fit: it narrows the inspector just enough and remembers that width.
  - While the inspector covers the list, choosing a host, a project or "Sessions" closes it so the list shows the result.
  - Double-clicking a handle resets its width. A focused handle moves with the arrow keys (Shift for bigger steps; Enter resets).
- Widths, the collapsed sidebar and the maximized inspector are remembered separately for each surface (`aux_pane`, `global`, `standalone`).
- Switching between split and maximized keeps the inspector mounted, so the open tab, scroll position and loaded trace survive.

**Inspector.** Tabs: Trace (per turn, scoped to this run or the whole thread), Output (rendered or raw), Prompt, Log, Details.
- Attach to chat: shown only when `updateModelContext` is available.
- Ask the agent to follow up: shown only when `message` is available.
- Open output in editor: `aux_pane` only.
- Copy actions: the `run_codex --mode resume` command, and either the `conversation://` link or `claude --resume`.

**Model config page.**
- One card per scene (`[default]` plus the six workflow scenes), each with:
  - a model picker: inherit, the Codex catalog from `$CODEX_HOME/models_cache.json` (models with visibility `list`), models seen in the ledger, or a custom slug;
  - an effort picker limited to the levels the model supports;
  - the effective value and its source (scene / `[default]` / built-in / Codex default);
  - last-30-day usage from the ledger.
- `[audit]` `mode`, `raw_log` and `retention_days` are editable; `dir` is read-only.
- Saving shows a change count. On an etag conflict the page reloads the file and keeps the unsaved edits.
- When `CODEX_WORKER_CONFIG` is set to an empty string, the page is read-only.

**Keyboard and deep links.** `⌘K` / `Ctrl+K` / `/` opens search, `j` / `k` move between runs, and `Esc` closes the inspector. In `--serve`, `#run=<id>` and `#thread=<session_id>` deep-link to a run, and the host, project and range filters plus theme and language are saved in `localStorage`. Inside Antigravity they stay in memory. The layout is saved in both (Section 2.3).

---

## 4. Parity Verification Against Legacy `audit_viewer.html`

The unified React UI (built to both `scripts/audit-app.html` and `skills/codex-worker/scripts/audit_viewer.html`) covers the legacy viewer capabilities:

- **Navigation & Grouping**: Overview/Stats KPIs and activity chart, projects grouped by `repo_root`, host conversation grouping, and Codex thread replay by `session_id` (chaining initial run + `resume` runs).
- **Live Monitoring**: Real-time indicator for `active_runs` (elapsed timer, live raw log tail, live incremental rollout Trace streaming).
- **Search & Filtering**: `⌘K` / `Ctrl+K` / `/` command palette, multi-facet filters (host, project, date range, status, scene, model, free text), `j`/`k` navigation, and `#run=` / `#thread=` deep links.
  - *Decision*: `status` filter is included; legacy `effort` filter facet and `file://` drag-and-drop offline mode are intentionally dropped (effort remains visible per run and editable on the Models config page).
- **Inspector & Trace Timeline**:
  - Formatted conversation/trace timeline (`turn_ctx`, `turn_start`/`turn_end`, `reasoning`, `msg`, paired `tool_call` + `tool_out`, `turn_abort`) with token usage breakdown.
  - Full `prompt.txt`, `output.md`, and `raw.log` tabs with copy buttons, CLI copy actions, and truncation notices.
  - Host conversation cross-links (Antigravity `conversation://<id>` & Claude Code `claude --resume <id>`), light/dark themes, and zh/en localization.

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
3. **Close and reopen the `Codex Worker` view in Antigravity** (from the left sidebar **Plugins** or the conversation top-right **`⋮` > Plugins** menu).
   - Because `scripts/mcp-server.mjs` reads `CODEX_WORKER_APP_HTML` / `scripts/audit-app.html` fresh from disk on every `resources/read`, **UI edits take effect immediately without restarting the MCP server**.
   - Only restart the `codex-worker_audit` MCP server when `scripts/mcp-server.mjs` itself changes.

### Tests & Verification Commands

```bash
# Inside audit-app/
npm run typecheck
npm run build
npm run test:mcp
npm run test:ui   # pure UI/shared logic: grouping, model, config editor
```

### Unified Bundle for `--serve` and Antigravity

`audit-app/ui/vite.config.ts` copies the built single-file React bundle (`<title>Codex Worker Audit</title>`, strict CSP compatible with no external scripts/fonts/`eval`) to both:
- `scripts/audit-app.html` (served by the Antigravity MCP App server `scripts/mcp-server.mjs`), and
- `skills/codex-worker/scripts/audit_viewer.html` (served by `audit_codex.sh --serve` and `audit_codex.ps1 --serve`).

The Linux CI job `test-audit-app` in `.github/workflows/ci.yml` verifies `typecheck`, `build`, `test:mcp`, `test:ui`, and ensures all three committed artifacts (`scripts/audit-app.html`, `scripts/mcp-server.mjs`, and `skills/codex-worker/scripts/audit_viewer.html`) match a fresh build.
