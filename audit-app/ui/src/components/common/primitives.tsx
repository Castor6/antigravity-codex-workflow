import { Check, Copy, Loader2 } from 'lucide-react';
import { useState, type ButtonHTMLAttributes, type ReactNode } from 'react';
import type { HostKind } from '../../../../shared/types';
import { useI18n, type I18nKey } from '../../lib/i18n';
import type { RunStatus } from '../../lib/model';
import { useToast } from './Toast';

export function cx(...parts: (string | false | null | undefined)[]): string {
  return parts.filter(Boolean).join(' ');
}

const STATUS_DOT: Record<RunStatus, string> = {
  running: 'bg-accent cw-pulse',
  ok: 'bg-ok',
  failed: 'bg-err',
  interrupted: 'bg-warn',
  unknown: 'bg-ink-subtle',
};

const STATUS_TEXT: Record<RunStatus, string> = {
  running: 'text-accent bg-accent-soft',
  ok: 'text-ok bg-ok-soft',
  failed: 'text-err bg-err-soft',
  interrupted: 'text-warn bg-warn-soft',
  unknown: 'text-ink-muted bg-surface-subtle',
};

const STATUS_LABEL: Record<RunStatus, I18nKey> = {
  running: 'status_running',
  ok: 'status_ok',
  failed: 'status_failed',
  interrupted: 'status_interrupted',
  unknown: 'status_ok',
};

export function StatusDot({ status, className }: { status: RunStatus; className?: string }) {
  return <span aria-hidden className={cx('inline-block size-2 shrink-0 rounded-full', STATUS_DOT[status], className)} />;
}

export function StatusPill({ status, raw }: { status: RunStatus; raw?: string }) {
  const { t } = useI18n();
  const label = status === 'unknown' ? raw || '—' : t(STATUS_LABEL[status]);
  return (
    <span className={cx('inline-flex items-center gap-1 rounded px-1.5 py-px text-[11px] font-medium', STATUS_TEXT[status])}>
      {status === 'running' && <Loader2 className="size-3 cw-spin" aria-hidden />}
      {label}
    </span>
  );
}

const HOST_STYLE: Record<HostKind, string> = {
  antigravity: 'text-accent border-accent/30',
  'claude-code': 'text-violet border-violet/30',
  other: 'text-ink-muted border-line',
};

export function hostLabelKey(host: HostKind | 'all', short = false): I18nKey {
  if (host === 'antigravity') return short ? 'host_antigravity_short' : 'host_antigravity';
  if (host === 'claude-code') return short ? 'host_claude_short' : 'host_claude';
  if (host === 'other') return 'host_other';
  return 'host_all';
}

export function HostBadge({ host, short }: { host: HostKind; short?: boolean }) {
  const { t } = useI18n();
  return (
    <span className={cx('inline-flex shrink-0 items-center rounded border px-1 text-[10.5px] leading-4 font-medium', HOST_STYLE[host])}>
      {t(hostLabelKey(host, short))}
    </span>
  );
}

export function Chip({ children, title, tone = 'neutral', className }: { children: ReactNode; title?: string; tone?: 'neutral' | 'warn' | 'err' | 'accent'; className?: string }) {
  const toneCls =
    tone === 'warn'
      ? 'bg-warn-soft text-warn'
      : tone === 'err'
        ? 'bg-err-soft text-err'
        : tone === 'accent'
          ? 'bg-accent-soft text-accent'
          : 'bg-surface-subtle text-ink-muted';
  return (
    <span title={title} className={cx('inline-flex max-w-full shrink-0 items-center truncate rounded px-1.5 text-[11px] leading-[18px]', toneCls, className)}>
      {children}
    </span>
  );
}

export function IconButton({
  label,
  children,
  active,
  className,
  ...rest
}: ButtonHTMLAttributes<HTMLButtonElement> & { label: string; active?: boolean }) {
  return (
    <button
      type="button"
      aria-label={label}
      title={label}
      className={cx(
        'inline-flex size-7 shrink-0 items-center justify-center rounded-md text-ink-muted transition-colors hover:bg-surface-subtle hover:text-ink disabled:opacity-40',
        active && 'bg-surface-subtle text-ink',
        className,
      )}
      {...rest}
    >
      {children}
    </button>
  );
}

