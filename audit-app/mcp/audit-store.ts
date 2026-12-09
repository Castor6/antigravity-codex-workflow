import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import type {
  ActiveRunsResponse,
  AuditMeta,
  AuditOverviewResponse,
  AuditRecord,
  AuditRunDetail,
  AuditTraceChunk,
  LiveRunMeta,
  TextSnapshot,
  TraceEvent,
  TraceUsage,
} from '../shared/types.js';
import { parseWorkerConfig } from '../shared/worker-config.js';
import { resolveWorkerConfigPath } from './worker-config-store.js';

const SNAPSHOT_MAX = 2_097_152;
const LOG_TAIL_MAX = 262_144;
const ACTIVE_JSON_MAX = 262_144;
const LOG_HEAD_MAX = 8_192;
const TRACE_CHUNK_MAX = 8_388_608;
const TRACE_LINE_SKIP_MAX = 33_554_432;
const TRACE_TEXT_MAX = 16_384;
const TRACE_MAX_EVENTS = 1_500;
const DEFAULT_OVERVIEW_LIMIT = 2_000;

const RUN_ID_RE = /^[A-Za-z0-9._-]{1,128}$/;
const UUID_RE = /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/;
const SKIP_LINE_RE = /^\s*\{.{0,180}"type"\s*:\s*"(world_state|session_meta)"/;
const USER_BOILERPLATE_PREFIXES = [
  '<environment_context>',
  '<permissions',
  '<collaboration_mode>',
  '<user_instructions>',
  '<skill>',
  '<agents',
  '# agents.md instructions',
];

export interface AuditStoreOptions {
  auditDir?: string;
  sessionsDir?: string;
  sessionsEnabled?: boolean;
  scriptPath?: string;
}

export class AuditStoreError extends Error {
  readonly code: 'INVALID_ARGUMENT' | 'NOT_FOUND';

  constructor(code: 'INVALID_ARGUMENT' | 'NOT_FOUND', message: string) {
    super(message);
    this.code = code;
  }
}

function expandTilde(input: string): string {
  const home = os.homedir();
  if (input === '~') return home;
  if (input.startsWith('~/') || input.startsWith('~\\')) {
    return path.join(home, input.slice(2));
  }
  return input;
}

/**
 * Reads `[audit] dir` from the worker config (honoring `CODEX_WORKER_CONFIG`) with the
 * same line-based semantics as `run_codex.sh` / `audit_codex.sh`.
 */
function readConfiguredAuditDir(): string {
  const { path: cfgPath } = resolveWorkerConfigPath();
  if (!cfgPath || !isFile(cfgPath)) return '';
  try {
    return parseWorkerConfig(fs.readFileSync(cfgPath, 'utf8')).audit.dir;
  } catch {
    return '';
  }
}

function uncShareRoot(p: string): string {
  if (process.platform !== 'win32' || !p) return '';
  const norm = String(p).replace(/\//g, '\\');
  const low = norm.toLowerCase();
  let rest = '';
  if (low.startsWith('\\\\?\\unc\\') || low.startsWith('\\\\.\\unc\\')) rest = norm.slice(8);
  else if (norm.startsWith('\\\\') && !low.startsWith('\\\\?\\') && !low.startsWith('\\\\.\\')) rest = norm.slice(2);
  else return '';
  const parts = rest.split('\\').filter(Boolean);
  if (parts.length < 2) return `\\\\${rest.toLowerCase()}`;
  return `\\\\${parts[0].toLowerCase()}\\${parts[1].toLowerCase()}`;
}

/**
 * Convert Git Bash / MSYS drive paths like `/c/Users/...` to native Windows paths.
 */
function toNativePath(p: string): string {
  if (process.platform !== 'win32' || !p) return p;
  const m = /^\/([a-zA-Z])\/(.*)$/.exec(p);
  if (m) {
    return `${m[1].toUpperCase()}:\\${m[2].replace(/\//g, '\\')}`;
  }
  return p;
}

function realOrAbs(p: string): string {
  try {
    return fs.realpathSync(p);
  } catch {
    return path.resolve(p);
  }
}

function isFile(p: string): boolean {
  try {
    return fs.statSync(p).isFile();
  } catch {
    return false;
  }
}

function isDir(p: string): boolean {
  try {
    return fs.statSync(p).isDirectory();
  } catch {
    return false;
  }
}

function isSymlink(p: string): boolean {
  try {
    return fs.lstatSync(p).isSymbolicLink();
  } catch {
    return false;
  }
}

function sameFile(a: string, b: string): boolean {
  try {
    const sa = fs.statSync(a, { bigint: true });
    const sb = fs.statSync(b, { bigint: true });
    return sa.ino !== 0n && sa.dev === sb.dev && sa.ino === sb.ino;
  } catch {
    return false;
  }
}

function validRunId(v: unknown): v is string {
  return typeof v === 'string' && RUN_ID_RE.test(v);
}

function validUuid(v: unknown): v is string {
  return typeof v === 'string' && UUID_RE.test(v.trim());
}

function parsePosInt(v: unknown): number {
  if (typeof v === 'boolean' || v === null || v === undefined) return 0;
  const n = Number(v);
  return Number.isInteger(n) && n > 0 ? n : 0;
}

function pidAlive(pid: unknown): boolean {
  const p = parsePosInt(pid);
  if (p <= 0) return false;
  try {
    process.kill(p, 0);
    return true;
  } catch (err: unknown) {
    return Boolean(err && typeof err === 'object' && 'code' in err && (err as { code?: string }).code === 'EPERM');
  }
}

function recordAlive(rec: AuditRecord | null): boolean {
  if (!rec || typeof rec !== 'object') return false;
  return pidAlive(rec.wrapper_pid) || pidAlive(rec.child_pid);
}

function readBytes(filePath: string, maxBytes: number, fromTail: boolean): { buf: Buffer; truncated: boolean } {
  const fd = fs.openSync(filePath, 'r');
  try {
    const size = fs.fstatSync(fd).size;
    const take = maxBytes > 0 && size > maxBytes ? maxBytes : size;
    const offset = fromTail && take < size ? size - take : 0;
    const buf = Buffer.allocUnsafe(take);
    let read = 0;
    while (read < take) {
      const n = fs.readSync(fd, buf, read, take - read, offset + read);
      if (n <= 0) break;
      read += n;
    }
    return { buf: read < take ? buf.subarray(0, read) : buf, truncated: take < size };
  } finally {
    fs.closeSync(fd);
  }
}

function truncText(val: unknown, limit = TRACE_TEXT_MAX): [string, boolean] {
  const s = val === null || val === undefined ? '' : String(val);
  if (s.length > limit) return [s.slice(0, limit), true];
  return [s, false];
}

function flattenText(val: unknown): string {
  if (val === null || val === undefined) return '';
  if (typeof val === 'string') return val;
  if (Array.isArray(val)) {
    const parts: string[] = [];
    for (const item of val) {
      if (typeof item === 'string') {
        if (item) parts.push(item);
      } else if (item && typeof item === 'object') {
        const rec = item as Record<string, unknown>;
        const txt =
          typeof rec.text === 'string'
            ? rec.text
            : typeof rec.summary_text === 'string'
              ? rec.summary_text
              : '';
        if (txt) parts.push(txt);
      }
    }
    return parts.join('\n');
  }
  if (typeof val === 'object') {
    const rec = val as Record<string, unknown>;
    if (typeof rec.text === 'string') return rec.text;
    try {
      return JSON.stringify(val);
    } catch {
      return String(val);
    }
  }
  return String(val);
}

function optInt(val: unknown): number | null {
  if (typeof val === 'boolean' || val === null || val === undefined) return null;
  const n = Number(val);
  return Number.isFinite(n) ? Math.trunc(n) : null;
}

function extractUsage(obj: unknown, ctxWin: unknown): TraceUsage | null {
  if (!obj || typeof obj !== 'object' || Array.isArray(obj)) return null;
  const rec = obj as Record<string, unknown>;
  const u: TraceUsage = {
    input: optInt(rec.input_tokens),
    cached_input: optInt(rec.cached_input_tokens),
    output: optInt(rec.output_tokens),
    reasoning_output: optInt(rec.reasoning_output_tokens),
    total: optInt(rec.total_tokens),
    ctx_window: optInt(ctxWin),
  };
  return Object.values(u).every((v) => v === null) ? null : u;
}

function getTurnId(p: Record<string, unknown>): string {
  if (typeof p.turn_id === 'string' && p.turn_id) return p.turn_id;
  const m = p.internal_chat_message_metadata_passthrough;
  if (m && typeof m === 'object' && !Array.isArray(m)) {
    const tid = (m as Record<string, unknown>).turn_id;
    if (typeof tid === 'string') return tid;
  }
  return '';
}

function isUserBoilerplate(text: string): boolean {
  const low = text.trimStart().toLowerCase();
  return USER_BOILERPLATE_PREFIXES.some((pref) => low.startsWith(pref));
}

function slimTraceLine(rawBuf: Buffer, isFirst: boolean): [TraceEvent | null, TraceUsage | null] {
  if (!rawBuf || rawBuf.length === 0) return [null, null];
  const head = rawBuf.subarray(0, Math.min(rawBuf.length, 240)).toString('utf8');
  if (SKIP_LINE_RE.test(head)) return [null, null];
  let text = rawBuf.toString('utf8');
  if (isFirst && text.charCodeAt(0) === 0xfeff) text = text.slice(1);
  text = text.trim();
  if (!text) return [null, null];

  let obj: unknown;
  try {
    obj = JSON.parse(text);
  } catch {
    return [null, null];
  }
  if (!obj || typeof obj !== 'object' || Array.isArray(obj)) return [null, null];
  const root = obj as Record<string, unknown>;
  const otype = root.type;
  const ts = String(root.timestamp || '');
  const payload = root.payload;
  if (!payload || typeof payload !== 'object' || Array.isArray(payload)) return [null, null];
  const p = payload as Record<string, unknown>;

  if (otype === 'turn_context') {
    let effort = String(p.effort || '');
    const collab = p.collaboration_mode as Record<string, unknown> | undefined;
    const settings = collab?.settings as Record<string, unknown> | undefined;
    if (!effort && settings) effort = String(settings.reasoning_effort || '');
    return [{ k: 'turn_ctx', ts, tid: getTurnId(p), model: String(p.model || ''), effort, cwd: String(p.cwd || '') }, null];
  }

  if (otype === 'token_usage_record') {
    const uSrc =
      p.thread_token_usage && typeof p.thread_token_usage === 'object' ? p.thread_token_usage : p.usage;
    const u = extractUsage(uSrc, null);
    if (u && p.turn_token_usage && typeof p.turn_token_usage === 'object') {
      u.turn_total = optInt((p.turn_token_usage as Record<string, unknown>).total_tokens);
    }
    return [null, u];
  }

  if (otype === 'event_msg') {
    const pt = p.type;
    const tid = getTurnId(p);
    if (pt === 'task_started') return [{ k: 'turn_start', ts, tid, ctx_window: optInt(p.model_context_window) }, null];
    if (pt === 'task_complete') return [{ k: 'turn_end', ts, tid, dur_ms: optInt(p.duration_ms) }, null];
    if (pt === 'turn_aborted') return [{ k: 'turn_abort', ts, tid, reason: String(p.reason || '') }, null];
    if (pt === 'agent_reasoning') {
      const [rt, tr] = truncText(String(p.text || '').trim());
      if (rt) return [{ k: 'reasoning', ts, tid, text: rt, enc: false, trunc: tr }, null];
    }
    if (pt === 'token_count' && p.info && typeof p.info === 'object') {
      const info = p.info as Record<string, unknown>;
      const uSrc =
        info.total_token_usage && typeof info.total_token_usage === 'object'
          ? info.total_token_usage
          : info.last_token_usage;
      return [null, extractUsage(uSrc, info.model_context_window)];
    }
    return [null, null];
  }

  if (otype === 'response_item') {
    const pt = p.type;
    const tid = getTurnId(p);
    if (pt === 'reasoning') {
      let rtxt = flattenText(p.summary).trim();
      if (!rtxt) rtxt = flattenText(p.content).trim();
      const hasEnc = Boolean(p.encrypted_content);
      if (rtxt || hasEnc) {
        const [rt, tr] = truncText(rtxt);
        return [{ k: 'reasoning', ts, tid, text: rt, enc: !rt && hasEnc, trunc: tr }, null];
      }
      return [null, null];
    }
    if (pt === 'message') {
      const role = String(p.role || '');
      if (role !== 'assistant' && role !== 'user') return [null, null];
      const mtxt = flattenText(p.content).trim();
      if (!mtxt) return [null, null];
      if (role === 'user' && isUserBoilerplate(mtxt)) return [null, null];
      const [mt, tr] = truncText(mtxt);
      return [{ k: 'msg', ts, tid, role, phase: String(p.phase || ''), text: mt, trunc: tr }, null];
    }
    if (pt === 'function_call' || pt === 'custom_tool_call') {
      const rawIn = pt === 'function_call' ? p.arguments : p.input;
      const inStr =
        typeof rawIn === 'string'
          ? rawIn
          : rawIn === null || rawIn === undefined
            ? ''
            : JSON.stringify(rawIn);
      const [it, tr] = truncText(inStr);
      const cid = String(p.call_id || p.id || '');
      return [{ k: 'tool_call', ts, tid, cid, id: String(p.id || ''), name: String(p.name || 'tool'), input: it, trunc: tr }, null];
    }
    if (pt === 'local_shell_call') {
      const act = (p.action && typeof p.action === 'object' ? p.action : {}) as Record<string, unknown>;
      const cmdStr = Array.isArray(act.command) ? act.command.map(String).join(' ') : String(act.command || '');
      const [it, tr] = truncText(cmdStr);
      const cid = String(p.call_id || p.id || '');
      return [{ k: 'tool_call', ts, tid, cid, id: String(p.id || ''), name: 'shell', input: it, trunc: tr }, null];
    }
    if (pt === 'web_search_call') {
      const act = (p.action && typeof p.action === 'object' ? p.action : {}) as Record<string, unknown>;
      let q = act.query || p.query || '';
      if (!q && Array.isArray(act.queries)) q = act.queries.map(String).join(', ');
      const [it, tr] = truncText(String(q));
      const cid = String(p.call_id || p.id || '');
      return [{ k: 'tool_call', ts, tid, cid, id: String(p.id || ''), name: 'web_search', input: it, trunc: tr }, null];
    }
    if (pt === 'function_call_output' || pt === 'custom_tool_call_output') {
      const [ot, tr] = truncText(flattenText(p.output));
      const cid = String(p.call_id || p.id || '');
      return [{ k: 'tool_out', ts, tid, cid, id: String(p.id || ''), name: String(p.name || ''), output: ot, trunc: tr }, null];
    }
  }

  return [null, null];
}

function readTraceChunkFromFile(filePath: string, startOffset: number, isActive: boolean) {
  const size = fs.statSync(filePath).size;
  let offset = startOffset < 0 ? 0 : startOffset;
  let reset = false;
  if (offset > size) {
    offset = 0;
    reset = true;
  }
  if (offset === size) {
    return { offset: size, size, reset, unchanged: true, has_more: false, events: [] as TraceEvent[], usage: null as TraceUsage | null };
  }

  const fd = fs.openSync(filePath, 'r');
  try {
    const want = Math.min(TRACE_CHUNK_MAX, size - offset);
    const raw = Buffer.allocUnsafe(want);
    let got = 0;
    while (got < want) {
      const n = fs.readSync(fd, raw, got, want - got, offset + got);
      if (n <= 0) break;
      got += n;
    }
    const buf = got < want ? raw.subarray(0, got) : raw;
    const nlLast = buf.lastIndexOf(0x0a);
    let chunk: Buffer;
    if (nlLast < 0) {
      if (offset + buf.length < size) {
        let skipped = buf.length;
        const scan = Buffer.allocUnsafe(262_144);
        while (skipped < TRACE_LINE_SKIP_MAX) {
          const n = fs.readSync(fd, scan, 0, scan.length, offset + skipped);
          if (n <= 0) break;
          const pos = scan.subarray(0, n).indexOf(0x0a);
          if (pos >= 0) {
            const nextOff = offset + skipped + pos + 1;
            return { offset: nextOff, size, reset, unchanged: false, has_more: nextOff < size, events: [], usage: null };
          }
          skipped += n;
        }
        const nextOff = Math.min(size, offset + skipped);
        return { offset: nextOff, size, reset, unchanged: false, has_more: nextOff < size, events: [], usage: null };
      }
      if (isActive) {
        return { offset, size, reset, unchanged: true, has_more: false, events: [], usage: null };
      }
      chunk = buf;
    } else {
      chunk = buf.subarray(0, nlLast + 1);
    }

    const events: TraceEvent[] = [];
    let latestUsage: TraceUsage | null = null;
    let curOff = offset;
    let pos = 0;
    while (pos < chunk.length) {
      const nl = chunk.indexOf(0x0a, pos);
      const rawLine = nl < 0 ? chunk.subarray(pos) : chunk.subarray(pos, nl);
      const lineEnd = nl < 0 ? chunk.length : nl + 1;
      const [ev, usage] = slimTraceLine(rawLine, curOff === 0);
      curOff = offset + lineEnd;
      pos = lineEnd;
      if (usage) {
        if (!latestUsage) {
          latestUsage = { ...usage };
        } else {
          for (const key of Object.keys(usage) as (keyof TraceUsage)[]) {
            const val = usage[key];
            if (val !== null && val !== undefined) {
              latestUsage[key] = val;
            }
          }
        }
      }
      if (ev) {
        events.push(ev);
        if (events.length >= TRACE_MAX_EVENTS) break;
      }
    }
    return { offset: curOff, size, reset, unchanged: false, has_more: curOff < size, events, usage: latestUsage };
  } finally {
    fs.closeSync(fd);
  }
}

export class AuditStore {
  readonly auditDir: string;
  readonly auditFile: string;
  readonly activeDir: string;
  readonly sessionsDir: string;
  readonly sessionsEnabled: boolean;
  private readonly scriptPath: string;
  private readonly auditUncRoot: string;
  private readonly sessionsUncRoot: string;
  private readonly auditReal: string;
  private readonly auditPrefixExact: string;
  private readonly sessionFileCache = new Map<string, string>();
  private ledgerCache: {
    size: bigint;
    mtimeNs: bigint;
    ctimeNs: bigint;
    ino: bigint;
    records: AuditRecord[];
  } | null = null;

  constructor(options: AuditStoreOptions = {}) {
    const rawAudit =
      options.auditDir ||
      process.env.CODEX_WORKER_AUDIT_DIR ||
      readConfiguredAuditDir() ||
      path.join(os.homedir(), '.codex-worker');
    const resolvedAudit = path.resolve(toNativePath(expandTilde(rawAudit)));

    const noSessions =
      options.sessionsEnabled === false || process.env.CODEX_WORKER_NO_SESSIONS === '1';
    const rawSessions =
      options.sessionsDir ||
      (process.env.CODEX_HOME
        ? path.join(expandTilde(process.env.CODEX_HOME), 'sessions')
        : path.join(os.homedir(), '.codex', 'sessions'));

    this.auditDir = resolvedAudit;
    this.auditFile = path.join(this.auditDir, 'audit.jsonl');
    this.activeDir = path.join(this.auditDir, 'active');
    this.sessionsEnabled = !noSessions && Boolean(rawSessions);
    this.sessionsDir = this.sessionsEnabled ? path.resolve(toNativePath(expandTilde(rawSessions))) : '';
    this.scriptPath = options.scriptPath || '';
    this.auditUncRoot = uncShareRoot(this.auditDir);
    this.sessionsUncRoot = this.sessionsDir ? uncShareRoot(this.sessionsDir) : '';
    this.auditReal = realOrAbs(this.auditDir);
    this.auditPrefixExact = this.auditReal.endsWith(path.sep) ? this.auditReal : this.auditReal + path.sep;
  }

  private isForeignUnc(p: string): boolean {
    if (process.platform !== 'win32' || !p) return false;
    const share = uncShareRoot(p);
    return Boolean(share) && share !== this.auditUncRoot;
  }

  private isWithinDir(realPath: string, rootReal: string): boolean {
    const prefix = rootReal.endsWith(path.sep) ? rootReal : rootReal + path.sep;
    if (process.platform === 'win32') {
      if (realPath.toLowerCase().startsWith(prefix.toLowerCase())) return true;
    } else if (realPath.startsWith(prefix)) {
      return true;
    }
    if (!isDir(rootReal)) return false;
    let cur = path.dirname(realPath);
    while (true) {
      if (sameFile(cur, rootReal)) return true;
      const parent = path.dirname(cur);
      if (parent === cur) return false;
      cur = parent;
    }
  }

  private isWithinAuditDir(realPath: string): boolean {
    if (process.platform === 'win32') {
      if (realPath.toLowerCase().startsWith(this.auditPrefixExact.toLowerCase())) return true;
    } else if (realPath.startsWith(this.auditPrefixExact)) {
      return true;
    }
    return this.isWithinDir(realPath, this.auditReal);
  }

  private readSnapshot(rawPath: string, maxBytes: number, fromTail: boolean): TextSnapshot {
    const empty: TextSnapshot = { text: '', truncated: false, exists: false };
    if (!rawPath || this.isForeignUnc(rawPath)) return empty;
    const native = toNativePath(rawPath);
    if (this.isForeignUnc(native)) return empty;
    let real: string;
    try {
      real = fs.realpathSync(native);
    } catch {
      return empty;
    }
    if (!this.isWithinAuditDir(real) || !isFile(real)) return empty;
    const data = readBytes(real, maxBytes, fromTail);
    let text = data.buf.toString('utf8');
    if (text.charCodeAt(0) === 0xfeff) text = text.slice(1);
    if (fromTail && data.truncated) {
      const nl = text.indexOf('\n');
      if (nl >= 0) text = text.slice(nl + 1);
    }
    return { text, truncated: data.truncated, exists: true };
  }

  getMeta(): AuditMeta {
    const exists = isFile(this.auditFile);
    return {
      audit_dir: this.auditDir,
      ledger_file: this.auditFile,
      exists,
      ledger_bytes: exists ? fs.statSync(this.auditFile).size : 0,
      sessions_enabled: this.sessionsEnabled,
      active_supported: true,
      server: 'codex-worker-mcp',
      script_path: this.scriptPath,
      runtime: 'node',
      api_version: 1,
      config_supported: true,
    };
  }

  readLedgerRecords(): AuditRecord[] {
    let st: fs.BigIntStats;
    try {
      st = fs.statSync(this.auditFile, { bigint: true });
    } catch {
      this.ledgerCache = null;
      return [];
    }
    if (!st.isFile()) {
      this.ledgerCache = null;
      return [];
    }
    if (
      this.ledgerCache &&
      this.ledgerCache.size === st.size &&
      this.ledgerCache.mtimeNs === st.mtimeNs &&
      this.ledgerCache.ctimeNs === st.ctimeNs &&
      this.ledgerCache.ino === st.ino
    ) {
      return this.ledgerCache.records.slice();
    }
    let rawText = readBytes(this.auditFile, 0, false).buf.toString('utf8');
    if (rawText.charCodeAt(0) === 0xfeff) rawText = rawText.slice(1);
    const records: AuditRecord[] = [];
    for (const line of rawText.split('\n')) {
      const trimmed = line.trim();
      if (!trimmed) continue;
      try {
        const parsed = JSON.parse(trimmed);
        if (parsed && typeof parsed === 'object' && !Array.isArray(parsed) && typeof parsed.run_id === 'string') {
          records.push(parsed as AuditRecord);
        }
      } catch {
        // Skip malformed lines fail-open.
      }
    }
    this.ledgerCache = {
      size: st.size,
      mtimeNs: st.mtimeNs,
      ctimeNs: st.ctimeNs,
      ino: st.ino,
      records,
    };
    return records.slice();
  }

  private findRecord(runId: string): AuditRecord | null {
    const records = this.readLedgerRecords();
    for (let i = records.length - 1; i >= 0; i -= 1) {
      if (records[i].run_id === runId) return records[i];
    }
    return null;
  }

  private loadActiveFile(filePath: string, expectedId?: string): AuditRecord | null {
    if (!filePath || isSymlink(filePath)) return null;
    let real: string;
    try {
      real = fs.realpathSync(filePath);
    } catch {
      return null;
    }
    if (!this.isWithinAuditDir(real) || !isFile(real)) return null;
    let rec: unknown;
    try {
      if (fs.statSync(real).size > ACTIVE_JSON_MAX) return null;
      let text = readBytes(real, ACTIVE_JSON_MAX, false).buf.toString('utf8');
      if (text.charCodeAt(0) === 0xfeff) text = text.slice(1);
      rec = JSON.parse(text);
    } catch {
      return null;
    }
    if (!rec || typeof rec !== 'object' || Array.isArray(rec)) return null;
    const record = rec as AuditRecord;
    if (!validRunId(record.run_id)) return null;
    if (expectedId !== undefined && record.run_id !== expectedId) return null;
    record.status = 'running';
    return record;
  }

  listActiveRuns(doneIds?: Set<string>): ActiveRunsResponse {
    const runs: AuditRecord[] = [];
    let stale = 0;
    const serverTime = new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
    if (!isDir(this.activeDir) || isSymlink(this.activeDir)) {
      return { runs, stale_count: stale, server_time: serverTime };
    }
    let activeReal: string;
    try {
      activeReal = fs.realpathSync(this.activeDir);
    } catch {
      return { runs, stale_count: stale, server_time: serverTime };
    }
    if (!this.isWithinAuditDir(activeReal)) {
      return { runs, stale_count: stale, server_time: serverTime };
    }
    const finished = doneIds ?? new Set(this.readLedgerRecords().map((r) => r.run_id));
    let entries: string[];
    try {
      entries = fs.readdirSync(activeReal);
    } catch {
      return { runs, stale_count: stale, server_time: serverTime };
    }
    for (const name of entries) {
      if (name.startsWith('.') || !name.endsWith('.json')) continue;
      const stem = name.slice(0, -5);
      if (!validRunId(stem) || finished.has(stem)) continue;
      const rec = this.loadActiveFile(path.join(activeReal, name), stem);
      if (!rec) continue;
      if (!recordAlive(rec)) {
        stale += 1;
        continue;
      }
      runs.push(rec);
    }
    runs.sort((a, b) => {
      const sa = String(a.started_at || '');
      const sb = String(b.started_at || '');
      if (sa !== sb) return sa < sb ? 1 : -1;
      return a.run_id < b.run_id ? 1 : a.run_id > b.run_id ? -1 : 0;
    });
    return { runs, stale_count: stale, server_time: serverTime };
  }

  private findActiveRecord(runId: string): AuditRecord | null {
    if (!validRunId(runId) || !isDir(this.activeDir) || isSymlink(this.activeDir)) return null;
    let activeReal: string;
    try {
      activeReal = fs.realpathSync(this.activeDir);
    } catch {
      return null;
    }
    if (!this.isWithinAuditDir(activeReal)) return null;
    return this.loadActiveFile(path.join(activeReal, `${runId}.json`), runId);
  }

  private peekLogHeader(rec: AuditRecord): LiveRunMeta {
    const meta: LiveRunMeta = {
      session_id: String(rec.session_id || rec.resumed_session_id || ''),
      effective_model: String(rec.effective_model || rec.requested_model || ''),
      effective_effort: String(rec.effective_effort || rec.requested_effort || ''),
      effective_cwd: String(rec.effective_cwd || rec.cwd || ''),
      sandbox: String(rec.sandbox || ''),
    };
    const found: Partial<LiveRunMeta> = {};
    for (const field of ['err_file', 'log_file'] as const) {
      const p = String(rec[field] || '');
      if (!p) continue;
      const snap = this.readSnapshot(p, LOG_HEAD_MAX, false);
      if (!snap.exists || !snap.text) continue;
      for (const rawLine of snap.text.split(/\r?\n/)) {
        const low = rawLine.toLowerCase();
        const ci = rawLine.indexOf(':');
        if (ci < 0) continue;
        const v = rawLine.slice(ci + 1).trim();
        if (!('session_id' in found) && low.startsWith('session id:') && validUuid(v)) found.session_id = v;
        else if (!('effective_cwd' in found) && low.startsWith('workdir:') && v) found.effective_cwd = v;
        else if (!('effective_model' in found) && low.startsWith('model:') && v) found.effective_model = v;
        else if (!('effective_effort' in found) && low.startsWith('reasoning effort:') && v) found.effective_effort = v;
        else if (!('sandbox' in found) && low.startsWith('sandbox:') && v) found.sandbox = v;
      }
    }
    return { ...meta, ...found };
  }

  private readActiveLog(rec: AuditRecord): TextSnapshot {
    const logSnap = this.readSnapshot(String(rec.log_file || ''), LOG_TAIL_MAX, true);
    const errPath = String(rec.err_file || '');
    if (!errPath) return logSnap;
    const errSnap = this.readSnapshot(errPath, LOG_TAIL_MAX, true);
    if (!errSnap.exists || !errSnap.text) return logSnap;
    if (!logSnap.exists || !logSnap.text) return errSnap;
    let combined = errSnap.text + (errSnap.text.endsWith('\n') ? '' : '\n') + logSnap.text;
    let trunc = errSnap.truncated || logSnap.truncated;
    const buf = Buffer.from(combined, 'utf8');
    if (buf.length > LOG_TAIL_MAX) {
      combined = buf.subarray(buf.length - LOG_TAIL_MAX).toString('utf8');
      const nl = combined.indexOf('\n');
      if (nl >= 0) combined = combined.slice(nl + 1);
      trunc = true;
    }
    return { text: combined, truncated: trunc, exists: true };
  }

  private safeSessionFile(candidate: string, sessReal: string): string {
    if (!candidate || isSymlink(candidate)) return '';
    if (process.platform === 'win32') {
      const share = uncShareRoot(candidate);
      if (share && share !== this.sessionsUncRoot) return '';
    }
    let real: string;
    try {
      real = fs.realpathSync(candidate);
    } catch {
      return '';
    }
    if (!this.isWithinDir(real, sessReal) || !isFile(real)) return '';
    let cur = path.dirname(candidate);
    while (cur && cur !== sessReal) {
      if (isSymlink(cur)) return '';
      if (sameFile(cur, sessReal)) break;
      const parent = path.dirname(cur);
      if (parent === cur) break;
      cur = parent;
    }
    return real;
  }

  private matchRolloutInDir(dirPath: string, suffixLow: string, sessReal: string): string {
    if (!isDir(dirPath) || isSymlink(dirPath)) return '';
    let names: string[];
    try {
      names = fs.readdirSync(dirPath).sort().reverse();
    } catch {
      return '';
    }
    for (const name of names) {
      const low = name.toLowerCase();
      if (low.startsWith('rollout-') && low.endsWith(suffixLow)) {
        const hit = this.safeSessionFile(path.join(dirPath, name), sessReal);
        if (hit) return hit;
      }
    }
    return '';
  }

  private findSessionRollout(sessionId: string, startedAt: string): string {
    if (!this.sessionsEnabled || !this.sessionsDir || !validUuid(sessionId)) return '';
    if (isSymlink(this.sessionsDir) || !isDir(this.sessionsDir)) return '';
    let sessReal: string;
    try {
      sessReal = fs.realpathSync(this.sessionsDir);
    } catch {
      return '';
    }
    const key = sessionId.trim().toLowerCase();
    const cached = this.sessionFileCache.get(key);
    if (cached) {
      const ok = this.safeSessionFile(cached, sessReal);
      if (ok) return ok;
      this.sessionFileCache.delete(key);
    }
    const cacheSet = (hit: string) => {
      if (this.sessionFileCache.size >= 512) this.sessionFileCache.clear();
      this.sessionFileCache.set(key, hit);
      return hit;
    };
    const suffixLow = `-${key}.jsonl`;
    if (startedAt && startedAt.length >= 10) {
      const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(startedAt);
      if (m) {
        const baseMs = Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3]));
        for (const delta of [0, -1, 1]) {
          const d = new Date(baseMs + delta * 86_400_000);
          const y = String(d.getUTCFullYear()).padStart(4, '0');
          const mo = String(d.getUTCMonth() + 1).padStart(2, '0');
          const dy = String(d.getUTCDate()).padStart(2, '0');
          const hit = this.matchRolloutInDir(path.join(sessReal, y, mo, dy), suffixLow, sessReal);
          if (hit) return cacheSet(hit);
        }
      }
    }
    let hit = this.matchRolloutInDir(sessReal, suffixLow, sessReal);
    if (hit) return cacheSet(hit);
    let years: string[];
    try {
      years = fs.readdirSync(sessReal).sort().reverse();
    } catch {
      return '';
    }
    for (const yr of years) {
      const yp = path.join(sessReal, yr);
      if (!isDir(yp) || isSymlink(yp)) continue;
      let months: string[];
      try {
        months = fs.readdirSync(yp).sort().reverse();
      } catch {
        continue;
      }
      for (const mo of months) {
        const mp = path.join(yp, mo);
        if (!isDir(mp) || isSymlink(mp)) continue;
        let days: string[];
        try {
          days = fs.readdirSync(mp).sort().reverse();
        } catch {
          continue;
        }
        for (const dy of days) {
          hit = this.matchRolloutInDir(path.join(mp, dy), suffixLow, sessReal);
          if (hit) return cacheSet(hit);
        }
      }
    }
    return '';
  }

  private currentLedgerCursor(records: AuditRecord[]): string {
    const c = this.ledgerCache;
    if (!c) return `v1:none:0:0:${records.length}:`;
    const last = records.length > 0 ? records[records.length - 1].run_id : '';
    return `v1:${c.ino}:${c.size}:${c.mtimeNs}:${records.length}:${encodeURIComponent(last)}`;
  }

  /**
   * Returns the overview. With `ledgerCursor` from a previous response, the ledger part
   * becomes incremental (`unchanged` / `append`) so frequent polling stays tiny.
   */
  getOverview(limit = DEFAULT_OVERVIEW_LIMIT, ledgerCursor?: string): AuditOverviewResponse {
    const meta = this.getMeta();
    const allRecords = this.readLedgerRecords();
    const doneIds = new Set(allRecords.map((r) => r.run_id));
    const active = this.listActiveRuns(doneIds);
    const safeLimit = Number.isFinite(limit) && limit > 0 ? Math.min(Math.trunc(limit), 5_000) : DEFAULT_OVERVIEW_LIMIT;
    const total = allRecords.length;
    const cursor = this.currentLedgerCursor(allRecords);

    let mode: AuditOverviewResponse['ledger_mode'] = 'full';
    let records = total > safeLimit ? allRecords.slice(total - safeLimit) : allRecords;
    if (ledgerCursor && ledgerCursor === cursor) {
      mode = 'unchanged';
      records = [];
    } else if (ledgerCursor && this.ledgerCache) {
      const parts = ledgerCursor.split(':');
      if (parts.length === 6 && parts[0] === 'v1' && parts[1] === String(this.ledgerCache.ino)) {
        const prevSize = Number(parts[2]);
        const prevCount = Number(parts[4]);
        let prevLast = '';
        try {
          prevLast = decodeURIComponent(parts[5]);
        } catch {
          prevLast = '\u0000';
        }
        const sizeGrew = Number.isFinite(prevSize) && BigInt(Math.trunc(prevSize)) < this.ledgerCache.size;
        const prefixMatches =
          Number.isInteger(prevCount) &&
          prevCount >= 0 &&
          prevCount <= total &&
          (prevCount === 0 ? prevLast === '' : allRecords[prevCount - 1]?.run_id === prevLast);
        if (sizeGrew && prefixMatches && total - prevCount <= safeLimit) {
          mode = 'append';
          records = allRecords.slice(prevCount);
        }
      }
    }
    return {
      meta,
      records,
      active_runs: active.runs,
      stale_count: active.stale_count,
      server_time: active.server_time,
      total_records: total,
      returned_records: records.length,
      has_more: total > safeLimit,
      ledger_cursor: cursor,
      ledger_mode: mode,
    };
  }

  getRunDetail(runId: string): AuditRunDetail {
    if (!validRunId(runId)) {
      throw new AuditStoreError('INVALID_ARGUMENT', 'invalid run id');
    }
    const rec = this.findRecord(runId);
    if (rec) {
      return {
        run_id: runId,
        active: false,
        alive: false,
        max_bytes: SNAPSHOT_MAX,
        record: rec,
        prompt: this.readSnapshot(String(rec.prompt_file || ''), SNAPSHOT_MAX, false),
        output: this.readSnapshot(String(rec.out_file || ''), SNAPSHOT_MAX, false),
        log: this.readSnapshot(String(rec.log_file || ''), LOG_TAIL_MAX, true),
      };
    }
    const arec = this.findActiveRecord(runId);
    if (!arec) {
      throw new AuditStoreError('NOT_FOUND', `no audit record matched run_id '${runId}'`);
    }
    return {
      run_id: runId,
      active: true,
      alive: recordAlive(arec),
      max_bytes: SNAPSHOT_MAX,
      meta: this.peekLogHeader(arec),
      prompt: this.readSnapshot(String(arec.prompt_file || ''), SNAPSHOT_MAX, false),
      output: { text: '', truncated: false, exists: false },
      log: this.readActiveLog(arec),
    };
  }

  getTraceChunk(runId: string, rawOffset = 0): AuditTraceChunk {
    if (!validRunId(runId)) {
      throw new AuditStoreError('INVALID_ARGUMENT', 'invalid run id');
    }
    if (!Number.isInteger(rawOffset) || rawOffset < 0) {
      throw new AuditStoreError('INVALID_ARGUMENT', 'invalid offset');
    }
    const offset = rawOffset;
    let rec = this.findRecord(runId);
    let isActive = false;
    let alive = false;
    let liveMeta: LiveRunMeta | null = null;
    let sid = '';

    if (!rec) {
      rec = this.findActiveRecord(runId);
      if (!rec) {
        throw new AuditStoreError('NOT_FOUND', `no audit record matched run_id '${runId}'`);
      }
      isActive = true;
      alive = recordAlive(rec);
      liveMeta = this.peekLogHeader(rec);
      sid = liveMeta.session_id;
    } else {
      sid = String(rec.session_id || rec.resumed_session_id || '');
    }

    const statusStr = isActive ? 'running' : String(rec.status || '');
    if (!this.sessionsEnabled) {
      return {
        run_id: runId,
        active: isActive,
        alive,
        status: statusStr,
        enabled: false,
        found: false,
        reason: 'disabled',
        session_id: validUuid(sid) ? sid : '',
        meta: liveMeta,
        offset: 0,
        size: 0,
        reset: false,
        unchanged: false,
        has_more: false,
        events: [],
        usage: null,
      };
    }

    if (!validUuid(sid)) {
      return {
        run_id: runId,
        active: isActive,
        alive,
        status: statusStr,
        enabled: true,
        found: false,
        reason: isActive ? 'pending_session' : 'no_session',
        session_id: '',
        meta: liveMeta,
        offset: 0,
        size: 0,
        reset: false,
        unchanged: false,
        has_more: false,
        events: [],
        usage: null,
      };
    }

    const rollout = this.findSessionRollout(sid, String(rec.started_at || ''));
    if (!rollout) {
      return {
        run_id: runId,
        active: isActive,
        alive,
        status: statusStr,
        enabled: true,
        found: false,
        reason: 'not_found',
        session_id: sid,
        meta: liveMeta,
        offset: 0,
        size: 0,
        reset: false,
        unchanged: false,
        has_more: false,
        events: [],
        usage: null,
      };
    }

    try {
      const chunk = readTraceChunkFromFile(rollout, offset, isActive);
      return {
        run_id: runId,
        active: isActive,
        alive,
        status: statusStr,
        enabled: true,
        found: true,
        reason: '',
        session_id: sid,
        meta: liveMeta,
        ...chunk,
      };
    } catch {
      return {
        run_id: runId,
        active: isActive,
        alive,
        status: statusStr,
        enabled: true,
        found: false,
        reason: 'read_error',
        session_id: sid,
        meta: liveMeta,
        offset,
        size: 0,
        reset: false,
        unchanged: true,
        has_more: false,
        events: [],
        usage: null,
      };
    }
  }
}
