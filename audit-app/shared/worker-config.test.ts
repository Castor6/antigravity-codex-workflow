import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  applyConfigChanges,
  parseCodexTopLevel,
  parseWorkerConfig,
  resolveEffective,
  validateConfigChange,
} from './worker-config';

const SAMPLE = [
  'model = "early-default"   # before any header counts as [default]',
  '',
  '[default]',
  'model = "gpt-6.2-sol"  # keep me',
  "effort = 'high'",
  '',
  '[review.l1]',
  'effort = medium # bare value with comment',
  'effort = low',
  '',
  '[backend]',
  'model = "codex#fast"',
  '',
  '[audit]',
  'mode = "index"',
  'retention_days = 90',
  '',
].join('\n');

test('parseWorkerConfig mirrors the wrapper parser semantics', () => {
  const parsed = parseWorkerConfig(SAMPLE);
  // Last occurrence wins, also across the implicit and explicit [default] sections.
  assert.equal(parsed.scenes.default.model, 'gpt-6.2-sol');
  assert.equal(parsed.scenes.default.effort, 'high');
  // Section names are literal: [review.l1] is not a dotted table.
  assert.equal(parsed.scenes['review.l1'].effort, 'low');
  // `#` inside quotes is part of the value.
  assert.equal(parsed.scenes.backend.model, 'codex#fast');
  assert.equal(parsed.scenes.plan.model, '');
  assert.equal(parsed.audit.mode, 'index');
  assert.equal(parsed.audit.retention_days, '90');
});

test('applyConfigChanges edits in place and keeps comments, quoting style for new lines', () => {
  const out = applyConfigChanges(SAMPLE, [
    { section: 'default', key: 'model', value: 'gpt-7' },
    { section: 'review.l1', key: 'effort', value: 'xhigh' },
    { section: 'plan', key: 'effort', value: 'max' },
    { section: 'backend', key: 'effort', value: '' },
    { section: 'audit', key: 'retention_days', value: '30' },
  ]);
  const lines = out.split('\n');
  assert.ok(lines.includes('model = "gpt-7"  # keep me'), 'replaces the value but keeps the trailing comment');
  assert.ok(lines.includes('model = "early-default"   # before any header counts as [default]'), 'only the last occurrence is rewritten');
  assert.ok(lines.includes('effort = medium # bare value with comment'), 'earlier duplicate stays untouched');
  assert.ok(lines.includes('effort = "xhigh"'), 'last duplicate is the one rewritten');
  assert.match(out, /\[backend\]\nmodel = "codex#fast"\neffort = ""\n/);
  assert.match(out, /\n\n\[plan\]\neffort = "max"\n$/);
  assert.ok(lines.includes('retention_days = 30'));

  const reparsed = parseWorkerConfig(out);
  assert.equal(reparsed.scenes.default.model, 'gpt-7');
  assert.equal(reparsed.scenes['review.l1'].effort, 'xhigh');
  assert.equal(reparsed.scenes.plan.effort, 'max');
  assert.equal(reparsed.audit.retention_days, '30');
});

test('applyConfigChanges preserves BOM and CRLF line endings', () => {
  const crlf = '﻿[default]\r\nmodel = "a"\r\n';
  const out = applyConfigChanges(crlf, [
    { section: 'default', key: 'effort', value: 'low' },
    { section: 'audit', key: 'mode', value: 'full' },
  ]);
  assert.equal(out, '﻿[default]\r\nmodel = "a"\r\neffort = "low"\r\n\r\n[audit]\r\nmode = "full"\r\n');
});

test('validateConfigChange rejects injection and out-of-range values', () => {
  const bad = [
    { section: 'default', key: 'model', value: 'x"\n[audit]' },
    { section: 'default', key: 'model', value: '-leading-dash' },
    { section: 'default', key: 'effort', value: 'extreme' },
    { section: 'audit', key: 'mode', value: 'verbose' },
    { section: 'audit', key: 'raw_log', value: 'sometimes' },
    { section: 'audit', key: 'retention_days', value: '-1' },
    { section: 'audit', key: 'retention_days', value: '1e3' },
    { section: 'audit', key: 'dir', value: '/tmp' },
    { section: 'audit', key: 'model', value: 'gpt' },
    { section: 'imagegen', key: 'mode', value: 'full' },
    { section: 'unknown', key: 'model', value: 'gpt' },
  ];
  for (const change of bad) {
    assert.throws(() => validateConfigChange(change as never), Error, JSON.stringify(change));
  }
  validateConfigChange({ section: 'review.l3', key: 'model', value: 'openai/gpt-6.2:latest' });
  validateConfigChange({ section: 'default', key: 'effort', value: '' });
  validateConfigChange({ section: 'audit', key: 'retention_days', value: '0' });
});

test('resolveEffective follows scene > [default] > built-in > codex', () => {
  const scenes = parseWorkerConfig('[default]\neffort = ""\n[plan]\nmodel = "m-plan"\n').scenes;
  const codex = { model: 'codex-default', effort: 'medium' };
  assert.deepEqual(resolveEffective(scenes, 'plan', codex), {
    model: { value: 'm-plan', source: 'scene' },
    effort: { value: 'xhigh', source: 'builtin' },
  });
  assert.deepEqual(resolveEffective(scenes, 'default', codex), {
    model: { value: 'codex-default', source: 'codex' },
    effort: { value: 'medium', source: 'codex' },
  });
  const withDefault = parseWorkerConfig('[default]\nmodel = "d"\neffort = "low"\n').scenes;
  assert.deepEqual(resolveEffective(withDefault, 'backend', codex), {
    model: { value: 'd', source: 'default' },
    effort: { value: 'low', source: 'default' },
  });
});

test('parseCodexTopLevel only reads keys before the first table', () => {
  const text = 'model = "gpt-6.2-sol"\nmodel_reasoning_effort = "high"\n\n[profiles.fast]\nmodel = "other"\n';
  assert.deepEqual(parseCodexTopLevel(text), { model: 'gpt-6.2-sol', effort: 'high' });
});
