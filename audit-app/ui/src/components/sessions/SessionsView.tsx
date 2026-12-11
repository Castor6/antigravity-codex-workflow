import { ChevronDown, ChevronRight, CornerDownRight, Eye, Inbox, Play } from 'lucide-react';
import { memo, useEffect, useMemo, useRef, useState } from 'react';
import { formatDuration, formatElapsed, formatRelative, formatTokens } from '../../lib/format';
import { HOST_ORDER, type ConversationGroup, type Filters, type GroupingResult, type ThreadGroup } from '../../lib/grouping';
import { useI18n } from '../../lib/i18n';
import type { Run } from '../../lib/model';
import { useNow } from '../../lib/polling';
import { CodexIcon, HostIcon } from '../common/icons';
import { Button, Chip, CodexRunIcon, cx, EmptyState, hostLabelKey, StatusIcon } from '../common/primitives';
import { FacetChips, RangeSelect, StatusSelect } from '../layout/controls';

const PAGE_SIZE = 30;

export function Elapsed({ from }: { from: number | null }) {
  const now = useNow(1_000, from !== null);
  if (from === null) return null;
  return <span className="tabular">{formatElapsed(from, now)}</span>;
}

function ModeIcon({ mode }: { mode: string }) {
  if (mode === 'resume') return <CornerDownRight className="size-3 shrink-0" aria-label="resume" />;
  if (mode === 'review') return <Eye className="size-3 shrink-0" aria-label="review" />;
  return <Play className="size-3 shrink-0" aria-label="exec" />;
}

export function RunRow({
  run,
  selected,
  onSelect,
}: {
  run: Run;
  selected: boolean;
  onSelect: (id: string) => void;
}) {
  const meta: string[] = [];
  if (run.model) meta.push(run.effort ? `${run.model} · ${run.effort}` : run.model);
  else if (run.effort) meta.push(run.effort);
  return (
    <button
      type="button"
      data-run-id={run.id}
      onClick={() => onSelect(run.id)}
      className={cx(
        'group flex w-full flex-col gap-0.5 rounded-md px-2 py-1.5 text-left transition-colors',
        selected ? 'bg-accent-soft' : 'hover:bg-surface-subtle/70',
      )}
    >
      <div className="flex w-full min-w-0 items-center gap-2">
        <CodexRunIcon status={run.status} />
        <span className="min-w-0 flex-1 truncate text-[12.5px] text-ink">{run.title}</span>
        <span className={cx('shrink-0 text-[11px]', run.active ? 'text-accent' : 'text-ink-subtle')}>
          {run.active ? <Elapsed from={run.startTs} /> : formatDuration(run.durationMs)}
        </span>
      </div>
      <div className="flex w-full min-w-0 items-center gap-1.5 pl-[22px] text-[11px] text-ink-subtle">
        <span className="inline-flex shrink-0 items-center gap-1">
          <ModeIcon mode={run.mode} />
          {run.mode}
        </span>
        {run.scene && <Chip tone={run.scene === 'review.l3' ? 'err' : 'neutral'}>{run.scene}</Chip>}
        {meta.length > 0 && <span className="min-w-0 truncate font-mono text-[10.5px]">{meta.join(' ')}</span>}
        <span className="flex-1" />
        {!run.active && run.tokenDelta > 0 && <span className="tabular shrink-0">{formatTokens(run.tokenDelta)}</span>}
      </div>
    </button>
  );
}

/** A Codex thread (exec + its resumes). Its status shows on the header only while collapsed. */
function ThreadBlock({
  thread,
  selectedRunId,
  onSelect,
  defaultOpen,
}: {
  thread: ThreadGroup;
  selectedRunId: string | null;
  onSelect: (id: string) => void;
  defaultOpen: boolean;
}) {
  const { t } = useI18n();
  const containsSelected = thread.runs.some((r) => r.id === selectedRunId);
  const [open, setOpen] = useState(defaultOpen || containsSelected);
  useEffect(() => {
    if (containsSelected || thread.running) setOpen(true);
  }, [containsSelected, thread.running]);

  if (thread.runs.length === 1) {
    return <RunRow run={thread.runs[0]} selected={thread.runs[0].id === selectedRunId} onSelect={onSelect} />;
  }
  return (
    <div className="flex flex-col">
      <button
        type="button"
        onClick={() => setOpen((v) => !v)}
        aria-expanded={open}
        title={t('codex_thread')}
        className="flex w-full min-w-0 items-center gap-2 rounded-md px-2 py-1.5 text-left hover:bg-surface-subtle/70"
      >
        {open ? <CodexRunIcon status="ok" /> : <CodexRunIcon status={thread.status} />}
        <span className="min-w-0 flex-1 truncate text-[12.5px] text-ink">{thread.title}</span>
        <span className="flex shrink-0 items-center gap-0.5 overflow-hidden text-[10.5px] text-ink-subtle">
          {thread.chain.slice(-3).map((step, i) => (
            <span key={`${step}-${i}`} className="inline-flex items-center gap-0.5">
              {i > 0 && <span aria-hidden>›</span>}
              <span>{step}</span>
            </span>
          ))}
        </span>
        {open ? <ChevronDown className="size-3 shrink-0 text-ink-subtle" /> : <ChevronRight className="size-3 shrink-0 text-ink-subtle" />}
      </button>
      {open && (
        <div className="ml-[15px] flex flex-col border-l border-line pl-1">
          {thread.runs.map((run) => (
            <RunRow key={run.id} run={run} selected={run.id === selectedRunId} onSelect={onSelect} />
          ))}
        </div>
      )}
    </div>
  );
}

