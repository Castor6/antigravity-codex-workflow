import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import type {
  CodexModelInfo,
  WorkerConfigSaveRequest,
  WorkerConfigSnapshot,
} from '../shared/types.js';
import {
  ALLOWED_EFFORTS,
  BUILTIN_SCENE_EFFORT,
  applyConfigChanges,
  parseCodexTopLevel,
  parseWorkerConfig,
} from '../shared/worker-config.js';
// Bundled as text by esbuild (`loader: { '.toml': 'text' }`) so a fresh file keeps the documented template.
import CONFIG_TEMPLATE from '../../skills/codex-worker/config.example.toml';

const CONFIG_MAX_BYTES = 262_144;
const MODELS_CACHE_MAX_BYTES = 4_194_304;
const MISSING_ETAG = 'missing';

export class WorkerConfigError extends Error {
  readonly code: 'INVALID_ARGUMENT' | 'CONFLICT' | 'DISABLED' | 'IO';

  constructor(code: WorkerConfigError['code'], message: string) {
    super(message);
    this.code = code;
  }
}

export interface WorkerConfigStoreOptions {
  /** Explicit config path (tests). Overrides `CODEX_WORKER_CONFIG` and the home default. */
  configPath?: string;
  /** Explicit Codex home (tests). Overrides `CODEX_HOME` and `~/.codex`. */
  codexHome?: string;
}

function expandTilde(input: string): string {
  const home = os.homedir();
  if (input === '~') return home;
  if (input.startsWith('~/') || input.startsWith('~\\')) return path.join(home, input.slice(2));
  return input;
}

/**
 * Mirrors the wrappers: `CODEX_WORKER_CONFIG` (when set, even to empty) wins;
 * an empty value disables the config file entirely.
 */
export function resolveWorkerConfigPath(explicit?: string): { path: string; disabled: boolean } {
  if (explicit !== undefined) return { path: explicit ? path.resolve(expandTilde(explicit)) : '', disabled: !explicit };
  if (Object.prototype.hasOwnProperty.call(process.env, 'CODEX_WORKER_CONFIG')) {
    const raw = (process.env.CODEX_WORKER_CONFIG ?? '').trim();
    return { path: raw ? path.resolve(expandTilde(raw)) : '', disabled: !raw };
  }
  return { path: path.join(os.homedir(), '.codex-worker', 'config.toml'), disabled: false };
}

function sha256(buf: Buffer): string {
  return crypto.createHash('sha256').update(buf).digest('hex');
}

function readSmallFile(p: string, maxBytes: number): Buffer | null {
  try {
    const st = fs.lstatSync(p);
    if (!st.isFile() || st.size > maxBytes) return null;
    return fs.readFileSync(p);
  } catch {
    return null;
  }
}

function stripBom(text: string): string {
  return text.charCodeAt(0) === 0xfeff ? text.slice(1) : text;
}

function parseModelsCache(buf: Buffer | null): { models: CodexModelInfo[]; fetchedAt: string | null } {
  if (!buf) return { models: [], fetchedAt: null };
  let data: unknown;
  try {
    data = JSON.parse(stripBom(buf.toString('utf8')));
  } catch {
    return { models: [], fetchedAt: null };
  }
  if (!data || typeof data !== 'object') return { models: [], fetchedAt: null };
  const obj = data as Record<string, unknown>;
  const list = Array.isArray(obj.models) ? obj.models : [];
  const models: CodexModelInfo[] = [];
  for (const item of list) {
    if (!item || typeof item !== 'object') continue;
    const m = item as Record<string, unknown>;
    const slug = typeof m.slug === 'string' ? m.slug : '';
    if (!slug || (typeof m.visibility === 'string' && m.visibility !== 'list')) continue;
    const efforts = Array.isArray(m.supported_reasoning_levels)
      ? m.supported_reasoning_levels
          .map((lvl) => (lvl && typeof lvl === 'object' ? (lvl as Record<string, unknown>).effort : lvl))
          .filter((e): e is string => typeof e === 'string' && ALLOWED_EFFORTS.includes(e))
      : [];
    models.push({
      slug,
      display_name: typeof m.display_name === 'string' ? m.display_name : slug,
      description: typeof m.description === 'string' ? m.description : '',
      default_effort: typeof m.default_reasoning_level === 'string' ? m.default_reasoning_level : '',
      efforts,
    });
  }
  return { models, fetchedAt: typeof obj.fetched_at === 'string' ? obj.fetched_at : null };
}

