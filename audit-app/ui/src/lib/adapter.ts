import type { App } from '@modelcontextprotocol/ext-apps';
import type {
  ActiveRunsResponse,
  AuditMeta,
  AuditOverviewResponse,
  AuditRecord,
  AuditRunDetail,
  AuditTraceChunk,
  UiLayoutPrefs,
  UiPrefs,
  UiSurface,
  WorkerConfigSaveRequest,
  WorkerConfigSnapshot,
} from '../../../shared/types';
import { normalizeUiPrefs } from '../../../shared/ui-prefs';

export const OVERVIEW_LIMIT = 2000;

export interface AuditDataSource {
  readonly kind: 'mcp-app' | 'http';
  /**
   * Returns the full recent overview. Implementations poll incrementally under the hood and
   * return the *same* `records` array instance when the ledger did not change, so callers can
   * skip recomputation with a cheap identity check.
   */
  getOverview(): Promise<AuditOverviewResponse>;
  getRunDetail(runId: string): Promise<AuditRunDetail>;
  getTraceChunk(runId: string, offset?: number): Promise<AuditTraceChunk>;
  getConfig(): Promise<WorkerConfigSnapshot>;
  saveConfig(req: WorkerConfigSaveRequest): Promise<WorkerConfigSnapshot>;
  /** Viewer layout per surface: `~/.codex-worker/ui-prefs.json` in Antigravity, `localStorage` in `--serve`. */
  getUiPrefs(): Promise<UiPrefs>;
  saveUiPrefs(surface: UiSurface, layout: UiLayoutPrefs): Promise<UiPrefs>;
}

export class ConfigConflictError extends Error {}

function extractStructured<T>(result: Awaited<ReturnType<App['callServerTool']>>, toolName: string): T {
  if (result.isError) {
    const first = result.content?.find((c) => c.type === 'text');
    const msg = first && 'text' in first ? first.text : `${toolName} failed`;
    throw new Error(msg);
  }
  if (!result.structuredContent) {
    throw new Error(`${toolName} returned no structuredContent`);
  }
  return result.structuredContent as T;
}

function trimWindow(records: AuditRecord[], limit: number): AuditRecord[] {
  return records.length > limit ? records.slice(records.length - limit) : records;
}

/**
 * Antigravity MCP App transport: calls app-only (`visibility: ["app"]`) tools on our MCP server.
 */
export function createMcpDataSource(app: App): AuditDataSource {
  let cursor: string | undefined;
  let records: AuditRecord[] = [];

  return {
    kind: 'mcp-app',
    async getOverview() {
      const res = await app.callServerTool({
        name: 'audit_get_overview',
        arguments: cursor ? { limit: OVERVIEW_LIMIT, ledger_cursor: cursor } : { limit: OVERVIEW_LIMIT },
      });
      const data = extractStructured<AuditOverviewResponse>(res, 'audit_get_overview');
      const mode = data.ledger_mode ?? 'full';
      if (mode === 'append') {
        records = trimWindow(records.concat(data.records), OVERVIEW_LIMIT);
      } else if (mode === 'full') {
        records = data.records;
      }
      cursor = data.ledger_cursor;
      return { ...data, records, returned_records: records.length };
    },
    async getRunDetail(runId: string) {
      const res = await app.callServerTool({ name: 'audit_get_run', arguments: { run_id: runId } });
      return extractStructured<AuditRunDetail>(res, 'audit_get_run');
    },
    async getTraceChunk(runId: string, offset = 0) {
      const res = await app.callServerTool({ name: 'audit_get_trace', arguments: { run_id: runId, offset } });
      return extractStructured<AuditTraceChunk>(res, 'audit_get_trace');
    },
    async getConfig() {
      const res = await app.callServerTool({ name: 'worker_config_get', arguments: {} });
      return extractStructured<WorkerConfigSnapshot>(res, 'worker_config_get');
    },
    async saveConfig(req: WorkerConfigSaveRequest) {
      const res = await app.callServerTool({
        name: 'worker_config_save',
        arguments: { base_etag: req.base_etag, changes: req.changes },
      });
      if (res.isError) {
        const first = res.content?.find((c) => c.type === 'text');
        const msg = first && 'text' in first ? first.text : 'worker_config_save failed';
        if (/^CONFLICT:/.test(msg)) throw new ConfigConflictError(msg);
        throw new Error(msg);
      }
      return extractStructured<WorkerConfigSnapshot>(res, 'worker_config_save');
    },
    async getUiPrefs() {
      const res = await app.callServerTool({ name: 'ui_prefs_get', arguments: {} });
      return normalizeUiPrefs(extractStructured<unknown>(res, 'ui_prefs_get'));
    },
    async saveUiPrefs(surface: UiSurface, layout: UiLayoutPrefs) {
      const res = await app.callServerTool({ name: 'ui_prefs_save', arguments: { surface, layout } });
      return normalizeUiPrefs(extractStructured<unknown>(res, 'ui_prefs_save'));
    },
  };
}

