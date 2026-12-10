import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import tailwindcss from '@tailwindcss/vite';
import react from '@vitejs/plugin-react';
import { defineConfig, type Plugin } from 'vite';
import { viteSingleFile } from 'vite-plugin-singlefile';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const distDir = path.resolve(__dirname, '../dist');
const bundleTargets = [
  path.resolve(__dirname, '../../scripts/audit-app.html'),
  path.resolve(__dirname, '../../skills/codex-worker/scripts/audit_viewer.html'),
];
const apiTarget = process.env.AUDIT_API_TARGET || 'http://127.0.0.1:47815';

function copySingleFileToPluginScripts(): Plugin {
  return {
    name: 'copy-singlefile-to-plugin-scripts',
    closeBundle() {
      const built = path.join(distDir, 'index.html');
      if (!fs.existsSync(built)) return;
      const html = fs.readFileSync(built, 'utf8').replace(/\r\n/g, '\n');
      const sizeKb = (Buffer.byteLength(html, 'utf8') / 1024).toFixed(1);
      for (const dest of bundleTargets) {
        fs.mkdirSync(path.dirname(dest), { recursive: true });
        fs.writeFileSync(dest, html, 'utf8');
        console.log(`Copied single-file Audit UI -> ${dest} (${sizeKb} KB)`);
      }
    },
  };
}

export default defineConfig({
  root: __dirname,
  plugins: [react(), tailwindcss(), viteSingleFile(), copySingleFileToPluginScripts()],
  server: {
    port: 5179,
    strictPort: false,
    proxy: {
      '/api': {
        target: apiTarget,
        changeOrigin: true,
        configure(proxy) {
          const targetOrigin = new URL(apiTarget).origin;
          proxy.on('proxyReq', (proxyReq) => {
            if (proxyReq.getHeader('origin')) {
              proxyReq.setHeader('origin', targetOrigin);
            }
          });
        },
      },
    },
  },
  build: {
    outDir: distDir,
    emptyOutDir: true,
    assetsInlineLimit: 100_000_000,
    cssCodeSplit: false,
    target: 'es2022',
  },
});
