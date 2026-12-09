import type { AuditRecord, HostKind } from '../../../shared/types';
import { basename, normPath, parseTs, str } from './format';

export type RunStatus = 'ok' | 'failed' | 'interrupted' | 'running' | 'unknown';

/** Normalized view of one wrapper run (completed ledger record or live active run). */
export interface Run {
  id: string;
  r: AuditRecord;
  active: boolean;
  host: HostKind;
  /** Claude Code run launched from inside an Antigravity session. */
  viaAntigravity: boolean;
  /** Host conversation id (`antigravity_conversation_id` / `claude_session_id`), empty for `other`. */
  hostConvId: string;
  /** Codex session id (`session_id || resumed_session_id`). */
  sid: string;
  threadKey: string;
  projectKey: string;
  projectName: string;
  startTs: number | null;
  endTs: number | null;
  durationMs: number | null;
  status: RunStatus;
  rawStatus: string;
  title: string;
  label: string;
  scene: string;
  mode: string;
  model: string;
  effort: string;
  /** Cumulative `tokens_used` reported for the Codex session at the end of this run. */
  tokens: number | null;
  /** Session-deduplicated tokens attributable to this run. */
  tokenDelta: number;
  /** Lower-cased search haystack. */
  hay: string;
}

const GENERIC_HEADING =
  /^#{1,6}\s*(?:task|context|background|goal|objective|instructions?|role|任务|背景|目标|上下文|说明|要求|角色)\s*[:：]?\s+/i;

/** Drops generic leading headings and inline Markdown markers from one-line prompt previews. */
export function cleanTitle(input: unknown): string {
  let s = str(input).replace(/\s+/g, ' ').trim().replace(GENERIC_HEADING, '');
  s = ` ${s} `.replace(/\s(?:#{1,6}|[-*+>])(?=\s)/g, ' ').replace(/\*\*|__|`+/g, '');
  return s.replace(/\s+/g, ' ').trim();
}

export function hostKind(r: AuditRecord): HostKind {
  const c = str(r.caller).trim().toLowerCase();
  if (c === 'antigravity') return 'antigravity';
  if (c === 'claude-code') return 'claude-code';
  return 'other';
}

export function hostConversationId(r: AuditRecord, host: HostKind): string {
  if (host === 'antigravity') return str(r.antigravity_conversation_id).trim();
  if (host === 'claude-code') return str(r.claude_session_id).trim();
  return '';
}

export function hostConversationTitle(r: AuditRecord, host: HostKind): string {
  if (host === 'antigravity') return str(r.antigravity_conversation_title).trim();
  if (host === 'claude-code') return str(r.claude_session_title).trim();
  return '';
}

export function normalizeStatus(raw: string, active: boolean): RunStatus {
  if (active) return 'running';
  const s = raw.trim().toLowerCase();
  if (s === 'ok' || s === 'success') return 'ok';
  if (s === 'failed' || s === 'error' || s === 'fail') return 'failed';
  if (s === 'interrupted' || s === 'cancelled' || s === 'canceled') return 'interrupted';
  if (s === 'running') return 'running';
  return 'unknown';
}

export function runTitle(r: AuditRecord): string {
  return str(r.label).trim() || cleanTitle(r.prompt_preview) || str(r.scene) || str(r.mode) || 'exec';
}

function toInt(v: unknown): number | null {
  if (typeof v === 'number' && Number.isFinite(v)) return Math.trunc(v);
  const s = str(v).trim();
  return /^-?\d+$/.test(s) ? Number(s) : null;
}

function makeRun(r: AuditRecord, active: boolean): Omit<Run, 'tokenDelta' | 'hay'> {
  const host = hostKind(r);
  const sid = str(r.session_id).trim() || str(r.resumed_session_id).trim();
  const projectKey = normPath(str(r.repo_root) || str(r.effective_cwd) || str(r.cwd));
  const startTs = parseTs(r.started_at);
  const duration = typeof r.duration_ms === 'number' && Number.isFinite(r.duration_ms) ? r.duration_ms : null;
  let endTs = active ? null : parseTs(r.finished_at);
  if (!active && endTs === null && startTs !== null && duration !== null) endTs = startTs + duration;
  const rawStatus = active ? 'running' : str(r.status);
  return {
    id: str(r.run_id),
    r,
    active,
    host,
    viaAntigravity: host === 'claude-code' && Boolean(str(r.antigravity_conversation_id).trim()),
    hostConvId: hostConversationId(r, host),
    sid,
    threadKey: sid ? `sid:${sid}` : `run:${str(r.run_id)}`,
    projectKey,
    projectName: projectKey ? basename(projectKey) : '',
    startTs,
    endTs,
    durationMs: duration,
    status: normalizeStatus(rawStatus, active),
    rawStatus,
    title: runTitle(r),
    label: str(r.label).trim(),
    scene: str(r.scene),
    mode: str(r.mode) || 'exec',
    model: str(r.effective_model) || str(r.requested_model),
    effort: str(r.effective_effort) || str(r.requested_effort),
    tokens: active ? null : toInt(r.tokens_used),
  };
}

export function conversationKey(run: Pick<Run, 'host' | 'hostConvId'>): string {
  return run.hostConvId ? `conv:${run.host}:${run.hostConvId}` : '';
}

/**
 * Builds normalized runs from ledger records (chronological ledger order) plus live active runs.
 * Token deltas mirror `audit_codex --stats`: cumulative session tokens minus the previous run's.
 */
export function buildRuns(records: AuditRecord[], activeRuns: AuditRecord[]): Run[] {
  const base: Omit<Run, 'tokenDelta' | 'hay'>[] = [];
  const doneIds = new Set<string>();
  for (const rec of records) {
    if (!rec || typeof rec.run_id !== 'string') continue;
    doneIds.add(rec.run_id);
    base.push(makeRun(rec, false));
  }
  for (const rec of activeRuns) {
    if (!rec || typeof rec.run_id !== 'string' || doneIds.has(rec.run_id)) continue;
    base.push(makeRun(rec, true));
  }

  // Latest non-empty host conversation title per conversation, so search also matches it.
  const convTitle = new Map<string, { ts: number; title: string }>();
  for (const run of base) {
    const key = conversationKey(run);
    const title = hostConversationTitle(run.r, run.host);
    if (!key || !title) continue;
    const ts = run.startTs ?? 0;
    const prev = convTitle.get(key);
    if (!prev || ts >= prev.ts) convTitle.set(key, { ts, title });
  }

  const prevTokens = new Map<string, number>();
  return base.map((run) => {
    let delta = 0;
    if (run.tokens !== null) {
      if (run.sid) {
        const prev = prevTokens.get(run.sid) ?? 0;
        delta = run.tokens >= prev ? run.tokens - prev : run.tokens;
        prevTokens.set(run.sid, run.tokens);
      } else {
        delta = run.tokens;
      }
    }
    const r = run.r;
    const hay = [
      run.id,
      run.title,
      convTitle.get(conversationKey(run))?.title,
      r.prompt_preview,
      r.label,
      r.antigravity_conversation_title,
      r.claude_session_title,
      r.antigravity_conversation_id,
      r.claude_session_id,
      run.sid,
      r.git_branch,
      run.projectKey,
      run.model,
      run.scene,
    ]
      .map(str)
      .filter(Boolean)
      .join('\n')
      .toLowerCase();
    return { ...run, tokenDelta: delta, hay };
  });
}
