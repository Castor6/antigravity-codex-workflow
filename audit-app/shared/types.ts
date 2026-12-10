/**
 * Shared read-only audit data contracts used by both the Antigravity MCP server
 * and the single-file frontend (MCP App, HTTP `--serve`, and offline file drop).
 */

/** Coordinating host agent recorded by the wrappers in `record.caller`. */
export type HostKind = 'antigravity' | 'claude-code' | 'other';

export interface AuditMeta {
  audit_dir: string;
  ledger_file: string;
  exists: boolean;
  ledger_bytes: number;
  sessions_enabled: boolean;
  active_supported: boolean;
  server: string;
  script_path: string;
  runtime: string;
  api_version: number;
  /** True when the server can read/write `~/.codex-worker/config.toml`. */
  config_supported?: boolean;
  /** Per-process write token for `POST /api/config` (standalone `--serve` only). */
  write_token?: string;
}

export interface AuditRecord {
  run_id: string;
  status?: string;
  started_at?: string;
  finished_at?: string;
  duration_ms?: number | null;
  scene?: string;
  label?: string;
  mode?: string;
  sandbox?: string;
  caller?: string;
  antigravity_conversation_id?: string;
  antigravity_conversation_title?: string;
  claude_session_id?: string;
  claude_session_title?: string;
  session_id?: string;
  resumed_session_id?: string;
  repo_root?: string;
  cwd?: string;
  effective_cwd?: string;
  git_branch?: string;
  git_head?: string;
  requested_model?: string;
  effective_model?: string;
  requested_effort?: string;
  effective_effort?: string;
  tokens_used?: number | null;
  exit_code?: number | null;
  prompt_file?: string;
  out_file?: string;
  log_file?: string;
  err_file?: string;
  prompt_preview?: string;
  output_preview?: string;
  wrapper_pid?: number;
  child_pid?: number;
  [key: string]: unknown;
}

export interface ActiveRunsResponse {
  runs: AuditRecord[];
  stale_count: number;
  server_time: string;
}

/**
 * How `records` relates to the caller's previous `ledger_cursor`:
 * - `full`: `records` is the complete (limit-trimmed) recent ledger window.
 * - `append`: `records` holds only entries appended since the cursor.
 * - `unchanged`: the ledger did not change; `records` is empty.
 */
export type LedgerDeltaMode = 'full' | 'append' | 'unchanged';

export interface AuditOverviewResponse {
  meta: AuditMeta;
  records: AuditRecord[];
  active_runs: AuditRecord[];
  stale_count: number;
  server_time: string;
  total_records: number;
  returned_records: number;
  has_more: boolean;
  /** Opaque cursor to pass back as `ledger_cursor` for incremental polling (MCP only). */
  ledger_cursor?: string;
  ledger_mode?: LedgerDeltaMode;
}

export interface TextSnapshot {
  text: string;
  truncated: boolean;
  exists: boolean;
}

export interface LiveRunMeta {
  session_id: string;
  effective_model: string;
  effective_effort: string;
  effective_cwd: string;
  sandbox: string;
}

export interface AuditRunDetail {
  run_id: string;
  active: boolean;
  alive: boolean;
  max_bytes: number;
  record?: AuditRecord;
  meta?: LiveRunMeta;
  prompt: TextSnapshot;
  output: TextSnapshot;
  log: TextSnapshot;
}

export interface TraceUsage {
  input: number | null;
  cached_input: number | null;
  output: number | null;
  reasoning_output: number | null;
  total: number | null;
  ctx_window: number | null;
  turn_total?: number | null;
}

