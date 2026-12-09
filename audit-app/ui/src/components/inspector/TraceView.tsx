import { AlertTriangle, ArrowDown, Brain, ChevronDown, ChevronRight, Lock, MessageSquare, Wrench } from 'lucide-react';
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { formatClock, formatDuration, formatTokens, parseTs } from '../../lib/format';
import { useI18n } from '../../lib/i18n';
import type { Run } from '../../lib/model';
import type { TraceState } from '../../lib/polling';
import { buildTurnViews, prettyToolInput, type TraceStep, type TurnView } from '../../lib/trace';
import { Button, Chip, cx, EmptyState, Segmented, Spinner } from '../common/primitives';
import { Markdown } from './Markdown';

function ClampText({ text, lines = 8 }: { text: string; lines?: number }) {
  const [open, setOpen] = useState(false);
  const long = text.length > 600 || text.split('\n').length > lines;
  return (
    <div>
      <div
        className={cx('text-[12.5px] whitespace-pre-wrap text-ink', !open && long && 'overflow-hidden')}
        style={!open && long ? { display: '-webkit-box', WebkitLineClamp: lines, WebkitBoxOrient: 'vertical' } : undefined}
      >
        {text}
      </div>
      {long && (
        <button type="button" onClick={() => setOpen((v) => !v)} className="mt-1 text-[11px] text-accent">
          {open ? '−' : '…'}
        </button>
      )}
    </div>
  );
}

function StepNode({ step }: { step: TraceStep }) {
  const { t } = useI18n();
  const [open, setOpen] = useState(false);
  if (step.kind === 'reasoning_encrypted') {
    return (
      <div className="flex items-center gap-1.5 rounded-md border border-dashed border-line px-2 py-1 text-[11px] text-ink-subtle">
        <Lock className="size-3" />
        {t('trace_reasoning_encrypted', { n: step.count })}
      </div>
    );
  }
  if (step.kind === 'abort') {
    return (
      <div className="flex items-start gap-1.5 rounded-md bg-warn-soft px-2 py-1.5 text-[12px] text-warn">
        <AlertTriangle className="mt-0.5 size-3.5 shrink-0" />
        <span>
          {t('trace_aborted')}
          {step.reason ? `: ${step.reason}` : ''}
        </span>
      </div>
    );
  }
  if (step.kind === 'reasoning' || step.kind === 'update') {
    const isReasoning = step.kind === 'reasoning';
    return (
      <div className={cx('rounded-md border-l-2 py-1 pr-2 pl-2', isReasoning ? 'border-violet/50 bg-violet-soft/40' : 'border-accent/50 bg-surface-muted')}>
        <div className="mb-0.5 flex items-center gap-1 text-[10.5px] font-medium tracking-wide text-ink-subtle uppercase">
          {isReasoning ? <Brain className="size-3" /> : <MessageSquare className="size-3" />}
          {isReasoning ? t('trace_reasoning') : t('trace_update')}
          {step.trunc && <Chip tone="warn">{t('trace_truncated')}</Chip>}
        </div>
        <ClampText text={step.text} lines={isReasoning ? 4 : 8} />
      </div>
    );
  }
  const done = step.output !== null;
  return (
    <div className="rounded-md border border-line-subtle">
      <button
        type="button"
        onClick={() => setOpen((v) => !v)}
        className="flex w-full min-w-0 items-center gap-1.5 px-2 py-1 text-left hover:bg-surface-muted"
      >
        {open ? <ChevronDown className="size-3 shrink-0 text-ink-subtle" /> : <ChevronRight className="size-3 shrink-0 text-ink-subtle" />}
        <Wrench className="size-3 shrink-0 text-ink-subtle" />
        <span className="shrink-0 rounded bg-surface-subtle px-1 font-mono text-[10.5px] text-ink-muted">{step.name}</span>
        <span className="min-w-0 flex-1 truncate font-mono text-[11px] text-ink-muted">{step.summary}</span>
        {!done && <span className="shrink-0 text-[10.5px] text-accent">{t('trace_tool_running')}</span>}
      </button>
      {open && (
        <div className="flex flex-col gap-1.5 border-t border-line-subtle px-2 py-1.5">
          {step.input && (
            <pre className="max-h-72 overflow-auto rounded bg-surface-muted p-1.5 font-mono text-[11px] whitespace-pre-wrap text-ink">
              {prettyToolInput(step.input)}
            </pre>
          )}
          {step.output !== null && (
            <pre className="max-h-72 overflow-auto rounded bg-surface-muted p-1.5 font-mono text-[11px] whitespace-pre-wrap text-ink-muted">
              {step.output || '∅'}
            </pre>
          )}
          {(step.inputTrunc || step.outputTrunc) && <span className="text-[10.5px] text-warn">{t('trace_truncated')}</span>}
        </div>
      )}
    </div>
  );
}

