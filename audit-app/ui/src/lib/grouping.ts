import type { HostKind } from '../../../shared/types';
import { shortId } from './format';
import { cleanTitle, conversationKey, hostConversationTitle, type Run, type RunStatus } from './model';

/** The list always shows one host at a time; there is no cross-host view. */
export type HostFilter = HostKind;
export type StatusFilter = 'all' | 'ok' | 'failed' | 'interrupted' | 'running';

export interface Filters {
  host: HostFilter;
  /** `null` = all projects; `''` = runs without a project path. */
  project: string | null;
  /** Rolling window in days; `null` = all time. */
  rangeDays: number | null;
  status: StatusFilter;
  query: string;
  scene: string | null;
  model: string | null;
}

export const HOST_ORDER: HostFilter[] = ['antigravity', 'claude-code', 'other'];

export const DEFAULT_FILTERS: Filters = {
  host: 'antigravity',
  project: null,
  rangeDays: 30,
  status: 'all',
  query: '',
  scene: null,
  model: null,
};

export interface ThreadGroup {
  key: string;
  sid: string;
  runs: Run[];
  latest: Run;
  title: string;
  running: boolean;
  status: RunStatus;
  firstTs: number | null;
  lastTs: number | null;
  tokens: number;
  /** Consecutive-deduplicated scene/mode chain, e.g. ['plan', 'backend', 'review.l1']. */
  chain: string[];
}

export interface ConversationGroup {
  key: string;
  /** `conversation` = grouped by host conversation; `thread` = standalone Codex thread card. */
  kind: 'conversation' | 'thread';
  host: HostKind;
  hostConvId: string;
  title: string;
  /** True when the title came from the host (Antigravity / Claude Code) rather than a run. */
  hostTitled: boolean;
  threads: ThreadGroup[];
  runCount: number;
  running: boolean;
  runningCount: number;
  status: RunStatus;
  firstTs: number | null;
  lastTs: number | null;
  tokens: number;
  projectNames: string[];
  viaAntigravity: boolean;
}

export interface ProjectSummary {
  key: string;
  name: string;
  runCount: number;
  running: boolean;
  lastTs: number | null;
}

export interface GroupingResult {
  groups: ConversationGroup[];
  visibleRuns: Run[];
  /** Runs per host, ignoring the host and project filters (the switcher always shows totals). */
  hostCounts: Record<HostFilter, number>;
  /** Running runs per host, counted like `hostCounts`; marks the host in the switcher. */
  hostRunning: Record<HostFilter, number>;
  projects: ProjectSummary[];
}

function runLastTs(run: Run, now: number): number | null {
  if (run.active) return now;
  return run.endTs ?? run.startTs;
}

function matchesQuery(run: Run, terms: string[]): boolean {
  for (const term of terms) if (!run.hay.includes(term)) return false;
  return true;
}

function aggregateStatus(runs: Run[]): RunStatus {
  if (runs.some((r) => r.active)) return 'running';
  return runs[runs.length - 1]?.status ?? 'unknown';
}

function byRecency<T extends { running: boolean; lastTs: number | null }>(a: T, b: T): number {
  if (a.running !== b.running) return a.running ? -1 : 1;
  return (b.lastTs ?? 0) - (a.lastTs ?? 0);
}

function sortChronological(runs: Run[]): Run[] {
  return runs.slice().sort((a, b) => {
    const ta = a.startTs ?? 0;
    const tb = b.startTs ?? 0;
    if (ta !== tb) return ta - tb;
    if (a.active !== b.active) return a.active ? 1 : -1;
    return a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
  });
}

export function buildThread(key: string, runs: Run[], now: number): ThreadGroup {
  const sorted = sortChronological(runs);
  const first = sorted[0];
  const latest = sorted[sorted.length - 1];
  const chain: string[] = [];
  let tokens = 0;
  let lastTs: number | null = null;
  for (const run of sorted) {
    const step = run.scene || run.mode;
    if (step && chain[chain.length - 1] !== step) chain.push(step);
    tokens += run.tokenDelta;
    const ts = runLastTs(run, now);
    if (ts !== null && (lastTs === null || ts > lastTs)) lastTs = ts;
  }
  return {
    key,
    sid: first.sid,
    runs: sorted,
    latest,
    title: first.label || cleanTitle(first.r.prompt_preview) || (first.sid ? `${shortId(first.sid)}` : first.id),
    running: sorted.some((r) => r.active),
    status: aggregateStatus(sorted),
    firstTs: first.startTs,
    lastTs,
    tokens,
    chain,
  };
}

function conversationTitle(runs: Run[]): { title: string; hostTitled: boolean } {
  let best: { ts: number; title: string } | null = null;
  for (const run of runs) {
    const title = hostConversationTitle(run.r, run.host);
    if (!title) continue;
    const ts = run.startTs ?? 0;
    if (!best || ts >= best.ts) best = { ts, title };
  }
  if (best) return { title: best.title, hostTitled: true };
  const first = sortChronological(runs)[0];
  const derived = first.label || cleanTitle(first.r.prompt_preview);
  if (derived) return { title: derived, hostTitled: false };
  const project = first.projectName;
  const id = shortId(first.hostConvId || first.sid || first.id);
  return { title: project ? `${project} · ${id}` : id, hostTitled: false };
}

