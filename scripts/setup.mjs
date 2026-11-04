import { spawnSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const root = fileURLToPath(new URL('..', import.meta.url));
process.chdir(root);
const mlx = process.argv.includes('--mlx');
const f5 = process.argv.includes('--f5');
const model = mlx || f5;
const environment = f5 ? '.venv-f5' : mlx ? '.venv-mlx' : '.venv';
const requirements = f5 ? 'requirements-f5.txt' : mlx ? 'requirements-mlx.txt' : 'requirements.txt';

function run(command, args, options = {}) {
  const result = spawnSync(command, args, { stdio: 'inherit', cwd: root, ...options });
  if (result.error || result.status !== 0) {
    console.error(`\n安装失败：${result.error?.message || command + ' 返回 ' + result.status}`);
    process.exit(1);
  }
}

if (model && (process.platform !== 'darwin' || process.arch !== 'arm64')) {
  console.error('这组模型启动脚本面向 Apple Silicon Mac。其他设备可运行实验台并连接兼容桥服务。');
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
console.log(`\n正在安装${model ? '模型' : '实验台'}依赖（${environment}）…\n`);
if (hasUv) run('uv', ['pip', 'install', '--python', python, '-r', requirements]);
else run(python, ['-m', 'pip', 'install', '-r', requirements]);
if (!model) run('npm', ['--prefix', 'frontend', 'install', '--cache', path.join(root, '.cache', 'npm')]);
console.log(model
  ? '\n安装完成。模型权重将在首次生成时下载，之后可使用本地缓存。'
  : '\n安装完成。运行 npm run dev 打开实验台；运行 npm run model:setup 安装 Qwen 模型环境。');