function TurnBlock({
  turn,
  index,
  showRunChip,
  currentRunId,
  onOpenLink,
}: {
  turn: TurnView;
  index: number;
  showRunChip: boolean;
  currentRunId: string;
  onOpenLink: (url: string) => void;
}) {
  const { t } = useI18n();
  const [open, setOpen] = useState(turn.live);
  useEffect(() => {
    if (turn.live) setOpen(true);
  }, [turn.live]);
  const runTokens = turn.run && !turn.run.active ? turn.run.tokenDelta : 0;
  const dur = turn.durMs ?? turn.run?.durationMs ?? null;
  return (
    <div className="flex flex-col gap-2">
      <div className="flex items-center gap-2 text-[11px] text-ink-subtle">
        <span className="h-px flex-1 bg-line-subtle" />
        <span className="font-medium">{t('trace_turn', { n: index + 1 })}</span>
        {turn.run?.mode === 'resume' && <Chip>resume</Chip>}
        {showRunChip && turn.run && turn.run.id !== currentRunId && <Chip title={turn.run.id}>{turn.run.title}</Chip>}
        {showRunChip && !turn.run && <Chip tone="warn">{t('trace_outside_run')}</Chip>}
        {(turn.model || turn.effort) && <span className="font-mono">{[turn.model, turn.effort].filter(Boolean).join(' · ')}</span>}
        {dur !== null && !turn.live && <span>{formatDuration(dur)}</span>}
        {runTokens > 0 && <span className="tabular">{formatTokens(runTokens)}</span>}
        {turn.startTs !== null && <span>{formatClock(turn.startTs)}</span>}
        <span className="h-px flex-1 bg-line-subtle" />
      </div>
      {turn.user && (
        <div className="ml-6 self-end rounded-lg rounded-tr-sm bg-surface-subtle px-2.5 py-1.5">
          <div className="mb-0.5 text-[10.5px] font-medium tracking-wide text-ink-subtle uppercase">{t('trace_user')}</div>
          <ClampText text={turn.user.text} lines={8} />
        </div>
      )}
      {turn.steps.length > 0 && (
        <div className="flex flex-col gap-1">
          <button
            type="button"
            onClick={() => setOpen((v) => !v)}
            className="flex items-center gap-1 self-start rounded px-1 text-[11.5px] text-ink-muted hover:text-ink"
          >
            {open ? <ChevronDown className="size-3" /> : <ChevronRight className="size-3" />}
            {turn.live ? (
              <span className="inline-flex items-center gap-1 text-accent">
                <Spinner className="size-3 text-accent" />
                {t('trace_working')}
              </span>
            ) : (
              <span>{dur !== null ? t('trace_worked', { t: formatDuration(dur) }) : t('trace_steps', { n: turn.steps.length })}</span>
            )}
            <span className="text-ink-subtle">· {t('trace_steps', { n: turn.steps.length })}</span>
          </button>
          {open && (
            <div className="ml-1.5 flex flex-col gap-1 border-l border-line-subtle pl-2">
              {turn.steps.map((step) => (
                <StepNode key={step.key} step={step} />
              ))}
            </div>
          )}
        </div>
      )}
      {turn.answer && (
        <div className="rounded-lg border border-line-subtle bg-surface px-3 py-2">
          <Markdown text={turn.answer.text} onOpenLink={onOpenLink} />
          {turn.answer.trunc && <div className="mt-1 text-[10.5px] text-warn">{t('trace_truncated')}</div>}
        </div>
      )}
    </div>
  );
}

