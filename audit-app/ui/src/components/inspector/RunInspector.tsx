import { ArrowLeft, FileText, Link2, Maximize2, MessageSquarePlus, Minimize2, Paperclip, Terminal, X } from 'lucide-react';
import { memo, useEffect, useRef, useState, type ReactNode } from 'react';
import type { AuditRunDetail, TextSnapshot } from '../../../../shared/types';
import type { AuditDataSource } from '../../lib/adapter';
import { formatDateTime, formatDuration, formatInt, formatTokens, str } from '../../lib/format';
import type { AuditHostState } from '../../lib/host';
import { useI18n, type I18nKey } from '../../lib/i18n';
import type { Run } from '../../lib/model';
import { useRunLive, type TraceState } from '../../lib/polling';
import { Chip, copyText, CopyButton, cx, HostBadge, IconButton, Segmented, Spinner, StatusPill } from '../common/primitives';
import { useToast } from '../common/Toast';
import { Elapsed } from '../sessions/SessionsView';
import { Markdown } from './Markdown';
import { TraceView, UsageLine } from './TraceView';

type Tab = 'trace' | 'output' | 'prompt' | 'log' | 'details';

function shellQuote(s: string): string {
  return /^[A-Za-z0-9_./:@%+=,-]+$/.test(s) ? s : `"${s.replace(/(["\\$`])/g, '\\$1')}"`;
}

function TextPane({
  snap,
  missingKey,
  markdown,
  onOpenLink,
  liveNote,
}: {
  snap: TextSnapshot | undefined;
  missingKey: I18nKey;
  markdown?: boolean;
  onOpenLink: (url: string) => void;
  liveNote?: string | null;
}) {
  const { t } = useI18n();
  const [raw, setRaw] = useState(false);
  if (!snap) return <Spinner />;
  if (!snap.exists || !snap.text) {
    return <div className="py-8 text-center text-[12.5px] text-ink-muted">{liveNote || t(missingKey)}</div>;
  }
  return (
    <div className="flex flex-col gap-2">
      <div className="flex items-center gap-2">
        {markdown && (
          <Segmented
            size="sm"
            value={raw ? 'raw' : 'md'}
            onChange={(v) => setRaw(v === 'raw')}
            options={[
              { value: 'md', label: t('output_rendered') },
              { value: 'raw', label: t('output_raw') },
            ]}
          />
        )}
        <div className="flex-1" />
        <CopyButton text={snap.text} compact />
      </div>
      {snap.truncated && <div className="text-[11px] text-warn">{t('text_truncated', { n: formatInt(snap.text.length) })}</div>}
      {markdown && !raw ? (
        <Markdown text={snap.text} onOpenLink={onOpenLink} />
      ) : (
        <pre className="overflow-x-auto font-mono text-[11.5px] leading-relaxed whitespace-pre-wrap text-ink">{snap.text}</pre>
      )}
    </div>
  );
}

function MetaRow({ label, children }: { label: string; children: ReactNode }) {
  return (
    <>
      <dt className="text-ink-subtle">{label}</dt>
      <dd className="min-w-0 break-all text-ink">{children}</dd>
    </>
  );
}

