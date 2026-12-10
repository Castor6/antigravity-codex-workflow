import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { McpServer } from '@modelcontextprotocol/sdk/server/mcp.js';
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js';
import {
  RESOURCE_MIME_TYPE,
  registerAppResource,
  registerAppTool,
} from '@modelcontextprotocol/ext-apps/server';
import { z } from 'zod';
import { AuditStore, AuditStoreError } from './audit-store.js';
import { UiPrefsStore } from './ui-prefs-store.js';
import { WorkerConfigError, WorkerConfigStore } from './worker-config-store.js';
import { UI_PREFS_BOUNDS, UI_SURFACES } from '../shared/ui-prefs.js';
import { WORKER_CONFIG_SCENES } from '../shared/worker-config.js';
import type { OpenAuditViewerPayload } from '../shared/types.js';

const APP_RESOURCE_URI = 'ui://codex-worker/audit-viewer.html';
const SERVER_VERSION = '1.0.0';

interface CliConfig {
  auditDir?: string;
  sessionsDir?: string;
  sessionsEnabled?: boolean;
  htmlPath?: string;
  configPath?: string;
  codexHome?: string;
  prefsPath?: string;
}

function parseCliArgs(argv: string[]): CliConfig {
  const cfg: CliConfig = {};
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === '--dir' && i + 1 < argv.length) {
      cfg.auditDir = argv[++i];
    } else if (arg.startsWith('--dir=')) {
      cfg.auditDir = arg.slice('--dir='.length);
    } else if (arg === '--sessions-dir' && i + 1 < argv.length) {
      cfg.sessionsDir = argv[++i];
    } else if (arg.startsWith('--sessions-dir=')) {
      cfg.sessionsDir = arg.slice('--sessions-dir='.length);
    } else if (arg === '--html' && i + 1 < argv.length) {
      cfg.htmlPath = argv[++i];
    } else if (arg.startsWith('--html=')) {
      cfg.htmlPath = arg.slice('--html='.length);
    } else if (arg === '--no-sessions') {
      cfg.sessionsEnabled = false;
    } else if (arg === '--config' && i + 1 < argv.length) {
      cfg.configPath = argv[++i];
    } else if (arg.startsWith('--config=')) {
      cfg.configPath = arg.slice('--config='.length);
    } else if (arg === '--codex-home' && i + 1 < argv.length) {
      cfg.codexHome = argv[++i];
    } else if (arg.startsWith('--codex-home=')) {
      cfg.codexHome = arg.slice('--codex-home='.length);
    } else if (arg === '--prefs' && i + 1 < argv.length) {
      cfg.prefsPath = argv[++i];
    } else if (arg.startsWith('--prefs=')) {
      cfg.prefsPath = arg.slice('--prefs='.length);
    }
  }
  return cfg;
}

function resolveHtmlPath(cliHtml?: string): string {
  if (cliHtml) return path.resolve(cliHtml);
  if (process.env.CODEX_WORKER_APP_HTML) return path.resolve(process.env.CODEX_WORKER_APP_HTML);
  const scriptDir = path.dirname(fileURLToPath(import.meta.url));
  return path.resolve(scriptDir, 'audit-app.html');
}

function readAppHtml(htmlPath: string): string {
  try {
    const text = fs.readFileSync(htmlPath, 'utf8');
    if (text.trim().length > 0) return text;
  } catch {
    // Fall through to diagnostic placeholder HTML.
  }
  return [
    '<!doctype html>',
    '<html lang="en"><head><meta charset="utf-8"><title>Codex Worker Audit</title></head>',
    '<body style="font-family:system-ui,sans-serif;padding:24px;">',
    '<h2>Codex Worker Audit UI is not built yet</h2>',
    `<p>Expected single-file HTML bundle at: <code>${htmlPath.replace(/</g, '&lt;')}</code></p>`,
    '<p>Run <code>npm run build</code> inside <code>audit-app/</code>, then reopen this view.</p>',
    '</body></html>',
  ].join('');
}

