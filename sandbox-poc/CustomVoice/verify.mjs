// Drive the real sandbox binary. All synthesis occurs in one resident native process.
import { strict as assert } from 'node:assert';
import { execFileSync, spawnSync } from 'node:child_process';
import { readFileSync, writeFileSync, mkdirSync, realpathSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { prompts } from './prompts.mjs';
import { verifyBundle, checkWav } from '../checks.mjs';

const root = fileURLToPath(new URL('../dist/', import.meta.url));
const app = join(root, 'VoiceShow CustomVoice.app');
const executable = join(app, 'Contents/MacOS/VoiceShowCustomVoice');
const container = join(homedir(), 'Library/Containers/com.voiceshow.qwen-custom-voice/Data');
const results = join(root, 'custom-results');
const entitlements = verifyBundle(root, app, 'VoiceShowCustomVoice');
const voices = { Vivian: 3065, Serena: 3066, Uncle_Fu: 3010, Dylan: 2878, Eric: 2875, Ryan: 3061, Aiden: 2861, Ono_Anna: 2873, Sohee: 2864 };
const languageIDs = { chinese: 2055, english: 2050, japanese: 2058, korean: 2064, beijing_dialect: 2074, sichuan_dialect: 2062 };
const jobs = [];
function writeJob(name, voice, text, seed, language = 'chinese') {
  jobs.push({ name, voice, language, text, seed });
}
for (const seed of [42, 137]) {
  for (const [i, text] of prompts.entries()) {
    for (const voice of Object.keys(voices)) {
      writeJob(voice + '-' + (i + 1) + '-' + seed, voice, text, seed);
    }
    if (i === 0 && seed === 42) writeJob('Vivian-return', 'Vivian', text, seed);
  }
}
const english = 'The bakery opened at sunrise. The whole street smelled of warm bread.';
writeJob('Ryan-en', 'Ryan', english, 42, 'english');
writeJob('Aiden-en', 'Aiden', english, 42, 'english');
writeJob('Ono_Anna-ja', 'Ono_Anna', '朝早く、街角のパン屋さんが開きました。焼きたてのパンの香りがします。', 42, 'japanese');
writeJob('Sohee-ko', 'Sohee', '이른 아침에 골목 빵집이 문을 열었어요. 따뜻한 빵 냄새가 나요.', 42, 'korean');
// Repeat every preset with a different predecessor, after changing languages.
for (const voice of Object.keys(voices).reverse()) {
  writeJob(voice + '-reverse', voice, prompts[0], 42);
}

const options = { encoding: 'utf8', timeout: 480_000, env: { PATH: '/usr/bin:/bin' } };
const bad = spawnSync(executable, ['--batch'], { ...options, input: JSON.stringify([{ ...jobs[0], voice: 'unknown' }]) });
assert.equal(bad.status, 1, 'Unknown speakers should fail without defaulting to another voice');
assert.equal(bad.stdout, '');
const raw = execFileSync(executable, ['--batch'], { ...options, input: JSON.stringify(jobs) });
const reports = raw.trim().split('\n').map(line => JSON.parse(line));
assert.equal(reports.length, jobs.length);
assert.equal(new Set(reports.map(row => row.processID)).size, 1);
const runs = [], native = [];
mkdirSync(join(results, 'languages'), { recursive: true });
for (const [i, report] of reports.entries()) {
  const job = jobs[i];
  const dialect = job.voice === 'Eric' ? 'sichuan_dialect' : job.voice === 'Dylan' ? 'beijing_dialect' : job.language;
  assert.equal(report.model, 'Qwen3-TTS-12Hz-0.6B-CustomVoice-4bit');
  assert.equal(report.speaker, job.voice);
  assert.equal(report.speakerID, voices[job.voice]);
  assert.equal(report.codecLanguage, dialect);
  assert.equal(report.languageID, languageIDs[dialect]);
  assert.equal(report.reusedWeights, i > 0);
  assert.equal(report.text, job.text);
  assert.equal(report.seed, job.seed);
  assert.equal(report.sandbox, true);
  assert.equal(report.networkClient, false);
  assert([1, 13].includes(report.outsideReadErrno));
  const {output, ...metrics} = report;
  assert(realpathSync(output).startsWith(realpathSync(container) + '/'));
  assert.equal(JSON.parse(readFileSync(output.replace(/\.wav$/, '.json'))).id, report.id);
  const data = readFileSync(output);
  const pcmSHA256 = checkWav(data, report);
  const file = job.name + '.wav';
  const chinese = job.language === 'chinese';
  writeFileSync(join(results, chinese ? '.' : 'languages', file), data);
  (chinese ? runs : native).push({ ...metrics, file, pcmSHA256, sequence: i + 1 });
}
const comparison = new Map();
for (const run of runs) {
  const key = JSON.stringify([run.speaker, run.text, run.seed]);
  if (comparison.has(key)) {
    assert.equal(comparison.get(key), run.pcmSHA256, run.file + ' changed after switching back');
  } else {
    comparison.set(key, run.pcmSHA256);
  }
}
assert.equal(comparison.size, 72);
assert.equal(new Set(comparison.values()).size, 72);
assert.equal(runs.length - comparison.size, 10);
assert.equal(native.length, 4);
execFileSync('/usr/bin/codesign', ['--verify', '--deep', '--strict', app]);
const summary = { verifiedAt: new Date(), entitlements, runs };
writeFileSync(join(results, 'report.json'), JSON.stringify(summary, null, 2) + '\n');
writeFileSync(join(results, 'languages', 'report.json'), JSON.stringify({ ...summary, runs: native }, null, 2) + '\n');
console.log('PASS', reports.length, 'clips,', comparison.size, 'Chinese conditions, ten exact switchbacks,', native.length, 'other languages');
console.log(results);
