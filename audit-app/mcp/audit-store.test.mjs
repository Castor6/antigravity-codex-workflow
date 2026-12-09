import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, '../..');
const serverBundle = path.join(repoRoot, 'scripts', 'mcp-server.mjs');

function makeFixture() {
  const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'cw-mcp-test-'));
  const auditDir = path.join(tmpRoot, 'audit');
  const runsDir = path.join(auditDir, 'runs', '2026-12', '20261209T100000Z_abc123');
  const activeDir = path.join(auditDir, 'active');
  const sessionsDir = path.join(tmpRoot, 'sessions', '2026', '12', '09');
  const outsideFile = path.join(tmpRoot, 'secret.txt');
  const htmlPath = path.join(tmpRoot, 'test-app.html');

  fs.mkdirSync(runsDir, { recursive: true });
  fs.mkdirSync(activeDir, { recursive: true });
  fs.mkdirSync(sessionsDir, { recursive: true });

  const promptFile = path.join(runsDir, 'prompt.txt');
  const outFile = path.join(runsDir, 'output.md');
  const logFile = path.join(runsDir, 'raw.log');
  fs.writeFileSync(promptFile, 'PROMPT_FIXTURE_ALPHA', 'utf8');
  fs.writeFileSync(outFile, 'OUTPUT_FIXTURE_OMEGA', 'utf8');
  fs.writeFileSync(logFile, 'raw log line 1\nraw log line 2\n', 'utf8');
  fs.writeFileSync(outsideFile, 'DO_NOT_LEAK', 'utf8');
  fs.writeFileSync(htmlPath, '<!doctype html><html><title>Codex Worker Audit</title><body>ok</body></html>', 'utf8');

  const sessionId = '11111111-2222-3333-4444-555555555555';
  const rolloutFile = path.join(sessionsDir, `rollout-2026-12-09T10-00-00-${sessionId}.jsonl`);
  const rolloutLines = [
    JSON.stringify({ type: 'session_meta', timestamp: '2026-12-09T10:00:00Z', payload: { id: sessionId } }),
    JSON.stringify({ type: 'turn_context', timestamp: '2026-12-09T10:00:01Z', payload: { turn_id: 't1', model: 'gpt-6.2-sol', effort: 'high', cwd: '/repo' } }),
    JSON.stringify({ type: 'event_msg', timestamp: '2026-12-09T10:00:02Z', payload: { type: 'task_started', turn_id: 't1', model_context_window: 200000 } }),
    JSON.stringify({ type: 'response_item', timestamp: '2026-12-09T10:00:03Z', payload: { type: 'message', role: 'assistant', turn_id: 't1', content: [{ text: 'Hello trace!' }] } }),
    JSON.stringify({ type: 'event_msg', timestamp: '2026-12-09T10:00:04Z', payload: { type: 'token_count', info: { total_token_usage: { input_tokens: 100, output_tokens: 50, total_tokens: 150 }, model_context_window: 200000 } } }),
  ];
  fs.writeFileSync(rolloutFile, `${rolloutLines.join('\n')}\n`, 'utf8');

  const records = [
    {
      run_id: '20261209T100000Z_abc123',
      status: 'ok',
      started_at: '2026-12-09T10:00:00Z',
      duration_ms: 4200,
      scene: 'review.l2',
      label: 'Review: auth middleware',
      caller: 'antigravity',
      antigravity_conversation_id: '94e300d5-432f-4f68-b566-2fcda1821c2d',
      antigravity_conversation_title: 'Auth Middleware Hardening',
      session_id: sessionId,
      repo_root: '/repo/demo',
      effective_model: 'gpt-6.2-sol',
      effective_effort: 'xhigh',
      tokens_used: 150,
      prompt_file: promptFile,
      out_file: outFile,
      log_file: logFile,
    },
    {
      run_id: '20261209T100500Z_escape01',
      status: 'error',
      started_at: '2026-12-09T10:05:00Z',
      prompt_file: outsideFile,
    },
  ];
  fs.writeFileSync(
    path.join(auditDir, 'audit.jsonl'),
    `${records.map((r) => JSON.stringify(r)).join('\n')}\n`,
    'utf8',
  );

  // Active run pointing to current test process PID so it counts as alive.
  fs.writeFileSync(
    path.join(activeDir, '20261209T101000Z_live01.json'),
    JSON.stringify({
      run_id: '20261209T101000Z_live01',
      started_at: '2026-12-09T10:10:00Z',
      scene: 'backend',
      label: 'Backend: billing service',
      antigravity_conversation_id: '69b6fbc9-1b95-400e-a5d6-1543f5abb978',
      antigravity_conversation_title: 'Subscription Billing Rollout',
      wrapper_pid: process.pid,
      log_file: logFile,
    }),
    'utf8',
  );

  return { tmpRoot, auditDir, sessionsRoot: path.join(tmpRoot, 'sessions'), htmlPath, sessionId };
}

