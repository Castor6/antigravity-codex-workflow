import { build } from 'esbuild';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const outFile = path.resolve(__dirname, '../../scripts/mcp-server.mjs');

fs.mkdirSync(path.dirname(outFile), { recursive: true });

await build({
  entryPoints: [path.resolve(__dirname, 'server.ts')],
  outfile: outFile,
  bundle: true,
  platform: 'node',
  format: 'esm',
  target: 'node20',
  minify: false,
  loader: { '.toml': 'text' },
  banner: {
    js: [
      '#!/usr/bin/env node',
      '// Bundled by audit-app/mcp/build.mjs — edit audit-app/mcp/server.ts instead.',
      'import { createRequire as __cwCreateRequire } from "node:module";',
      'const require = __cwCreateRequire(import.meta.url);',
    ].join('\n'),
  },
});

if (process.platform !== 'win32') {
  fs.chmodSync(outFile, 0o755);
}

console.log(`Built MCP server -> ${outFile}`);
