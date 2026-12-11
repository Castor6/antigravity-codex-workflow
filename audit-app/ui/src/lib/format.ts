import type { Lang } from './i18n';

export function str(v: unknown): string {
  return v === null || v === undefined ? '' : String(v);
}

export function parseTs(v: unknown): number | null {
  const ms = Date.parse(str(v));
  return Number.isNaN(ms) ? null : ms;
}

export function basename(p: string): string {
  const norm = p.replace(/\\/g, '/').replace(/\/+$/, '');
  const idx = norm.lastIndexOf('/');
  return idx >= 0 ? norm.slice(idx + 1) : norm;
}

export function normPath(p: unknown): string {
  return str(p).replace(/\\/g, '/').replace(/\/+$/, '');
}

export function formatDuration(ms: number | null | undefined): string {
  if (ms === null || ms === undefined || !Number.isFinite(ms) || ms < 0) return '—';
  const sec = Math.round(ms / 1000);
  if (sec < 60) return `${sec}s`;
  const min = Math.floor(sec / 60);
  const s = sec % 60;
  if (min < 60) return s ? `${min}m ${s}s` : `${min}m`;
  const h = Math.floor(min / 60);
  const m = min % 60;
  return m ? `${h}h ${m}m` : `${h}h`;
}

/** Live clock style elapsed time, e.g. `1:05` or `1:02:09`. */
export function formatElapsed(fromMs: number, nowMs: number): string {
  const total = Math.max(0, Math.floor((nowMs - fromMs) / 1000));
  const h = Math.floor(total / 3600);
  const m = Math.floor((total % 3600) / 60);
  const s = total % 60;
  const pad = (n: number) => String(n).padStart(2, '0');
  return h > 0 ? `${h}:${pad(m)}:${pad(s)}` : `${m}:${pad(s)}`;
}

export function formatTokens(n: number | null | undefined): string {
  if (n === null || n === undefined || !Number.isFinite(n)) return '—';
  const abs = Math.abs(n);
  if (abs >= 1_000_000) return `${(n / 1_000_000).toFixed(abs >= 10_000_000 ? 0 : 1)}M`;
  if (abs >= 1_000) return `${(n / 1_000).toFixed(abs >= 10_000 ? 0 : 1)}k`;
  return String(Math.round(n));
}

export function formatInt(n: number | null | undefined): string {
  if (n === null || n === undefined || !Number.isFinite(n)) return '—';
  return Math.round(n).toLocaleString();
}

export function formatPercent(ratio: number): string {
  if (!Number.isFinite(ratio)) return '—';
  return `${Math.round(ratio * 1000) / 10}%`;
}

export function formatRelative(ts: number | null, now: number, lang: Lang): string {
  if (ts === null) return '—';
  const diff = Math.max(0, now - ts);
  const sec = Math.floor(diff / 1000);
  const zh = lang === 'zh';
  if (sec < 45) return zh ? '刚刚' : 'just now';
  const min = Math.floor(sec / 60);
  if (min < 60) return zh ? `${Math.max(1, min)} 分钟前` : `${Math.max(1, min)}m ago`;
  const h = Math.floor(min / 60);
  if (h < 24) return zh ? `${h} 小时前` : `${h}h ago`;
  const d = Math.floor(h / 24);
  if (d < 7) return zh ? `${d} 天前` : `${d}d ago`;
  return formatDate(ts);
}

export function formatDate(ts: number): string {
  const dt = new Date(ts);
  const pad = (n: number) => String(n).padStart(2, '0');
  const sameYear = dt.getFullYear() === new Date().getFullYear();
  return `${sameYear ? '' : `${dt.getFullYear()}-`}${pad(dt.getMonth() + 1)}-${pad(dt.getDate())}`;
}

export function formatDateTime(ts: number | null): string {
  if (ts === null) return '—';
  const dt = new Date(ts);
  const pad = (n: number) => String(n).padStart(2, '0');
  return `${dt.getFullYear()}-${pad(dt.getMonth() + 1)}-${pad(dt.getDate())} ${pad(dt.getHours())}:${pad(dt.getMinutes())}:${pad(dt.getSeconds())}`;
}

export function formatClock(ts: number | null): string {
  if (ts === null) return '';
  const dt = new Date(ts);
  const pad = (n: number) => String(n).padStart(2, '0');
  return `${pad(dt.getHours())}:${pad(dt.getMinutes())}`;
}

export function shortId(id: string, len = 8): string {
  return id.length > len ? id.slice(0, len) : id;
}

export function truncate(s: string, max: number): string {
  return s.length > max ? `${s.slice(0, max - 1)}…` : s;
}