function Details({
  run,
  detail,
  trace,
  cliPrefix,
}: {
  run: Run;
  detail: AuditRunDetail | null;
  trace: TraceState;
  cliPrefix: string;
}) {
  const { t } = useI18n();
  const r = run.r;
  const live = detail?.meta;
  const model = live?.effective_model || run.model;
  const effort = live?.effective_effort || run.effort;
  const requested = (eff: string, req: unknown) => {
    const q = str(req);
    return q && q !== eff ? <span className="ml-1 text-ink-subtle">{t('meta_requested', { v: q })}</span> : null;
  };
  const sid = live?.session_id || run.sid;
  return (
    <div className="flex flex-col gap-4">
      <dl className="grid grid-cols-[max-content_minmax(0,1fr)] gap-x-3 gap-y-1.5 text-[12px]">
        <MetaRow label={t('meta_run_id')}>
          <span className="font-mono">{run.id}</span>
        </MetaRow>
        <MetaRow label={t('meta_started')}>{formatDateTime(run.startTs)}</MetaRow>
        {!run.active && <MetaRow label={t('meta_finished')}>{formatDateTime(run.endTs)}</MetaRow>}
        <MetaRow label={t('meta_duration')}>{run.active ? <Elapsed from={run.startTs} /> : formatDuration(run.durationMs)}</MetaRow>
        <MetaRow label={t('meta_caller')}>
          <span className="inline-flex flex-wrap items-center gap-1">
            <HostBadge host={run.host} />
            {run.viaAntigravity && <Chip tone="accent">{t('via_antigravity')}</Chip>}
            {str(r.claude_entrypoint) && <span className="text-ink-subtle">{str(r.claude_entrypoint)}</span>}
          </span>
        </MetaRow>
        {run.hostConvId && (
          <MetaRow label={t('meta_conversation')}>
            <span className="font-mono">{run.hostConvId}</span>
          </MetaRow>
        )}
        <MetaRow label={t('meta_mode')}>{run.mode}</MetaRow>
        {run.scene && <MetaRow label={t('meta_scene')}>{run.scene}</MetaRow>}
        <MetaRow label={t('meta_model')}>
          <span className="font-mono">{model || '—'}</span>
          {requested(model, r.requested_model)}
        </MetaRow>
        <MetaRow label={t('meta_effort')}>
          {effort || '—'}
          {requested(effort, r.requested_effort)}
        </MetaRow>
        <MetaRow label={t('meta_sandbox')}>{live?.sandbox || str(r.sandbox) || '—'}</MetaRow>
        {run.projectKey && (
          <MetaRow label={t('meta_repo')}>
            <span className="font-mono">{run.projectKey}</span>
          </MetaRow>
        )}
        {str(r.git_branch) && (
          <MetaRow label={t('meta_branch')}>
            <span className="font-mono">
              {str(r.git_branch)}
              {str(r.git_head) ? ` @ ${str(r.git_head)}` : ''}
            </span>
          </MetaRow>
        )}
        {(live?.effective_cwd || str(r.effective_cwd)) && (
          <MetaRow label={t('meta_cwd')}>
            <span className="font-mono">{live?.effective_cwd || str(r.effective_cwd)}</span>
          </MetaRow>
        )}
        {sid && (
          <MetaRow label={t('meta_session')}>
            <span className="font-mono">{sid}</span>
          </MetaRow>
        )}
        {str(r.resumed_session_id) && (
          <MetaRow label={t('meta_resumed')}>
            <span className="font-mono">{str(r.resumed_session_id)}</span>
          </MetaRow>
        )}
        {!run.active && (
          <MetaRow label={t('meta_tokens')}>
            <span className="tabular">
              {formatTokens(run.tokenDelta)}
              {run.tokens !== null && run.tokens !== run.tokenDelta ? (
                <span className="ml-1 text-ink-subtle">(Σ {formatTokens(run.tokens)})</span>
              ) : null}
            </span>
          </MetaRow>
        )}
        {r.exit_code !== undefined && r.exit_code !== null && <MetaRow label={t('meta_exit')}>{String(r.exit_code)}</MetaRow>}
      </dl>
      {trace.usage && (
        <div className="flex flex-col gap-1">
          <div className="text-[11px] font-medium text-ink-subtle">{t('meta_usage')}</div>
          <UsageLine usage={trace.usage} />
        </div>
      )}
      <div className="flex flex-col gap-1.5">
        <CliLine text={`${cliPrefix} --show ${run.id}`} />
        {sid && <CliLine text={`${cliPrefix} --session ${sid}`} />}
      </div>
    </div>
  );
}

function CliLine({ text }: { text: string }) {
  return (
    <div className="flex min-w-0 items-center gap-1 rounded-md bg-surface-muted px-2 py-1">
      <Terminal className="size-3 shrink-0 text-ink-subtle" />
      <code className="min-w-0 flex-1 truncate font-mono text-[11px] text-ink-muted" title={text}>
        {text}
      </code>
      <CopyButton text={text} compact />
    </div>
  );
}

/**
 * `split`: beside the session list. `maximized`: fills the area right of the sidebar,
 * by choice or because the list does not fit. `narrow`: replaces the list in the side panel.
 */
export type InspectorVariant = 'split' | 'maximized' | 'narrow';

