import { build } from 'esbuild';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const outFile = path.resolve(__dirname, '../../scripts/mcp-server.mjs');

fs.mkdirSync(path.dirname(outFile), { recursive: true });

const normalizeTomlLf = {
  name: 'normalize-toml-lf',
  setup(buildApi) {
    buildApi.onLoad({ filter: /\.toml$/ }, (args) => ({
      contents: fs.readFileSync(args.path, 'utf8').replace(/\r\n/g, '\n'),
      loader: 'text',
    }));
  },
};

await build({
  entryPoints: [path.resolve(__dirname, 'server.ts')],
  outfile: outFile,
  bundle: true,
  platform: 'node',
  format: 'esm',
  target: 'node20',
  minify: false,
  plugins: [normalizeTomlLf],
  banner: {
    js: [
      '#!/usr/bin/env node',
      '// Bundled by audit-app/mcp/build.mjs — edit audit-app/mcp/server.ts instead.',
      'import { createRequire as __cwCreateRequire } from "node:module";',
      'const require = __cwCreateRequire(import.meta.url);',
    ].join('\n'),
  },
});

const built = fs.readFileSync(outFile, 'utf8').replace(/\r\n/g, '\n');
fs.writeFileSync(outFile, built, 'utf8');

if (process.platform !== 'win32') {
  fs.chmodSync(outFile, 0o755);
}

console.log(`Built MCP server -> ${outFile}`);
