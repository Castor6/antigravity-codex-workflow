import assert from 'node:assert/strict';
import { test } from 'node:test';
import type { AuditRecord } from '../../../shared/types';
import { applyFilters, DEFAULT_FILTERS, groupRuns, latestHost, threadRunsFor, type Filters } from './grouping';
import { buildRuns, cleanTitle, hostKind, runTitle } from './model';

const NOW = Date.parse('2026-12-09T12:00:00Z');
let seq = 0;

function rec(partial: Partial<AuditRecord> & { minutesAgo?: number }): AuditRecord {
  seq += 1;
  const { minutesAgo = 60, ...rest } = partial;
  const started = new Date(NOW - minutesAgo * 60_000);
  return {
    run_id: `run-${seq}`,
    status: 'ok',
    started_at: started.toISOString(),
    finished_at: new Date(started.getTime() + 60_000).toISOString(),
    duration_ms: 60_000,
    mode: 'exec',
    caller: 'antigravity',
    repo_root: '/work/alpha',
    ...rest,
  } as AuditRecord;
}

function filters(patch: Partial<Filters> = {}): Filters {
  return { ...DEFAULT_FILTERS, ...patch };
}

test('hostKind maps anything that is not Antigravity or Claude Code to other', () => {
  assert.equal(hostKind(rec({ caller: 'antigravity' })), 'antigravity');
  assert.equal(hostKind(rec({ caller: 'claude-code' })), 'claude-code');
  assert.equal(hostKind(rec({ caller: 'other' })), 'other');
  assert.equal(hostKind(rec({ caller: 'manual' })), 'other');
  assert.equal(hostKind(rec({ caller: '' })), 'other');
});

test('runTitle prefers label, then a cleaned prompt preview', () => {
  assert.equal(runTitle(rec({ label: 'Fix billing race', prompt_preview: '# Task: other' })), 'Fix billing race');
  assert.equal(runTitle(rec({ prompt_preview: '## Task: **Refactor** the `installer`' })), 'Refactor the installer');
  assert.equal(cleanTitle('# 任务： 修复 - 并发问题'), '修复 并发问题');
});

test('token deltas are de-duplicated along a resumed Codex thread', () => {
  const runs = buildRuns(
    [
      rec({ session_id: 's1', tokens_used: 1000, minutesAgo: 30 }),
      rec({ mode: 'resume', resumed_session_id: 's1', session_id: 's1', tokens_used: 1600, minutesAgo: 20 }),
      rec({ session_id: 's2', tokens_used: 500, minutesAgo: 10 }),
    ],
    [],
  );
  assert.deepEqual(
    runs.map((r) => r.tokenDelta),
    [1000, 600, 500],
  );
});

test('runs group into host conversation → Codex thread → run, sorted by activity', () => {
  const records = [
    rec({ antigravity_conversation_id: 'ag-1', antigravity_conversation_title: 'Old title', session_id: 's1', scene: 'plan', minutesAgo: 90 }),
    rec({ antigravity_conversation_id: 'ag-1', antigravity_conversation_title: 'Billing race', session_id: 's2', scene: 'backend', minutesAgo: 60 }),
    rec({ antigravity_conversation_id: 'ag-1', session_id: 's2', mode: 'resume', resumed_session_id: 's2', scene: 'review.l1', minutesAgo: 50 }),
    rec({ caller: 'claude-code', claude_session_id: 'cc-1', claude_session_title: 'Installer cleanup', session_id: 's3', minutesAgo: 40 }),
    rec({ caller: 'other', session_id: 's4', label: 'Script run', minutesAgo: 30 }),
    rec({ caller: 'other', session_id: 's4', mode: 'resume', minutesAgo: 25 }),
  ];
  const active = [
    {
      run_id: 'live-1',
      started_at: new Date(NOW - 120_000).toISOString(),
      mode: 'exec',
      caller: 'antigravity',
      antigravity_conversation_id: 'ag-2',
      repo_root: '/work/beta',
    } as AuditRecord,
  ];
  const runs = buildRuns(records, active);
  const groups = groupRuns(runs, NOW);

  assert.deepEqual(
    groups.map((g) => [g.kind, g.title, g.runCount]),
    [
      ['conversation', 'beta · ag-2', 1], // running first; untitled falls back to project · id
      ['thread', 'Script run', 2],
      ['conversation', 'Installer cleanup', 1],
      ['conversation', 'Billing race', 3],
    ],
  );
  const live = groups[0];
  assert.equal(live.running, true);
  assert.equal(live.hostConvId, 'ag-2');

  const billing = groups[3];
  assert.equal(billing.hostTitled, true, 'latest non-empty host title wins');
  assert.equal(billing.threads.length, 2);
  assert.deepEqual(billing.threads[0].chain, ['backend', 'review.l1']);
  assert.equal(billing.threads[0].runs.length, 2);

  // The list shows one host at a time; the switcher still counts every host.
  const ag = applyFilters(runs, filters({ host: 'antigravity' }), NOW);
  assert.deepEqual(ag.hostCounts, { antigravity: 4, 'claude-code': 1, other: 2 });
  assert.deepEqual(ag.hostRunning, { antigravity: 1, 'claude-code': 0, other: 0 });
  // A running run is marked on its host whichever host is shown.
  assert.deepEqual(applyFilters(runs, filters({ host: 'other' }), NOW).hostRunning, ag.hostRunning);
  assert.deepEqual(
    ag.groups.map((g) => g.title),
    ['beta · ag-2', 'Billing race'],
  );
  // The project list respects the host filter.
  assert.deepEqual(
    ag.projects.map((p) => [p.name, p.runCount, p.running]),
    [
      ['beta', 1, true],
      ['alpha', 3, false],
    ],
  );
});