export function groupRuns(runs: Run[], now: number): ConversationGroup[] {
  const convBuckets = new Map<string, Run[]>();
  const looseThreads = new Map<string, Run[]>();
  for (const run of runs) {
    const ck = conversationKey(run);
    if (ck) {
      const list = convBuckets.get(ck);
      if (list) list.push(run);
      else convBuckets.set(ck, [run]);
    } else {
      const list = looseThreads.get(run.threadKey);
      if (list) list.push(run);
      else looseThreads.set(run.threadKey, [run]);
    }
  }

  const groups: ConversationGroup[] = [];
  for (const [key, convRuns] of convBuckets) {
    const threadBuckets = new Map<string, Run[]>();
    for (const run of convRuns) {
      const list = threadBuckets.get(run.threadKey);
      if (list) list.push(run);
      else threadBuckets.set(run.threadKey, [run]);
    }
    const threads = [...threadBuckets.entries()].map(([tk, tr]) => buildThread(tk, tr, now)).sort(byRecency);
    const { title, hostTitled } = conversationTitle(convRuns);
    groups.push(makeGroup(key, 'conversation', convRuns, threads, title, hostTitled));
  }
  for (const [key, threadRuns] of looseThreads) {
    const thread = buildThread(key, threadRuns, now);
    groups.push(makeGroup(`thread:${key}`, 'thread', threadRuns, [thread], thread.title, false));
  }
  return groups.sort(byRecency);
}

function makeGroup(
  key: string,
  kind: ConversationGroup['kind'],
  runs: Run[],
  threads: ThreadGroup[],
  title: string,
  hostTitled: boolean,
): ConversationGroup {
  const projectNames: string[] = [];
  for (const run of runs) {
    const name = run.projectName;
    if (name && !projectNames.includes(name)) projectNames.push(name);
  }
  let firstTs: number | null = null;
  let lastTs: number | null = null;
  let tokens = 0;
  for (const th of threads) {
    if (th.firstTs !== null && (firstTs === null || th.firstTs < firstTs)) firstTs = th.firstTs;
    if (th.lastTs !== null && (lastTs === null || th.lastTs > lastTs)) lastTs = th.lastTs;
    tokens += th.tokens;
  }
  const runningCount = runs.filter((r) => r.active).length;
  const latestThread = threads.slice().sort((a, b) => (b.lastTs ?? 0) - (a.lastTs ?? 0))[0];
  return {
    key,
    kind,
    host: runs[0].host,
    hostConvId: runs[0].hostConvId,
    title,
    hostTitled,
    threads,
    runCount: runs.length,
    running: runningCount > 0,
    runningCount,
    status: runningCount > 0 ? 'running' : (latestThread?.status ?? 'unknown'),
    firstTs,
    lastTs,
    tokens,
    projectNames,
    viaAntigravity: runs.some((r) => r.viaAntigravity),
  };
}

/**
 * Applies filters in a fixed order and derives counts for the host switcher and project list.
 * Host counts ignore both the host and the project filter; project counts respect the host filter only.
 */
export function applyFilters(runs: Run[], filters: Filters, now: number): GroupingResult {
  const terms = filters.query.trim().toLowerCase().split(/\s+/).filter(Boolean);
  const cutoff = filters.rangeDays ? now - filters.rangeDays * 86_400_000 : null;

  const scoped = runs.filter((run) => {
    if (cutoff !== null && !run.active) {
      const ts = runLastTs(run, now);
      if (ts === null || ts < cutoff) return false;
    }
    if (filters.status !== 'all' && run.status !== filters.status) return false;
    if (filters.scene !== null && (run.scene || '') !== filters.scene) return false;
    if (filters.model !== null && (run.model || '') !== filters.model) return false;
    if (terms.length > 0 && !matchesQuery(run, terms)) return false;
    return true;
  });

  const inProject = (run: Run) => filters.project === null || run.projectKey === filters.project;

  const hostCounts: Record<HostFilter, number> = { antigravity: 0, 'claude-code': 0, other: 0 };
  const hostRunning: Record<HostFilter, number> = { antigravity: 0, 'claude-code': 0, other: 0 };
  const projectMap = new Map<string, ProjectSummary>();
  const visibleRuns: Run[] = [];

  for (const run of scoped) {
    hostCounts[run.host] += 1;
    if (run.active) hostRunning[run.host] += 1;
    if (run.host === filters.host) {
      const key = run.projectKey;
      const ts = runLastTs(run, now);
      const summary = projectMap.get(key);
      if (summary) {
        summary.runCount += 1;
        summary.running = summary.running || run.active;
        if (ts !== null && (summary.lastTs === null || ts > summary.lastTs)) summary.lastTs = ts;
      } else {
        projectMap.set(key, { key, name: run.projectName, runCount: 1, running: run.active, lastTs: ts });
      }
      if (inProject(run)) visibleRuns.push(run);
    }
  }

  const projects = [...projectMap.values()].sort((a, b) => {
    if (a.running !== b.running) return a.running ? -1 : 1;
    return (b.lastTs ?? 0) - (a.lastTs ?? 0);
  });

  return { groups: groupRuns(visibleRuns, now), visibleRuns, hostCounts, hostRunning, projects };
}

/** Host of the most recently started run (running runs first); used to pick a starting host. */
export function latestHost(runs: Run[]): HostFilter | null {
  let best: Run | null = null;
  for (const run of runs) {
    if (!best || (run.active && !best.active) || (run.active === best.active && (run.startTs ?? 0) > (best.startTs ?? 0))) best = run;
  }
  return best?.host ?? null;
}

/** All runs (unfiltered) of the Codex thread a run belongs to, oldest first. */
export function threadRunsFor(runs: Run[], run: Run): Run[] {
  return sortChronological(runs.filter((r) => r.threadKey === run.threadKey));
}
