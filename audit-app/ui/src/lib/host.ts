import { useCallback, useEffect, useRef, useState } from 'react';
import {
  App,
  applyDocumentTheme,
  applyHostFonts,
  applyHostStyleVariables,
  type McpUiHostCapabilities,
  type McpUiHostContext,
} from '@modelcontextprotocol/ext-apps';
import { z } from 'zod/v4';
import type { InitialAuditFilter, OpenAuditViewerPayload } from '../../../shared/types';

/**
 * `file-unsupported`: opened directly from disk (`file://`); the UI only explains how to open it.
 */
export type RuntimeMode = 'connecting' | 'mcp-app' | 'http' | 'file-unsupported';

/**
 * Antigravity surface: `aux_pane` (beside a conversation, conversation actions available),
 * `global` (full page from Plugins, no conversation), or `standalone` (browser via `--serve`).
 */
export type HostSurface = 'aux_pane' | 'global' | 'standalone';

export interface HostCapabilitiesSummary {
  serverTools: boolean;
  message: boolean;
  updateModelContext: boolean;
  openLinks: boolean;
}

export interface AuditHostState {
  mode: RuntimeMode;
  surface: HostSurface;
  app: App | null;
  theme: 'light' | 'dark';
  /** True when the theme follows the host (Antigravity) rather than a manual toggle. */
  hostThemed: boolean;
  locale: string | undefined;
  hostContext: McpUiHostContext | undefined;
  capabilities: HostCapabilitiesSummary;
  initialFilter: InitialAuditFilter;
  /** Increments whenever a new initial filter arrives (e.g. the agent re-invokes open_audit_viewer). */
  initialFilterVersion: number;
  hostError: string | null;
  setManualTheme: (theme: 'light' | 'dark') => void;
  attachRunContext: (label: string, text: string) => Promise<void>;
  sendFollowupMessage: (text: string, targetNew?: boolean) => Promise<void>;
  openWorkspaceFile: (absPath: string) => Promise<boolean>;
  openExternalLink: (url: string) => Promise<void>;
}

const DEFAULT_CAPABILITIES: HostCapabilitiesSummary = {
  serverTools: false,
  message: false,
  updateModelContext: false,
  openLinks: false,
};

function summarizeCapabilities(caps: McpUiHostCapabilities | undefined): HostCapabilitiesSummary {
  return {
    serverTools: Boolean(caps?.serverTools),
    message: Boolean(caps?.message),
    updateModelContext: Boolean(caps?.updateModelContext),
    openLinks: Boolean(caps?.openLinks),
  };
}

function detectInitialTheme(): 'light' | 'dark' {
  if (typeof window !== 'undefined' && window.matchMedia?.('(prefers-color-scheme: dark)').matches) {
    return 'dark';
  }
  return 'light';
}

function applyThemeAttr(theme: 'light' | 'dark') {
  document.documentElement.dataset.theme = theme;
  applyDocumentTheme(theme);
}

function toFileUri(absPath: string): string {
  const normalized = absPath.replace(/\\/g, '/');
  if (/^[a-zA-Z]:\//.test(normalized)) {
    return `file:///${encodeURI(normalized)}`;
  }
  return `file://${encodeURI(normalized.startsWith('/') ? normalized : `/${normalized}`)}`;
}

function extractFilterFromArgs(args: Record<string, unknown> | undefined): InitialAuditFilter {
  if (!args) return {};
  const filter: InitialAuditFilter = {};
  if (typeof args.run_id === 'string' && args.run_id) filter.run_id = args.run_id;
  if (typeof args.repo === 'string' && args.repo) filter.repo = args.repo;
  if (typeof args.days === 'number' && Number.isFinite(args.days) && args.days > 0) filter.days = args.days;
  if (args.caller === 'antigravity' || args.caller === 'claude-code' || args.caller === 'other' || args.caller === 'all') {
    filter.caller = args.caller;
  }
  if (typeof args.conversation_id === 'string' && args.conversation_id) filter.conversation_id = args.conversation_id;
  return filter;
}

function readStoredTheme(): 'light' | 'dark' | null {
  try {
    const v = window.localStorage.getItem('cw-audit.theme');
    return v === 'light' || v === 'dark' ? v : null;
  } catch {
    return null;
  }
}

function storeTheme(theme: 'light' | 'dark') {
  try {
    window.localStorage.setItem('cw-audit.theme', theme);
  } catch {
    // Storage is unavailable inside Antigravity's opaque-origin iframes; in-memory state is enough.
  }
}

const ToggleAuxPaneResultSchema = z.object({ isError: z.boolean().optional() }).passthrough();

/**
 * Connects to the Antigravity MCP Apps host when embedded in an iframe,
 * or immediately falls back to standalone HTTP (`--serve`) mode.
 */