export type TraceEvent =
  | { k: 'turn_ctx'; ts: string; tid: string; model: string; effort: string; cwd: string }
  | { k: 'turn_start'; ts: string; tid: string; ctx_window: number | null }
  | { k: 'turn_end'; ts: string; tid: string; dur_ms: number | null }
  | { k: 'turn_abort'; ts: string; tid: string; reason: string }
  | { k: 'reasoning'; ts: string; tid: string; text: string; enc: boolean; trunc: boolean }
  | { k: 'msg'; ts: string; tid: string; role: string; phase: string; text: string; trunc: boolean }
  | { k: 'tool_call'; ts: string; tid: string; cid: string; id: string; name: string; input: string; trunc: boolean }
  | { k: 'tool_out'; ts: string; tid: string; cid: string; id: string; name: string; output: string; trunc: boolean };

export interface AuditTraceChunk {
  run_id: string;
  active: boolean;
  alive: boolean;
  status: string;
  enabled: boolean;
  found: boolean;
  reason: string;
  session_id: string;
  meta: LiveRunMeta | null;
  offset: number;
  size: number;
  reset: boolean;
  unchanged: boolean;
  has_more: boolean;
  events: TraceEvent[];
  usage: TraceUsage | null;
}

export interface InitialAuditFilter {
  run_id?: string;
  repo?: string;
  days?: number;
  caller?: HostKind | 'all';
  conversation_id?: string;
}

export interface OpenAuditViewerPayload {
  initial_filter: InitialAuditFilter;
  meta: AuditMeta;
  summary: {
    total_records: number;
    active_count: number;
    latest_run_id: string | null;
    latest_started_at: string | null;
  };
}

/* ------------------------------------------------------------------------ */
/* Worker configuration (`~/.codex-worker/config.toml`)                      */
/* ------------------------------------------------------------------------ */

export type WorkerConfigScene =
  | 'default'
  | 'plan'
  | 'backend'
  | 'review.l1'
  | 'review.l2'
  | 'review.l3'
  | 'imagegen';

export type WorkerConfigWorkflowScene = Exclude<WorkerConfigScene, 'default'>;

export interface WorkerSceneConfig {
  model: string;
  effort: string;
}

export interface WorkerAuditConfig {
  mode: string;
  raw_log: string;
  retention_days: string;
  dir: string;
}

export interface CodexModelInfo {
  slug: string;
  display_name: string;
  description: string;
  default_effort: string;
  efforts: string[];
}

export interface WorkerConfigSnapshot {
  /** Absolute config path, or empty when disabled via `CODEX_WORKER_CONFIG=""`. */
  path: string;
  exists: boolean;
  /** True when `CODEX_WORKER_CONFIG` is set to an empty string (wrappers ignore the file). */
  disabled: boolean;
  writable: boolean;
  /** sha256 of the raw file bytes, or `missing` when the file does not exist. */
  etag: string;
  scenes: Record<WorkerConfigScene, WorkerSceneConfig>;
  audit: WorkerAuditConfig;
  builtin_effort: Record<WorkerConfigWorkflowScene, string>;
  codex_defaults: { model: string; effort: string; config_path: string; found: boolean };
  models: CodexModelInfo[];
  models_source: string;
  models_fetched_at: string | null;
  allowed_efforts: string[];
}

export type WorkerConfigKey = 'model' | 'effort' | 'mode' | 'raw_log' | 'retention_days';

export interface WorkerConfigChange {
  section: WorkerConfigScene | 'audit';
  key: WorkerConfigKey;
  value: string;
}

export interface WorkerConfigSaveRequest {
  base_etag: string;
  changes: WorkerConfigChange[];
}

/* ------------------------------------------------------------------------ */
/* Viewer preferences (`~/.codex-worker/ui-prefs.json`)                      */
/* ------------------------------------------------------------------------ */

/** Where the viewer runs; each surface keeps its own layout. */
export type UiSurface = 'aux_pane' | 'global' | 'standalone';

/** Layout chosen by the user, in CSS pixels. */
export interface UiLayoutPrefs {
  sidebar_width: number;
  sidebar_collapsed: boolean;
  inspector_width: number;
  inspector_maximized: boolean;
}

export interface UiPrefs {
  version: 1;
  layout: Partial<Record<UiSurface, UiLayoutPrefs>>;
}
