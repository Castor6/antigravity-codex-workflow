import type { App } from '@modelcontextprotocol/ext-apps';
import type {
  ActiveRunsResponse,
  AuditMeta,
  AuditOverviewResponse,
  AuditRecord,
  AuditRunDetail,
  AuditTraceChunk,
} from '../../../shared/types';

export interface AuditDataSource {
  readonly kind: 'mcp-app' | 'http' | 'file';
  getOverview(limit?: number): Promise<AuditOverviewResponse>;
  getRunDetail(runId: string): Promise<AuditRunDetail>;
  getTraceChunk(runId: string, offset?: number): Promise<AuditTraceChunk>;
}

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

/**
 * Antigravity MCP App transport: calls app-only (`visibility: ["app"]`) tools on our MCP server.
 */
export function createMcpDataSource(app: App): AuditDataSource {
  return {
    kind: 'mcp-app',
    async getOverview(limit?: number) {
      const res = await app.callServerTool({
        name: 'audit_get_overview',
        arguments: limit ? { limit } : {},
      });
      return extractStructured<AuditOverviewResponse>(res, 'audit_get_overview');
    },
    async getRunDetail(runId: string) {
      const res = await app.callServerTool({
        name: 'audit_get_run',
        arguments: { run_id: runId },
      });
      return extractStructured<AuditRunDetail>(res, 'audit_get_run');
    },
    async getTraceChunk(runId: string, offset = 0) {
      const res = await app.callServerTool({
        name: 'audit_get_trace',
        arguments: { run_id: runId, offset },
      });
      return extractStructured<AuditTraceChunk>(res, 'audit_get_trace');
    },
  };
}

export function parseLedgerText(raw: string): AuditRecord[] {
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
 * and local `vite dev` proxying `/api/*`.
 */
export function createHttpDataSource(basePrefix = ''): AuditDataSource {
  const prefix = basePrefix.replace(/\/$/, '');
  const apiUrl = (pathAndQuery: string) => `${prefix}/${pathAndQuery.replace(/^\//, '')}`;

  async function fetchJson<T>(url: string): Promise<T> {
    const res = await fetch(url, { cache: 'no-store' });
    const data = await res.json();
    if (!res.ok) {
      throw new Error((data && typeof data.error === 'string' ? data.error : '') || `HTTP ${res.status}`);
    }
    return data as T;
  }

  return {
    kind: 'http',
    async getOverview(limit = 2000) {
      const [meta, ledgerText, active] = await Promise.all([
        fetchJson<AuditMeta>(apiUrl('api/meta')),
        fetch(apiUrl('api/ledger'), { cache: 'no-store' }).then(async (res) => {
          if (!res.ok) throw new Error(`api/ledger: HTTP ${res.status}`);
          return res.text();
        }),
        fetch(apiUrl('api/active'), { cache: 'no-store' })
          .then((res) => (res.ok ? (res.json() as Promise<ActiveRunsResponse>) : null))
          .catch(() => null),
      ]);

      const allRecords = parseLedgerText(ledgerText);
      const total = allRecords.length;
      const records = total > limit ? allRecords.slice(total - limit) : allRecords;
      const doneIds = new Set(allRecords.map((r) => r.run_id));
      const activeRuns = (active?.runs ?? []).filter((r) => !doneIds.has(r.run_id));

      return {
        meta,
        records,
        active_runs: activeRuns,
        stale_count: active?.stale_count ?? 0,
        server_time: active?.server_time ?? new Date().toISOString(),
        total_records: total,
        returned_records: records.length,
        has_more: total > records.length,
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
  };
}

/**
 * Offline `file://` transport backed by a user-dropped `audit.jsonl` file.
 */
export function createFileDataSource(fileName: string, rawText: string): AuditDataSource {
  const records = parseLedgerText(rawText);
  const byId = new Map(records.map((r) => [r.run_id, r]));

  return {
    kind: 'file',
    async getOverview(limit = 2000) {
      const total = records.length;
      const sliced = total > limit ? records.slice(total - limit) : records;
      return {
        meta: {
          audit_dir: '(offline file)',
          ledger_file: fileName,
          exists: true,
          ledger_bytes: rawText.length,
          sessions_enabled: false,
          active_supported: false,
          server: 'offline-file',
          script_path: '',
          runtime: 'browser',
          api_version: 1,
        },
        records: sliced,
        active_runs: [],
        stale_count: 0,
        server_time: new Date().toISOString(),
        total_records: total,
        returned_records: sliced.length,
        has_more: total > sliced.length,
      };
    },
    async getRunDetail(runId: string) {
      const rec = byId.get(runId);
      if (!rec) throw new Error(`no audit record matched run_id '${runId}'`);
      return {
        run_id: runId,
        active: false,
        alive: false,
        max_bytes: 0,
        record: rec,
        prompt: { text: String(rec.prompt_preview || ''), truncated: true, exists: Boolean(rec.prompt_preview) },
        output: { text: String(rec.output_preview || ''), truncated: true, exists: Boolean(rec.output_preview) },
        log: { text: '', truncated: false, exists: false },
      };
    },
    async getTraceChunk(runId: string) {
      return {
        run_id: runId,
        active: false,
        alive: false,
        status: String(byId.get(runId)?.status || ''),
        enabled: false,
        found: false,
        reason: 'offline_mode',
        session_id: '',
        meta: null,
        offset: 0,
        size: 0,
        reset: false,
        unchanged: true,
        has_more: false,
        events: [],
        usage: null,
      };
    },
  };
}