export function useAuditHost(): AuditHostState {
  const isEmbedded = typeof window !== 'undefined' && window.parent !== window;
  const fallbackMode: RuntimeMode =
    typeof window !== 'undefined' && window.location.protocol === 'file:' ? 'file-unsupported' : 'http';

  const [mode, setMode] = useState<RuntimeMode>(isEmbedded ? 'connecting' : fallbackMode);
  const [app, setApp] = useState<App | null>(null);
  const [theme, setTheme] = useState<'light' | 'dark'>(() => (isEmbedded ? null : readStoredTheme()) ?? detectInitialTheme());
  const [hostThemed, setHostThemed] = useState(false);
  const [hostContext, setHostContext] = useState<McpUiHostContext | undefined>(undefined);
  const [capabilities, setCapabilities] = useState<HostCapabilitiesSummary>(DEFAULT_CAPABILITIES);
  const [initialFilter, setInitialFilter] = useState<InitialAuditFilter>({});
  const [initialFilterVersion, setInitialFilterVersion] = useState(0);
  const [hostError, setHostError] = useState<string | null>(null);
  const appRef = useRef<App | null>(null);

  useEffect(() => {
    applyThemeAttr(theme);
  }, [theme]);

  // Standalone without a saved choice: follow the OS theme live.
  useEffect(() => {
    if (isEmbedded || typeof window.matchMedia !== 'function') return;
    const mq = window.matchMedia('(prefers-color-scheme: dark)');
    const onChange = () => {
      if (!readStoredTheme()) setTheme(mq.matches ? 'dark' : 'light');
    };
    mq.addEventListener('change', onChange);
    return () => mq.removeEventListener('change', onChange);
  }, [isEmbedded]);

  useEffect(() => {
    if (!isEmbedded) return;

    let cancelled = false;
    const instance = new App(
      { name: 'Codex Worker Audit', version: '1.0.0' },
      {},
      { autoResize: true },
    );

    const applyHostCtx = (ctx: McpUiHostContext | undefined) => {
      if (!ctx) return;
      setHostContext((prev) => ({ ...prev, ...ctx }));
      if (ctx.theme === 'light' || ctx.theme === 'dark') {
        setTheme(ctx.theme);
        setHostThemed(true);
        applyThemeAttr(ctx.theme);
      }
      if (ctx.styles?.variables) {
        applyHostStyleVariables(ctx.styles.variables);
      }
      if (ctx.styles?.css?.fonts) {
        applyHostFonts(ctx.styles.css.fonts);
      }
    };

    // Register handlers BEFORE connect() so no initial tool input/result notification is missed.
    instance.ontoolinput = ({ arguments: args }) => {
      const next = extractFilterFromArgs(args);
      if (Object.keys(next).length > 0) {
        setInitialFilter(next);
        setInitialFilterVersion((v) => v + 1);
      }
    };

    instance.ontoolresult = (result) => {
      const sc = result?.structuredContent as Partial<OpenAuditViewerPayload> | undefined;
      if (sc?.initial_filter && Object.keys(sc.initial_filter).length > 0) {
        setInitialFilter(sc.initial_filter);
        setInitialFilterVersion((v) => v + 1);
      }
    };

    instance.onhostcontextchanged = (ctx) => {
      applyHostCtx(ctx);
    };

    instance.onerror = (err) => {
      if (!cancelled) setHostError(err.message);
    };

    instance
      .connect()
      .then(() => {
        if (cancelled) return;
        appRef.current = instance;
        setApp(instance);
        setCapabilities(summarizeCapabilities(instance.getHostCapabilities()));
        applyHostCtx(instance.getHostContext());
        setMode('mcp-app');
      })
      .catch((err: unknown) => {
        if (cancelled) return;
        setHostError(err instanceof Error ? err.message : String(err));
        setMode(fallbackMode);
      });

    return () => {
      cancelled = true;
    };
  }, [fallbackMode, isEmbedded]);

  const setManualTheme = useCallback((next: 'light' | 'dark') => {
    setTheme(next);
    applyThemeAttr(next);
    storeTheme(next);
  }, []);

  const openExternalLink = useCallback(async (url: string) => {
    if (!/^https?:\/\//i.test(url)) return;
    const inst = appRef.current;
    if (inst && inst.getHostCapabilities()?.openLinks) {
      try {
        await inst.openLink({ url });
        return;
      } catch {
        // Fall through to window.open.
      }
    }
    window.open(url, '_blank', 'noopener,noreferrer');
  }, []);

  const attachRunContext = useCallback(async (label: string, text: string) => {
    const inst = appRef.current;
    if (!inst || !inst.getHostCapabilities()?.updateModelContext) return;
    await inst.updateModelContext({
      content: [
        {
          type: 'text',
          text,
          _meta: {
            'com.google.antigravity/ui': { label },
          },
        } as unknown as { type: 'text'; text: string },
      ],
    });
  }, []);

  const sendFollowupMessage = useCallback(async (text: string, targetNew = false) => {
    const inst = appRef.current;
    if (!inst || !inst.getHostCapabilities()?.message) return;
    await inst.sendMessage({
      role: 'user',
      content: [{ type: 'text', text }],
      ...(targetNew ? { _meta: { 'com.google.antigravity/message': { target: 'new' } } } : {}),
    } as Parameters<App['sendMessage']>[0]);
  }, []);

  const openWorkspaceFile = useCallback(async (absPath: string): Promise<boolean> => {
    const inst = appRef.current;
    if (!inst || !absPath) return false;
    try {
      const requestExtension = inst.request.bind(inst) as (
        req: { method: string; params?: Record<string, unknown> },
        schema: typeof ToggleAuxPaneResultSchema,
      ) => Promise<z.infer<typeof ToggleAuxPaneResultSchema>>;
      const res = await requestExtension(
        {
          method: 'com.google.antigravity/toggle-aux-pane',
          params: { tabType: 'fileView', uri: toFileUri(absPath) },
        },
        ToggleAuxPaneResultSchema,
      );
      return !res.isError;
    } catch {
      return false;
    }
  }, []);

  const surface: HostSurface =
    mode !== 'mcp-app' ? 'standalone' : capabilities.message || capabilities.updateModelContext ? 'aux_pane' : 'global';

  return {
    mode,
    surface,
    app,
    theme,
    hostThemed,
    locale: typeof hostContext?.locale === 'string' ? hostContext.locale : undefined,
    hostContext,
    capabilities,
    initialFilter,
    initialFilterVersion,
    hostError,
    setManualTheme,
    attachRunContext,
    sendFollowupMessage,
    openWorkspaceFile,
    openExternalLink,
  };
}
