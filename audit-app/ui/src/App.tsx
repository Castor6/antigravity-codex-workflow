import { useCallback, useEffect, useMemo, useState } from 'react';
import {
  Activity,
  CheckCircle2,
  FileUp,
  Moon,
  Paperclip,
  RefreshCw,
  Sun,
  Terminal,
  XCircle,
  AlertTriangle,
} from 'lucide-react';
import type {
  AuditOverviewResponse,
  AuditRecord,
  AuditRunDetail,
  AuditTraceChunk,
} from '../../shared/types';
import {
  createFileDataSource,
  createHttpDataSource,
  createMcpDataSource,
  type AuditDataSource,
} from './lib/adapter';
import { useAuditHost } from './lib/host';

type DetailTab = 'prompt' | 'output' | 'log' | 'trace';

function StatusBadge({ status }: { status?: string }) {
  const s = (status || 'unknown').toLowerCase();
  if (s === 'running') {
    return (
      <span className="inline-flex items-center gap-1 rounded-full bg-accent-soft px-2 py-0.5 text-xs font-medium text-accent">
        <Activity className="h-3 w-3 animate-pulse" />
        running
      </span>
    );
  }
  if (s === 'ok') {
    return (
      <span className="inline-flex items-center gap-1 rounded-full bg-ok-soft px-2 py-0.5 text-xs font-medium text-ok">
        <CheckCircle2 className="h-3 w-3" />
        ok
      </span>
    );
  }
  if (s === 'interrupted') {
    return (
      <span className="inline-flex items-center gap-1 rounded-full bg-warn-soft px-2 py-0.5 text-xs font-medium text-warn">
        <AlertTriangle className="h-3 w-3" />
        interrupted
      </span>
    );
  }
  return (
    <span className="inline-flex items-center gap-1 rounded-full bg-err-soft px-2 py-0.5 text-xs font-medium text-err">
      <XCircle className="h-3 w-3" />
      {s}
    </span>
  );
}

function formatDuration(ms?: number | null): string {
  if (typeof ms !== 'number' || !Number.isFinite(ms)) return '—';
  if (ms < 1000) return `${Math.round(ms)}ms`;
  return `${(ms / 1000).toFixed(1)}s`;
}

function formatTokens(n?: number | null): string {
  if (typeof n !== 'number' || !Number.isFinite(n)) return '—';
  return n.toLocaleString();
}

