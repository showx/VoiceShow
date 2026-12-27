// Reproduce the outlier as the very first utterance in a fresh process.
import { strict as assert } from 'node:assert';
import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { checkWav } from '../../checks.mjs';

const dist = fileURLToPath(new URL('../../dist/', import.meta.url));
const root = join(dist, 'custom-results');
const { runs } = JSON.parse(readFileSync(join(root, 'report.json')));
const previous = runs.find(r => r.file === 'Ryan-3-137.wav');
const input = [{ voice: previous.speaker, language: 'chinese', text: previous.text, seed: previous.seed }];
const executable = join(dist, 'VoiceShow CustomVoice.app/Contents/MacOS/VoiceShowCustomVoice');
const { output, ...now } = JSON.parse(execFileSync(executable, ['--batch'], {
  encoding: 'utf8', timeout: 120_000, input: JSON.stringify(input), env: { PATH: '/usr/bin:/bin' },
}));
assert(!now.reusedWeights && previous.reusedWeights && now.sandbox && !now.networkClient);
assert.equal(now.speaker, previous.speaker);
const pcmSHA256 = checkWav(readFileSync(output), now);
assert.equal(pcmSHA256, previous.pcmSHA256);
writeFileSync(join(root, 'recheck.json'), JSON.stringify({ ...now, pcmSHA256, matches: previous.file }, null, 2));
console.log('PASS', previous.file, 'same PCM when generated first', now.audioSeconds, 's');
