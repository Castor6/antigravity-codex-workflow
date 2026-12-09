import type { TraceEvent } from '../../../shared/types';
import { parseTs, str } from './format';
import type { Run } from './model';

export type TraceStep =
  | { kind: 'reasoning'; key: string; text: string; trunc: boolean }
  | { kind: 'reasoning_encrypted'; key: string; count: number }
  | { kind: 'update'; key: string; text: string; trunc: boolean }
  | {
      kind: 'tool';
      key: string;
      name: string;
      summary: string;
      input: string;
      inputTrunc: boolean;
      output: string | null;
      outputTrunc: boolean;
    }
  | { kind: 'abort'; key: string; reason: string };

export interface TurnView {
  idx: number;
  tid: string;
  startTs: number | null;
  model: string;
  effort: string;
  durMs: number | null;
  run: Run | null;
  user: { text: string; trunc: boolean } | null;
  steps: TraceStep[];
  answer: { text: string; trunc: boolean } | null;
  aborted: boolean;
  /** Turn is still in progress (latest turn of an active run). */
  live: boolean;
}

interface RawTurn {
  tid: string;
  ts: number | null;
  model: string;
  effort: string;
  start: number;
  end: number;
}

/** Splits slim trace events into turns on `turn_start` / new `turn_ctx` ids. */
export function computeTurns(events: TraceEvent[]): RawTurn[] {
  const turns: RawTurn[] = [];
  let cur: RawTurn | null = null;
  const start = (ts: string, tid: string, idx: number): RawTurn => {
    const turn: RawTurn = { tid: tid || '', ts: parseTs(ts), model: '', effort: '', start: idx, end: idx };
    turns.push(turn);
    return turn;
  };
  for (let i = 0; i < events.length; i += 1) {
    const ev = events[i];
    if (ev.k === 'turn_start') {
      cur = start(ev.ts, ev.tid, i);
    } else if (ev.k === 'turn_ctx') {
      if (!cur || (ev.tid && cur.tid && ev.tid !== cur.tid)) cur = start(ev.ts, ev.tid, i);
      else if (ev.tid && !cur.tid) cur.tid = ev.tid;
      if (ev.model) cur.model = ev.model;
      if (ev.effort) cur.effort = ev.effort;
      cur.end = i;
    } else {
      if (!cur) cur = start(ev.ts, ev.tid, i);
      cur.end = i;
    }
  }
  return turns;
}

/** Each resume run appends one turn to the session rollout: match turns to runs by start time (±15s). */
export function mapTurnsToRuns(turns: RawTurn[], runs: Run[]): (Run | null)[] {
  const out: (Run | null)[] = turns.map(() => null);
  const pending: Run[] = [];
  for (const run of runs) {
    let matched = false;
    if (run.startTs !== null) {
      const fin = run.active ? null : run.endTs;
      for (let k = 0; k < turns.length; k += 1) {
        const tt = turns[k].ts;
        if (out[k] || tt === null) continue;
        if (tt >= run.startTs - 15_000 && (fin === null || tt <= fin + 15_000)) {
          out[k] = run;
          matched = true;
          break;
        }
      }
    }
    // A running run whose turn has not started yet must not grab an older turn.
    if (!matched && !run.active) pending.push(run);
  }
  let pi = 0;
  for (let i = 0; i < turns.length && pi < pending.length; i += 1) {
    if (!out[i]) out[i] = pending[pi++];
  }
  return out;
}

export function summarizeToolInput(name: string, input: string): string {
  let s = str(input).trim();
  if (!s) return '';
  if (name === 'apply_patch' || s.startsWith('*** Begin Patch')) {
    const files: string[] = [];
    for (const ln of s.split(/\r?\n/)) {
      const m = /^\*\*\* (?:Update|Add|Delete) File:\s*(.+)$/.exec(ln);
      if (m) files.push(m[1].trim());
    }
    if (files.length) return files.slice(0, 4).join(', ') + (files.length > 4 ? ` +${files.length - 4}` : '');
  }
  if (s.startsWith('{')) {
    try {
      const o = JSON.parse(s) as Record<string, unknown>;
      if (o && typeof o === 'object' && !Array.isArray(o)) {
        let v = o.cmd ?? o.command ?? o.path ?? o.file_path ?? o.query ?? o.pattern ?? o.url ?? o.patch;
        if (Array.isArray(v)) v = v.join(' ');
        if (typeof v === 'string' && v.trim()) s = v.trim();
      }
    } catch {
      // Keep the raw input.
    }
  }
  const first = s.split(/\r?\n/).map((ln) => ln.trim()).find(Boolean) ?? '';
  return first.length > 120 ? `${first.slice(0, 117)}…` : first;
}

