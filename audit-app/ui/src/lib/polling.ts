import { useCallback, useEffect, useRef, useState } from 'react';
import type { AuditOverviewResponse, AuditRunDetail, TraceEvent, TraceUsage } from '../../../shared/types';
import type { AuditDataSource } from './adapter';

/** Cadences (ms). Kept in one place so the auto-refresh policy is easy to audit. */
export const POLL = {
  overviewActive: 2_000,
  overviewIdle: 5_000,
  overviewDormant: 15_000,
  /** Idle time without any change before the overview backs off to the dormant cadence. */
  dormantAfter: 10 * 60_000,
  runActive: 1_500,
  backoffBase: 2_000,
  backoffMax: 30_000,
  initialTraceChunks: 6,
} as const;

function isVisible(): boolean {
  return typeof document === 'undefined' || document.visibilityState !== 'hidden';
}

function backoff(failures: number): number {
  return Math.min(POLL.backoffMax, POLL.backoffBase * 2 ** Math.max(0, failures - 1));
}

/**
 * Wakes `run` on visibility/focus changes. Returns a cleanup function.
 */
function onWake(run: () => void): () => void {
  const onVisibility = () => {
    if (isVisible()) run();
  };
  window.addEventListener('focus', run);
  document.addEventListener('visibilitychange', onVisibility);
  return () => {
    window.removeEventListener('focus', run);
    document.removeEventListener('visibilitychange', onVisibility);
  };
}

export interface OverviewState {
  overview: AuditOverviewResponse | null;
  /** Error from the very first load (shown as a full-pane message). */
  initialError: string | null;
  /** Consecutive background failures (UI shows "reconnecting" after a few). */
  failures: number;
  lastUpdated: number | null;
}

/**
 * Sequential adaptive overview polling: the next request is scheduled only after the
 * previous one settles, so at most one overview call is ever in flight.
 */
export function useOverviewPolling(source: AuditDataSource | null): OverviewState {
  const [state, setState] = useState<OverviewState>({ overview: null, initialError: null, failures: 0, lastUpdated: null });

  useEffect(() => {
    if (!source) return;
    let cancelled = false;
    let timer: ReturnType<typeof setTimeout> | null = null;
    let inFlight = false;
    let rerun = false;
    let failures = 0;
    let loadedOnce = false;
    let lastChangeAt = Date.now();
    let lastRecords: unknown = null;
    let lastActiveSig = '';
    let lastActiveCount = 0;

    const schedule = (ms: number) => {
      if (timer) clearTimeout(timer);
      timer = setTimeout(tick, ms);
    };

    const nextDelay = () => {
      if (failures > 0) return backoff(failures);
      if (lastActiveCount > 0) return POLL.overviewActive;
      return Date.now() - lastChangeAt > POLL.dormantAfter ? POLL.overviewDormant : POLL.overviewIdle;
    };

    async function tick() {
      timer = null;
      if (cancelled) return;
      if (!isVisible()) return; // Resumed by onWake.
      if (inFlight) {
        rerun = true;
        return;
      }
      inFlight = true;
      try {
        const data = await source!.getOverview();
        if (cancelled) return;
        const activeSig = data.active_runs.map((r) => `${r.run_id}:${r.session_id ?? ''}`).join('|');
        if (data.records !== lastRecords || activeSig !== lastActiveSig) lastChangeAt = Date.now();
        lastRecords = data.records;
        lastActiveSig = activeSig;
        lastActiveCount = data.active_runs.length;
        failures = 0;
        loadedOnce = true;
        setState({ overview: data, initialError: null, failures: 0, lastUpdated: Date.now() });
      } catch (err) {
        if (cancelled) return;
        failures += 1;
        const message = err instanceof Error ? err.message : String(err);
        // Background failures (including host-aborted calls) never replace data with an error pane.
        setState((prev) => ({
          ...prev,
          failures,
          initialError: loadedOnce ? prev.initialError : message,
        }));
      } finally {
        inFlight = false;
      }
      if (cancelled) return;
      if (rerun) {
        rerun = false;
        schedule(0);
      } else {
        schedule(nextDelay());
      }
    }

    const wake = () => {
      lastChangeAt = Date.now();
      schedule(0);
    };
    const offWake = onWake(wake);
    schedule(0);
    return () => {
      cancelled = true;
      if (timer) clearTimeout(timer);
      offWake();
    };
  }, [source]);

  return state;
}

export interface TraceState {
  status: 'idle' | 'loading' | 'ready' | 'error';
  events: TraceEvent[];
  usage: TraceUsage | null;
  offset: number;
  hasMore: boolean;
  found: boolean;
  enabled: boolean;
  reason: string;
  error: string | null;
}

const EMPTY_TRACE: TraceState = {
  status: 'idle',
  events: [],
  usage: null,
  offset: 0,
  hasMore: false,
  found: false,
  enabled: true,
  reason: '',
  error: null,
};

export interface RunLiveState {
  detail: AuditRunDetail | null;
  detailError: string | null;
  trace: TraceState;
  loadMoreTrace: () => void;
}

