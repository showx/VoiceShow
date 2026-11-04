import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync } from 'node:fs';
import { homedir } from 'node:os';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const root = fileURLToPath(new URL('..', import.meta.url));
const built = path.join(root, 'src-tauri/target/release/bundle/macos/VoiceShow.app');
const installed = path.join(homedir(), 'Applications/VoiceShow.app');
if (process.platform !== 'darwin') throw new Error('当前安装包面向 Apple 芯片 Mac。');
if (process.argv.includes('--install')) {
  if (!existsSync(built)) throw new Error('请先运行 npm run desktop:build。');
  mkdirSync(path.dirname(installed), { recursive: true });
  const copy = spawnSync('ditto', [built, installed], { stdio: 'inherit' });
  if (copy.status !== 0) process.exit(copy.status || 1);
  console.log(`已安装到 ${installed}`);
}
const app = existsSync(installed) ? installed : built;
if (!existsSync(app)) throw new Error('未找到应用，请先运行 npm run desktop:build。');
const result = spawnSync('/usr/bin/open', [app], { stdio: 'inherit' });
process.exit(result.status || 0);
