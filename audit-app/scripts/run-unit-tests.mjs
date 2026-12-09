#!/usr/bin/env node
// Bundles the TypeScript unit tests (pure UI/shared logic) with esbuild, then runs them with `node --test`.
import { spawnSync } from 'node:child_process';
import { mkdirSync, readdirSync, rmSync } from 'node:fs';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import { build } from 'esbuild';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const outDir = join(root, 'dist', 'unit-tests');
const testDirs = ['shared', join('ui', 'src', 'lib')];

const entries = testDirs.flatMap((dir) =>
  readdirSync(join(root, dir))
    .filter((name) => name.endsWith('.test.ts'))
    .map((name) => join(root, dir, name)),
);
if (entries.length === 0) {
  console.error('No *.test.ts files found.');
  process.exit(1);
}

rmSync(outDir, { recursive: true, force: true });
mkdirSync(outDir, { recursive: true });
await build({
  entryPoints: entries,
  outdir: outDir,
  outbase: root,
  outExtension: { '.js': '.mjs' },
  bundle: true,
  platform: 'node',
  format: 'esm',
  target: 'node20',
  sourcemap: 'inline',
  logLevel: 'warning',
});

const outputs = entries.map((entry) => join(outDir, relative(root, entry)).replace(/\.ts$/, '.mjs'));
const result = spawnSync(process.execPath, ['--enable-source-maps', '--test', ...outputs], { stdio: 'inherit' });
process.exit(result.status ?? 1);
