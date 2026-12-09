import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import tailwindcss from '@tailwindcss/vite';
import react from '@vitejs/plugin-react';
import { defineConfig, type Plugin } from 'vite';
import { viteSingleFile } from 'vite-plugin-singlefile';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const distDir = path.resolve(__dirname, '../dist');
const pluginHtmlOut = path.resolve(__dirname, '../../scripts/audit-app.html');
const apiTarget = process.env.AUDIT_API_TARGET || 'http://127.0.0.1:47815';

function copySingleFileToPluginScripts(): Plugin {
  return {
    name: 'copy-singlefile-to-plugin-scripts',
    closeBundle() {
      const built = path.join(distDir, 'index.html');
      if (!fs.existsSync(built)) return;
      fs.mkdirSync(path.dirname(pluginHtmlOut), { recursive: true });
      fs.copyFileSync(built, pluginHtmlOut);
      const sizeKb = (fs.statSync(pluginHtmlOut).size / 1024).toFixed(1);
      console.log(`Copied single-file MCP App -> ${pluginHtmlOut} (${sizeKb} KB)`);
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
        changeOrigin: false,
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