/**
 * One agent conversation (Antigravity / Claude Code), marked with the host's icon. The Codex
 * runs it dispatched sit in a tinted body below, each marked with the Codex icon. Status icons
 * appear on the runs; the header repeats them only while the card is collapsed.
 */
function ConversationCard({
  group,
  expanded,
  onToggle,
  selectedRunId,
  onSelect,
  showProject,
  now,
}: {
  group: ConversationGroup;
  expanded: boolean;
  onToggle: () => void;
  selectedRunId: string | null;
  onSelect: (id: string) => void;
  showProject: boolean;
  now: number;
}) {
  const { t, lang } = useI18n();
  const flatRuns = group.threads.length === 1 ? group.threads[0].runs : null;
  const latestRunning = group.running ? group.threads.flatMap((th) => th.runs).find((r) => r.active) : undefined;
  // Rows show their own elapsed timers; the header only needs one while they are hidden.
  const liveRun = expanded ? undefined : latestRunning;
  return (
    <section className="rounded-lg border border-line-subtle bg-surface">
      <button
        type="button"
        onClick={onToggle}
        aria-expanded={expanded}
        className={cx(
          'flex w-full min-w-0 flex-col gap-1 px-3 py-2 text-left hover:bg-surface-muted/60',
          expanded ? 'rounded-t-lg' : 'rounded-lg',
        )}
      >
        <div className="flex w-full min-w-0 items-center gap-2">
          {group.kind === 'conversation' ? (
            <HostIcon host={group.host} title={t(hostLabelKey(group.host))} className="size-4 shrink-0 text-ink-muted" />
          ) : (
            <CodexIcon title={t('codex_thread')} className="size-4 shrink-0 text-ink-muted" />
          )}
          <span className="min-w-0 flex-1 truncate text-[13px] font-medium text-ink">{group.title}</span>
          {!expanded && <StatusIcon status={group.status} />}
          <span className={cx('shrink-0 text-[11px]', liveRun ? 'text-accent' : 'text-ink-subtle')}>
            {liveRun ? <Elapsed from={liveRun.startTs} /> : formatRelative(group.lastTs, now, lang)}
          </span>
          {expanded ? <ChevronDown className="size-3.5 shrink-0 text-ink-subtle" /> : <ChevronRight className="size-3.5 shrink-0 text-ink-subtle" />}
        </div>
        <div className="flex w-full min-w-0 flex-wrap items-center gap-1.5 pl-6 text-[11px] text-ink-subtle">
          {group.viaAntigravity && <Chip tone="accent">{t('via_antigravity')}</Chip>}
          {showProject && group.projectNames.slice(0, 2).map((name) => <Chip key={name}>{name}</Chip>)}
          {showProject && group.projectNames.length > 2 && <Chip>+{group.projectNames.length - 2}</Chip>}
          {group.kind === 'conversation' && group.threads.length > 1 && <span>{t('threads_n', { n: group.threads.length })}</span>}
          <span>{t('runs_n', { n: group.runCount })}</span>
          {group.tokens > 0 && <span className="tabular">{t('tokens_n', { n: formatTokens(group.tokens) })}</span>}
        </div>
      </button>
      {expanded && (
        <div className="flex flex-col gap-px rounded-b-lg border-t border-line-subtle bg-surface-muted/60 px-1.5 py-1.5">
          {flatRuns
            ? flatRuns.map((run) => <RunRow key={run.id} run={run} selected={run.id === selectedRunId} onSelect={onSelect} />)
            : group.threads.map((th, i) => (
                <ThreadBlock key={th.key} thread={th} selectedRunId={selectedRunId} onSelect={onSelect} defaultOpen={i === 0 || th.running} />
              ))}
        </div>
      )}
    </section>
  );
}

