import type { UiLayoutPrefs } from '../../../shared/types';
import { UI_PREFS_BOUNDS } from '../../../shared/ui-prefs';

/*
 * Layout is driven by the width the host gives us (Antigravity owns the side panel
 * width), plus the widths the user picked. The run panel wins over the session list:
 * it keeps the user's width, and when the list no longer fits beside it, the list hides
 * and the run panel fills the area right of the sidebar.
 */

/** Below this container width: compact top bar, and the run panel replaces the list. */
export const NARROW_MAX = 720;
export const RAIL_WIDTH = 48;
export const LIST_MIN = 360;
export const SIDEBAR = { min: 200, max: 400, default: 240, snapCollapse: 140 } as const;
export const INSPECTOR = { min: 380, max: UI_PREFS_BOUNDS.inspectorWidth.max, default: 520 } as const;
/** Arrow-key step for the resize handles. */
export const RESIZE_STEP = 16;

export const DEFAULT_LAYOUT: UiLayoutPrefs = {
  sidebar_width: SIDEBAR.default,
  sidebar_collapsed: false,
  inspector_width: INSPECTOR.default,
  inspector_maximized: false,
};

export function clamp(value: number, min: number, max: number): number {
  return Math.min(Math.max(value, min), Math.max(min, max));
}

export type SidebarMode = 'full' | 'rail' | 'none';
export type InspectorMode = 'none' | 'split' | 'maximized' | 'narrow';

export interface LayoutPlan {
  narrow: boolean;
  sidebar: SidebarMode;
  /** Rendered sidebar width (0 when hidden). */
  sidebarWidth: number;
  /** Largest width the sidebar may be dragged to right now. */
  sidebarMax: number;
  listVisible: boolean;
  inspector: InspectorMode;
  /** Rendered run panel width in split mode (0 otherwise). */
  inspectorWidth: number;
  /** Widest split run panel that still leaves LIST_MIN for the list. */
  inspectorMax: number;
  /** True when the list and the run panel can sit side by side at this width. */
  canSplit: boolean;
  /** Maximized only because the list does not fit next to the user's run panel width. */
  forcedMaximized: boolean;
}

export function computeLayout(width: number, prefs: UiLayoutPrefs, inspectorOpen: boolean): LayoutPlan {
  const w = Math.max(0, Math.floor(width));
  if (w < NARROW_MAX) {
    return {
      narrow: true,
      sidebar: 'none',
      sidebarWidth: 0,
      sidebarMax: 0,
      listVisible: !inspectorOpen,
      inspector: inspectorOpen ? 'narrow' : 'none',
      inspectorWidth: 0,
      inspectorMax: 0,
      canSplit: false,
      forcedMaximized: false,
    };
  }

  const sidebarRoom = Math.min(SIDEBAR.max, w - LIST_MIN);
  const collapsed = prefs.sidebar_collapsed;
  const sidebarWidth = collapsed ? RAIL_WIDTH : clamp(Math.round(prefs.sidebar_width), SIDEBAR.min, sidebarRoom);
  const inspectorMax = Math.min(INSPECTOR.max, w - sidebarWidth - LIST_MIN);
  const canSplit = inspectorMax >= INSPECTOR.min;
  const base = {
    narrow: false,
    sidebar: (collapsed ? 'rail' : 'full') as SidebarMode,
    sidebarWidth,
    sidebarMax: clamp(sidebarRoom, SIDEBAR.min, SIDEBAR.max),
    inspectorMax: Math.max(0, inspectorMax),
    canSplit,
  };

  if (!inspectorOpen) {
    return { ...base, listVisible: true, inspector: 'none', inspectorWidth: 0, forcedMaximized: false };
  }

  const wanted = Math.max(INSPECTOR.min, Math.round(prefs.inspector_width));
  if (prefs.inspector_maximized || !canSplit || wanted > inspectorMax) {
    return {
      ...base,
      listVisible: false,
      inspector: 'maximized',
      inspectorWidth: 0,
      forcedMaximized: !prefs.inspector_maximized,
    };
  }

  // Keep the list at LIST_MIN or wider while the sidebar is dragged in split mode.
  const sidebarMax = collapsed ? base.sidebarMax : clamp(w - LIST_MIN - wanted, sidebarWidth, SIDEBAR.max);
  return { ...base, sidebarMax, listVisible: true, inspector: 'split', inspectorWidth: wanted, forcedMaximized: false };
}

/**
 * Sidebar width from a drag. Dragging below SIDEBAR.snapCollapse collapses it to the
 * icon rail and keeps the previous width for when it is expanded again.
 */
export function sidebarFromDrag(raw: number, max: number): Partial<UiLayoutPrefs> {
  if (raw < SIDEBAR.snapCollapse) return { sidebar_collapsed: true };
  return { sidebar_collapsed: false, sidebar_width: Math.round(clamp(raw, SIDEBAR.min, max)) };
}

export function inspectorFromDrag(raw: number, max: number): Partial<UiLayoutPrefs> {
  return { inspector_width: Math.round(clamp(raw, INSPECTOR.min, max)) };
}

/** Leaves the maximized run panel and narrows it, if needed, so the list fits beside it. */
export function splitPatch(plan: LayoutPlan, prefs: UiLayoutPrefs): Partial<UiLayoutPrefs> | null {
  if (!plan.canSplit) return null;
  return {
    inspector_maximized: false,
    inspector_width: Math.round(clamp(prefs.inspector_width, INSPECTOR.min, plan.inspectorMax)),
  };
}
