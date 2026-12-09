import { useEffect, useMemo, useState } from 'react';
import type { AuditOverviewResponse } from '../../shared/types';
import {
  createFileDataSource,
  createHttpDataSource,
  createMcpDataSource,
  type AuditDataSource,
} from './lib/adapter';
import { useAuditHost } from './lib/host';

/**
 * Intentionally minimal connectivity stub.
 * Replace this component freely when designing the production Audit UI;
 * keep `useAuditHost()` (`./lib/host`) and `AuditDataSource` (`./lib/adapter`)
 * as the integration boundary with Antigravity MCP Apps, `--serve`, and `file://`.
 */
export function App() {
  const host = useAuditHost();
  const [offlineSource, setOfflineSource] = useState<AuditDataSource | null>(null);
  const [overview, setOverview] = useState<AuditOverviewResponse | null>(null);
  const [error, setError] = useState<string | null>(null);

  const dataSource = useMemo<AuditDataSource | null>(() => {
    if (host.mode === 'mcp-app' && host.app) return createMcpDataSource(host.app);
    if (host.mode === 'http') return createHttpDataSource();
    if (host.mode === 'file') return offlineSource;
    return null;
  }, [host.app, host.mode, offlineSource]);

  useEffect(() => {
    if (!dataSource) return;
    let cancelled = false;
    dataSource
      .getOverview(500)
      .then((data) => {
        if (!cancelled) {
          setOverview(data);
          setError(null);
        }
      })
      .catch((err: unknown) => {
        if (!cancelled) setError(err instanceof Error ? err.message : String(err));
      });
    return () => {
      cancelled = true;
    };
  }, [dataSource]);

  return (
    <main className="flex h-full flex-col items-center justify-center gap-2 bg-surface p-6 text-center text-sm text-ink-muted">
      <div className="font-semibold text-ink">Codex Worker Audit — UI Shell Ready</div>
      <div className="text-xs">
        mode: <code>{host.mode}</code>
        {overview ? ` · ${overview.total_records} runs · ${overview.active_runs.length} active` : ''}
      </div>
      {error && <div className="text-xs text-err">{error}</div>}
      {host.mode === 'file' && !offlineSource && (
        <label className="mt-2 cursor-pointer rounded-md border border-line px-3 py-1.5 text-xs text-ink">
          Open audit.jsonl
          <input
            type="file"
            accept=".jsonl,.ndjson,text/plain"
            className="hidden"
            onChange={async (e) => {
              const file = e.target.files?.[0];
              if (file) setOfflineSource(createFileDataSource(file.name, await file.text()));
            }}
          />
        </label>
      )}
    </main>
  );
}
