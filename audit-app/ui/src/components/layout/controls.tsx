import { FolderGit2, Layers, X } from 'lucide-react';
import type { Filters, HostFilter, ProjectSummary, StatusFilter } from '../../lib/grouping';
import { useI18n } from '../../lib/i18n';
import { formatRelative } from '../../lib/format';
import { useNow } from '../../lib/polling';
import { cx, hostLabelKey, Segmented, Select } from '../common/primitives';

const HOST_ORDER: HostFilter[] = ['antigravity', 'claude-code', 'other', 'all'];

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
        label: t(hostLabelKey(h, compact)),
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

export function ProjectList({
  projects,
  value,
  onChange,
  total,
}: {
  projects: ProjectSummary[];
  value: string | null;
  onChange: (key: string | null) => void;
  total: number;
}) {
  const { t, lang } = useI18n();
  const now = useNow(30_000);
  const item = (key: string | null, name: string, count: number, running: boolean, lastTs: number | null) => {
    const selected = value === key;
    return (
      <button
        key={key ?? '__all'}
        type="button"
        onClick={() => onChange(key)}
        title={key ?? undefined}
        className={cx(
          'group flex w-full items-center gap-2 rounded-md px-2 py-1 text-left text-[12.5px] transition-colors',
          selected ? 'bg-surface-subtle text-ink' : 'text-ink-muted hover:bg-surface-subtle/60 hover:text-ink',
        )}
      >
        {key === null ? <Layers className="size-3.5 shrink-0" /> : <FolderGit2 className="size-3.5 shrink-0" />}
        <span className="min-w-0 flex-1 truncate">{name}</span>
        {running && <span className="size-1.5 shrink-0 rounded-full bg-accent cw-pulse" />}
        <span className="tabular shrink-0 text-[11px] text-ink-subtle" title={lastTs ? formatRelative(lastTs, now, lang) : undefined}>
          {count}
        </span>
      </button>
    );
  };
  return (
    <div className="flex flex-col gap-px">
      {item(null, t('all_projects'), total, projects.some((p) => p.running), null)}
      {projects.map((p) => item(p.key, p.name || t('no_project'), p.runCount, p.running, p.lastTs))}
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
    { value: ALL, label: t('all_projects') },
    ...projects.map((p) => ({ value: p.key, label: `${p.running ? '● ' : ''}${p.name || t('no_project')} (${p.runCount})` })),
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

export function LiveIndicator({
  lastUpdated,
  failures,
  running,
}: {
  lastUpdated: number | null;
  failures: number;
  running: number;
}) {
  const { t, lang } = useI18n();
  const now = useNow(5_000);
  const reconnecting = failures >= 3;
  const title = lastUpdated ? t('updated_ago', { t: formatRelative(lastUpdated, now, lang) }) : t('loading');
  return (
    <span title={title} className="inline-flex items-center gap-1.5 text-[11px] text-ink-subtle">
      <span
        className={cx(
          'size-1.5 rounded-full',
          reconnecting ? 'bg-warn' : running > 0 ? 'bg-accent cw-pulse' : 'bg-ok',
        )}
      />
      {reconnecting ? t('reconnecting') : running > 0 ? t('running_now', { n: running }) : t('live')}
    </span>
  );
}
