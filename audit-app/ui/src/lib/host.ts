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

export type RuntimeMode = 'connecting' | 'mcp-app' | 'http' | 'file';

export interface HostCapabilitiesSummary {
  serverTools: boolean;
  message: boolean;
  updateModelContext: boolean;
  openLinks: boolean;
}

export interface AuditHostState {
  mode: RuntimeMode;
  app: App | null;
  theme: 'light' | 'dark';
  hostContext: McpUiHostContext | undefined;
  capabilities: HostCapabilitiesSummary;
  initialFilter: InitialAuditFilter;
  hostError: string | null;
  setManualTheme: (theme: 'light' | 'dark') => void;
  attachRunContext: (label: string, text: string) => Promise<void>;
  sendFollowupMessage: (text: string, targetNew?: boolean) => Promise<void>;
  openWorkspaceFile: (absPath: string) => Promise<boolean>;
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
  return filter;
}

const ToggleAuxPaneResultSchema = z.object({ isError: z.boolean().optional() }).passthrough();

/**
 * Connects to the Antigravity MCP Apps host when embedded in an iframe,
 * or immediately falls back to standalone HTTP (`--serve`) / offline `file://` mode.
 */
export function useAuditHost(): AuditHostState {
  const isEmbedded = typeof window !== 'undefined' && window.parent !== window;
  const fallbackMode: RuntimeMode =
    typeof window !== 'undefined' && window.location.protocol === 'file:' ? 'file' : 'http';

  const [mode, setMode] = useState<RuntimeMode>(isEmbedded ? 'connecting' : fallbackMode);
  const [app, setApp] = useState<App | null>(null);
  const [theme, setTheme] = useState<'light' | 'dark'>(detectInitialTheme);
  const [hostContext, setHostContext] = useState<McpUiHostContext | undefined>(undefined);
  const [capabilities, setCapabilities] = useState<HostCapabilitiesSummary>(DEFAULT_CAPABILITIES);
  const [initialFilter, setInitialFilter] = useState<InitialAuditFilter>({});
  const [hostError, setHostError] = useState<string | null>(null);
  const appRef = useRef<App | null>(null);

  useEffect(() => {
    applyThemeAttr(theme);
  }, [theme]);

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
      if (Object.keys(next).length > 0) setInitialFilter(next);
    };

    instance.ontoolresult = (result) => {
      const sc = result?.structuredContent as Partial<OpenAuditViewerPayload> | undefined;
      if (sc?.initial_filter) {
        setInitialFilter(sc.initial_filter);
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

  return {
    mode,
    app,
    theme,
    hostContext,
    capabilities,
    initialFilter,
    hostError,
    setManualTheme,
    attachRunContext,
    sendFollowupMessage,
    openWorkspaceFile,
  };
}
