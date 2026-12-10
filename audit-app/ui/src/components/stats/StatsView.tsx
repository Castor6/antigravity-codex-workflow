import { BarChart3, Table2 } from 'lucide-react';
import { useMemo, useRef, useState } from 'react';
import { formatDate, formatDuration, formatInt, formatPercent, formatTokens } from '../../lib/format';
import type { Filters } from '../../lib/grouping';
import { useI18n } from '../../lib/i18n';
import type { Run } from '../../lib/model';
import { useElementWidth } from '../../lib/useElementWidth';
import { cx, Segmented } from '../common/primitives';
import { FacetChips, RangeSelect, StatusSelect } from '../layout/controls';

interface Bucket {
  start: number;
  runs: number;
  ok: number;
  failed: number;
  interrupted: number;
  running: number;
  tokens: number;
}

const DAY = 86_400_000;

function startOfDay(ts: number): number {
  const d = new Date(ts);
  d.setHours(0, 0, 0, 0);
  return d.getTime();
}

function buildBuckets(runs: Run[], rangeDays: number | null, now: number): { buckets: Bucket[]; weekly: boolean } {
  const stamps = runs.map((r) => r.startTs).filter((t): t is number => t !== null);
  if (stamps.length === 0) return { buckets: [], weekly: false };
  const end = startOfDay(now);
  const first = rangeDays ? end - (rangeDays - 1) * DAY : startOfDay(Math.min(...stamps));
  const spanDays = Math.max(1, Math.round((end - first) / DAY) + 1);
  const weekly = spanDays > 120;
  const step = weekly ? 7 * DAY : DAY;
  const count = Math.max(1, Math.ceil(spanDays / (weekly ? 7 : 1)));
  const origin = end - (count - 1) * step;
  const buckets: Bucket[] = Array.from({ length: count }, (_, i) => ({
    start: origin + i * step,
    runs: 0,
    ok: 0,
    failed: 0,
    interrupted: 0,
    running: 0,
    tokens: 0,
  }));
  for (const run of runs) {
    if (run.startTs === null) continue;
    const idx = Math.floor((startOfDay(run.startTs) - origin) / step);
    const b = buckets[Math.min(Math.max(idx, 0), buckets.length - 1)];
    b.runs += 1;
    b.tokens += run.tokenDelta;
    if (run.status === 'ok') b.ok += 1;
    else if (run.status === 'failed') b.failed += 1;
    else if (run.status === 'interrupted') b.interrupted += 1;
    else if (run.status === 'running') b.running += 1;
  }
  return { buckets, weekly };
}

function niceMax(v: number): number {
  if (v <= 0) return 1;
  const pow = 10 ** Math.floor(Math.log10(v));
  for (const m of [1, 2, 2.5, 5, 10]) if (m * pow >= v) return m * pow;
  return 10 * pow;
}

function axisLabel(v: number, metric: 'runs' | 'tokens'): string {
  if (metric === 'tokens' || v >= 10_000) return formatTokens(v);
  return formatInt(v);
}

