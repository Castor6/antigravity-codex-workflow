import { useCallback, useEffect, useRef, useState } from 'react';
import type { UiLayoutPrefs, UiSurface } from '../../../shared/types';
import type { AuditDataSource } from './adapter';
import { DEFAULT_LAYOUT } from './layout';

const SAVE_DELAY_MS = 300;

export interface LayoutPrefsApi {
  layout: UiLayoutPrefs;
  /** Applies a change; `persist: false` while dragging, then call `commit()` once on release. */
  update: (patch: Partial<UiLayoutPrefs>, persist?: boolean) => void;
  commit: () => void;
}

/**
 * The layout of one surface. Loaded once; saved shortly after each change because
 * Antigravity gives no teardown notice. Failures (e.g. an older MCP server without
 * `ui_prefs_*`) leave the layout in memory only.
 */
export function useLayoutPrefs(source: AuditDataSource | null, surface: UiSurface): LayoutPrefsApi {
  const [layout, setLayout] = useState<UiLayoutPrefs>(DEFAULT_LAYOUT);
  const latest = useRef(layout);
  const touched = useRef(false);
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);

  useEffect(() => {
    if (!source) return;
    let cancelled = false;
    source
      .getUiPrefs()
      .then((prefs) => {
        const saved = prefs.layout[surface];
        // A change made before loading finished wins over the stored layout.
        if (cancelled || touched.current || !saved) return;
        latest.current = saved;
        setLayout(saved);
      })
      .catch(() => {});
    return () => {
      cancelled = true;
    };
  }, [source, surface]);

  // Flush a pending save if the view goes away first.
  useEffect(
    () => () => {
      if (!timer.current) return;
      clearTimeout(timer.current);
      timer.current = null;
      source?.saveUiPrefs(surface, latest.current).catch(() => {});
    },
    [source, surface],
  );

  const commit = useCallback(() => {
    if (!source) return;
    if (timer.current) clearTimeout(timer.current);
    timer.current = setTimeout(() => {
      timer.current = null;
      source.saveUiPrefs(surface, latest.current).catch(() => {});
    }, SAVE_DELAY_MS);
  }, [source, surface]);

  const update = useCallback(
    (patch: Partial<UiLayoutPrefs>, persist = true) => {
      touched.current = true;
      const next = { ...latest.current, ...patch };
      latest.current = next;
      setLayout(next);
      if (persist) commit();
    },
    [commit],
  );

  return { layout, update, commit };
}
