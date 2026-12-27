// Host only. All inference and all four complete WAVs come from the signed app.
import { strict as assert } from 'node:assert';
import { execFileSync } from 'node:child_process';
import { copyFileSync, mkdirSync, readFileSync, realpathSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join, basename } from 'node:path';
import { fileURLToPath } from 'node:url';
import { verifyBundle, checkWav } from '../checks.mjs';

const dist = fileURLToPath(new URL('../dist/', import.meta.url));
const app = join(dist, 'VoiceShow Longform.app');
const binary = 'VoiceShowLongform';
const exe = join(app, 'Contents/MacOS', binary);
const results = join(dist, 'long-results');
const entitlements = verifyBundle(dist, app, binary);
const original = readFileSync(new URL('essay.txt', import.meta.url), 'utf8');
assert.equal(readFileSync(join(app, 'Contents/Resources/essay.txt'), 'utf8'), original);
const paragraphs = original.trim().split(/\n+/).map(p => p.trim());
const log = process.argv[2] === '--stdin' ? readFileSync(0, 'utf8') : execFileSync(exe, ['--experiment'], {
  encoding: 'utf8', timeout: 600_000, env: { PATH: '/usr/bin:/bin' },
});
const reports = log.trim().split('\n').map(s => JSON.parse(s));
const books = reports.pop();
const container = realpathSync(join(homedir(), 'Library/Containers/com.voiceshow.qwen-longform/Data/Library/Application Support/VoiceShowProbe'));
function inside(path, file) {
  assert.equal(realpathSync(path), join(container, file));
  return path;
}
assert.equal(new Set(reports.map(row => row.processID)).size, 1);
mkdirSync(results, {recursive: true});
const runs = [];
for (const [variant, name] of [['grouped','vivian'], ['single','single']]) {
  const book = books[variant];
  const texts = paragraphs.map(() => '');
  let rawSamples = 0, samples = 0;
  for (const [i, region] of book.regions.entries()) {
    const { index, paragraph } = region;
    assert.equal(index, runs.length);
    assert(paragraph >= 1 && paragraph <= paragraphs.length);
    if (i) assert(paragraph >= book.regions[i - 1].paragraph);
    const { output, ...row } = reports[index];
    assert.equal(row.model, 'Qwen3-TTS-12Hz-0.6B-CustomVoice-4bit');
    assert.equal(row.speaker, 'Vivian');
    assert.equal(row.speakerID, 3065);
    assert.equal(row.languageID, 2055);
    assert.equal(row.seed, 42);
    assert(row.sandbox && !row.networkClient && [1, 13].includes(row.outsideReadErrno));
    assert.equal(row.reusedWeights, index > 0);
    assert.equal(region.sourceSamples, row.sampleCount);
    assert.equal(region.rawOffset, rawSamples);
    assert.equal(region.offset, samples + region.insertBefore);
    assert(0 <= region.keepStart && region.keepStart <= region.activeStart);
    assert(region.activeEnd <= region.keepEnd && region.keepEnd <= region.sourceSamples);
    rawSamples += row.sampleCount;
    samples = region.offset + region.keepEnd - region.keepStart;
    texts[paragraph - 1] += row.text;
    const wav = readFileSync(inside(output, 'probe-' + index + '.wav'));
    assert.equal(JSON.parse(readFileSync(join(container, 'probe-' + index + '.json'))).id, row.id);
    const pcmSHA256 = checkWav(wav, row);
    const file = variant + '-' + String(i + 1).padStart(2, '0') + '.wav';
    writeFileSync(join(results, file), wav);
    runs.push({...row, paragraph, variant, file, pcmSHA256});
  }
  assert.deepEqual(texts, paragraphs, 'text changed or paragraph missing');
  assert.equal(rawSamples, book.rawSamples);
  assert.equal(samples, book.samples);
  for (const [field, suffix] of [['path','.wav'], ['rawPath','.raw.wav']]) {
    const file = inside(book[field], name + suffix);
    copyFileSync(file, join(results, basename(file)));
    book[field] = basename(file);
  }
  console.log(variant, paragraphs.length, 'paragraphs', book.regions.length, 'segments', rawSamples/24000, '->', samples/24000, 's');
}
assert.equal(runs.length, reports.length);
execFileSync('/usr/bin/codesign', ['--verify', '--deep', '--strict', app]);
writeFileSync(join(results, 'essay.txt'), original);
writeFileSync(join(results, 'report.json'), JSON.stringify({ verifiedAt: new Date(), entitlements, runs, books }, null, 2) + '\n');
