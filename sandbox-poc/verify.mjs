// Host-side verification only. Neither Node nor the control file ships in the app.
import { strict as assert } from 'node:assert';
import { execFileSync } from 'node:child_process';
import { checkWav, verifyBundle } from './checks.mjs';
import { readFileSync, writeFileSync, mkdirSync, realpathSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('dist/', import.meta.url));
const app = join(root, 'VoiceShow Probe.app');
const executable = join(app, 'Contents/MacOS/VoiceShowProbe');
const container = join(homedir(), 'Library/Containers/com.voiceshow.qwen-sandbox-probe/Data');
const results = join(root, 'results');
mkdirSync(results, { recursive: true });
const entitlements = verifyBundle(root, app, 'VoiceShowProbe');

function run(name, text, seed) {
  const raw = execFileSync(executable, ['--probe', text, String(seed)], {
    timeout: 120_000, encoding: 'utf8', env: { PATH: '/usr/bin:/bin' },
  });
  const report = JSON.parse(raw);
  assert.equal(report.text, text);
  assert.equal(report.seed, seed);
  assert.equal(report.sandbox, true);
  assert.equal(report.networkClient, false);
  assert([1, 13].includes(report.outsideReadErrno));
  assert(realpathSync(report.output).startsWith(realpathSync(container) + '/'));
  assert.equal(JSON.parse(readFileSync(report.output.replace(/\.wav$/, '.json'))).id, report.id);
  const data = readFileSync(report.output);
  const pcmSHA256 = checkWav(data, report);
  writeFileSync(join(results, name + '.wav'), data);
  const { output, ...metrics } = report;
  console.log(name, metrics.audioSeconds, 's,', metrics.elapsedSeconds.toFixed(3), 's elapsed, RTF', metrics.realTimeFactor.toFixed(3));
  return { ...metrics, file: name + '.wav', pcmSHA256 };
}

const short = '你好，欢迎使用语音工作室。今天的天气真不错！';
const runs = [
  run('sample', short, 42),
  run('morning', '天刚亮，街角的面包店就开门了。', 17),
  run('longer', '早晨的阳光穿过窗帘，照在书桌上。我端起一杯热茶，打开电脑，开始今天的工作。', 42),
  run('repeat', short, 42),
];
assert.equal(new Set(runs.slice(0, 3).map(r => r.pcmSHA256)).size, 3);
assert.equal(runs[0].pcmSHA256, runs[3].pcmSHA256, 'same prompt and seed did not reproduce PCM');
execFileSync('/usr/bin/codesign', ['--verify', '--deep', '--strict', app]);
const summary = { verifiedAt: new Date(), entitlements, runs };
writeFileSync(join(results, 'report.json'), JSON.stringify(summary, null, 2) + '\n');
console.log('PASS', results);
