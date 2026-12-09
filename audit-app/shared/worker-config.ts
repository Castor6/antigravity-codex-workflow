/**
 * Pure (I/O-free) helpers for `~/.codex-worker/config.toml`.
 *
 * The parser intentionally mirrors the minimal line-based readers used by
 * `run_codex.sh` (`read_config_value`, awk) and `run_codex.ps1` (`Read-ConfigToml`):
 * - section names are literal strings (`[review.l1]` is NOT a dotted TOML table);
 * - keys before the first section header belong to `[default]`;
 * - the last assignment of a key within a section wins;
 * - single/double quoted values and inline `#` comments are supported.
 *
 * The editor rewrites only the targeted lines so user comments and layout survive.
 */
import type {
  WorkerConfigChange,
  WorkerConfigKey,
  WorkerConfigScene,
  WorkerConfigWorkflowScene,
  WorkerSceneConfig,
  WorkerAuditConfig,
} from './types';

export const WORKER_CONFIG_SCENES: readonly WorkerConfigScene[] = [
  'default',
  'plan',
  'backend',
  'review.l1',
  'review.l2',
  'review.l3',
  'imagegen',
];

export const WORKFLOW_SCENES: readonly WorkerConfigWorkflowScene[] = [
  'plan',
  'backend',
  'review.l1',
  'review.l2',
  'review.l3',
  'imagegen',
];

/** Built-in scene effort defaults (keep in sync with run_codex.sh / run_codex.ps1). */
export const BUILTIN_SCENE_EFFORT: Record<WorkerConfigWorkflowScene, string> = {
  plan: 'xhigh',
  backend: 'high',
  'review.l1': 'high',
  'review.l2': 'xhigh',
  'review.l3': 'max',
  imagegen: 'medium',
};

export const ALLOWED_EFFORTS: readonly string[] = ['low', 'medium', 'high', 'xhigh', 'max', 'ultra'];
export const AUDIT_MODES: readonly string[] = ['off', 'index', 'full'];
export const AUDIT_RAW_LOG_MODES: readonly string[] = ['always', 'on-error', 'never'];
export const MODEL_SLUG_RE = /^[A-Za-z0-9][A-Za-z0-9._:/-]{0,63}$/;
export const MAX_CONFIG_CHANGES = 32;

export interface ParsedWorkerConfig {
  scenes: Record<WorkerConfigScene, WorkerSceneConfig>;
  audit: WorkerAuditConfig;
}

interface LineInfo {
  /** Section in effect for this line (header lines carry their own name). */
  section: string;
  kind: 'blank' | 'comment' | 'header' | 'kv' | 'other';
  key?: string;
  /** End index (exclusive) of the value token within the raw line. */
  valueEnd?: number;
}

function parseValueToken(raw: string, start: number): { value: string; end: number } {
  let i = start;
  while (i < raw.length && (raw[i] === ' ' || raw[i] === '\t')) i += 1;
  if (i >= raw.length) return { value: '', end: i };
  const q = raw[i];
  if (q === '"' || q === "'") {
    let out = '';
    let esc = false;
    for (let j = i + 1; j < raw.length; j += 1) {
      const c = raw[j];
      if (q === '"' && esc) {
        out += c === 'n' ? '\n' : c === 't' ? '\t' : c;
        esc = false;
      } else if (q === '"' && c === '\\') {
        esc = true;
      } else if (c === q) {
        return { value: out, end: j + 1 };
      } else {
        out += c;
      }
    }
    return { value: out, end: raw.length };
  }
  const hash = raw.indexOf('#', i);
  let end = hash >= 0 ? hash : raw.length;
  while (end > i && (raw[end - 1] === ' ' || raw[end - 1] === '\t')) end -= 1;
  return { value: raw.slice(i, end).trim(), end };
}

function analyzeLines(lines: string[]): { infos: LineInfo[]; values: Map<string, string> } {
  const infos: LineInfo[] = [];
  const values = new Map<string, string>();
  let section = 'default';
  for (const raw of lines) {
    const line = raw.trim();
    if (!line) {
      infos.push({ section, kind: 'blank' });
      continue;
    }
    if (line.startsWith('#')) {
      infos.push({ section, kind: 'comment' });
      continue;
    }
    if (line.startsWith('[')) {
      const end = line.indexOf(']');
      if (end > 0) section = line.slice(1, end).trim();
      infos.push({ section, kind: 'header' });
      continue;
    }
    const eqRaw = raw.indexOf('=');
    const eqTrim = line.indexOf('=');
    if (eqTrim > 0 && eqRaw >= 0) {
      const key = raw.slice(0, eqRaw).trim();
      const token = parseValueToken(raw, eqRaw + 1);
      infos.push({ section, kind: 'kv', key, valueEnd: token.end });
      values.set(`${section}\u0000${key}`, token.value);
      continue;
    }
    infos.push({ section, kind: 'other' });
  }
  return { infos, values };
}

