import os from 'node:os';
import path from 'node:path';
import type { UiLayoutPrefs, UiPrefs, UiSurface } from '../shared/types.js';
import { emptyUiPrefs, isUiSurface, normalizeUiPrefs, parseUiLayoutPrefs } from '../shared/ui-prefs.js';
import { expandTilde, readSmallFile, stripBom, writeFileAtomic } from './fs-util.js';

const PREFS_MAX_BYTES = 65_536;

/** `--prefs <path>` (tests) or `~/.codex-worker/ui-prefs.json`. */
export function resolveUiPrefsPath(explicit?: string): string {
  if (explicit) return path.resolve(expandTilde(explicit));
  return path.join(os.homedir(), '.codex-worker', 'ui-prefs.json');
}

/** Viewer preferences, one layout per surface. Unreadable or invalid content reads as empty. */
export class UiPrefsStore {
  readonly path: string;

  constructor(explicitPath?: string) {
    this.path = resolveUiPrefsPath(explicitPath);
  }

  private readRaw(): Record<string, unknown> | null {
    const buf = readSmallFile(this.path, PREFS_MAX_BYTES);
    if (!buf) return null;
    try {
      const data: unknown = JSON.parse(stripBom(buf.toString('utf8')));
      return data && typeof data === 'object' && !Array.isArray(data) ? (data as Record<string, unknown>) : null;
    } catch {
      return null;
    }
  }

  read(): UiPrefs {
    const raw = this.readRaw();
    return raw ? normalizeUiPrefs(raw) : emptyUiPrefs();
  }

  /** Replaces one surface's layout and keeps everything else in the file, including keys this version does not know. */
  saveLayout(surface: UiSurface, layout: UiLayoutPrefs): UiPrefs {
    if (!isUiSurface(surface)) throw new Error(`INVALID_ARGUMENT: unknown surface ${String(surface)}`);
    const entry = parseUiLayoutPrefs(layout);
    if (!entry) throw new Error('INVALID_ARGUMENT: layout fields are missing or out of range');
    const raw = this.readRaw() ?? {};
    const prevLayout = raw.layout && typeof raw.layout === 'object' && !Array.isArray(raw.layout) ? raw.layout : {};
    const next = { ...raw, version: 1, layout: { ...prevLayout, [surface]: entry } };
    try {
      writeFileAtomic(this.path, `${JSON.stringify(next, null, 2)}\n`);
    } catch (err) {
      throw new Error(`IO: failed to write ${this.path}: ${err instanceof Error ? err.message : String(err)}`);
    }
    return normalizeUiPrefs(next);
  }
}