test('host and project filters narrow groups but host counts stay totals', () => {
  const runs = buildRuns(
    [
      rec({ antigravity_conversation_id: 'ag-1', repo_root: '/work/alpha', minutesAgo: 20 }),
      rec({ antigravity_conversation_id: 'ag-1', repo_root: '/work/beta', minutesAgo: 10 }),
      rec({ caller: 'claude-code', claude_session_id: 'cc-1', repo_root: '/work/beta', minutesAgo: 5 }),
    ],
    [],
  );
  const ag = applyFilters(runs, filters({ host: 'antigravity' }), NOW);
  assert.equal(ag.groups.length, 1);
  assert.equal(ag.groups[0].runCount, 2);
  assert.equal(ag.hostCounts['claude-code'], 1);

  // Filtering happens before grouping: a cross-project conversation only shows in-project runs.
  const beta = applyFilters(runs, filters({ host: 'antigravity', project: '/work/beta' }), NOW);
  assert.equal(beta.groups[0].runCount, 1);
  assert.deepEqual(beta.hostCounts, ag.hostCounts, 'selecting a project does not change the host counts');
  assert.deepEqual(beta.hostCounts, { antigravity: 2, 'claude-code': 1, other: 0 });
  assert.equal(beta.projects.length, 2, 'project list still lists every project for the host');

  const empty = applyFilters(runs, filters({ host: 'other' }), NOW);
  assert.equal(empty.groups.length, 0);
  assert.equal(empty.hostCounts.antigravity, 2, 'drives the "switch host" empty-state action');
});

test('latestHost prefers a running host, then the most recent start', () => {
  const finished = buildRuns(
    [
      rec({ caller: 'antigravity', minutesAgo: 30 }),
      rec({ caller: 'claude-code', claude_session_id: 'cc-1', minutesAgo: 5 }),
      rec({ caller: 'other', minutesAgo: 60 }),
    ],
    [],
  );
  assert.equal(latestHost(finished), 'claude-code');
  assert.equal(latestHost([]), null);

  const withLive = buildRuns(
    [rec({ caller: 'claude-code', claude_session_id: 'cc-1', minutesAgo: 1 })],
    [{ run_id: 'live-other', started_at: new Date(NOW - 600_000).toISOString(), caller: 'other' } as AuditRecord],
  );
  assert.equal(latestHost(withLive), 'other');
});

test('time range, facets and search compose', () => {
  const runs = buildRuns(
    [
      rec({ scene: 'plan', minutesAgo: 60 * 24 * 40, label: 'ancient' }),
      rec({ scene: 'backend', effective_model: 'gpt-6.2-sol', label: 'Billing fix', git_branch: 'fix/billing' }),
      rec({ scene: 'plan', label: 'Plan installer' }),
    ],
    [],
  );
  assert.equal(applyFilters(runs, filters({ rangeDays: 30 }), NOW).visibleRuns.length, 2);
  assert.equal(applyFilters(runs, filters({ rangeDays: null }), NOW).visibleRuns.length, 3);
  assert.deepEqual(
    applyFilters(runs, filters({ scene: 'plan', rangeDays: null }), NOW).visibleRuns.map((r) => r.label),
    ['ancient', 'Plan installer'],
  );
  assert.deepEqual(
    applyFilters(runs, filters({ query: 'billing SOL' }), NOW).visibleRuns.map((r) => r.label),
    ['Billing fix'],
  );

  const statusRuns = buildRuns(
    [
      rec({ status: 'ok', label: 's-ok' }),
      rec({ status: 'failed', label: 's-fail' }),
      rec({ status: 'interrupted', label: 's-int' }),
    ],
    [{ run_id: 'live-st', started_at: new Date(NOW - 30_000).toISOString(), label: 's-run', caller: 'antigravity' } as AuditRecord],
  );
  assert.deepEqual(applyFilters(statusRuns, filters({ status: 'failed' }), NOW).visibleRuns.map((r) => r.label), ['s-fail']);
  assert.deepEqual(applyFilters(statusRuns, filters({ status: 'interrupted' }), NOW).visibleRuns.map((r) => r.label), ['s-int']);
  assert.deepEqual(applyFilters(statusRuns, filters({ status: 'running' }), NOW).visibleRuns.map((r) => r.label), ['s-run']);
  assert.equal(applyFilters(statusRuns, filters({ status: 'all' }), NOW).visibleRuns.length, 4);
});

test('threadRunsFor returns the whole Codex thread regardless of filters', () => {
  const runs = buildRuns(
    [
      rec({ session_id: 's1', minutesAgo: 30 }),
      rec({ session_id: 's2', minutesAgo: 20 }),
      rec({ session_id: 's1', mode: 'resume', minutesAgo: 10 }),
    ],
    [],
  );
  const thread = threadRunsFor(runs, runs[2]);
  assert.deepEqual(
    thread.map((r) => r.id),
    [runs[0].id, runs[2].id],
  );
});