export function Button({
  children,
  variant = 'default',
  className,
  ...rest
}: ButtonHTMLAttributes<HTMLButtonElement> & { variant?: 'default' | 'primary' | 'ghost' }) {
  return (
    <button
      type="button"
      className={cx(
        'inline-flex h-7 shrink-0 items-center gap-1.5 rounded-md px-2.5 text-xs font-medium transition-colors disabled:opacity-50',
        variant === 'primary' && 'bg-accent text-surface hover:opacity-90',
        variant === 'default' && 'border border-line bg-surface text-ink hover:bg-surface-muted',
        variant === 'ghost' && 'text-ink-muted hover:bg-surface-subtle hover:text-ink',
        className,
      )}
      {...rest}
    >
      {children}
    </button>
  );
}

export interface SegmentOption<T extends string> {
  value: T;
  label: ReactNode;
  count?: number;
  title?: string;
}

export function Segmented<T extends string>({
  value,
  options,
  onChange,
  className,
  size = 'md',
}: {
  value: T;
  options: SegmentOption<T>[];
  onChange: (v: T) => void;
  className?: string;
  size?: 'sm' | 'md';
}) {
  return (
    <div role="radiogroup" className={cx('flex min-w-0 rounded-md bg-surface-subtle p-0.5', className)}>
      {options.map((opt) => {
        const selected = opt.value === value;
        return (
          <button
            key={opt.value}
            type="button"
            role="radio"
            aria-checked={selected}
            title={opt.title}
            onClick={() => onChange(opt.value)}
            className={cx(
              'flex flex-auto items-center justify-center gap-1 rounded px-1.5 font-medium whitespace-nowrap transition-colors',
              size === 'sm' ? 'h-6 text-[11px]' : 'h-7 text-xs',
              selected ? 'bg-surface text-ink shadow-sm' : 'text-ink-muted hover:text-ink',
            )}
          >
            <span>{opt.label}</span>
            {opt.count !== undefined && (
              <span className={cx('tabular text-[10.5px]', selected ? 'text-ink-muted' : 'text-ink-subtle')}>{opt.count}</span>
            )}
          </button>
        );
      })}
    </div>
  );
}

export async function copyText(text: string): Promise<boolean> {
  try {
    if (navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(text);
      return true;
    }
  } catch {
    // Sandboxed iframes often deny the async clipboard API; fall back below.
  }
  try {
    const ta = document.createElement('textarea');
    ta.value = text;
    ta.setAttribute('readonly', '');
    ta.style.position = 'fixed';
    ta.style.opacity = '0';
    document.body.appendChild(ta);
    ta.select();
    const ok = document.execCommand('copy');
    document.body.removeChild(ta);
    return ok;
  } catch {
    return false;
  }
}

export function CopyButton({ text, label, compact }: { text: string; label?: string; compact?: boolean }) {
  const { t } = useI18n();
  const toast = useToast();
  const [done, setDone] = useState(false);
  const onClick = async () => {
    const ok = await copyText(text);
    if (ok) {
      setDone(true);
      setTimeout(() => setDone(false), 1200);
      toast(t('copied'));
    } else {
      toast(t('copy_failed'), 'error');
    }
  };
  if (compact) {
    return (
      <IconButton label={label || t('copy')} onClick={onClick} className="size-6">
        {done ? <Check className="size-3.5 text-ok" /> : <Copy className="size-3.5" />}
      </IconButton>
    );
  }
  return (
    <Button onClick={onClick}>
      {done ? <Check className="size-3.5 text-ok" /> : <Copy className="size-3.5" />}
      {label || t('copy')}
    </Button>
  );
}

export function EmptyState({ title, children, icon }: { title: string; children?: ReactNode; icon?: ReactNode }) {
  return (
    <div className="flex flex-col items-center justify-center gap-2 px-6 py-12 text-center">
      {icon && <div className="text-ink-subtle">{icon}</div>}
      <div className="text-sm text-ink-muted">{title}</div>
      {children}
    </div>
  );
}

export function Spinner({ className }: { className?: string }) {
  return <Loader2 className={cx('size-4 cw-spin text-ink-subtle', className)} aria-hidden />;
}

export function Select<T extends string>({
  value,
  onChange,
  options,
  className,
  ariaLabel,
}: {
  value: T;
  onChange: (v: T) => void;
  options: { value: T; label: string }[];
  className?: string;
  ariaLabel: string;
}) {
  return (
    <select
      aria-label={ariaLabel}
      value={value}
      onChange={(e) => onChange(e.target.value as T)}
      className={cx(
        'h-7 min-w-0 rounded-md border border-line bg-surface px-1.5 text-xs text-ink outline-none hover:border-ink-subtle focus:border-accent',
        className,
      )}
    >
      {options.map((o) => (
        <option key={o.value} value={o.value}>
          {o.label}
        </option>
      ))}
    </select>
  );
}
