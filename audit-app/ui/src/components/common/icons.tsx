import { Terminal } from 'lucide-react';
import type { ReactNode, SVGProps } from 'react';
import type { HostKind } from '../../../../shared/types';

/*
 * Monochrome brand glyphs (currentColor), path data from @lobehub/icons-static-svg
 * (MIT, https://github.com/lobehub/lobe-icons). Inlined because the Antigravity
 * MCP App CSP forbids loading remote assets.
 */

type GlyphProps = Omit<SVGProps<SVGSVGElement>, 'viewBox' | 'fill'> & { title?: string };

function Glyph({ title, children, ...rest }: GlyphProps & { children: ReactNode }) {
  return (
    <svg
      viewBox="0 0 24 24"
      fill="currentColor"
      fillRule="evenodd"
      role={title ? 'img' : undefined}
      aria-label={title}
      aria-hidden={title ? undefined : true}
      {...rest}
    >
      {title && <title>{title}</title>}
      {children}
    </svg>
  );
}

export function AntigravityIcon(props: GlyphProps) {
  return (
    <Glyph {...props}>
      <path d="M21.751 22.607c1.34 1.005 3.35.335 1.508-1.508C17.73 15.74 18.904 1 12.037 1 5.17 1 6.342 15.74.815 21.1c-2.01 2.009.167 2.511 1.507 1.506 5.192-3.517 4.857-9.714 9.715-9.714 4.857 0 4.522 6.197 9.714 9.715z" />
    </Glyph>
  );
}

export function ClaudeCodeIcon(props: GlyphProps) {
  return (
    <Glyph {...props}>
      <path
        clipRule="evenodd"
        d="M20.998 10.949H24v3.102h-3v3.028h-1.487V20H18v-2.921h-1.487V20H15v-2.921H9V20H7.488v-2.921H6V20H4.487v-2.921H3V14.05H0V10.95h3V5h17.998v5.949zM6 10.949h1.488V8.102H6v2.847zm10.51 0H18V8.102h-1.49v2.847z"
      />
    </Glyph>
  );
}

export function CodexIcon(props: GlyphProps) {
  return (
    <Glyph {...props}>
      <path
        clipRule="evenodd"
        d="M8.086.457a6.105 6.105 0 013.046-.415c1.333.153 2.521.72 3.564 1.7a.117.117 0 00.107.029c1.408-.346 2.762-.224 4.061.366l.063.03.154.076c1.357.703 2.33 1.77 2.918 3.198.278.679.418 1.388.421 2.126a5.655 5.655 0 01-.18 1.631.167.167 0 00.04.155 5.982 5.982 0 011.578 2.891c.385 1.901-.01 3.615-1.183 5.14l-.182.22a6.063 6.063 0 01-2.934 1.851.162.162 0 00-.108.102c-.255.736-.511 1.364-.987 1.992-1.199 1.582-2.962 2.462-4.948 2.451-1.583-.008-2.986-.587-4.21-1.736a.145.145 0 00-.14-.032c-.518.167-1.04.191-1.604.185a5.924 5.924 0 01-2.595-.622 6.058 6.058 0 01-2.146-1.781c-.203-.269-.404-.522-.551-.821a7.74 7.74 0 01-.495-1.283 6.11 6.11 0 01-.017-3.064.166.166 0 00.008-.074.115.115 0 00-.037-.064 5.958 5.958 0 01-1.38-2.202 5.196 5.196 0 01-.333-1.589 6.915 6.915 0 01.188-2.132c.45-1.484 1.309-2.648 2.577-3.493.282-.188.55-.334.802-.438.286-.12.573-.22.861-.304a.129.129 0 00.087-.087A6.016 6.016 0 015.635 2.31C6.315 1.464 7.132.846 8.086.457zm-.804 7.85a.848.848 0 00-1.473.842l1.694 2.965-1.688 2.848a.849.849 0 001.46.864l1.94-3.272a.849.849 0 00.007-.854l-1.94-3.393zm5.446 6.24a.849.849 0 000 1.695h4.848a.849.849 0 000-1.696h-4.848z"
      />
    </Glyph>
  );
}

/** Codex Worker project mark (`assets/logo.svg`), drawn in currentColor so it follows the theme. */
export function CodexWorkerLogo({ className, title }: { className?: string; title?: string }) {
  return (
    <svg
      viewBox="0 0 64 64"
      fill="none"
      stroke="currentColor"
      className={className}
      role={title ? 'img' : undefined}
      aria-label={title}
      aria-hidden={title ? undefined : true}
    >
      {title && <title>{title}</title>}
      <path
        d="M 32.00 5.20 C 36.68 5.20 39.12 12.55 42.20 14.33 C 45.28 16.11 52.87 14.55 55.21 18.60 C 57.55 22.65 52.40 28.44 52.40 32.00 C 52.40 35.56 57.55 41.35 55.21 45.40 C 52.87 49.45 45.28 47.89 42.20 49.67 C 39.12 51.45 36.68 58.80 32.00 58.80 C 27.32 58.80 24.88 51.45 21.80 49.67 C 18.72 47.89 11.13 49.45 8.79 45.40 C 6.45 41.35 11.60 35.56 11.60 32.00 C 11.60 28.44 6.45 22.65 8.79 18.60 C 11.13 14.55 18.72 16.11 21.80 14.33 C 24.88 12.55 27.32 5.20 32.00 5.20 Z"
        strokeWidth="4.8"
        strokeLinejoin="round"
      />
      <path d="M 22 24 L 30.5 32 L 22 40" strokeWidth="5.2" strokeLinecap="round" strokeLinejoin="round" />
      <path d="M 34 40 L 42.5 40" strokeWidth="5.2" strokeLinecap="round" />
    </svg>
  );
}

/** Glyph for the agent host that launched a run; `other` uses a generic terminal. */
export function HostIcon({ host, className, title }: { host: HostKind; className?: string; title?: string }) {
  if (host === 'antigravity') return <AntigravityIcon className={className} title={title} />;
  if (host === 'claude-code') return <ClaudeCodeIcon className={className} title={title} />;
  return title ? <Terminal className={className} aria-label={title} role="img" /> : <Terminal className={className} />;
}
