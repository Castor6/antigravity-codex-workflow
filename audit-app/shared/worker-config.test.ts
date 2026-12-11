import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import {
  applyConfigChanges,
  parseCodexTopLevel,
  parseWorkerConfig,
  resolveEffective,
  validateConfigChange,
} from './worker-config';
import type { WorkerConfigChange } from './types';

function findRepoRoot(): string {
  let dir = path.dirname(fileURLToPath(import.meta.url));
  for (let i = 0; i < 8; i += 1) {
    if (fs.existsSync(path.join(dir, 'tests', 'fixtures', 'config-edit'))) return dir;
    const parent = path.dirname(dir);
    if (parent === dir) break;
    dir = parent;
  }
  throw new Error('Could not locate tests/fixtures/config-edit from ' + import.meta.url);
}

const REPO_ROOT = findRepoRoot();
const FIXTURES_DIR = path.join(REPO_ROOT, 'tests', 'fixtures', 'config-edit');
const TEMPLATE_PATH = path.join(REPO_ROOT, 'skills', 'codex-worker', 'config.example.toml');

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

test('shared config-edit fixtures match applyConfigChanges and validation', () => {
  const cases = fs
    .readdirSync(FIXTURES_DIR, { withFileTypes: true })
    .filter((d) => d.isDirectory())
    .map((d) => d.name)
    .sort();
  assert.ok(cases.length >= 15, `expected shared fixture cases, found ${cases.length}`);

  for (const name of cases) {
    const dir = path.join(FIXTURES_DIR, name);
    const inputPath = path.join(dir, 'input.toml');
    const changesPath = path.join(dir, 'changes.json');
    const expectedPath = path.join(dir, 'expected.toml');
    const errorPath = path.join(dir, 'expected-error.txt');

    const hasInput = fs.existsSync(inputPath);
    const baseText = hasInput
      ? fs.readFileSync(inputPath, 'utf8')
      : fs.readFileSync(TEMPLATE_PATH, 'utf8');
    const changes = JSON.parse(fs.readFileSync(changesPath, 'utf8')) as WorkerConfigChange[];

    if (fs.existsSync(errorPath)) {
      const expectedErr = fs.readFileSync(errorPath, 'utf8').trim();
      assert.throws(
        () => applyConfigChanges(baseText, changes),
        (err: unknown) => {
          assert.ok(err instanceof Error, `fixture ${name}: expected Error`);
          assert.ok(
            err.message.includes(expectedErr),
            `fixture ${name}: expected "${err.message}" to include "${expectedErr}"`,
          );
          return true;
        },
        `fixture ${name} should reject`,
      );
    } else {
      const actual = applyConfigChanges(baseText, changes);
      const expected = fs.readFileSync(expectedPath, 'utf8');
      if (hasInput) {
        assert.equal(actual, expected, `fixture ${name} byte-for-byte output`);
      } else {
        // Missing-file case seeds from config.example.toml whose checkout EOL may be CRLF on Windows.
        assert.equal(
          actual.replace(/\r\n/g, '\n'),
          expected.replace(/\r\n/g, '\n'),
          `fixture ${name} seeded template output`,
        );
      }
      // Every valid edit output must parse cleanly with the changed values applied.
      const reparsed = parseWorkerConfig(actual);
      for (const ch of changes) {
        const expectedVal = ch.key === 'retention_days' && ch.value === '' ? '0' : ch.value;
        if (ch.section === 'audit') {
          assert.equal(reparsed.audit[ch.key as keyof typeof reparsed.audit], expectedVal, `${name} reparsed audit.${ch.key}`);
        } else {
          assert.equal(reparsed.scenes[ch.section][ch.key as 'model' | 'effort'], expectedVal, `${name} reparsed ${ch.section}.${ch.key}`);
        }
      }
    }
  }

  // Positive edge checks for valid values not covered by rejection fixtures.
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