export const RunInspector = memo(function RunInspector({
  run,
  threadRuns,
  source,
  host,
  onClose,
  variant,
  onMaximize,
  onSplit,
  serverScript,
}: {
  run: Run;
  threadRuns: Run[];
  source: AuditDataSource | null;
  host: AuditHostState;
  onClose: () => void;
  variant: InspectorVariant;
  /** Shown in split mode. */
  onMaximize: (() => void) | null;
  /** Shown when maximized and the list could fit beside the panel. */
  onSplit: (() => void) | null;
  serverScript: string;
}) {
  const { t } = useI18n();
  const toast = useToast();
  const { detail, trace, loadMoreTrace } = useRunLive(source, run.id, run.active);
  const [tab, setTab] = useState<Tab>(run.active ? 'trace' : 'output');
  const scrollRef = useRef<HTMLDivElement | null>(null);
  const prevRunId = useRef(run.id);
  useEffect(() => {
    if (prevRunId.current !== run.id) {
      prevRunId.current = run.id;
      if (scrollRef.current) scrollRef.current.scrollTop = 0;
      if (run.active && tab === 'output') setTab('trace');
    }
  }, [run.active, run.id, tab]);

  const r = run.r;
  const sid = detail?.meta?.session_id || run.sid;
  const isPs = /\.ps1$/i.test(serverScript);
  const cliPrefix = isPs ? 'audit_codex.ps1' : 'audit_codex';
  const resumeCmd = sid ? `run_codex --mode resume --session ${sid}` : '';
  const convLink =
    run.host === 'antigravity' && run.hostConvId
      ? `conversation://${run.hostConvId}`
      : run.host === 'claude-code' && run.hostConvId
        ? `${run.projectKey ? `cd ${shellQuote(run.projectKey)} && ` : ''}claude --resume ${run.hostConvId}`
        : '';

  const summaryText = () =>
    [
      `Codex Worker run ${run.id}`,
      `title: ${run.title}`,
      `status: ${run.rawStatus || run.status}`,
      run.scene ? `scene: ${run.scene}` : '',
      run.model ? `model: ${run.model}${run.effort ? ` (${run.effort})` : ''}` : '',
      run.projectKey ? `repo: ${run.projectKey}` : '',
      sid ? `codex session: ${sid}` : '',
      str(r.out_file) ? `output file: ${str(r.out_file)}` : '',
      detail?.output.exists ? `\n--- output.md ---\n${detail.output.text.slice(0, 6000)}` : '',
    ]
      .filter(Boolean)
      .join('\n');

  const onAttach = async () => {
    try {
      await host.attachRunContext(`Codex · ${run.title}`.slice(0, 80), summaryText());
      toast(t('attach_done'));
    } catch (err) {
      toast(err instanceof Error ? err.message : String(err), 'error');
    }
  };
  const onFollowup = async () => {
    try {
      await host.sendFollowupMessage(t('followup_text', { id: run.id, title: run.title }));
    } catch (err) {
      toast(err instanceof Error ? err.message : String(err), 'error');
    }
  };
  const onOpenOutput = async () => {
    const ok = await host.openWorkspaceFile(str(r.out_file));
    if (!ok) toast(t('open_failed'), 'error');
  };
  const onOpenLink = (url: string) => {
    void host.openExternalLink(url);
  };

  const tabs: { value: Tab; label: string }[] = [
    { value: 'trace', label: t('tab_trace') },
    { value: 'output', label: t('tab_output') },
    { value: 'prompt', label: t('tab_prompt') },
    { value: 'log', label: t('tab_log') },
    { value: 'details', label: t('tab_details') },
  ];

  const status = detail && detail.active && !detail.alive ? 'interrupted' : run.status;

  const isSplit = variant === 'split';
  // Keep long lines readable when the panel spans a wide window.
  const column = variant === 'maximized' ? 'mx-auto w-full max-w-[1280px]' : 'w-full';

  return (
    <div className={cx('flex min-h-0 min-w-0 flex-1 flex-col bg-surface', isSplit && 'border-l border-line-subtle')}>
      <div className="shrink-0 border-b border-line-subtle px-3 pt-2.5 pb-2">
        <div className={cx('flex flex-col gap-2', column)}>
          <div className="flex min-w-0 items-start gap-1.5">
            <IconButton
              label={isSplit ? t('close') : variant === 'maximized' ? t('back_to_list') : t('back')}
              onClick={onClose}
              className="-ml-1"
            >
              {isSplit ? <X className="size-4" /> : <ArrowLeft className="size-4" />}
            </IconButton>
            <div className="min-w-0 flex-1 pt-0.5">
              <div className="line-clamp-2 text-[13px] leading-snug font-medium text-ink">{run.title}</div>
            </div>
            {isSplit && onMaximize && (
              <IconButton label={t('inspector_maximize')} onClick={onMaximize} className="-mr-1">
                <Maximize2 className="size-3.5" />
              </IconButton>
            )}
            {variant === 'maximized' && onSplit && (
              <IconButton label={t('inspector_split')} onClick={onSplit} className="-mr-1">
                <Minimize2 className="size-3.5" />
              </IconButton>
            )}
          </div>
          <div className="flex flex-wrap items-center gap-1.5 text-[11px] text-ink-subtle">
            <StatusPill status={status} raw={run.rawStatus} />
            {detail && detail.active && !detail.alive && <Chip tone="warn">{t('status_stale')}</Chip>}
            <HostBadge host={run.host} short />
            <Chip>{run.mode}</Chip>
            {run.scene && <Chip tone={run.scene === 'review.l3' ? 'err' : 'neutral'}>{run.scene}</Chip>}
            {(run.model || run.effort) && <span className="font-mono">{[run.model, run.effort].filter(Boolean).join(' · ')}</span>}
            <span className="tabular">{run.active ? <Elapsed from={run.startTs} /> : formatDuration(run.durationMs)}</span>
            {!run.active && run.tokenDelta > 0 && <span className="tabular">{formatTokens(run.tokenDelta)}</span>}
          </div>
          <div className="flex flex-wrap items-center gap-0.5">
            {host.capabilities.updateModelContext && (
              <IconButton label={t('attach_context')} onClick={onAttach}>
                <Paperclip className="size-3.5" />
              </IconButton>
            )}
            {host.capabilities.message && (
              <IconButton label={t('followup')} onClick={onFollowup}>
                <MessageSquarePlus className="size-3.5" />
              </IconButton>
            )}
            {host.surface === 'aux_pane' && str(r.out_file) && !run.active && (
              <IconButton label={t('open_output')} onClick={onOpenOutput}>
                <FileText className="size-3.5" />
              </IconButton>
            )}
            {resumeCmd && (
              <IconButton
                label={t('copy_resume')}
                onClick={async () => toast((await copyText(resumeCmd)) ? t('copied') : t('copy_failed'))}
              >
                <Terminal className="size-3.5" />
              </IconButton>
            )}
            {convLink && (
              <IconButton
                label={run.host === 'claude-code' ? t('copy_claude_resume') : t('copy_conversation')}
                onClick={async () => toast((await copyText(convLink)) ? t('copied') : t('copy_failed'))}
              >
                <Link2 className="size-3.5" />
              </IconButton>
            )}
          </div>
          <Segmented size="sm" value={tab} onChange={setTab} options={tabs} />
        </div>
      </div>
      <div ref={scrollRef} className="min-h-0 flex-1 overflow-y-auto px-3 py-3">
        <div className={column}>
          {tab === 'trace' && (
            <TraceView run={run} threadRuns={threadRuns} trace={trace} onLoadMore={loadMoreTrace} onOpenLink={onOpenLink} scrollRef={scrollRef} />
          )}
          {tab === 'output' && (
            <TextPane
              snap={detail?.output}
              missingKey="text_missing_output"
              markdown
              onOpenLink={onOpenLink}
              liveNote={run.active ? t('text_live_output') : null}
            />
          )}
          {tab === 'prompt' && <TextPane snap={detail?.prompt} missingKey="text_missing_prompt" onOpenLink={onOpenLink} />}
          {tab === 'log' && <TextPane snap={detail?.log} missingKey="text_missing_log" onOpenLink={onOpenLink} />}
          {tab === 'details' && <Details run={run} detail={detail} trace={trace} cliPrefix={cliPrefix} />}
        </div>
      </div>
    </div>
  );
});
