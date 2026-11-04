import { spawn } from 'node:child_process';
import { existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const root = fileURLToPath(new URL('..', import.meta.url));
const configurations = {
  'qwen-small': { environment: '.venv-mlx', engine: 'qwen', model: 'mlx-community/Qwen3-TTS-12Hz-0.6B-Base-4bit', port: '8010' },
  'qwen-large': { environment: '.venv-mlx', engine: 'qwen', model: 'mlx-community/Qwen3-TTS-12Hz-1.7B-Base-4bit', port: '8011' },
  f5: { environment: '.venv-f5', engine: 'f5', model: 'F5TTS_v1_Base', port: '8012' },
};
const configuration = configurations[process.argv[2]];
if (!configuration) { console.error('支持的模型：qwen-small、qwen-large、f5'); process.exit(1); }
const python = path.join(root, configuration.environment, 'bin', 'python');
if (!existsSync(python)) {
  console.error(`请先运行 npm run ${configuration.engine === 'f5' ? 'model:setup:f5' : 'model:setup'}`);
  process.exit(1);
}
const args = ['-m', 'model_bridge.server', '--engine', configuration.engine, '--model', configuration.model, '--port', configuration.port];
if (process.argv.includes('--preload')) args.push('--preload');
const child = spawn(python, args, { cwd: root, stdio: 'inherit', env: { ...process.env, PYTORCH_ENABLE_MPS_FALLBACK: '1' } });
child.on('error', error => { console.error(error.message); process.exit(1); });
child.on('exit', code => process.exit(code || 0));
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => child.kill(signal));