/**
 * Loads detail + trace for the selected run. While the run is active (and alive) both are
 * refreshed sequentially every ~1.5s with incremental trace offsets; when the run finishes,
 * one final refresh is made and polling stops.
 */
export function useRunLive(source: AuditDataSource | null, runId: string | null, active: boolean): RunLiveState {
  const [detail, setDetail] = useState<AuditRunDetail | null>(null);
  const [detailError, setDetailError] = useState<string | null>(null);
  const [trace, setTrace] = useState<TraceState>(EMPTY_TRACE);
  const traceRef = useRef<TraceState>(EMPTY_TRACE);
  const busyRef = useRef(false);
  const runRef = useRef<string | null>(null);
  const wasActiveRef = useRef(false);

  const commitTrace = useCallback((next: TraceState) => {
    traceRef.current = next;
    setTrace(next);
  }, []);

  const fetchTrace = useCallback(
    async (id: string, maxChunks: number) => {
      if (!source) return;
      let cur = traceRef.current;
      for (let i = 0; i < maxChunks; i += 1) {
        const chunk = await source.getTraceChunk(id, cur.offset);
        if (runRef.current !== id) return;
        const base = chunk.reset ? [] : cur.events;
        cur = {
          status: 'ready',
          events: chunk.events.length ? base.concat(chunk.events) : base,
          usage: chunk.usage ?? cur.usage,
          offset: chunk.offset,
          hasMore: chunk.has_more,
          found: chunk.found,
          enabled: chunk.enabled,
          reason: chunk.reason,
          error: null,
        };
        commitTrace(cur);
        if (!chunk.has_more) break;
      }
    },
    [commitTrace, source],
  );

  // Reset and load on run change.
  useEffect(() => {
    runRef.current = runId;
    wasActiveRef.current = false;
    setDetail(null);
    setDetailError(null);
    commitTrace(runId ? { ...EMPTY_TRACE, status: 'loading' } : EMPTY_TRACE);
    if (!source || !runId) return;
    let cancelled = false;
    (async () => {
      busyRef.current = true;
      try {
        const d = await source.getRunDetail(runId);
        if (!cancelled && runRef.current === runId) setDetail(d);
      } catch (err) {
        if (!cancelled) setDetailError(err instanceof Error ? err.message : String(err));
      }
      try {
        await fetchTrace(runId, POLL.initialTraceChunks);
      } catch (err) {
        if (!cancelled && runRef.current === runId) {
          commitTrace({ ...traceRef.current, status: 'error', error: err instanceof Error ? err.message : String(err) });
        }
      } finally {
        busyRef.current = false;
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [commitTrace, fetchTrace, runId, source]);

  // Live loop while active; one final refresh when it stops being active.
  useEffect(() => {
    if (!source || !runId) return;
    let cancelled = false;
    let timer: ReturnType<typeof setTimeout> | null = null;
    let failures = 0;

    const refresh = async () => {
      const d = await source.getRunDetail(runId);
      if (cancelled || runRef.current !== runId) return d;
      setDetail(d);
      await fetchTrace(runId, 2);
      return d;
    };

    if (!active) {
      if (wasActiveRef.current) {
        wasActiveRef.current = false;
        // Final snapshot after completion (output.md / final trace turn now exist).
        refresh().catch(() => {});
      }
      return () => {
        cancelled = true;
      };
    }
    wasActiveRef.current = true;

    const tick = async () => {
      timer = null;
      if (cancelled) return;
      if (!isVisible()) return;
      if (busyRef.current) {
        timer = setTimeout(tick, 300);
        return;
      }
      busyRef.current = true;
      let stop = false;
      try {
        const d = await refresh();
        failures = 0;
        if (d && d.active && !d.alive) stop = true; // Stale wrapper: stop polling.
      } catch {
        failures += 1;
      } finally {
        busyRef.current = false;
      }
      if (cancelled || stop) return;
      timer = setTimeout(tick, failures > 0 ? backoff(failures) : POLL.runActive);
    };

    const wake = () => {
      if (timer) clearTimeout(timer);
      timer = setTimeout(tick, 0);
    };
    const offWake = onWake(wake);
    timer = setTimeout(tick, POLL.runActive);
    return () => {
      cancelled = true;
      if (timer) clearTimeout(timer);
      offWake();
    };
  }, [active, fetchTrace, runId, source]);

  const loadMoreTrace = useCallback(() => {
    if (!runId || busyRef.current) return;
    busyRef.current = true;
    fetchTrace(runId, 2)
      .catch(() => {})
      .finally(() => {
        busyRef.current = false;
      });
  }, [fetchTrace, runId]);

  return { detail, detailError, trace, loadMoreTrace };
}

/** Re-renders every `intervalMs` (for live elapsed timers / relative times). No network. */
export function useNow(intervalMs: number, enabled = true): number {
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    if (!enabled) return;
    const id = setInterval(() => {
      if (isVisible()) setNow(Date.now());
    }, intervalMs);
    return () => clearInterval(id);
  }, [enabled, intervalMs]);
  return now;
}