const LAYOUT_STORAGE_KEY = 'cw-audit.layout';

function readStoredUiPrefs(): UiPrefs {
  try {
    const raw = window.localStorage.getItem(LAYOUT_STORAGE_KEY);
    return normalizeUiPrefs(raw ? JSON.parse(raw) : null);
  } catch {
    return normalizeUiPrefs(null);
  }
}

function parseLedgerText(raw: string): AuditRecord[] {
  const cleaned = raw.charCodeAt(0) === 0xfeff ? raw.slice(1) : raw;
  const records: AuditRecord[] = [];
  for (const line of cleaned.split('\n')) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    try {
      const parsed = JSON.parse(trimmed);
      if (parsed && typeof parsed === 'object' && !Array.isArray(parsed) && typeof parsed.run_id === 'string') {
        records.push(parsed as AuditRecord);
      }
    } catch {
      // Skip malformed lines fail-open.
    }
  }
  return records;
}

/**
 * Standalone HTTP transport compatible with `audit_codex.sh --serve`, `audit_codex.ps1 --serve`,
 * and local `vite dev` proxying `/api/*`. The ledger is re-downloaded only when its size changes.
 */
export function createHttpDataSource(basePrefix = ''): AuditDataSource {
  const prefix = basePrefix.replace(/\/$/, '');
  const apiUrl = (pathAndQuery: string) => `${prefix}/${pathAndQuery.replace(/^\//, '')}`;
  let ledgerBytes = -1;
  let ledgerFile = '';
  let allRecords: AuditRecord[] = [];
  let windowRecords: AuditRecord[] = [];
  let writeToken = '';

  async function fetchJson<T>(url: string, init?: RequestInit): Promise<T> {
    const res = await fetch(url, { cache: 'no-store', ...init });
    let data: unknown = null;
    try {
      data = await res.json();
    } catch {
      data = null;
    }
    if (!res.ok) {
      const errObj = data as { error?: unknown; code?: unknown } | null;
      const msg = (errObj && typeof errObj.error === 'string' ? errObj.error : '') || `HTTP ${res.status}`;
      if (res.status === 409 || errObj?.code === 'CONFLICT') throw new ConfigConflictError(msg);
      throw new Error(msg);
    }
    return data as T;
  }

  return {
    kind: 'http',
    async getOverview() {
      const [meta, active] = await Promise.all([
        fetchJson<AuditMeta>(apiUrl('api/meta')),
        fetch(apiUrl('api/active'), { cache: 'no-store' })
          .then((res) => (res.ok ? (res.json() as Promise<ActiveRunsResponse>) : null))
          .catch(() => null),
      ]);
      if (typeof meta.write_token === 'string') writeToken = meta.write_token;
      if (meta.ledger_bytes !== ledgerBytes || meta.ledger_file !== ledgerFile) {
        const res = await fetch(apiUrl('api/ledger'), { cache: 'no-store' });
        if (!res.ok) throw new Error(`api/ledger: HTTP ${res.status}`);
        allRecords = parseLedgerText(await res.text());
        windowRecords = trimWindow(allRecords, OVERVIEW_LIMIT);
        ledgerBytes = meta.ledger_bytes;
        ledgerFile = meta.ledger_file;
      }
      const doneIds = new Set(allRecords.map((r) => r.run_id));
      const activeRuns = (active?.runs ?? []).filter((r) => !doneIds.has(r.run_id));
      return {
        meta,
        records: windowRecords,
        active_runs: activeRuns,
        stale_count: active?.stale_count ?? 0,
        server_time: active?.server_time ?? new Date().toISOString(),
        total_records: allRecords.length,
        returned_records: windowRecords.length,
        has_more: allRecords.length > windowRecords.length,
      };
    },
    async getRunDetail(runId: string) {
      return fetchJson<AuditRunDetail>(apiUrl(`api/run?id=${encodeURIComponent(runId)}`));
    },
    async getTraceChunk(runId: string, offset = 0) {
      return fetchJson<AuditTraceChunk>(
        apiUrl(`api/trace?id=${encodeURIComponent(runId)}&offset=${encodeURIComponent(String(offset))}`),
      );
    },
    async getConfig() {
      return fetchJson<WorkerConfigSnapshot>(apiUrl('api/config'));
    },
    async saveConfig(req: WorkerConfigSaveRequest) {
      return fetchJson<WorkerConfigSnapshot>(apiUrl('api/config'), {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-CW-Write-Token': writeToken },
        body: JSON.stringify(req),
      });
    },
    async getUiPrefs() {
      return readStoredUiPrefs();
    },
    async saveUiPrefs(surface: UiSurface, layout: UiLayoutPrefs) {
      const prefs = readStoredUiPrefs();
      prefs.layout[surface] = layout;
      try {
        window.localStorage.setItem(LAYOUT_STORAGE_KEY, JSON.stringify(prefs));
      } catch {
        // Storage unavailable (privacy mode): the layout stays in memory for this visit.
      }
      return prefs;
    },
  };
}