export function TraceView({
  run,
  threadRuns,
  trace,
  onLoadMore,
  onOpenLink,
  scrollRef,
}: {
  run: Run;
  threadRuns: Run[];
  trace: TraceState;
  onLoadMore: () => void;
  onOpenLink: (url: string) => void;
  scrollRef: React.RefObject<HTMLDivElement | null>;
}) {
  const { t } = useI18n();
  const [scope, setScope] = useState<'run' | 'thread'>('run');
  const turns = useMemo(() => buildTurnViews(trace.events, threadRuns), [trace.events, threadRuns]);
  const shown = useMemo(() => {
    if (scope === 'thread' || threadRuns.length <= 1) return turns;
    const own = turns.filter((tv) => tv.run?.id === run.id);
    return own.length > 0 ? own : turns.filter((tv) => tv.run === null && tv.live);
  }, [run.id, scope, threadRuns.length, turns]);

  // Follow live output only when the reader is already near the bottom.
  const nearBottomRef = useRef(true);
  const [showJump, setShowJump] = useState(false);
  useEffect(() => {
    const el = scrollRef.current;
    if (!el) return;
    const onScroll = () => {
      nearBottomRef.current = el.scrollHeight - el.scrollTop - el.clientHeight < 72;
      if (nearBottomRef.current) setShowJump(false);
    };
    el.addEventListener('scroll', onScroll, { passive: true });
    return () => el.removeEventListener('scroll', onScroll);
  }, [scrollRef]);
  const eventCount = trace.events.length;
  useLayoutEffect(() => {
    const el = scrollRef.current;
    if (!el || !run.active) return;
    if (nearBottomRef.current) el.scrollTop = el.scrollHeight;
    else setShowJump(true);
  }, [eventCount, run.active, scrollRef]);

  let notice: string | null = null;
  if (trace.status === 'loading' && eventCount === 0) notice = t('trace_loading');
  else if (eventCount === 0) {
    if (!trace.enabled || trace.reason === 'disabled') notice = t('trace_disabled');
    else if (trace.reason === 'pending_session') notice = t('trace_pending');
    else if (trace.reason === 'no_session') notice = t('trace_no_session');
    else if (trace.reason === 'not_found') notice = t('trace_not_found');
    else if (trace.error) notice = t('load_error', { msg: trace.error });
    else notice = t('trace_empty');
  }

  const startedTs = parseTs(run.r.started_at);
  return (
    <div className="flex flex-col gap-3">
      {threadRuns.length > 1 && (
        <Segmented
          className="self-start"
          size="sm"
          value={scope}
          onChange={setScope}
          options={[
            { value: 'run', label: t('trace_this_run') },
            { value: 'thread', label: `${t('trace_whole_thread')} (${threadRuns.length})` },
          ]}
        />
      )}
      {trace.usage && <UsageLine usage={trace.usage} />}
      {notice ? (
        <EmptyState title={notice}>{trace.status === 'loading' && <Spinner />}</EmptyState>
      ) : shown.length === 0 ? (
        <EmptyState title={run.active && startedTs ? t('trace_pending') : t('trace_empty')} />
      ) : (
        shown.map((turn) => (
          <TurnBlock
            key={`${turn.idx}-${turn.tid}`}
            turn={turn}
            index={turn.idx}
            showRunChip={scope === 'thread'}
            currentRunId={run.id}
            onOpenLink={onOpenLink}
          />
        ))
      )}
      {trace.hasMore && (
        <div className="flex justify-center">
          <Button onClick={onLoadMore}>{t('trace_load_more')}</Button>
        </div>
      )}
      {showJump && run.active && (
        <button
          type="button"
          onClick={() => {
            const el = scrollRef.current;
            if (el) el.scrollTop = el.scrollHeight;
            setShowJump(false);
          }}
          className="sticky bottom-2 inline-flex items-center gap-1 self-center rounded-full border border-line bg-surface px-2.5 py-1 text-[11px] text-ink shadow-sm"
        >
          <ArrowDown className="size-3" />
        </button>
      )}
    </div>
  );
}

export function UsageLine({ usage }: { usage: NonNullable<TraceState['usage']> }) {
  const { t } = useI18n();
  const parts: [string, number | null][] = [
    [t('usage_input'), usage.input],
    [t('usage_cached'), usage.cached_input],
    [t('usage_output'), usage.output],
    [t('usage_reasoning'), usage.reasoning_output],
  ];
  return (
    <div className="flex flex-wrap items-center gap-x-3 gap-y-1 text-[11px] text-ink-subtle">
      {parts
        .filter(([, v]) => v !== null && v !== undefined && (v as number) > 0)
        .map(([label, v]) => (
          <span key={label}>
            {label} <b className="tabular font-medium text-ink-muted">{formatTokens(v)}</b>
          </span>
        ))}
      {usage.ctx_window ? (
        <span>
          {t('usage_ctx')} {formatTokens(usage.ctx_window)}
        </span>
      ) : null}
    </div>
  );
}