function ActivityChart({ buckets, weekly, metric }: { buckets: Bucket[]; weekly: boolean; metric: 'runs' | 'tokens' }) {
  const { t } = useI18n();
  const wrapRef = useRef<HTMLDivElement | null>(null);
  const width = useElementWidth(wrapRef, 600);
  const [hover, setHover] = useState<number | null>(null);
  const height = 168;
  const pad = { top: 8, right: 4, bottom: 20, left: 40 };
  const plotW = Math.max(40, width - pad.left - pad.right);
  const plotH = height - pad.top - pad.bottom;
  const values = buckets.map((b) => (metric === 'runs' ? b.runs : b.tokens));
  const max = niceMax(Math.max(0, ...values));
  const slot = plotW / Math.max(1, buckets.length);
  const barW = Math.max(1, Math.min(24, slot - 2));
  const ticks = [0, max / 2, max];
  const labelEvery = Math.max(1, Math.ceil(buckets.length / Math.max(2, Math.floor(plotW / 56))));
  const hovered = hover !== null ? buckets[hover] : null;

  return (
    <div ref={wrapRef} className="relative w-full">
      <svg width={width} height={height} role="img" aria-label={t('stats_activity')} className="block overflow-visible">
        {ticks.map((tk) => {
          const y = pad.top + plotH - (tk / max) * plotH;
          return (
            <g key={tk}>
              <line x1={pad.left} x2={pad.left + plotW} y1={y} y2={y} stroke="var(--cw-border-secondary)" strokeWidth={1} />
              <text x={pad.left - 6} y={y} dy="0.32em" textAnchor="end" fontSize={10} fill="var(--cw-text-tertiary)" className="tabular">
                {axisLabel(tk, metric)}
              </text>
            </g>
          );
        })}
        {buckets.map((b, i) => {
          const v = values[i];
          const h = v > 0 ? Math.max(2, (v / max) * plotH) : 0;
          const x = pad.left + i * slot + (slot - barW) / 2;
          const y = pad.top + plotH - h;
          const r = Math.min(4, barW / 2, h);
          // 4px rounded data-end, square at the baseline.
          const path =
            h > 0
              ? `M${x},${pad.top + plotH}V${y + r}Q${x},${y} ${x + r},${y}H${x + barW - r}Q${x + barW},${y} ${x + barW},${y + r}V${pad.top + plotH}Z`
              : '';
          return (
            <g key={b.start}>
              {path && <path d={path} fill="var(--cw-accent)" opacity={hover === null || hover === i ? 1 : 0.55} />}
              {i % labelEvery === 0 && (
                <text x={pad.left + i * slot + slot / 2} y={height - 4} textAnchor="middle" fontSize={10} fill="var(--cw-text-tertiary)">
                  {formatDate(b.start)}
                </text>
              )}
              <rect
                x={pad.left + i * slot}
                y={pad.top}
                width={slot}
                height={plotH}
                fill="transparent"
                tabIndex={0}
                aria-label={`${formatDate(b.start)}: ${axisLabel(v, metric)}`}
                onPointerEnter={() => setHover(i)}
                onPointerLeave={() => setHover((cur) => (cur === i ? null : cur))}
                onFocus={() => setHover(i)}
                onBlur={() => setHover((cur) => (cur === i ? null : cur))}
              />
            </g>
          );
        })}
        <line x1={pad.left} x2={pad.left + plotW} y1={pad.top + plotH} y2={pad.top + plotH} stroke="var(--cw-border-primary)" strokeWidth={1} />
      </svg>
      {hovered && hover !== null && (
        <div
          className="pointer-events-none absolute top-0 z-10 min-w-[132px] rounded-md border border-line bg-surface px-2 py-1.5 text-[11px] shadow-md"
          style={{
            left: Math.min(Math.max(0, pad.left + hover * slot + slot / 2 - 66), Math.max(0, width - 140)),
          }}
        >
          <div className="mb-0.5 text-ink-subtle">
            {formatDate(hovered.start)}
            {weekly ? ' +7d' : ''}
          </div>
          <div className="flex justify-between gap-3">
            <span className="text-ink-muted">{t('stats_by_runs')}</span>
            <b className="tabular text-ink">{formatInt(hovered.runs)}</b>
          </div>
          <div className="flex justify-between gap-3">
            <span className="text-ink-muted">{t('status_ok')}</span>
            <span className="tabular text-ink">{hovered.ok}</span>
          </div>
          {hovered.failed > 0 && (
            <div className="flex justify-between gap-3">
              <span className="text-ink-muted">{t('status_failed')}</span>
              <span className="tabular text-ink">{hovered.failed}</span>
            </div>
          )}
          {hovered.interrupted > 0 && (
            <div className="flex justify-between gap-3">
              <span className="text-ink-muted">{t('status_interrupted')}</span>
              <span className="tabular text-ink">{hovered.interrupted}</span>
            </div>
          )}
          {hovered.running > 0 && (
            <div className="flex justify-between gap-3">
              <span className="text-ink-muted">{t('status_running')}</span>
              <span className="tabular text-ink">{hovered.running}</span>
            </div>
          )}
          <div className="flex justify-between gap-3">
            <span className="text-ink-muted">{t('stats_by_tokens')}</span>
            <b className="tabular text-ink">{formatTokens(hovered.tokens)}</b>
          </div>
        </div>
      )}
    </div>
  );
}

