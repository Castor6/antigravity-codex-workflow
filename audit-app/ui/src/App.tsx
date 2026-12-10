import { FileWarning } from 'lucide-react';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import type { AuditRecord } from '../../shared/types';
import { ToastProvider } from './components/common/Toast';
import { cx, EmptyState, Spinner } from './components/common/primitives';
import { ConfigView } from './components/config/ConfigView';
import { RunInspector } from './components/inspector/RunInspector';
import { ResizeHandle } from './components/layout/ResizeHandle';
import { Sidebar, SidebarRail, TopBar, type ShellProps, type View } from './components/layout/Shell';
import { CommandPalette } from './components/palette/CommandPalette';
import { SessionsView } from './components/sessions/SessionsView';
import { StatsView } from './components/stats/StatsView';
import { createHttpDataSource, createMcpDataSource, type AuditDataSource } from './lib/adapter';
import { basename, normPath } from './lib/format';
import { applyFilters, DEFAULT_FILTERS, HOST_ORDER, latestHost, threadRunsFor, type Filters } from './lib/grouping';
import { useAuditHost, type AuditHostState } from './lib/host';
import { detectLang, I18nContext, makeTranslator, useI18n, type Lang } from './lib/i18n';
import {
  computeLayout,
  INSPECTOR,
  inspectorFromDrag,
  RAIL_WIDTH,
  SIDEBAR,
  sidebarFromDrag,
  splitPatch,
  type LayoutPlan,
} from './lib/layout';
import { buildRuns, conversationKey, type Run } from './lib/model';
import { useNow, useOverviewPolling } from './lib/polling';
import { useElementWidth } from './lib/useElementWidth';
import { useLayoutPrefs } from './lib/useLayoutPrefs';

const PREF_LANG = 'cw-audit.lang';
const PREF_FILTERS = 'cw-audit.filters';

/* -------------------------------------------------------------------------- */
/* Preferences (standalone only; Antigravity iframes have no usable storage)   */
/* -------------------------------------------------------------------------- */

function readPref(key: string): string | null {
  try {
    return window.localStorage.getItem(key);
  } catch {
    return null;
  }
}

function writePref(key: string, value: string) {
  try {
    window.localStorage.setItem(key, value);
  } catch {
    // Storage unavailable (opaque-origin iframe / privacy mode): keep in memory only.
  }
}

/** `hostChosen` is false when no host came from preferences, so the first data load may pick one. */
function initialFilters(mode: AuditHostState['mode']): { filters: Filters; hostChosen: boolean } {
  if (mode === 'mcp-app') return { filters: { ...DEFAULT_FILTERS, host: 'antigravity' }, hostChosen: true };
  const base: Filters = { ...DEFAULT_FILTERS };
  let hostChosen = false;
  const raw = readPref(PREF_FILTERS);
  if (!raw) return { filters: base, hostChosen };
  try {
    const saved = JSON.parse(raw) as Partial<Filters>;
    if (saved.host && HOST_ORDER.includes(saved.host)) {
      base.host = saved.host;
      hostChosen = true;
    }
    if (saved.project === null || typeof saved.project === 'string') base.project = saved.project;
    if (saved.rangeDays === null || (typeof saved.rangeDays === 'number' && saved.rangeDays > 0)) base.rangeDays = saved.rangeDays;
  } catch {
    // Ignore malformed preferences.
  }
  return { filters: base, hostChosen };
}

/** Deep-link targets that are resolved once data is available. */
interface PendingTarget {
  runId?: string;
  threadSid?: string;
  conversationId?: string;
  repo?: string;
}

