import { FolderGit2, X } from 'lucide-react';
import { HOST_ORDER, type Filters, type HostFilter, type ProjectSummary, type StatusFilter } from '../../lib/grouping';
import { useI18n } from '../../lib/i18n';
import { formatRelative } from '../../lib/format';
import { useNow } from '../../lib/polling';
import { HostIcon } from '../common/icons';
import { cx, hostLabelKey, RunningIcon, Segmented, Select } from '../common/primitives';

export function HostSwitcher({
  value,
  counts,
  onChange,
  compact,
}: {
  value: HostFilter;
  counts: Record<HostFilter, number>;
  onChange: (v: HostFilter) => void;
  compact?: boolean;
}) {
  const { t } = useI18n();
  return (
    <Segmented
      value={value}
      onChange={onChange}
      size={compact ? 'sm' : 'md'}
      options={HOST_ORDER.map((h) => ({
        value: h,
        // Agent hosts are shown by their mark; the catch-all "other" keeps a text label.
        label: h === 'other' ? t('host_other') : <HostIcon host={h} className="size-3.5" />,
        title: t(hostLabelKey(h)),
        count: counts[h],
      }))}
    />
  );
}

const RANGE_OPTIONS: { value: string; days: number | null; key: 'range_1d' | 'range_7d' | 'range_30d' | 'range_all' }[] = [
  { value: '1', days: 1, key: 'range_1d' },
  { value: '7', days: 7, key: 'range_7d' },
  { value: '30', days: 30, key: 'range_30d' },
  { value: 'all', days: null, key: 'range_all' },
];

export function RangeSelect({ value, onChange }: { value: number | null; onChange: (days: number | null) => void }) {
  const { t } = useI18n();
  const current = value === null ? 'all' : String(value);
  const options = RANGE_OPTIONS.map((o) => ({ value: o.value, label: t(o.key) }));
  if (!options.some((o) => o.value === current)) options.push({ value: current, label: `${current}d` });
  return (
    <Select
      ariaLabel="range"
      value={current}
      onChange={(v) => onChange(v === 'all' ? null : Number(v))}
      options={options}
    />
  );
}

const STATUS_OPTIONS: {
  value: StatusFilter;
  key: 'status_all' | 'status_ok' | 'status_failed' | 'status_interrupted' | 'status_running';
}[] = [
  { value: 'all', key: 'status_all' },
  { value: 'ok', key: 'status_ok' },
  { value: 'failed', key: 'status_failed' },
  { value: 'interrupted', key: 'status_interrupted' },
  { value: 'running', key: 'status_running' },
];

export function StatusSelect({ value, onChange }: { value: StatusFilter; onChange: (status: StatusFilter) => void }) {
  const { t } = useI18n();
  return (
    <Select
      ariaLabel={t('filter_status')}
      value={value}
      onChange={(v) => onChange(v as StatusFilter)}
      options={STATUS_OPTIONS.map((o) => ({ value: o.value, label: t(o.key) }))}
    />
  );
}

/** Project filter list. No selection means every project; clicking the selected project clears it. */
export function ProjectList({
  projects,
  value,
  onChange,
}: {
  projects: ProjectSummary[];
  value: string | null;
  onChange: (key: string | null) => void;
}) {
  const { t, lang } = useI18n();
  const now = useNow(30_000);
  return (
    <div className="flex flex-col gap-px">
      {projects.map((p) => {
        const selected = value === p.key;
        return (
          <button
            key={p.key}
            type="button"
            aria-pressed={selected}
            onClick={() => onChange(selected ? null : p.key)}
            title={p.key || undefined}
            className={cx(
              'group flex w-full items-center gap-2 rounded-md px-2 py-1 text-left text-[12.5px] transition-colors',
              selected ? 'bg-surface-subtle text-ink' : 'text-ink-muted hover:bg-surface-subtle/60 hover:text-ink',
            )}
          >
            <FolderGit2 className="size-3.5 shrink-0" />
            <span className="min-w-0 flex-1 truncate">{p.name || t('no_project')}</span>
            {p.running && <RunningIcon className="size-3" />}
            <span className="tabular shrink-0 text-[11px] text-ink-subtle" title={p.lastTs ? formatRelative(p.lastTs, now, lang) : undefined}>
              {p.runCount}
            </span>
          </button>
        );
      })}
    </div>
  );
}

export function ProjectSelect({
  projects,
  value,
  onChange,
  className,
}: {
  projects: ProjectSummary[];
  value: string | null;
  onChange: (key: string | null) => void;
  className?: string;
}) {
  const { t } = useI18n();
  const ALL = '\u0000all';
  const options = [
    { value: ALL, label: t('project_any') },
    ...projects.map((p) => ({ value: p.key, label: `${p.name || t('no_project')} (${p.runCount})` })),
  ];
  if (value !== null && !projects.some((p) => p.key === value)) {
    options.push({ value, label: value.split('/').pop() || value });
  }
  return (
    <Select
      ariaLabel={t('projects')}
      className={className}
      value={value === null ? ALL : value}
      onChange={(v) => onChange(v === ALL ? null : v)}
      options={options}
    />
  );
}

export function FacetChips({ filters, onChange }: { filters: Filters; onChange: (patch: Partial<Filters>) => void }) {
  const { t } = useI18n();
  if (filters.scene === null && filters.model === null) return null;
  const chip = (label: string, onClear: () => void) => (
    <span className="inline-flex items-center gap-1 rounded bg-accent-soft py-px pr-0.5 pl-1.5 text-[11px] text-accent">
      {label}
      <button type="button" aria-label={t('close')} onClick={onClear} className="rounded p-px hover:bg-accent/15">
        <X className="size-3" />
      </button>
    </span>
  );
  return (
    <div className="flex flex-wrap items-center gap-1">
      {filters.scene !== null && chip(`${t('meta_scene')}: ${filters.scene || t('stats_none')}`, () => onChange({ scene: null }))}
      {filters.model !== null && chip(`${t('meta_model')}: ${filters.model || t('stats_none')}`, () => onChange({ model: null }))}
    </div>
  );
}

/** "Updated 5s ago" tooltip text for the live data. */
export function useUpdatedTitle(lastUpdated: number | null): string {
  const { t, lang } = useI18n();
  const now = useNow(5_000);
  return lastUpdated ? t('updated_ago', { t: formatRelative(lastUpdated, now, lang) }) : t('loading');
}

/**
 * The one global "something is running" signal (lists only mark the rows themselves),
 * or a reconnecting warning. Renders nothing while idle and connected.
 * `compact` shows only the glyph, for the collapsed sidebar rail.
 */
export function LiveIndicator({
  lastUpdated,
  failures,
  running,
  compact,
}: {
  lastUpdated: number | null;
  failures: number;
  running: number;
  compact?: boolean;
}) {
  const { t } = useI18n();
  const updated = useUpdatedTitle(lastUpdated);
  const reconnecting = failures >= 3;
  if (reconnecting) {
    const label = t('reconnecting');
    return (
      <span title={compact ? `${label} · ${updated}` : updated} className="inline-flex items-center gap-1.5 text-[11px] text-warn">
        <span className="size-1.5 rounded-full bg-warn" />
        {!compact && label}
      </span>
    );
  }
  if (running > 0) {
    const label = t('running_now', { n: running });
    return (
      <span title={compact ? `${label} · ${updated}` : updated} className="inline-flex items-center gap-1 text-[11px] text-accent">
        <RunningIcon className="size-3" />
        {!compact && label}
      </span>
    );
  }
  return null;
}
