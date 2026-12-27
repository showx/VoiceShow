// Separate bundle and sandbox container. Keep the original Base app and WAVs intact.
import { strict as assert } from 'node:assert';
import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync, mkdirSync, realpathSync } from 'node:fs';
import { join } from 'node:path';
import { homedir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { prompts } from './prompts.mjs';
import { verifyBundle, checkWav } from '../checks.mjs';

const root = fileURLToPath(new URL('../.build/', import.meta.url));
const app = join(root, 'VoiceShow Base Control.app');
const entitlements = verifyBundle(root, app, 'VoiceShowProbe');
const container = join(homedir(), 'Library/Containers/com.voiceshow.qwen-base-control/Data');
const results = fileURLToPath(new URL('../dist/custom-results/base/', import.meta.url));
mkdirSync(results, {recursive: true});
const runs = [];
for (const seed of [42, 137]) {
  for (const [i, text] of prompts.entries()) {
    const raw = execFileSync(join(app, 'Contents/MacOS/VoiceShowProbe'), ['--probe', text, String(seed)], {
      encoding: 'utf8', timeout: 120_000, env: { PATH: '/usr/bin:/bin' },
    });
    const { output, ...report } = JSON.parse(raw);
    assert.equal(report.model, 'Qwen3-TTS-12Hz-0.6B-Base-4bit');
    assert.equal(report.speakerID, -1);
    assert.equal(report.languageID, 2055);
    assert.equal(report.seed, seed);
    assert.equal(report.text, text);
    assert(report.sandbox && !report.networkClient && [1, 13].includes(report.outsideReadErrno));
    assert(realpathSync(output).startsWith(realpathSync(container) + '/'));
    const data = readFileSync(output);
    const pcmSHA256 = checkWav(data, report);
    const file = 'base-' + (i + 1) + '-' + seed + '.wav';
    writeFileSync(join(results, file), data);
    runs.push({ ...report, file, pcmSHA256 });
    console.log(file, report.audioSeconds, 's');
  }
}
assert.equal(new Set(runs.map(r => r.pcmSHA256)).size, 8);
writeFileSync(join(results, 'report.json'), JSON.stringify({ verifiedAt: new Date(), entitlements, runs }, null, 2) + '\n');
