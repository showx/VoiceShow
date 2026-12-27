import { spawnSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const root = fileURLToPath(new URL('..', import.meta.url));
process.chdir(root);
const f5 = process.argv.includes('--f5');
const environment = f5 ? '.venv-f5' : '.venv-mlx';
const requirements = f5 ? 'requirements-f5.txt' : 'requirements-mlx.txt';

function run(command, args, options = {}) {
  const result = spawnSync(command, args, { stdio: 'inherit', cwd: root, ...options });
  if (result.error || result.status !== 0) {
    console.error(`\n安装失败：${result.error?.message || command + ' 返回 ' + result.status}`);
    process.exit(1);
  }
}

if (process.platform !== 'darwin' || process.arch !== 'arm64') {
  console.error('VoiceShow 的本机模型需要 Apple 芯片 Mac。');
  process.exit(1);
}
if (spawnSync('ffmpeg', ['-version'], { stdio: 'ignore' }).status !== 0) {
  console.error('请先安装 FFmpeg：brew install ffmpeg');
  process.exit(1);
}
const hasUv = spawnSync('uv', ['--version'], { stdio: 'ignore' }).status === 0;
const python = path.join(root, environment, 'bin', 'python');
if (!existsSync(python)) {
  if (hasUv) run('uv', ['venv', environment, '--python', '3.11']);
  else run('python3', ['-m', 'venv', environment]);
}
console.log(`\n正在安装本机模型依赖（${environment}）…\n`);
if (hasUv) run('uv', ['pip', 'install', '--python', python, '-r', requirements]);
else run(python, ['-m', 'pip', 'install', '-r', requirements]);
console.log('\n安装完成。运行 npm run dev 打开桌面窗口，首次使用克隆模型时会按需下载权重。');