function splitText(text: string): { lines: string[]; bom: boolean; eol: string; trailingNewline: boolean } {
  const bom = text.charCodeAt(0) === 0xfeff;
  const body = bom ? text.slice(1) : text;
  const eol = body.includes('\r\n') ? '\r\n' : '\n';
  const trailingNewline = body.length === 0 || /\r?\n$/.test(body);
  const lines = body.split(/\r?\n/);
  if (trailingNewline && lines.length > 0 && lines[lines.length - 1] === '') lines.pop();
  return { lines, bom, eol, trailingNewline };
}

function joinText(lines: string[], bom: boolean, eol: string, trailingNewline: boolean): string {
  const body = lines.join(eol) + (trailingNewline && lines.length > 0 ? eol : '');
  return (bom ? '﻿' : '') + body;
}

export function emptyParsedConfig(): ParsedWorkerConfig {
  const scenes = {} as Record<WorkerConfigScene, WorkerSceneConfig>;
  for (const scene of WORKER_CONFIG_SCENES) scenes[scene] = { model: '', effort: '' };
  return { scenes, audit: { mode: '', raw_log: '', retention_days: '', dir: '' } };
}

export function parseWorkerConfig(text: string): ParsedWorkerConfig {
  const { lines } = splitText(text);
  const { values } = analyzeLines(lines);
  const get = (section: string, key: string) => values.get(`${section}\u0000${key}`) ?? '';
  const parsed = emptyParsedConfig();
  for (const scene of WORKER_CONFIG_SCENES) {
    parsed.scenes[scene] = { model: get(scene, 'model'), effort: get(scene, 'effort') };
  }
  parsed.audit = {
    mode: get('audit', 'mode'),
    raw_log: get('audit', 'raw_log'),
    retention_days: get('audit', 'retention_days'),
    dir: get('audit', 'dir'),
  };
  return parsed;
}

/** Throws an Error with a user-facing message when a change is not allowed. */
export function validateConfigChange(change: WorkerConfigChange): void {
  const { section, key, value } = change;
  if (typeof value !== 'string') throw new Error(`invalid value for ${section}.${key}`);
  if (section === 'audit') {
    if (key === 'mode') {
      if (value !== '' && !AUDIT_MODES.includes(value)) throw new Error(`audit.mode must be one of ${AUDIT_MODES.join('|')}`);
      return;
    }
    if (key === 'raw_log') {
      if (value !== '' && !AUDIT_RAW_LOG_MODES.includes(value)) {
        throw new Error(`audit.raw_log must be one of ${AUDIT_RAW_LOG_MODES.join('|')}`);
      }
      return;
    }
    if (key === 'retention_days') {
      if (value !== '' && !/^(0|[1-9][0-9]{0,5})$/.test(value)) {
        throw new Error('audit.retention_days must be an integer between 0 and 999999');
      }
      return;
    }
    throw new Error(`audit.${key} cannot be edited here`);
  }
  if (!WORKER_CONFIG_SCENES.includes(section)) throw new Error(`unknown section '${section}'`);
  if (key === 'model') {
    if (value !== '' && !MODEL_SLUG_RE.test(value)) {
      throw new Error(`${section}.model must match ${MODEL_SLUG_RE.source}`);
    }
    return;
  }
  if (key === 'effort') {
    if (value !== '' && !ALLOWED_EFFORTS.includes(value)) {
      throw new Error(`${section}.effort must be one of ${ALLOWED_EFFORTS.join('|')}`);
    }
    return;
  }
  throw new Error(`${section}.${key} is not an editable key`);
}

function formatValue(key: WorkerConfigKey, value: string): string {
  if (key === 'retention_days') return value === '' ? '0' : value;
  return `"${value}"`;
}