export function App() {
  const host = useAuditHost();
  const [offlineSource, setOfflineSource] = useState<AuditDataSource | null>(null);

  const dataSource = useMemo<AuditDataSource | null>(() => {
    if (host.mode === 'mcp-app' && host.app) return createMcpDataSource(host.app);
    if (host.mode === 'http') return createHttpDataSource();
    if (host.mode === 'file') return offlineSource;
    return null;
  }, [host.app, host.mode, offlineSource]);

  const [overview, setOverview] = useState<AuditOverviewResponse | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const [detail, setDetail] = useState<AuditRunDetail | null>(null);
  const [trace, setTrace] = useState<AuditTraceChunk | null>(null);
  const [detailLoading, setDetailLoading] = useState(false);
  const [detailError, setDetailError] = useState<string | null>(null);
  const [activeTab, setActiveTab] = useState<DetailTab>('output');
  const [attachNotice, setAttachNotice] = useState<string | null>(null);

  const loadOverview = useCallback(async () => {
    if (!dataSource) return;
    setLoading(true);
    setError(null);
    try {
      const data = await dataSource.getOverview(500);
      setOverview(data);
    } catch (err: unknown) {
      setError(err instanceof Error ? err.message : String(err));
    } finally {
      setLoading(false);
    }
  }, [dataSource]);

  useEffect(() => {
    void loadOverview();
  }, [loadOverview]);

  const allRuns = useMemo<AuditRecord[]>(() => {
    if (!overview) return [];
    const completedDesc = [...overview.records].reverse();
    return [...overview.active_runs, ...completedDesc];
  }, [overview]);

  // Honor initial_filter.run_id passed when Antigravity opens the view from a tool call.
  useEffect(() => {
    if (host.initialFilter.run_id) {
      setSelectedId(host.initialFilter.run_id);
    } else if (!selectedId && allRuns.length > 0) {
      setSelectedId(allRuns[0].run_id);
    }
  }, [allRuns, host.initialFilter.run_id, selectedId]);

  useEffect(() => {
    if (!dataSource || !selectedId) {
      setDetail(null);
      setTrace(null);
      return;
    }
    let cancelled = false;
    setDetailLoading(true);
    setDetailError(null);

    Promise.all([
      dataSource.getRunDetail(selectedId),
      dataSource.getTraceChunk(selectedId, 0),
    ])
      .then(([runDetail, traceChunk]) => {
        if (cancelled) return;
        setDetail(runDetail);
        setTrace(traceChunk);
      })
      .catch((err: unknown) => {
        if (cancelled) return;
        setDetailError(err instanceof Error ? err.message : String(err));
      })
      .finally(() => {
        if (!cancelled) setDetailLoading(false);
      });

    return () => {
      cancelled = true;
    };
  }, [dataSource, selectedId]);

  const handleFileLoad = async (file: File | null | undefined) => {
    if (!file) return;
    const text = await file.text();
    setOfflineSource(createFileDataSource(file.name, text));
  };

  const selectedRecord = useMemo(
    () => allRuns.find((r) => r.run_id === selectedId) ?? detail?.record ?? null,
    [allRuns, detail?.record, selectedId],
  );

  const handleAttachContext = async () => {
    if (!selectedRecord) return;
    const label = `Audit ${selectedRecord.run_id}`;
    const summaryLines = [
      `Codex Worker Audit Run: ${selectedRecord.run_id}`,
      `Status: ${selectedRecord.status || 'unknown'} | Scene: ${selectedRecord.scene || 'n/a'} | Model: ${selectedRecord.effective_model || 'n/a'}`,
      selectedRecord.repo_root ? `Repo: ${selectedRecord.repo_root}` : '',
      selectedRecord.session_id ? `Codex session_id: ${selectedRecord.session_id}` : '',
      detail?.output?.text ? `\n--- Output Excerpt ---\n${detail.output.text.slice(0, 4000)}` : '',
    ].filter(Boolean);
    await host.attachRunContext(label, summaryLines.join('\n'));
    setAttachNotice('Attached to next message');
    window.setTimeout(() => setAttachNotice(null), 2500);
  };

  const modeLabel =
    host.mode === 'mcp-app'
      ? 'Antigravity MCP App'
      : host.mode === 'http'
        ? 'Local HTTP (--serve)'
        : host.mode === 'file'
          ? 'Offline File'
          : 'Connecting...';

  return (
    <div className="flex h-full flex-col bg-surface text-ink">
      {/* Shell header */}
      <header className="flex flex-wrap items-center gap-2 border-b border-line bg-surface-muted px-4 py-2.5">
        <div className="flex items-center gap-2">
          <Terminal className="h-4 w-4 text-accent" />
          <span className="text-sm font-semibold">Codex Worker Audit</span>
          <span className="rounded-md border border-line bg-surface px-2 py-0.5 text-xs text-ink-muted">
            {modeLabel}
          </span>
        </div>

        <div className="ml-auto flex items-center gap-2 text-xs text-ink-muted">
          {overview && (
            <span className="hidden sm:inline">
              {overview.total_records} runs
              {overview.active_runs.length > 0 ? ` · ${overview.active_runs.length} active` : ''}
            </span>
          )}
          {host.mode !== 'mcp-app' && (
            <button
              type="button"
              onClick={() => host.setManualTheme(host.theme === 'dark' ? 'light' : 'dark')}
              className="inline-flex items-center gap-1 rounded-md border border-line bg-surface px-2 py-1 text-ink hover:bg-surface-subtle"
              title="Toggle light/dark preview theme"
            >
              {host.theme === 'dark' ? <Sun className="h-3.5 w-3.5" /> : <Moon className="h-3.5 w-3.5" />}
            </button>
          )}
          {dataSource && (
            <button
              type="button"
              onClick={() => void loadOverview()}
              disabled={loading}
              className="inline-flex items-center gap-1 rounded-md border border-line bg-surface px-2.5 py-1 font-medium text-ink hover:bg-surface-subtle disabled:opacity-50"
            >
              <RefreshCw className={`h-3.5 w-3.5 ${loading ? 'animate-spin' : ''}`} />
              Refresh
            </button>
          )}
        </div>
      </header>

      {/* Main split body */}
      {host.mode === 'file' && !offlineSource ? (
        <main className="flex flex-1 items-center justify-center p-6">
          <label className="flex max-w-md cursor-pointer flex-col items-center gap-3 rounded-xl border border-dashed border-line bg-surface-muted p-8 text-center hover:border-accent">
            <FileUp className="h-8 w-8 text-accent" />
            <div className="text-sm font-medium">Open an offline audit.jsonl file</div>
            <div className="text-xs text-ink-muted">
              Click to select <code>~/.codex-worker/audit.jsonl</code>
            </div>
            <input
              type="file"
              accept=".jsonl,.ndjson,text/plain"
              className="hidden"
              onChange={(e) => void handleFileLoad(e.target.files?.[0])}
            />
          </label>
        </main>
      ) : (
        <div className="flex min-h-0 flex-1 overflow-hidden">
          {/* Left run list */}
          <aside className="flex w-72 shrink-0 flex-col border-r border-line bg-surface-muted">
            <div className="border-b border-line-subtle px-3 py-2 text-xs text-ink-muted">
              <div className="truncate font-mono" title={overview?.meta.audit_dir}>
                {overview?.meta.audit_dir || 'Loading audit directory...'}
              </div>
            </div>
            <div className="flex-1 overflow-y-auto p-2">
              {error && (
                <div className="mb-2 rounded-lg border border-err/30 bg-err-soft p-2.5 text-xs text-err">
                  {error}
                </div>
              )}
              {!loading && allRuns.length === 0 && !error && (
                <div className="p-3 text-xs text-ink-muted">
                  No Codex Worker audit runs found yet.
                </div>
              )}
              <ul className="space-y-1">
                {allRuns.map((run) => {
                  const selected = run.run_id === selectedId;
                  return (
                    <li key={run.run_id}>
                      <button
                        type="button"
                        onClick={() => setSelectedId(run.run_id)}
                        className={`flex w-full flex-col gap-1 rounded-lg px-2.5 py-2 text-left transition-colors ${
                          selected
                            ? 'bg-accent-soft ring-1 ring-accent/40'
                            : 'hover:bg-surface-subtle'
                        }`}
                      >
                        <div className="flex items-center justify-between gap-2">
                          <span className="truncate font-mono text-xs font-medium text-ink">
                            {run.scene || run.mode || 'exec'}
                          </span>
                          <StatusBadge status={run.status} />
                        </div>
                        <div className="truncate font-mono text-[11px] text-ink-muted">
                          {run.run_id}
                        </div>
                        <div className="flex items-center justify-between text-[11px] text-ink-subtle">
                          <span className="truncate">{run.effective_model || '—'}</span>
                          <span>{formatDuration(run.duration_ms)}</span>
                        </div>
                      </button>
                    </li>
                  );
                })}
              </ul>
            </div>
          </aside>

          {/* Right detail verifier pane */}
          <main className="flex min-w-0 flex-1 flex-col overflow-hidden bg-surface">
            {selectedRecord ? (
              <>
                <div className="flex flex-wrap items-center justify-between gap-2 border-b border-line px-4 py-3">
                  <div className="min-w-0">
                    <div className="flex items-center gap-2">
                      <span className="truncate font-mono text-sm font-semibold">
                        {selectedRecord.run_id}
                      </span>
                      <StatusBadge status={selectedRecord.status} />
                    </div>
                    <div className="mt-1 flex flex-wrap gap-x-3 gap-y-0.5 text-xs text-ink-muted">
                      <span>Model: {selectedRecord.effective_model || '—'}</span>
                      <span>Effort: {selectedRecord.effective_effort || '—'}</span>
                      <span>Tokens: {formatTokens(selectedRecord.tokens_used)}</span>
                      <span>Duration: {formatDuration(selectedRecord.duration_ms)}</span>
                    </div>
                  </div>

                  {host.capabilities.updateModelContext && (
                    <button
                      type="button"
                      onClick={() => void handleAttachContext()}
                      className="inline-flex items-center gap-1.5 rounded-md border border-line bg-surface-muted px-2.5 py-1.5 text-xs font-medium text-ink hover:bg-surface-subtle"
                    >
                      <Paperclip className="h-3.5 w-3.5 text-accent" />
                      {attachNotice || 'Attach to Chat'}
                    </button>
                  )}
                </div>

                {/* Detail tabs */}
                <div className="flex items-center gap-1 border-b border-line-subtle bg-surface-muted/50 px-4 py-1.5 text-xs">
                  {(['output', 'prompt', 'log', 'trace'] as const).map((tab) => (
                    <button
                      key={tab}
                      type="button"
                      onClick={() => setActiveTab(tab)}
                      className={`rounded-md px-2.5 py-1 font-medium capitalize transition-colors ${
                        activeTab === tab
                          ? 'bg-surface text-ink shadow-xs ring-1 ring-line'
                          : 'text-ink-muted hover:text-ink'
                      }`}
                    >
                      {tab}
                      {tab === 'trace' && trace?.found ? ` (${trace.events.length})` : ''}
                    </button>
                  ))}
                </div>

                <div className="min-h-0 flex-1 overflow-auto p-4">
                  {detailLoading && (
                    <div className="text-xs text-ink-muted">Loading run snapshots &amp; trace...</div>
                  )}
                  {detailError && (
                    <div className="rounded-lg border border-err/30 bg-err-soft p-3 text-xs text-err">
                      {detailError}
                    </div>
                  )}
                  {!detailLoading && !detailError && detail && (
                    <>
                      {activeTab === 'output' && (
                        <pre className="whitespace-pre-wrap break-words font-mono text-xs leading-relaxed">
                          {detail.output.exists ? detail.output.text : '(no output snapshot recorded)'}
                        </pre>
                      )}
                      {activeTab === 'prompt' && (
                        <pre className="whitespace-pre-wrap break-words font-mono text-xs leading-relaxed">
                          {detail.prompt.exists ? detail.prompt.text : '(no prompt snapshot recorded)'}
                        </pre>
                      )}
                      {activeTab === 'log' && (
                        <pre className="whitespace-pre-wrap break-words font-mono text-xs leading-relaxed">
                          {detail.log.exists ? detail.log.text : '(no raw log recorded)'}
                        </pre>
                      )}
                      {activeTab === 'trace' && (
                        <div className="space-y-2 text-xs">
                          <div className="text-ink-muted">
                            {trace?.found
                              ? `Session ${trace.session_id} · ${trace.events.length} slimmed events · ${trace.size.toLocaleString()} bytes`
                              : `Trace unavailable (${trace?.reason || 'unknown'})`}
                          </div>
                          {trace?.events.slice(0, 60).map((ev, idx) => (
                            <div
                              key={`${ev.ts}-${idx}`}
                              className="rounded-lg border border-line-subtle bg-surface-muted p-2.5 font-mono"
                            >
                              <div className="mb-1 flex items-center justify-between text-[11px] text-ink-subtle">
                                <span className="font-semibold text-accent">{ev.k}</span>
                                <span>{ev.ts}</span>
                              </div>
                              <div className="whitespace-pre-wrap break-words text-ink">
                                {'text' in ev
                                  ? ev.text || (ev.k === 'reasoning' && ev.enc ? '(encrypted reasoning)' : '')
                                  : 'input' in ev
                                    ? `${ev.name}: ${ev.input}`
                                    : 'output' in ev
                                      ? ev.output
                                      : JSON.stringify(ev)}
                              </div>
                            </div>
                          ))}
                        </div>
                      )}
                    </>
                  )}
                </div>
              </>
            ) : (
              <div className="flex flex-1 items-center justify-center p-6 text-xs text-ink-muted">
                Select a run on the left to inspect its snapshots and rollout trace.
              </div>
            )}
          </main>
        </div>
      )}
    </div>
  );
}
