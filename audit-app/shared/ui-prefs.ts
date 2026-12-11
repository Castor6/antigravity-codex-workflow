/**
 * Viewer preferences shared by the MCP server (`ui_prefs_get` / `ui_prefs_save`,
 * stored in `~/.codex-worker/ui-prefs.json`) and the UI (which also keeps them in
 * `localStorage` in standalone `--serve` mode).
 */
import type { UiLayoutPrefs, UiPrefs, UiSurface } from './types';

export const UI_SURFACES: readonly UiSurface[] = ['aux_pane', 'global', 'standalone'];

/** Sanity bounds for stored widths. The UI applies its own, tighter clamps on top. */
export const UI_PREFS_BOUNDS = {
  sidebarWidth: { min: 120, max: 800 },
  inspectorWidth: { min: 240, max: 4000 },
} as const;

export function isUiSurface(value: unknown): value is UiSurface {
  return typeof value === 'string' && (UI_SURFACES as readonly string[]).includes(value);
}

function intInRange(value: unknown, range: { min: number; max: number }): number | null {
  return typeof value === 'number' && Number.isInteger(value) && value >= range.min && value <= range.max ? value : null;
}

/** Returns the layout entry when every field is present and valid, otherwise null. */
export function parseUiLayoutPrefs(raw: unknown): UiLayoutPrefs | null {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
  const o = raw as Record<string, unknown>;
  const sidebarWidth = intInRange(o.sidebar_width, UI_PREFS_BOUNDS.sidebarWidth);
  const inspectorWidth = intInRange(o.inspector_width, UI_PREFS_BOUNDS.inspectorWidth);
  if (sidebarWidth === null || inspectorWidth === null) return null;
  if (typeof o.sidebar_collapsed !== 'boolean' || typeof o.inspector_maximized !== 'boolean') return null;
  return {
    sidebar_width: sidebarWidth,
    sidebar_collapsed: o.sidebar_collapsed,
    inspector_width: inspectorWidth,
    inspector_maximized: o.inspector_maximized,
  };
}

export function emptyUiPrefs(): UiPrefs {
  return { version: 1, layout: {} };
}

/** Keeps only the valid entries of a stored or received preferences object. */
export function normalizeUiPrefs(raw: unknown): UiPrefs {
  const prefs = emptyUiPrefs();
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return prefs;
  const layout = (raw as Record<string, unknown>).layout;
  if (!layout || typeof layout !== 'object' || Array.isArray(layout)) return prefs;
  for (const surface of UI_SURFACES) {
    const entry = parseUiLayoutPrefs((layout as Record<string, unknown>)[surface]);
    if (entry) prefs.layout[surface] = entry;
  }
  return prefs;
}
