import { memo, useMemo, type MouseEvent } from 'react';
import { renderMarkdown } from '../../lib/markdown';
import { cx } from '../common/primitives';

/**
 * Renders escape-first Markdown. Link clicks are routed through `onOpenLink`
 * (MCP host `openLink` inside Antigravity, `window.open` in the browser).
 */
export const Markdown = memo(function Markdown({
  text,
  onOpenLink,
  className,
}: {
  text: string;
  onOpenLink: (url: string) => void;
  className?: string;
}) {
  const html = useMemo(() => renderMarkdown(text), [text]);
  const onClick = (e: MouseEvent<HTMLDivElement>) => {
    const anchor = (e.target as HTMLElement).closest('a[data-href]');
    if (!anchor) return;
    e.preventDefault();
    const href = anchor.getAttribute('data-href') || '';
    if (/^https?:\/\//i.test(href)) onOpenLink(href);
  };
  // renderMarkdown escapes every text fragment before adding markup.
  return <div className={cx('cw-md text-[13px] text-ink', className)} onClick={onClick} dangerouslySetInnerHTML={{ __html: html }} />;
});