function toolError(err: unknown) {
  const message =
    err instanceof AuditStoreError
      ? err.message
      : err instanceof WorkerConfigError
        ? `${err.code}: ${err.message}`
        : err instanceof Error
          ? err.message
          : String(err);
  return {
    isError: true,
    content: [{ type: 'text' as const, text: message }],
  };
}

function asRecord(value: unknown): Record<string, unknown> {
  return value as Record<string, unknown>;
}

export function createAuditMcpServer(cli: CliConfig = {}) {
  const scriptPath = fileURLToPath(import.meta.url);
  const htmlPath = resolveHtmlPath(cli.htmlPath);
  const store = new AuditStore({
    auditDir: cli.auditDir,
    sessionsDir: cli.sessionsDir,
    sessionsEnabled: cli.sessionsEnabled,
    scriptPath,
  });
  const configStore = new WorkerConfigStore({ configPath: cli.configPath, codexHome: cli.codexHome });
  const prefsStore = new UiPrefsStore(cli.prefsPath);

  const server = new McpServer({
    name: 'codex-worker-audit',
    version: SERVER_VERSION,
  });

  registerAppResource(
    server,
    'Codex Worker Audit Viewer',
    APP_RESOURCE_URI,
    {
      description: 'Read-only interactive audit viewer for local Codex Worker runs and session traces.',
      _meta: {
        ui: {
          prefersBorder: false,
        },
      },
    },
    async () => ({
      contents: [
        {
          uri: APP_RESOURCE_URI,
          mimeType: RESOURCE_MIME_TYPE,
          text: readAppHtml(htmlPath),
          _meta: {
            ui: {
              prefersBorder: false,
            },
          },
        },
      ],
    }),
  );

  registerAppTool(
    server,
    'open_audit_viewer',
    {
      title: 'Codex Worker',
      description:
        'Open the local read-only Codex Worker audit dashboard in Antigravity (side panel or full page) to inspect past runs, active runs, and session traces.',
      inputSchema: {
        run_id: z.string().min(1).max(128).optional().describe('Optional run_id to focus on open.'),
        repo: z.string().min(1).max(256).optional().describe('Optional repository name or path filter.'),
        days: z.number().int().positive().max(3650).optional().describe('Optional rolling day window filter.'),
        caller: z
          .enum(['antigravity', 'claude-code', 'other', 'all'])
          .optional()
          .describe('Optional host filter (defaults to antigravity inside Antigravity).'),
        conversation_id: z
          .string()
          .min(1)
          .max(128)
          .optional()
          .describe('Optional host conversation/session id to focus on open.'),
      },
      annotations: {
        readOnlyHint: true,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false,
      },
      _meta: {
        ui: {
          resourceUri: APP_RESOURCE_URI,
        },
        'com.google.antigravity/ui': {
          entrypoints: [
            { type: 'aux_pane', title: 'Codex Worker' },
            { type: 'global', title: 'Codex Worker' },
          ],
        },
      },
    },
    async (args) => {
      try {
        const meta = store.getMeta();
        const records = store.readLedgerRecords();
        const doneIds = new Set(records.map((r) => r.run_id));
        const active = store.listActiveRuns(doneIds);
        const latest = records.length > 0 ? records[records.length - 1] : null;
        const payload: OpenAuditViewerPayload = {
          initial_filter: {
            ...(args?.run_id ? { run_id: args.run_id } : {}),
            ...(args?.repo ? { repo: args.repo } : {}),
            ...(args?.days ? { days: args.days } : {}),
            ...(args?.caller ? { caller: args.caller } : {}),
            ...(args?.conversation_id ? { conversation_id: args.conversation_id } : {}),
          },
          meta,
          summary: {
            total_records: records.length,
            active_count: active.runs.length,
            latest_run_id: latest?.run_id ?? null,
            latest_started_at: latest?.started_at ?? null,
          },
        };
        const lines = [
          `Codex Worker Audit Viewer ready (${meta.audit_dir}).`,
          `Recorded runs: ${records.length} | Active runs: ${active.runs.length}`,
          latest ? `Latest run: ${latest.run_id} (${latest.status || 'unknown'}, ${latest.started_at || 'n/a'})` : 'No audit records found yet.',
        ];
        return {
          content: [{ type: 'text' as const, text: lines.join('\n') }],
          structuredContent: asRecord(payload),
        };
      } catch (err) {
        return toolError(err);
      }
    },
  );

  registerAppTool(
    server,
    'audit_get_overview',
    {
      title: 'Get Audit Overview',
      description: 'Read local audit metadata, recent ledger records, and currently active runs.',
      inputSchema: {
        limit: z.number().int().positive().max(5000).optional().describe('Maximum number of most recent records to return (default 2000).'),
        ledger_cursor: z
          .string()
          .max(512)
          .optional()
          .describe('Cursor from a previous response; when given, only ledger changes are returned.'),
      },
      annotations: {
        readOnlyHint: true,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false,
      },
      _meta: {
        ui: {
          visibility: ['app'],
        },
      },
    },
    async (args) => {
      try {
        const overview = store.getOverview(args?.limit, args?.ledger_cursor);
        const summary = `Loaded ${overview.returned_records}/${overview.total_records} records (${overview.ledger_mode}) and ${overview.active_runs.length} active runs from ${overview.meta.audit_dir}.`;
        return {
          content: [{ type: 'text' as const, text: summary }],
          structuredContent: asRecord(overview),
        };
      } catch (err) {
        return toolError(err);
      }
    },
  );

  registerAppTool(
    server,
    'audit_get_run',
    {
      title: 'Get Audit Run Detail',
      description: 'Read prompt, output, and raw log snapshots for a specific completed or active audit run.',
      inputSchema: {
        run_id: z.string().min(1).max(128).describe('Exact run_id to inspect.'),
      },
      annotations: {
        readOnlyHint: true,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false,
      },
      _meta: {
        ui: {
          visibility: ['app'],
        },
      },
    },
    async ({ run_id }) => {
      try {
        const detail = store.getRunDetail(run_id);
        const summary = `Run ${detail.run_id}: active=${detail.active}, prompt=${detail.prompt.exists}, output=${detail.output.exists}, log=${detail.log.exists}.`;
        return {
          content: [{ type: 'text' as const, text: summary }],
          structuredContent: asRecord(detail),
        };
      } catch (err) {
        return toolError(err);
      }
    },
  );

  registerAppTool(
    server,
    'audit_get_trace',
    {
      title: 'Get Audit Session Trace Chunk',
      description: 'Incrementally read slimmed Codex session rollout trace events and token usage for a run.',
      inputSchema: {
        run_id: z.string().min(1).max(128).describe('Exact run_id whose session rollout to inspect.'),
        offset: z.number().int().nonnegative().optional().describe('Byte offset into the rollout JSONL file (default 0).'),
      },
      annotations: {
        readOnlyHint: true,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false,
      },
      _meta: {
        ui: {
          visibility: ['app'],
        },
      },
    },
    async ({ run_id, offset }) => {
      try {
        const chunk = store.getTraceChunk(run_id, offset ?? 0);
        const summary = `Trace ${chunk.run_id}: found=${chunk.found}, events=${chunk.events.length}, offset=${chunk.offset}/${chunk.size}.`;
        return {
          content: [{ type: 'text' as const, text: summary }],
          structuredContent: asRecord(chunk),
        };
      } catch (err) {
        return toolError(err);
      }
    },
  );

  registerAppTool(
    server,
    'worker_config_get',
    {
      title: 'Get Codex Worker Config',
      description:
        'UI-only: read per-scene model/effort settings from ~/.codex-worker/config.toml plus the local Codex model catalog.',
      inputSchema: {},
      annotations: {
        readOnlyHint: true,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false,
      },
      _meta: {
        ui: {
          visibility: ['app'],
        },
      },
    },
    async () => {
      try {
        const snapshot = configStore.getSnapshot();
        return {
          content: [{ type: 'text' as const, text: `Config ${snapshot.path || '(disabled)'}: exists=${snapshot.exists}.` }],
          structuredContent: asRecord(snapshot),
        };
      } catch (err) {
        return toolError(err);
      }
    },
  );

  const sectionEnum = z.enum(['audit', ...WORKER_CONFIG_SCENES] as [string, ...string[]]);
  registerAppTool(
    server,
    'worker_config_save',
    {
      title: 'Save Codex Worker Config',
      description:
        'UI-only settings editor action: OVERWRITES selected model/effort/audit keys in the user\'s ~/.codex-worker/config.toml. ' +
        'Do not call this from a model; it exists for the Codex Worker settings page and requires the base_etag from worker_config_get.',
      inputSchema: {
        base_etag: z.string().min(1).max(128).describe('etag from worker_config_get; the save is rejected if the file changed since.'),
        changes: z
          .array(
            z.object({
              section: sectionEnum,
              key: z.enum(['model', 'effort', 'mode', 'raw_log', 'retention_days']),
              value: z.string().max(64),
            }),
          )
          .min(1)
          .max(32),
      },
      annotations: {
        readOnlyHint: false,
        destructiveHint: true,
        idempotentHint: true,
        openWorldHint: false,
      },
      _meta: {
        ui: {
          visibility: ['app'],
        },
      },
    },
    async ({ base_etag, changes }) => {
      try {
        const snapshot = configStore.save({
          base_etag,
          changes: changes as Parameters<WorkerConfigStore['save']>[0]['changes'],
        });
        return {
          content: [{ type: 'text' as const, text: `Saved ${changes.length} change(s) to ${snapshot.path}.` }],
          structuredContent: asRecord(snapshot),
        };
      } catch (err) {
        return toolError(err);
      }
    },
  );

  registerAppTool(
    server,
    'ui_prefs_get',
    {
      title: 'Get Codex Worker Viewer Preferences',
      description: 'UI-only: read the audit viewer layout preferences from ~/.codex-worker/ui-prefs.json.',
      inputSchema: {},
      annotations: {
        readOnlyHint: true,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false,
      },
      _meta: {
        ui: {
          visibility: ['app'],
        },
      },
    },
    async () => {
      try {
        const prefs = prefsStore.read();
        return {
          content: [{ type: 'text' as const, text: `Viewer preferences for ${Object.keys(prefs.layout).length} surface(s).` }],
          structuredContent: asRecord(prefs),
        };
      } catch (err) {
        return toolError(err);
      }
    },
  );

  const { sidebarWidth, inspectorWidth } = UI_PREFS_BOUNDS;
  registerAppTool(
    server,
    'ui_prefs_save',
    {
      title: 'Save Codex Worker Viewer Preferences',
      description:
        'UI-only: store the audit viewer layout (sidebar and run panel widths) for one surface in ~/.codex-worker/ui-prefs.json. ' +
        'Do not call this from a model; the viewer calls it when the user resizes or collapses a panel.',
      inputSchema: {
        surface: z.enum(UI_SURFACES as unknown as [string, ...string[]]),
        layout: z
          .object({
            sidebar_width: z.number().int().min(sidebarWidth.min).max(sidebarWidth.max),
            sidebar_collapsed: z.boolean(),
            inspector_width: z.number().int().min(inspectorWidth.min).max(inspectorWidth.max),
            inspector_maximized: z.boolean(),
          })
          .strict(),
      },
      annotations: {
        readOnlyHint: false,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false,
      },
      _meta: {
        ui: {
          visibility: ['app'],
        },
      },
    },
    async ({ surface, layout }) => {
      try {
        const prefs = prefsStore.saveLayout(surface as Parameters<UiPrefsStore['saveLayout']>[0], layout);
        return {
          content: [{ type: 'text' as const, text: `Saved ${surface} layout to ${prefsStore.path}.` }],
          structuredContent: asRecord(prefs),
        };
      } catch (err) {
        return toolError(err);
      }
    },
  );

  return server;
}

async function main() {
  const cli = parseCliArgs(process.argv.slice(2));
  const server = createAuditMcpServer(cli);
  const transport = new StdioServerTransport();
  await server.connect(transport);
}

main().catch((err) => {
  process.stderr.write(`codex-worker MCP server fatal error: ${err instanceof Error ? err.stack || err.message : String(err)}\n`);
  process.exit(1);
});
