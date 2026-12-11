import { CornerDownLeft, Filter, Search } from 'lucide-react';
import { useEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import { formatRelative } from '../../lib/format';
import { useI18n } from '../../lib/i18n';
import { hostConversationTitle, type Run } from '../../lib/model';
import { CodexRunIcon, cx, HostBadge } from '../common/primitives';

const MAX_RESULTS = 50;

/** Splits text around case-insensitive term matches for highlighting. */
function highlight(text: string, terms: string[]) {
  if (!terms.length) return text;
  const lower = text.toLowerCase();
  const marks: [number, number][] = [];
  for (const term of terms) {
    let idx = lower.indexOf(term);
    while (idx >= 0) {
      marks.push([idx, idx + term.length]);
      idx = lower.indexOf(term, idx + term.length);
    }
  }
  if (!marks.length) return text;
  marks.sort((a, b) => a[0] - b[0]);
  const out: (ReactNode)[] = [];
  let pos = 0;
  marks.forEach(([s, e], i) => {
    if (s < pos) return;
    if (s > pos) out.push(text.slice(pos, s));
    out.push(
      <mark key={i} className="rounded-sm bg-warn-soft text-ink">
        {text.slice(s, e)}
      </mark>,
    );
    pos = e;
  });
  if (pos < text.length) out.push(text.slice(pos));
  return out;
}

export function CommandPalette({
  runs,
  initialQuery,
  onClose,
  onPickRun,
  onApplyQuery,
  now,
}: {
  runs: Run[];
  initialQuery: string;
  onClose: () => void;
  onPickRun: (id: string) => void;
  onApplyQuery: (query: string) => void;
  now: number;
}) {
  const { t, lang } = useI18n();
  const [query, setQuery] = useState(initialQuery);
  const [active, setActive] = useState(0);
  const inputRef = useRef<HTMLInputElement | null>(null);
  const listRef = useRef<HTMLDivElement | null>(null);

  useEffect(() => {
    inputRef.current?.focus();
    inputRef.current?.select();
  }, []);

  const terms = useMemo(() => query.trim().toLowerCase().split(/\s+/).filter(Boolean), [query]);
  const results = useMemo(() => {
    if (!terms.length) return [];
    const matched = runs.filter((r) => terms.every((term) => r.hay.includes(term)));
    matched.sort((a, b) => {
      if (a.active !== b.active) return a.active ? -1 : 1;
      return (b.startTs ?? 0) - (a.startTs ?? 0);
    });
    return matched.slice(0, MAX_RESULTS);
  }, [runs, terms]);

  useEffect(() => setActive(0), [query]);
  useEffect(() => {
    listRef.current?.querySelector(`[data-idx="${active}"]`)?.scrollIntoView({ block: 'nearest' });
  }, [active]);

  // Row 0 applies the query as a list filter; result rows follow.
  const rowCount = (terms.length ? 1 : 0) + results.length;
  const choose = (idx: number) => {
    if (terms.length && idx === 0) {
      onApplyQuery(query.trim());
    } else {
      const run = results[idx - (terms.length ? 1 : 0)];
      if (run) onPickRun(run.id);
    }
    onClose();
  };

  return (
    <div className="fixed inset-0 z-40 flex items-start justify-center bg-ink/20 px-3 pt-[8vh]" onMouseDown={onClose}>
      <div
        role="dialog"
        aria-modal="true"
        aria-label={t('kbd_search')}
        className="flex max-h-[76vh] w-full max-w-[620px] flex-col overflow-hidden rounded-lg border border-line bg-surface shadow-xl"
        onMouseDown={(e) => e.stopPropagation()}
      >
        <div className="flex items-center gap-2 border-b border-line-subtle px-3">
          <Search className="size-4 shrink-0 text-ink-subtle" />
          <input
            ref={inputRef}
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            placeholder={t('search_placeholder')}
            className="h-10 min-w-0 flex-1 bg-transparent text-[13px] text-ink outline-none placeholder:text-ink-subtle"
            onKeyDown={(e) => {
              if (e.key === 'Escape') {
                e.preventDefault();
                onClose();
              } else if (e.key === 'ArrowDown') {
                e.preventDefault();
                setActive((a) => Math.min(rowCount - 1, a + 1));
              } else if (e.key === 'ArrowUp') {
                e.preventDefault();
                setActive((a) => Math.max(0, a - 1));
              } else if (e.key === 'Enter' && rowCount > 0) {
                e.preventDefault();
                choose(active);
              }
            }}
          />
        </div>
        <div ref={listRef} className="min-h-0 flex-1 overflow-y-auto p-1.5">
          {!terms.length && <div className="px-2 py-6 text-center text-[12px] text-ink-subtle">{t('search_hint')}</div>}
          {terms.length > 0 && (
            <button
              type="button"
              data-idx={0}
              onMouseEnter={() => setActive(0)}
              onClick={() => choose(0)}
              className={cx('flex w-full items-center gap-2 rounded-md px-2 py-1.5 text-left text-[12.5px]', active === 0 && 'bg-surface-subtle')}
            >
              <Filter className="size-3.5 shrink-0 text-ink-subtle" />
              <span className="min-w-0 flex-1 truncate text-ink">“{query.trim()}”</span>
              <span className="text-[11px] text-ink-subtle">{results.length}</span>
            </button>
          )}
          {terms.length > 0 && results.length === 0 && (
            <div className="px-2 py-4 text-center text-[12px] text-ink-subtle">{t('search_none')}</div>
          )}
          {results.map((run, i) => {
            const idx = i + 1;
            const conv = hostConversationTitle(run.r, run.host);
            return (
              <button
                key={run.id}
                type="button"
                data-idx={idx}
                onMouseEnter={() => setActive(idx)}
                onClick={() => choose(idx)}
                className={cx('flex w-full min-w-0 flex-col gap-0.5 rounded-md px-2 py-1.5 text-left', active === idx && 'bg-surface-subtle')}
              >
                <div className="flex w-full min-w-0 items-center gap-2">
                  <CodexRunIcon status={run.status} />
                  <span className="min-w-0 flex-1 truncate text-[12.5px] text-ink">{highlight(run.title, terms)}</span>
                  {active === idx && <CornerDownLeft className="size-3 shrink-0 text-ink-subtle" />}
                  <span className="shrink-0 text-[11px] text-ink-subtle">{formatRelative(run.startTs, now, lang)}</span>
                </div>
                <div className="flex w-full min-w-0 items-center gap-1.5 pl-[22px] text-[11px] text-ink-subtle">
                  <HostBadge host={run.host} short />
                  {conv && <span className="min-w-0 truncate">{highlight(conv, terms)}</span>}
                  {run.projectName && <span className="shrink-0">· {run.projectName}</span>}
                  {run.scene && <span className="shrink-0">· {run.scene}</span>}
                </div>
              </button>
            );
          })}
        </div>
      </div>
    </div>
  );
}
