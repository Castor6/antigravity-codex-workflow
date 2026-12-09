/**
 * Shared read-only audit data contracts used by both the Antigravity MCP server
 * and the single-file frontend (MCP App, HTTP `--serve`, and offline file drop).
 */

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

export interface AuditOverviewResponse {
  meta: AuditMeta;
  records: AuditRecord[];
  active_runs: AuditRecord[];
  stale_count: number;
  server_time: string;
  total_records: number;
  returned_records: number;
  has_more: boolean;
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