export function prettyToolInput(input: string): string {
  const s = str(input);
  if (s.trim().startsWith('{')) {
    try {
      return JSON.stringify(JSON.parse(s), null, 2);
    } catch {
      // Keep raw.
    }
  }
  return s;
}

/**
 * Converts slim events into per-turn views: user task, collapsible process steps
 * (reasoning / updates / paired tool calls), and the final answer.
 */
export function buildTurnViews(events: TraceEvent[], threadRuns: Run[]): TurnView[] {
  const turns = computeTurns(events);
  const owners = mapTurnsToRuns(turns, threadRuns);
  const lastRun = threadRuns[threadRuns.length - 1];
  const views: TurnView[] = [];

  turns.forEach((turn, ti) => {
    const end = ti + 1 < turns.length ? turns[ti + 1].start : events.length;
    const owner = owners[ti];
    const live = ti === turns.length - 1 && Boolean(lastRun?.active) && (!owner || owner.active);
    const view: TurnView = {
      idx: ti,
      tid: turn.tid,
      startTs: turn.ts,
      model: turn.model,
      effort: turn.effort,
      durMs: null,
      run: owner,
      user: null,
      steps: [],
      answer: null,
      aborted: false,
      live,
    };
    const toolByCall = new Map<string, Extract<TraceStep, { kind: 'tool' }>>();
    const toolQueueByName = new Map<string, Extract<TraceStep, { kind: 'tool' }>[]>();
    let encryptedRun: Extract<TraceStep, { kind: 'reasoning_encrypted' }> | null = null;
    let lastPhaseless: Extract<TraceStep, { kind: 'update' }> | null = null;
    let hasFinal = false;

    for (let i = turn.start; i < end; i += 1) {
      const ev = events[i];
      const key = `${ti}:${i}`;
      if (ev.k === 'turn_end') {
        view.durMs = ev.dur_ms;
        continue;
      }
      if (ev.k === 'turn_start' || ev.k === 'turn_ctx') continue;
      if (ev.k === 'turn_abort') {
        view.aborted = true;
        view.steps.push({ kind: 'abort', key, reason: ev.reason });
        continue;
      }
      if (ev.k === 'reasoning') {
        if (ev.enc && !ev.text) {
          if (encryptedRun) encryptedRun.count += 1;
          else {
            encryptedRun = { kind: 'reasoning_encrypted', key, count: 1 };
            view.steps.push(encryptedRun);
          }
          continue;
        }
        encryptedRun = null;
        view.steps.push({ kind: 'reasoning', key, text: ev.text, trunc: ev.trunc });
        continue;
      }
      encryptedRun = null;
      if (ev.k === 'msg') {
        if (ev.role === 'user') {
          if (!view.user) view.user = { text: ev.text, trunc: ev.trunc };
          continue;
        }
        if (ev.phase === 'final_answer') {
          view.answer = { text: ev.text, trunc: ev.trunc };
          hasFinal = true;
          continue;
        }
        const step: Extract<TraceStep, { kind: 'update' }> = { kind: 'update', key, text: ev.text, trunc: ev.trunc };
        view.steps.push(step);
        if (!ev.phase) lastPhaseless = step;
        continue;
      }
      if (ev.k === 'tool_call') {
        const step: Extract<TraceStep, { kind: 'tool' }> = {
          kind: 'tool',
          key,
          name: ev.name,
          summary: summarizeToolInput(ev.name, ev.input),
          input: ev.input,
          inputTrunc: ev.trunc,
          output: null,
          outputTrunc: false,
        };
        view.steps.push(step);
        const callKey = ev.cid || ev.id;
        if (callKey) toolByCall.set(callKey, step);
        const q = toolQueueByName.get(ev.name);
        if (q) q.push(step);
        else toolQueueByName.set(ev.name, [step]);
        continue;
      }
      if (ev.k === 'tool_out') {
        const callKey = ev.cid || ev.id;
        let step = callKey ? toolByCall.get(callKey) : undefined;
        if (!step) {
          const q = toolQueueByName.get(ev.name);
          step = q?.find((s) => s.output === null);
        }
        if (step && step.output === null) {
          step.output = ev.output;
          step.outputTrunc = ev.trunc;
        } else {
          view.steps.push({
            kind: 'tool',
            key,
            name: ev.name || 'tool',
            summary: '',
            input: '',
            inputTrunc: false,
            output: ev.output,
            outputTrunc: ev.trunc,
          });
        }
      }
    }

    // Older rollouts carry no message phase: promote the last phase-less update of a finished turn.
    if (!hasFinal && !live && lastPhaseless) {
      const promoted = lastPhaseless;
      view.steps = view.steps.filter((s) => s !== promoted);
      view.answer = { text: promoted.text, trunc: promoted.trunc };
    }
    views.push(view);
  });
  return views;
}
