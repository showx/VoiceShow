import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
export default defineConfig(() => {
  const env = (globalThis as unknown as { process?: { env: Record<string, string | undefined> } }).process?.env || {};
  return { plugins: [react()], server: { port: Number(env.VOICESHOW_WEB_PORT || 5178), strictPort: true, proxy: { '/api': `http://127.0.0.1:${env.VOICESHOW_API_PORT || 8790}` } } };
});
