import { execFileSync, spawnSync } from 'node:child_process';
import { existsSync, lstatSync, mkdirSync, mkdtempSync, renameSync, rmSync } from 'node:fs';
import { homedir } from 'node:os';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const root = fileURLToPath(new URL('..', import.meta.url));
const built = path.join(root, 'src-tauri/target/release/bundle/macos/VoiceShow.app');
const installed = path.join(homedir(), 'Applications/VoiceShow.app');
if (process.platform !== 'darwin') throw new Error('当前安装包面向 Apple 芯片 Mac。');

function checkBundle(app) {
  const stat = file => lstatSync(file, { throwIfNoEntry: false });
  const info = path.join(app, 'Contents/Info.plist');
  const binary = path.join(app, 'Contents/MacOS/voiceshow-desktop');
  if (stat(app)?.isDirectory() && stat(info)?.isFile() && stat(binary)?.isFile()) {
    const plist = spawnSync('/usr/bin/plutil', ['-convert', 'json', '-o', '-', info], { encoding: 'utf8' });
    if (plist.status === 0) {
      const metadata = JSON.parse(plist.stdout);
      if (metadata.CFBundleIdentifier === 'com.voiceshow.desktop' && metadata.CFBundleExecutable === 'voiceshow-desktop') return;
    }
  }
  throw new Error(`无法确认这是 VoiceShow 应用，已停止操作：${app}`);
}

function checkStopped() {
  const result = spawnSync('/usr/bin/pgrep', ['-u', String(process.getuid()), '-f', '^(.*/)?voiceshow-desktop([[:space:]]|$)']);
  if (result.status === 0) throw new Error('VoiceShow 正在运行。请先退出应用，再重新安装。');
  if (result.status !== 1) throw new Error('无法确认 VoiceShow 是否已退出，已停止安装。');
}

function launch(app) {
  execFileSync('/usr/bin/open', [app], { stdio: 'inherit' });
}

function cleanStaging(staging) {
  try {
    // macOS may report ENOTEMPTY while removing a large Python environment.
    rmSync(staging, { recursive: true, force: true, maxRetries: 4, retryDelay: 200 });
  } catch (error) {
    console.warn(`无法清理安装临时目录 ${staging}（${error.message}）`);
  }
}

function install() {
  if (!existsSync(built)) throw new Error('请先运行 npm run desktop:build。');
  checkStopped();
  const directory = path.dirname(installed);
  mkdirSync(directory, { recursive: true });
  // Copy into an empty bundle so a prior install cannot leave stale signed resources.
  const staging = mkdtempSync(path.join(directory, '.voiceshow-install-'));
  const next = path.join(staging, 'VoiceShow.app');
  const previous = path.join(staging, 'previous.app');
  let keepBackup = false;
  let replaced = false;
  try {
    execFileSync('/usr/bin/ditto', [built, next], { stdio: 'inherit' });
    checkBundle(next);
    execFileSync('/usr/bin/codesign', ['--verify', '--deep', '--strict', next], { stdio: 'inherit' });
    checkStopped();
    if (lstatSync(installed, { throwIfNoEntry: false })) {
      checkBundle(installed);
      renameSync(installed, previous);
      keepBackup = true;
    }
    try {
      renameSync(next, installed);
      replaced = true;
      launch(installed);
    } catch (error) {
      if (replaced) renameSync(installed, next);
      if (keepBackup) renameSync(previous, installed);
      keepBackup = false;
      throw error;
    }
    keepBackup = false;
  } finally {
    if (keepBackup) console.error(`旧版本已保留在 ${previous}`);
    else cleanStaging(staging);
  }
  console.log(`已安装到 ${installed}`);
}

if (process.argv.includes('--install')) {
  install();
} else {
  const app = existsSync(installed) ? installed : built;
  if (!existsSync(app)) throw new Error('未找到应用，请先运行 npm run desktop:build。');
  checkBundle(app);
  launch(app);
}