function ActivityTable({ buckets }: { buckets: Bucket[] }) {
  const { t } = useI18n();
  const rows = buckets.filter((b) => b.runs > 0).reverse();
  return (
    <div className="max-h-64 overflow-y-auto">
      <table className="w-full text-[11.5px]">
        <thead className="sticky top-0 bg-surface text-ink-subtle">
          <tr className="text-left">
            <th className="py-1 font-medium">{t('meta_started')}</th>
            <th className="py-1 text-right font-medium">{t('stats_by_runs')}</th>
            <th className="py-1 text-right font-medium">{t('status_ok')}</th>
            <th className="py-1 text-right font-medium">{t('status_failed')}</th>
            <th className="py-1 text-right font-medium">{t('status_interrupted')}</th>
            <th className="py-1 text-right font-medium">{t('stats_by_tokens')}</th>
          </tr>
        </thead>
        <tbody className="tabular text-ink">
          {rows.map((b) => (
            <tr key={b.start} className="border-t border-line-subtle">
              <td className="py-1">{formatDate(b.start)}</td>
              <td className="py-1 text-right">{b.runs}</td>
              <td className="py-1 text-right">{b.ok}</td>
              <td className="py-1 text-right">{b.failed}</td>
              <td className="py-1 text-right">{b.interrupted}</td>
              <td className="py-1 text-right">{formatTokens(b.tokens)}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

interface BreakdownRow {
  key: string;
  label: string;
  runs: number;
  tokens: number;
}

function breakdown(runs: Run[], keyOf: (r: Run) => string, labelOf: (k: string) => string): BreakdownRow[] {
  const map = new Map<string, BreakdownRow>();
  for (const run of runs) {
    const key = keyOf(run);
    const row = map.get(key);
    if (row) {
      row.runs += 1;
      row.tokens += run.tokenDelta;
    } else {
      map.set(key, { key, label: labelOf(key), runs: 1, tokens: run.tokenDelta });
    }
  }
  return [...map.values()].sort((a, b) => b.runs - a.runs || b.tokens - a.tokens).slice(0, 12);
}

function BreakdownCard({
  title,
  rows,
  activeKey,
  onPick,
}: {
  title: string;
  rows: BreakdownRow[];
  activeKey: string | null;
  onPick: (key: string) => void;
}) {
  const { t } = useI18n();
  const max = Math.max(1, ...rows.map((r) => r.runs));
  return (
    <section className="flex min-w-0 flex-col gap-1.5 rounded-lg border border-line-subtle p-3">
      <h3 className="text-[12px] font-medium text-ink">{title}</h3>
      {rows.length === 0 && <div className="text-[12px] text-ink-subtle">—</div>}
      {rows.map((row) => (
        <button
          key={row.key}
          type="button"
          title={`${t('stats_click_filter')} · ${formatTokens(row.tokens)} tokens`}
          onClick={() => onPick(row.key)}
          className={cx(
            'flex min-w-0 flex-col gap-0.5 rounded px-1 py-0.5 text-left hover:bg-surface-muted',
            activeKey === row.key && 'bg-accent-soft',
          )}
        >
          <div className="flex min-w-0 items-center gap-2 text-[11.5px]">
            <span className="min-w-0 flex-1 truncate text-ink-muted">{row.label}</span>
            <span className="tabular shrink-0 text-ink">{row.runs}</span>
          </div>
          <div className="h-1.5 w-full rounded-full bg-surface-subtle">
            <div className="h-1.5 rounded-full bg-accent" style={{ width: `${(row.runs / max) * 100}%` }} />
          </div>
        </button>
      ))}
    </section>
  );
}

function Kpi({ label, value, sub }: { label: string; value: string; sub?: string }) {
  return (
    <div className="flex min-w-0 flex-col gap-0.5 rounded-lg border border-line-subtle px-3 py-2.5">
      <span className="truncate text-[11.5px] text-ink-muted">{label}</span>
      <span className="text-[20px] leading-tight font-semibold text-ink">{value}</span>
      {sub && <span className="truncate text-[11px] text-ink-subtle">{sub}</span>}
    </div>
  );
}

export function StatsView({
  runs,
  filters,
  onFilters,
  now,
}: {
  runs: Run[];
  filters: Filters;
  onFilters: (patch: Partial<Filters>) => void;
  now: number;
}) {
  const { t } = useI18n();
  const [metric, setMetric] = useState<'runs' | 'tokens'>('runs');
  const [asTable, setAsTable] = useState(false);
  const done = runs.filter((r) => !r.active);
  const ok = done.filter((r) => r.status === 'ok').length;
  const tokens = runs.reduce((n, r) => n + r.tokenDelta, 0);
  const duration = done.reduce((n, r) => n + (r.durationMs ?? 0), 0);
  const sessions = new Set(runs.map((r) => r.sid).filter(Boolean));
  const resumed = runs.filter((r) => r.mode === 'resume').length;
  const l3 = runs.filter((r) => r.scene === 'review.l3').length;
  const { buckets, weekly } = useMemo(() => buildBuckets(runs, filters.rangeDays, now), [filters.rangeDays, now, runs]);

  const byScene = useMemo(() => breakdown(runs, (r) => r.scene, (k) => k || t('stats_none')), [runs, t]);
  const byModel = useMemo(() => breakdown(runs, (r) => r.model, (k) => k || t('stats_none')), [runs, t]);
  const byProject = useMemo(
    () => breakdown(runs, (r) => r.projectKey, (k) => (k ? k.split('/').pop() || k : t('no_project'))),
    [runs, t],
  );

  return (
    <div className="flex min-h-0 flex-1 flex-col overflow-y-auto">
      <div className="flex flex-wrap items-center gap-2 px-3 pt-2.5 pb-2">
        <RangeSelect value={filters.rangeDays} onChange={(rangeDays) => onFilters({ rangeDays })} />
        <StatusSelect value={filters.status} onChange={(status) => onFilters({ status })} />
        <FacetChips filters={filters} onChange={onFilters} />
      </div>
      <div className="flex flex-col gap-3 px-3 pb-4">
        <div className="grid grid-cols-[repeat(auto-fit,minmax(136px,1fr))] gap-2">
          <Kpi label={t('stats_runs')} value={formatInt(runs.length)} />
          <Kpi label={t('stats_success')} value={done.length ? formatPercent(ok / done.length) : '—'} sub={`${ok} / ${done.length}`} />
          <Kpi label={t('stats_tokens')} value={formatTokens(tokens)} />
          <Kpi label={t('stats_duration')} value={formatDuration(duration)} />
          <Kpi label={t('stats_sessions')} value={formatInt(sessions.size)} sub={t('stats_resumed', { n: resumed })} />
          <Kpi label={t('stats_l3')} value={formatInt(l3)} />
        </div>
        <section className="flex flex-col gap-2 rounded-lg border border-line-subtle p-3">
          <div className="flex flex-wrap items-center gap-2">
            <h3 className="text-[12px] font-medium text-ink">{t('stats_activity')}</h3>
            <div className="flex-1" />
            <Segmented
              size="sm"
              value={metric}
              onChange={setMetric}
              options={[
                { value: 'runs', label: t('stats_by_runs') },
                { value: 'tokens', label: t('stats_by_tokens') },
              ]}
            />
            <Segmented
              size="sm"
              value={asTable ? 'table' : 'chart'}
              onChange={(v) => setAsTable(v === 'table')}
              options={[
                { value: 'chart', label: <BarChart3 className="size-3" aria-label="chart" /> },
                { value: 'table', label: <Table2 className="size-3" aria-label="table" /> },
              ]}
            />
          </div>
          {buckets.length === 0 ? (
            <div className="py-6 text-center text-[12px] text-ink-subtle">—</div>
          ) : asTable ? (
            <ActivityTable buckets={buckets} />
          ) : (
            <ActivityChart buckets={buckets} weekly={weekly} metric={metric} />
          )}
        </section>
        <div className="grid grid-cols-[repeat(auto-fit,minmax(220px,1fr))] gap-2">
          <BreakdownCard
            title={t('stats_by_scene')}
            rows={byScene}
            activeKey={filters.scene}
            onPick={(k) => onFilters({ scene: filters.scene === k ? null : k })}
          />
          <BreakdownCard
            title={t('stats_by_model')}
            rows={byModel}
            activeKey={filters.model}
            onPick={(k) => onFilters({ model: filters.model === k ? null : k })}
          />
          <BreakdownCard
            title={t('stats_by_project')}
            rows={byProject}
            activeKey={filters.project}
            onPick={(k) => onFilters({ project: filters.project === k ? null : k })}
          />
        </div>
      </div>
    </div>
  );
}
