import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const appRoot = path.resolve(__dirname, '..');
const tmpDir = path.join(appRoot, '.vite', 'tmp');
const viteBin = path.join(appRoot, 'node_modules', 'vite', 'bin', 'vite.js');

fs.mkdirSync(tmpDir, { recursive: true });

try {
  // Use a workspace-local TEMP directory so Windows AV/sandbox policies on
  // AppData\Local\Temp never block esbuild from removing short-lived temp files.
  const res = spawnSync(process.execPath, [viteBin, 'build', '--config', 'ui/vite.config.ts'], {
    cwd: appRoot,
    stdio: 'inherit',
    env: {
      ...process.env,
      TEMP: tmpDir,
      TMP: tmpDir,
      TMPDIR: tmpDir,
    },
  });
  if (res.error) throw res.error;
  process.exitCode = res.status ?? 1;
} finally {
  fs.rmSync(tmpDir, { recursive: true, force: true });
}