export class WorkerConfigStore {
  private readonly explicitPath?: string;
  private readonly codexHome: string;

  constructor(options: WorkerConfigStoreOptions = {}) {
    this.explicitPath = options.configPath;
    const rawCodexHome = options.codexHome || process.env.CODEX_HOME || path.join(os.homedir(), '.codex');
    this.codexHome = path.resolve(expandTilde(rawCodexHome));
  }

  private location() {
    return resolveWorkerConfigPath(this.explicitPath);
  }

  getSnapshot(): WorkerConfigSnapshot {
    const loc = this.location();
    const buf = loc.path ? readSmallFile(loc.path, CONFIG_MAX_BYTES) : null;
    const text = buf ? stripBom(buf.toString('utf8')) : '';
    const parsed = parseWorkerConfig(text);

    const codexConfigPath = path.join(this.codexHome, 'config.toml');
    const codexBuf = readSmallFile(codexConfigPath, CONFIG_MAX_BYTES);
    const codexTop = codexBuf ? parseCodexTopLevel(stripBom(codexBuf.toString('utf8'))) : { model: '', effort: '' };

    const modelsPath = path.join(this.codexHome, 'models_cache.json');
    const catalog = parseModelsCache(readSmallFile(modelsPath, MODELS_CACHE_MAX_BYTES));

    return {
      path: loc.path,
      exists: Boolean(buf),
      disabled: loc.disabled,
      writable: !loc.disabled && Boolean(loc.path),
      etag: buf ? sha256(buf) : MISSING_ETAG,
      scenes: parsed.scenes,
      audit: parsed.audit,
      builtin_effort: { ...BUILTIN_SCENE_EFFORT },
      codex_defaults: {
        model: codexTop.model,
        effort: codexTop.effort,
        config_path: codexConfigPath,
        found: Boolean(codexBuf),
      },
      models: catalog.models,
      models_source: catalog.models.length > 0 ? modelsPath : '',
      models_fetched_at: catalog.fetchedAt,
      allowed_efforts: [...ALLOWED_EFFORTS],
    };
  }

  save(req: WorkerConfigSaveRequest): WorkerConfigSnapshot {
    const loc = this.location();
    if (loc.disabled || !loc.path) {
      throw new WorkerConfigError('DISABLED', 'config file is disabled (CODEX_WORKER_CONFIG is set to an empty value)');
    }
    if (!req || typeof req.base_etag !== 'string' || !Array.isArray(req.changes)) {
      throw new WorkerConfigError('INVALID_ARGUMENT', 'base_etag and changes are required');
    }
    const current = readSmallFile(loc.path, CONFIG_MAX_BYTES);
    if (!current && fs.existsSync(loc.path)) {
      throw new WorkerConfigError('IO', `config path is not a regular file or is too large: ${loc.path}`);
    }
    const currentEtag = current ? sha256(current) : MISSING_ETAG;
    if (currentEtag !== req.base_etag) {
      throw new WorkerConfigError('CONFLICT', 'config.toml changed since it was loaded; reload and try again');
    }
    const baseText = current ? current.toString('utf8') : String(CONFIG_TEMPLATE);
    let nextText: string;
    try {
      nextText = applyConfigChanges(baseText, req.changes);
    } catch (err) {
      throw new WorkerConfigError('INVALID_ARGUMENT', err instanceof Error ? err.message : String(err));
    }

    const dir = path.dirname(loc.path);
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    const tmp = path.join(dir, `.config.toml.${process.pid}.${crypto.randomBytes(6).toString('hex')}.tmp`);
    let fd: number | null = null;
    try {
      fd = fs.openSync(tmp, 'wx', 0o600);
      fs.writeFileSync(fd, nextText, 'utf8');
      fs.fsyncSync(fd);
      fs.closeSync(fd);
      fd = null;
      try {
        fs.renameSync(tmp, loc.path);
      } catch (err) {
        // Windows can transiently refuse renames over a file another process has open.
        if (process.platform !== 'win32') throw err;
        fs.copyFileSync(tmp, loc.path);
        fs.rmSync(tmp, { force: true });
      }
    } catch (err) {
      if (fd !== null) fs.closeSync(fd);
      fs.rmSync(tmp, { force: true });
      throw new WorkerConfigError('IO', `failed to write ${loc.path}: ${err instanceof Error ? err.message : String(err)}`);
    }
    return this.getSnapshot();
  }
}