/** Memoized so resizing panels does not re-render the whole list. */
export const SessionsView = memo(function SessionsView({
  grouping,
  filters,
  onFilters,
  selectedRunId,
  onSelect,
  focusKey,
  now,
  hasAnyRecords,
  loading,
}: {
  grouping: GroupingResult;
  filters: Filters;
  onFilters: (patch: Partial<Filters>) => void;
  selectedRunId: string | null;
  onSelect: (id: string) => void;
  /** Conversation key to expand + scroll to (e.g. from open_audit_viewer conversation_id). */
  focusKey: string | null;
  now: number;
  hasAnyRecords: boolean;
  loading: boolean;
}) {
  const { t } = useI18n();
  const [page, setPage] = useState(1);
  const [overrides, setOverrides] = useState<Record<string, boolean>>({});
  const groups = grouping.groups;

  useEffect(() => {
    setPage(1);
  }, [filters.host, filters.project, filters.query, filters.rangeDays, filters.status, filters.scene, filters.model]);

  const visible = groups.slice(0, page * PAGE_SIZE);
  const selectedGroupKey = useMemo(() => {
    if (!selectedRunId) return null;
    return groups.find((g) => g.threads.some((th) => th.runs.some((r) => r.id === selectedRunId)))?.key ?? null;
  }, [groups, selectedRunId]);

  // React only to new focus requests (and to the first data load), not to every poll.
  const groupsRef = useRef(groups);
  groupsRef.current = groups;
  const groupsReady = groups.length > 0;
  useEffect(() => {
    if (!focusKey || !groupsReady) return;
    const idx = groupsRef.current.findIndex((g) => g.key === focusKey);
    if (idx < 0) return;
    setOverrides((prev) => ({ ...prev, [focusKey]: true }));
    setPage((p) => (idx >= p * PAGE_SIZE ? Math.ceil((idx + 1) / PAGE_SIZE) : p));
    requestAnimationFrame(() => {
      document.getElementById(`group-${focusKey}`)?.scrollIntoView({ block: 'start', behavior: 'smooth' });
    });
  }, [focusKey, groupsReady]);

  // Cards start collapsed unless something in them is running or selected.
  const isExpanded = (g: ConversationGroup) => {
    if (g.key in overrides) return overrides[g.key];
    return g.running || g.key === selectedGroupKey;
  };

  const header = (
    <div className="flex flex-wrap items-center gap-2">
      <RangeSelect value={filters.rangeDays} onChange={(rangeDays) => onFilters({ rangeDays })} />
      <StatusSelect value={filters.status} onChange={(status) => onFilters({ status })} />
      <FacetChips filters={filters} onChange={onFilters} />
      {filters.query && (
        <span className="truncate text-[11px] text-ink-subtle">
          “{filters.query}”
          <button type="button" className="ml-1 text-accent" onClick={() => onFilters({ query: '' })}>
            ×
          </button>
        </span>
      )}
    </div>
  );

  let body;
  if (loading) {
    body = <EmptyState title={t('loading')} />;
  } else if (!hasAnyRecords) {
    body = <EmptyState icon={<Inbox className="size-6" />} title={t('empty_ledger')} />;
  } else if (groups.length === 0) {
    // When this host has nothing in scope, offer the busiest other host instead.
    const counts = grouping.hostCounts;
    const alternative = counts[filters.host] === 0
      ? HOST_ORDER.filter((h) => h !== filters.host && counts[h] > 0).sort((a, b) => counts[b] - counts[a])[0]
      : undefined;
    body = alternative ? (
      <EmptyState icon={<Inbox className="size-6" />} title={t('empty_host', { host: t(hostLabelKey(filters.host)) })}>
        <Button onClick={() => onFilters({ host: alternative })}>
          <HostIcon host={alternative} className="size-3.5" />
          {t('empty_host_action', { host: t(hostLabelKey(alternative)), n: counts[alternative] })}
        </Button>
      </EmptyState>
    ) : (
      <EmptyState icon={<Inbox className="size-6" />} title={t('empty_filtered')} />
    );
  } else {
    body = (
      <>
        {visible.map((g) => (
          <div key={g.key} id={`group-${g.key}`}>
            <ConversationCard
              group={g}
              expanded={isExpanded(g)}
              onToggle={() => setOverrides((prev) => ({ ...prev, [g.key]: !isExpanded(g) }))}
              selectedRunId={selectedRunId}
              onSelect={onSelect}
              showProject={filters.project === null}
              now={now}
            />
          </div>
        ))}
        {groups.length > visible.length && (
          <div className="flex justify-center py-2">
            <Button onClick={() => setPage((p) => p + 1)}>{t('load_more', { n: groups.length - visible.length })}</Button>
          </div>
        )}
      </>
    );
  }

  return (
    <div className="flex min-h-0 flex-1 flex-col">
      <div className="shrink-0 px-3 pt-2.5 pb-2">{header}</div>
      <div className="flex min-h-0 flex-1 flex-col gap-2 overflow-y-auto px-3 pb-4">{body}</div>
    </div>
  );
});