function parseHash(): PendingTarget | null {
  if (typeof window === 'undefined') return null;
  const params = new URLSearchParams(window.location.hash.replace(/^#/, ''));
  const runId = params.get('run') || undefined;
  const threadSid = params.get('thread') || undefined;
  return runId || threadSid ? { runId, threadSid } : null;
}

function isTypingTarget(target: EventTarget | null): boolean {
  if (!(target instanceof HTMLElement)) return false;
  return target.isContentEditable || ['INPUT', 'TEXTAREA', 'SELECT'].includes(target.tagName);
}

/** Display order used by j/k: groups → threads → runs, as SessionsView renders them. */
function navigationOrder(groups: ReturnType<typeof applyFilters>['groups']): string[] {
  const ids: string[] = [];
  for (const g of groups) for (const th of g.threads) for (const run of th.runs) ids.push(run.id);
  return ids;
}

/** Relaxes filters just enough for `run` to show up in the list. */
function revealRun(prev: Filters, run: Run, now: number): Filters {
  const next = { ...prev };
  if (next.host !== run.host) next.host = run.host;
  if (next.project !== null && next.project !== run.projectKey) next.project = null;
  if (next.status !== 'all' && next.status !== run.status) next.status = 'all';
  if (next.scene !== null && next.scene !== (run.scene || '')) next.scene = null;
  if (next.model !== null && next.model !== (run.model || '')) next.model = null;
  if (next.query && !next.query.toLowerCase().split(/\s+/).every((term) => run.hay.includes(term))) next.query = '';
  const ts = run.endTs ?? run.startTs;
  if (!run.active && next.rangeDays !== null && (ts === null || ts < now - next.rangeDays * 86_400_000)) next.rangeDays = null;
  return next;
}

/* -------------------------------------------------------------------------- */
/* Root                                                                        */
/* -------------------------------------------------------------------------- */

export function App() {
  const host = useAuditHost();
  const [langOverride, setLangOverride] = useState<Lang | null>(() => {
    const v = readPref(PREF_LANG);
    return v === 'zh' || v === 'en' ? v : null;
  });
  const lang = langOverride ?? detectLang(host.locale);
  const i18n = useMemo(
    () => ({
      lang,
      t: makeTranslator(lang),
      setLang: (next: Lang) => {
        setLangOverride(next);
        writePref(PREF_LANG, next);
      },
    }),
    [lang],
  );

  useEffect(() => {
    document.documentElement.lang = lang === 'zh' ? 'zh-CN' : 'en';
  }, [lang]);

  return (
    <I18nContext.Provider value={i18n}>
      <ToastProvider>
        <AppBody host={host} />
      </ToastProvider>
    </I18nContext.Provider>
  );
}

function AppBody({ host }: { host: AuditHostState }) {
  const { t } = useI18n();
  if (host.mode === 'file-unsupported') {
    return (
      <main className="flex h-full items-center justify-center bg-surface p-6">
        <EmptyState icon={<FileWarning className="size-6" />} title={t('file_mode_title')}>
          <p className="max-w-sm text-xs leading-relaxed text-ink-muted">{t('file_mode_body')}</p>
        </EmptyState>
      </main>
    );
  }
  if (host.mode === 'connecting') {
    return (
      <main className="flex h-full items-center justify-center gap-2 bg-surface text-xs text-ink-subtle">
        <Spinner />
        {t('loading')}
      </main>
    );
  }
  return <Dashboard key={host.mode} host={host} />;
}

/* -------------------------------------------------------------------------- */
/* Dashboard                                                                   */
/* -------------------------------------------------------------------------- */

function Dashboard({ host }: { host: AuditHostState }) {
  const { t } = useI18n();
  const isHttp = host.mode === 'http';

  const source = useMemo<AuditDataSource | null>(() => {
    if (host.mode === 'mcp-app' && host.app) return createMcpDataSource(host.app);
    if (host.mode === 'http') return createHttpDataSource();
    return null;
  }, [host.app, host.mode]);

  const { overview, initialError, failures, lastUpdated } = useOverviewPolling(source);
  const now = useNow(30_000);

  // Rebuild runs only when the ledger array or the active-run payload actually changed.
  const records = overview?.records;
  const activeKey = useMemo(() => JSON.stringify(overview?.active_runs ?? []), [overview?.active_runs]);
  const runs = useMemo(
    () => buildRuns(records ?? [], JSON.parse(activeKey) as AuditRecord[]),
    [records, activeKey],
  );

  const [initial] = useState(() => initialFilters(host.mode));
  const [filters, setFilters] = useState<Filters>(initial.filters);
  const hostChosenRef = useRef(initial.hostChosen);
  const patchFilters = useCallback((patch: Partial<Filters>) => {
    if (patch.host) hostChosenRef.current = true;
    setFilters((prev) => ({ ...prev, ...patch }));
  }, []);
  const grouping = useMemo(() => applyFilters(runs, filters, now), [runs, filters, now]);

  /* ---- Standalone without a saved host: start on the host that ran most recently ---- */
  useEffect(() => {
    if (hostChosenRef.current || runs.length === 0) return;
    hostChosenRef.current = true;
    const pick = latestHost(runs);
    if (pick) setFilters((prev) => (prev.host === pick ? prev : { ...prev, host: pick }));
  }, [runs]);

  const [view, setView] = useState<View>('sessions');
  const [selectedRunId, setSelectedRunId] = useState<string | null>(null);
  const [focusKey, setFocusKey] = useState<string | null>(null);
  const [paletteOpen, setPaletteOpen] = useState(false);
  const [pending, setPending] = useState<PendingTarget | null>(() => (isHttp ? parseHash() : null));

  const configAvailable = Boolean(overview?.meta?.config_supported);
  const activeView: View = view === 'config' && !configAvailable ? 'sessions' : view;

  const selectedRun = useMemo(() => (selectedRunId ? runs.find((r) => r.id === selectedRunId) ?? null : null), [runs, selectedRunId]);
  const threadRuns = useMemo(() => (selectedRun ? threadRunsFor(runs, selectedRun) : []), [runs, selectedRun]);

  /* ---- Persist standalone preferences ---- */
  useEffect(() => {
    if (!isHttp) return;
    writePref(PREF_FILTERS, JSON.stringify({ host: filters.host, project: filters.project, rangeDays: filters.rangeDays }));
  }, [filters.host, filters.project, filters.rangeDays, isHttp]);

  /* ---- Initial filter pushed by open_audit_viewer (Antigravity) ---- */
  const { initialFilter, initialFilterVersion } = host;
  useEffect(() => {
    if (!initialFilterVersion) return;
    const f = initialFilter;
    // `caller: 'all'` is still accepted by open_audit_viewer; the list has no cross-host view, so keep the current host.
    const callerHost = f.caller && f.caller !== 'all' ? f.caller : null;
    if (callerHost) hostChosenRef.current = true;
    setFilters((prev) => ({
      ...prev,
      ...(callerHost ? { host: callerHost } : {}),
      ...(f.days ? { rangeDays: f.days } : {}),
    }));
    if (f.run_id || f.conversation_id || f.repo) {
      setPending({ runId: f.run_id, conversationId: f.conversation_id, repo: f.repo });
    }
    setView('sessions');
  }, [initialFilter, initialFilterVersion]);

  /* ---- Standalone deep links (#run= / #thread=) ---- */
  useEffect(() => {
    if (!isHttp) return;
    const onHash = () => {
      const target = parseHash();
      if (target) setPending(target);
    };
    window.addEventListener('hashchange', onHash);
    return () => window.removeEventListener('hashchange', onHash);
  }, [isHttp]);

  useEffect(() => {
    if (!isHttp || pending) return;
    const next = selectedRunId ? `#run=${encodeURIComponent(selectedRunId)}` : '';
    if (window.location.hash !== next) {
      window.history.replaceState(null, '', `${window.location.pathname}${window.location.search}${next}`);
    }
  }, [isHttp, pending, selectedRunId]);

  /* ---- Resolve pending targets once data has loaded ---- */
  useEffect(() => {
    if (!pending || !overview) return;
    const latestOf = (list: Run[]) =>
      list.reduce<Run | null>((best, r) => (!best || (r.startTs ?? 0) >= (best.startTs ?? 0) ? r : best), null);

    let target: Run | null = null;
    if (pending.runId) target = runs.find((r) => r.id === pending.runId) ?? null;
    if (!target && pending.threadSid) target = latestOf(runs.filter((r) => r.sid === pending.threadSid));

    let convRun: Run | null = null;
    if (pending.conversationId) convRun = latestOf(runs.filter((r) => r.hostConvId === pending.conversationId));

    let projectKey: string | null | undefined;
    if (pending.repo) {
      const want = normPath(pending.repo);
      const keys = [...new Set(runs.map((r) => r.projectKey))];
      projectKey =
        keys.find((k) => k === want) ??
        keys.find((k) => k.endsWith(`/${want}`) || want.endsWith(`/${k}`)) ??
        keys.find((k) => basename(k) === basename(want)) ??
        want;
    }

    setFilters((prev) => {
      let next = projectKey !== undefined ? { ...prev, project: projectKey } : prev;
      const reveal = target ?? convRun;
      if (reveal) next = revealRun(next, reveal, Date.now());
      return next;
    });
    if (target) setSelectedRunId(target.id);
    if (convRun) setFocusKey(conversationKey(convRun));
    else if (target) setFocusKey(conversationKey(target) || null);
    setPending(null);
  }, [overview, pending, runs]);

  /* ---- Layout (per-surface preferences, see lib/layout.ts) ---- */
  const rootRef = useRef<HTMLDivElement | null>(null);
  const width = useElementWidth(rootRef, typeof window !== 'undefined' ? window.innerWidth : 1280);
  const { layout, update: updateLayout, commit: commitLayout } = useLayoutPrefs(source, host.surface);
  const showInspector = activeView === 'sessions' && selectedRun !== null;
  const plan = computeLayout(width, layout, showInspector);
  // Stable inspector callbacks (the inspector is memoized) read the latest plan from here.
  const planRef = useRef<{ plan: LayoutPlan; layout: typeof layout }>({ plan, layout });
  planRef.current = { plan, layout };
  const maximizeInspector = useCallback(() => updateLayout({ inspector_maximized: true }), [updateLayout]);
  const splitInspector = useCallback(() => {
    const patch = splitPatch(planRef.current.plan, planRef.current.layout);
    if (patch) updateLayout(patch);
  }, [updateLayout]);

  const selectRun = useCallback((id: string) => setSelectedRunId(id), []);
  const closeInspector = useCallback(() => setSelectedRunId(null), []);
  const pickFromPalette = useCallback(
    (id: string) => {
      const run = runs.find((r) => r.id === id);
      if (run) setFilters((prev) => revealRun(prev, run, Date.now()));
      setView('sessions');
      setSelectedRunId(id);
    },
    [runs],
  );

  /* ---- Keyboard: ⌘K / Ctrl+K / "/" search, Esc close, j/k navigate ---- */
  const navRef = useRef<string[]>([]);
  navRef.current = activeView === 'sessions' ? navigationOrder(grouping.groups) : [];
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if ((e.metaKey || e.ctrlKey) && !e.altKey && e.key.toLowerCase() === 'k') {
        e.preventDefault();
        setPaletteOpen(true);
        return;
      }
      if (paletteOpen || isTypingTarget(e.target) || e.metaKey || e.ctrlKey || e.altKey) return;
      if (e.key === '/') {
        e.preventDefault();
        setPaletteOpen(true);
      } else if (e.key === 'Escape') {
        setSelectedRunId(null);
      } else if (e.key === 'j' || e.key === 'k') {
        const order = navRef.current;
        if (!order.length) return;
        e.preventDefault();
        setSelectedRunId((cur) => {
          const idx = cur ? order.indexOf(cur) : -1;
          const nextIdx = idx < 0 ? 0 : Math.max(0, Math.min(order.length - 1, idx + (e.key === 'j' ? 1 : -1)));
          const id = order[nextIdx];
          requestAnimationFrame(() => {
            document.querySelector(`[data-run-id="${CSS.escape(id)}"]`)?.scrollIntoView({ block: 'nearest' });
          });
          return id;
        });
      }
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [paletteOpen]);

  /* ---- Render ---- */
  // The measured root element must stay the same across loading → loaded.
  if (!overview) {
    return (
      <div ref={rootRef} className="flex h-full w-full items-center justify-center bg-surface p-6 text-xs text-ink-subtle">
        {initialError ? (
          <span className="text-err">{t('load_error', { msg: initialError })}</span>
        ) : (
          <span className="inline-flex items-center gap-2">
            <Spinner />
            {t('loading')}
          </span>
        )}
      </div>
    );
  }

  // While the run panel covers the list, changing what the list shows brings the list back.
  const listCovered = plan.inspector === 'maximized';
  const shellProps: ShellProps = {
    view: activeView,
    onView: (v) => {
      if (listCovered && v === 'sessions') closeInspector();
      setView(v);
    },
    filters,
    onFilters: (patch) => {
      if (listCovered && ('host' in patch || 'project' in patch)) closeInspector();
      patchFilters(patch);
    },
    grouping,
    onOpenSearch: () => setPaletteOpen(true),
    live: { lastUpdated, failures, running: overview.active_runs.length },
    theme: host.theme,
    onToggleTheme: host.hostThemed ? null : () => host.setManualTheme(host.theme === 'dark' ? 'light' : 'dark'),
    configAvailable,
  };

  const inspector =
    selectedRun && plan.inspector !== 'none' ? (
      <RunInspector
        key={selectedRun.threadKey}
        run={selectedRun}
        threadRuns={threadRuns}
        source={source}
        host={host}
        onClose={closeInspector}
        variant={plan.inspector}
        onMaximize={plan.inspector === 'split' ? maximizeInspector : null}
        onSplit={plan.inspector === 'maximized' && plan.canSplit ? splitInspector : null}
        serverScript={overview.meta.script_path}
      />
    ) : null;

  let main;
  if (activeView === 'stats') {
    main = <StatsView runs={grouping.visibleRuns} filters={filters} onFilters={patchFilters} now={now} />;
  } else if (activeView === 'config') {
    main = <ConfigView source={source} runs={runs} now={now} />;
  } else {
    main = (
      <SessionsView
        grouping={grouping}
        filters={filters}
        onFilters={patchFilters}
        selectedRunId={selectedRunId}
        onSelect={selectRun}
        focusKey={focusKey}
        now={now}
        hasAnyRecords={runs.length > 0}
        loading={false}
      />
    );
  }

  // Children keep fixed slots so the run panel is not remounted when it switches between
  // split and maximized (its tab, scroll position and loaded trace survive).
  return (
    <div ref={rootRef} className="flex h-full min-h-0 w-full overflow-hidden bg-surface text-ink">
      {plan.sidebar !== 'none' && (
        <div className="relative flex shrink-0" style={{ width: plan.sidebarWidth }}>
          {plan.sidebar === 'rail' ? (
            <SidebarRail {...shellProps} onExpand={() => updateLayout({ sidebar_collapsed: false })} />
          ) : (
            <Sidebar {...shellProps} onCollapse={() => updateLayout({ sidebar_collapsed: true })} />
          )}
          <ResizeHandle
            side="right"
            value={plan.sidebarWidth}
            min={plan.sidebar === 'rail' ? RAIL_WIDTH : SIDEBAR.min}
            max={plan.sidebarMax}
            label={t('resize_sidebar')}
            onResize={(raw) => updateLayout(sidebarFromDrag(raw, plan.sidebarMax), false)}
            onCommit={commitLayout}
            onReset={() => updateLayout({ sidebar_collapsed: false, sidebar_width: SIDEBAR.default })}
          />
        </div>
      )}
      {/* Kept mounted while the run panel covers it so scroll and expansion survive "back". */}
      <div className={cx('flex min-h-0 min-w-0 flex-1 flex-col', !plan.listVisible && 'hidden')}>
        {plan.narrow && <TopBar {...shellProps} />}
        <div className="flex min-h-0 min-w-0 flex-1 flex-col">{main}</div>
      </div>
      {inspector && (
        <div
          className={cx('relative flex min-h-0 min-w-0', plan.inspector === 'split' ? 'shrink-0' : 'flex-1')}
          style={plan.inspector === 'split' ? { width: plan.inspectorWidth } : undefined}
        >
          {plan.inspector === 'split' && (
            <ResizeHandle
              side="left"
              value={plan.inspectorWidth}
              min={INSPECTOR.min}
              max={plan.inspectorMax}
              label={t('resize_inspector')}
              onResize={(raw) => updateLayout(inspectorFromDrag(raw, plan.inspectorMax), false)}
              onCommit={commitLayout}
              onReset={() => updateLayout({ inspector_width: Math.min(INSPECTOR.default, plan.inspectorMax) })}
            />
          )}
          {inspector}
        </div>
      )}
      {paletteOpen && (
        <CommandPalette
          runs={runs}
          initialQuery={filters.query}
          onClose={() => setPaletteOpen(false)}
          onPickRun={pickFromPalette}
          onApplyQuery={(query) => {
            patchFilters({ query });
            setView((v) => (v === 'config' ? 'sessions' : v));
          }}
          now={now}
        />
      )}
    </div>
  );
}
