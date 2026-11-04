import { spawn } from 'node:child_process';
import { existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { createServer } from 'node:net';

const root = fileURLToPath(new URL('..', import.meta.url));
const python = path.join(root, '.venv', 'bin', 'python');
const production = process.argv.includes('--production');
const apiPort = Number(process.env.VOICESHOW_API_PORT || 8790);
const webPort = Number(process.env.VOICESHOW_WEB_PORT || 5178);
if (![apiPort, webPort].every(port => Number.isInteger(port) && port >= 1024 && port <= 65535) || apiPort === webPort) {
  console.error('服务端口应是 1024–65535 范围内的不同整数。');
  process.exit(1);
}
if (!existsSync(python) || !existsSync(path.join(root, 'frontend', 'node_modules'))) {
  console.error('请先运行 npm run setup 安装实验台。');
  process.exit(1);
}
if (production && !existsSync(path.join(root, 'frontend', 'dist', 'index.html'))) {
  console.error('请先运行 npm run build。');
  process.exit(1);
}
async function checkPort(port) {
  await new Promise((resolve, reject) => {
    const server = createServer();
    server.once('error', reject);
    server.listen(port, '127.0.0.1', () => server.close(resolve));
  });
}
try {
  await checkPort(apiPort);
  if (!production) await checkPort(webPort);
} catch (error) {
  console.error(`本机端口被占用：${error.port || ''}。可用 VOICESHOW_API_PORT / VOICESHOW_WEB_PORT 指定其他端口。`);
  process.exit(1);
}
const children = [];
let exiting = false;
function stop(code = 0) {
  if (exiting) return;
  exiting = true;
  for (const child of children) child.kill('SIGTERM');
  setTimeout(() => process.exit(code), 400).unref();
}
function start(command, args) {
  const child = spawn(command, args, { cwd: root, stdio: 'inherit', env: process.env });
  children.push(child);
  child.on('error', error => { console.error(error.message); stop(1); });
  child.on('exit', code => { if (!exiting) stop(code || 0); });
}
start(python, ['-m', 'uvicorn', 'backend.app:app', '--host', '127.0.0.1', '--port', String(apiPort)]);
if (!production) start('npm', ['--prefix', 'frontend', 'run', 'dev', '--', '--port', String(webPort)]);
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => stop());
console.log(`\nVoiceShow 本机实验室：http://127.0.0.1:${production ? apiPort : webPort}\n`);

