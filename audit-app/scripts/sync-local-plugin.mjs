import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, '../..');
const devHtmlMode = process.argv.includes('--dev-html');
const pluginDest = path.join(os.homedir(), '.gemini', 'config', 'plugins', 'codex-worker');

function copyFile(relPath) {
  const src = path.join(repoRoot, relPath);
  const dst = path.join(pluginDest, relPath);
  fs.mkdirSync(path.dirname(dst), { recursive: true });
  fs.copyFileSync(src, dst);
}

function copyDir(relPath) {
  const src = path.join(repoRoot, relPath);
  const dst = path.join(pluginDest, relPath);
  fs.rmSync(dst, { recursive: true, force: true });
  fs.cpSync(src, dst, { recursive: true });
}

fs.mkdirSync(pluginDest, { recursive: true });
copyFile('.antigravity-plugin/plugin.json');
copyFile('README.md');
copyFile('assets/logo.svg');
copyFile('scripts/mcp-server.mjs');
copyFile('scripts/audit-app.html');
copyDir('skills');

const mcpCfg = JSON.parse(fs.readFileSync(path.join(repoRoot, 'mcp_config.json'), 'utf8'));
if (devHtmlMode && mcpCfg?.mcpServers?.audit) {
  mcpCfg.mcpServers.audit.env = {
    ...(mcpCfg.mcpServers.audit.env || {}),
    CODEX_WORKER_APP_HTML: path.join(repoRoot, 'scripts', 'audit-app.html'),
  };
}
fs.writeFileSync(path.join(pluginDest, 'mcp_config.json'), `${JSON.stringify(mcpCfg, null, 2)}\n`, 'utf8');

console.log(`Synced local Antigravity plugin -> ${pluginDest}`);
if (devHtmlMode) {
  console.log(`Live HTML override enabled -> ${path.join(repoRoot, 'scripts', 'audit-app.html')}`);
}