test('bundled MCP server exposes ui resource, entrypoints, visibility, and read-only audit tools', async () => {
  assert.ok(fs.existsSync(serverBundle), `expected bundled server at ${serverBundle}`);
  const fx = makeFixture();
  const transport = new StdioClientTransport({
    command: process.execPath,
    args: [serverBundle, '--dir', fx.auditDir, '--sessions-dir', fx.sessionsRoot, '--html', fx.htmlPath],
  });
  const client = new Client({ name: 'mcp-test-client', version: '1.0.0' });

  try {
    await client.connect(transport);

    // 1. Verify tools and Antigravity UI metadata.
    const { tools } = await client.listTools();
    const byName = new Map(tools.map((t) => [t.name, t]));
    assert.deepEqual([...byName.keys()].sort(), [
      'audit_get_overview',
      'audit_get_run',
      'audit_get_trace',
      'open_audit_viewer',
    ]);

    const openTool = byName.get('open_audit_viewer');
    assert.equal(openTool?._meta?.ui?.resourceUri, 'ui://codex-worker/audit-viewer.html');
    const entrypoints = openTool?._meta?.['com.google.antigravity/ui']?.entrypoints;
    assert.deepEqual(entrypoints, [
      { type: 'aux_pane', title: 'Codex Worker' },
      { type: 'global', title: 'Codex Worker' },
    ]);

    for (const appOnlyName of ['audit_get_overview', 'audit_get_run', 'audit_get_trace']) {
      assert.deepEqual(byName.get(appOnlyName)?._meta?.ui?.visibility, ['app']);
    }

    // 2. Verify UI resource MIME type and HTML content.
    const { resources } = await client.listResources();
    const appRes = resources.find((r) => r.uri === 'ui://codex-worker/audit-viewer.html');
    assert.ok(appRes, 'expected ui://codex-worker/audit-viewer.html resource');
    assert.equal(appRes.mimeType, 'text/html;profile=mcp-app');

    const readRes = await client.readResource({ uri: 'ui://codex-worker/audit-viewer.html' });
    assert.equal(readRes.contents[0].mimeType, 'text/html;profile=mcp-app');
    assert.match(readRes.contents[0].text, /Codex Worker Audit/);

    // 3. Verify open_audit_viewer works with empty `{}` (entrypoint launch contract).
    const openRes = await client.callTool({ name: 'open_audit_viewer', arguments: {} });
    assert.notEqual(openRes.isError, true);
    assert.equal(openRes.structuredContent.summary.total_records, 2);
    assert.equal(openRes.structuredContent.summary.active_count, 1);

    // 4. Verify overview returns ledger + live active run (including label and Antigravity title).
    const overviewRes = await client.callTool({ name: 'audit_get_overview', arguments: {} });
    assert.notEqual(overviewRes.isError, true);
    assert.equal(overviewRes.structuredContent.records.length, 2);
    assert.equal(overviewRes.structuredContent.records[0].label, 'Review: auth middleware');
    assert.equal(
      overviewRes.structuredContent.records[0].antigravity_conversation_title,
      'Auth Middleware Hardening',
    );
    assert.equal(overviewRes.structuredContent.active_runs.length, 1);
    assert.equal(overviewRes.structuredContent.active_runs[0].run_id, '20261209T101000Z_live01');
    assert.equal(overviewRes.structuredContent.active_runs[0].label, 'Backend: billing service');
    assert.equal(
      overviewRes.structuredContent.active_runs[0].antigravity_conversation_title,
      'Subscription Billing Rollout',
    );

    // 4b. Verify ledger stat cache invalidates immediately when audit.jsonl grows.
    fs.appendFileSync(
      path.join(fx.auditDir, 'audit.jsonl'),
      `${JSON.stringify({
        run_id: '20261209T101200Z_appended',
        status: 'ok',
        started_at: '2026-12-09T10:12:00Z',
        label: 'Plan: cache invalidation',
        antigravity_conversation_title: 'Cache Check Thread',
      })}\n`,
      'utf8',
    );
    const overviewRes2 = await client.callTool({ name: 'audit_get_overview', arguments: {} });
    assert.equal(overviewRes2.structuredContent.records.length, 3);
    assert.equal(overviewRes2.structuredContent.records[2].run_id, '20261209T101200Z_appended');
    assert.equal(overviewRes2.structuredContent.records[2].label, 'Plan: cache invalidation');
    assert.equal(
      overviewRes2.structuredContent.records[2].antigravity_conversation_title,
      'Cache Check Thread',
    );

    // 5. Verify run detail + path-escape refusal + invalid run_id rejection.
    const runRes = await client.callTool({
      name: 'audit_get_run',
      arguments: { run_id: '20261209T100000Z_abc123' },
    });
    assert.equal(runRes.structuredContent.prompt.text, 'PROMPT_FIXTURE_ALPHA');
    assert.equal(runRes.structuredContent.output.text, 'OUTPUT_FIXTURE_OMEGA');

    const escapeRes = await client.callTool({
      name: 'audit_get_run',
      arguments: { run_id: '20261209T100500Z_escape01' },
    });
    assert.equal(escapeRes.structuredContent.prompt.exists, false);
    assert.equal(escapeRes.structuredContent.prompt.text, '');

    const badIdRes = await client.callTool({
      name: 'audit_get_run',
      arguments: { run_id: '../../secret' },
    });
    assert.equal(badIdRes.isError, true);

    // 6. Verify incremental rollout trace reading.
    const trace1 = await client.callTool({
      name: 'audit_get_trace',
      arguments: { run_id: '20261209T100000Z_abc123', offset: 0 },
    });
    assert.equal(trace1.structuredContent.found, true);
    assert.equal(trace1.structuredContent.usage.total, 150);
    assert.ok(trace1.structuredContent.events.some((e) => e.k === 'msg' && e.text === 'Hello trace!'));

    const trace2 = await client.callTool({
      name: 'audit_get_trace',
      arguments: { run_id: '20261209T100000Z_abc123', offset: trace1.structuredContent.offset },
    });
    assert.equal(trace2.structuredContent.unchanged, true);
    assert.equal(trace2.structuredContent.events.length, 0);
  } finally {
    await client.close();
    fs.rmSync(fx.tmpRoot, { recursive: true, force: true });
  }
});