function applyOne(lines: string[], change: WorkerConfigChange): string[] {
  const { infos } = analyzeLines(lines);
  const newValue = formatValue(change.key, change.value);
  let lastKv = -1;
  for (let i = 0; i < infos.length; i += 1) {
    const info = infos[i];
    if (info.kind === 'kv' && info.section === change.section && info.key === change.key) lastKv = i;
  }
  if (lastKv >= 0) {
    const raw = lines[lastKv];
    const indent = /^\s*/.exec(raw)?.[0] ?? '';
    // Keep whatever followed the old value token (spacing + inline comment).
    const rest = raw.slice(infos[lastKv].valueEnd ?? raw.length);
    const out = lines.slice();
    out[lastKv] = `${indent}${change.key} = ${newValue}${rest}`;
    return out;
  }
  let lastHeader = -1;
  for (let i = 0; i < infos.length; i += 1) {
    if (infos[i].kind === 'header' && infos[i].section === change.section) lastHeader = i;
  }
  const newLine = `${change.key} = ${newValue}`;
  if (lastHeader >= 0) {
    let insertAt = lastHeader + 1;
    for (let i = lastHeader + 1; i < infos.length && infos[i].kind !== 'header'; i += 1) {
      if (infos[i].kind === 'kv') insertAt = i + 1;
    }
    const out = lines.slice();
    out.splice(insertAt, 0, newLine);
    return out;
  }
  const out = lines.slice();
  if (out.length > 0 && out[out.length - 1].trim() !== '') out.push('');
  out.push(`[${change.section}]`, newLine);
  return out;
}

/**
 * Applies validated changes to the raw config text, preserving comments, BOM,
 * line endings, and every untouched line.
 */
export function applyConfigChanges(text: string, changes: WorkerConfigChange[]): string {
  if (!Array.isArray(changes) || changes.length === 0) throw new Error('no changes to apply');
  if (changes.length > MAX_CONFIG_CHANGES) throw new Error(`at most ${MAX_CONFIG_CHANGES} changes per save`);
  for (const change of changes) validateConfigChange(change);
  const split = splitText(text);
  let lines = split.lines;
  for (const change of changes) lines = applyOne(lines, change);
  return joinText(lines, split.bom, split.eol, true);
}

export type EffectiveSource = 'scene' | 'default' | 'builtin' | 'codex' | 'none';

export interface EffectiveValue {
  value: string;
  source: EffectiveSource;
}

/**
 * Resolves what the wrapper will use for a scene when the agent passes only `--scene`
 * (no `--model`/`--effort`), ignoring agent-shell env overrides the server cannot observe
 * (`CODEX_WORKER_MODEL` / `CODEX_WORKER_EFFORT`).
 */
export function resolveEffective(
  scenes: Record<WorkerConfigScene, WorkerSceneConfig>,
  scene: WorkerConfigScene,
  codexDefaults: { model: string; effort: string },
): { model: EffectiveValue; effort: EffectiveValue } {
  const def = scenes.default ?? { model: '', effort: '' };
  const own = scene === 'default' ? { model: '', effort: '' } : (scenes[scene] ?? { model: '', effort: '' });
  let model: EffectiveValue;
  if (own.model) model = { value: own.model, source: 'scene' };
  else if (def.model) model = { value: def.model, source: 'default' };
  else if (codexDefaults.model) model = { value: codexDefaults.model, source: 'codex' };
  else model = { value: '', source: 'none' };

  let effort: EffectiveValue;
  if (own.effort) effort = { value: own.effort, source: 'scene' };
  else if (def.effort) effort = { value: def.effort, source: 'default' };
  else if (scene !== 'default' && BUILTIN_SCENE_EFFORT[scene]) effort = { value: BUILTIN_SCENE_EFFORT[scene], source: 'builtin' };
  else if (codexDefaults.effort) effort = { value: codexDefaults.effort, source: 'codex' };
  else effort = { value: '', source: 'none' };
  return { model, effort };
}

/** Reads top-level `model` / `model_reasoning_effort` from Codex's own `config.toml`. */
export function parseCodexTopLevel(text: string): { model: string; effort: string } {
  const { lines } = splitText(text);
  let model = '';
  let effort = '';
  for (const raw of lines) {
    const line = raw.trim();
    if (!line || line.startsWith('#')) continue;
    if (line.startsWith('[')) break;
    const eq = raw.indexOf('=');
    if (eq <= 0) continue;
    const key = raw.slice(0, eq).trim();
    if (key !== 'model' && key !== 'model_reasoning_effort') continue;
    const { value } = parseValueToken(raw, eq + 1);
    if (key === 'model') model = value;
    else effort = value;
  }
  return { model, effort };
}
