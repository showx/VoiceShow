// Host-side driver. The signed app only receives --experiment. Every Qwen call
// prints one synthesis receipt followed by one replacement receipt.
import { strict as assert } from 'node:assert';
import { execFileSync } from 'node:child_process';
import { readFileSync, mkdirSync, writeFileSync, realpathSync, copyFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import { homedir } from 'node:os';
import { verifyBundle, checkWav } from '../checks.mjs';

const dist = fileURLToPath(new URL('../dist/', import.meta.url));
const app = join(dist, 'VoiceShow Retake.app');
const binary = 'VoiceShowRetake';
const entitlements = verifyBundle(dist, app, binary);
const destination = join(dist, 'retake-results');
const original = join(dist, 'long-results', 'vivian.wav');
const resources = join(app, 'Contents/Resources');
assert(readFileSync(original).equals(readFileSync(join(resources,'original.wav'))));
const lines = JSON.parse(readFileSync(join(resources, 'lines.json')));
assert.equal(lines.length, 48);
assert.equal(lines.map(s => s.text).join(''), readFileSync(join(dist,'long-results','essay.txt'),'utf8').replaceAll(/\s/g,''));
const [previous, target, next] = lines.slice(22,25);
const log = process.argv[2] === '--stdin' ? readFileSync(0, 'utf8') :
  execFileSync(join(app, 'Contents/MacOS', binary), ['--experiment'], {
    env: { PATH: '/usr/bin:/bin' }, timeout: 120_000, encoding: 'utf8',
  });
const reports = log.trim().split('\n').map(s => JSON.parse(s));
const container = realpathSync(join(homedir(),'Library/Containers/com.voiceshow.qwen-retake/Data/Library/Application Support/VoiceShowProbe'));
const seeds = [42,137,2026];
assert.equal(reports.length, seeds.length * 2);
mkdirSync(destination, {recursive: true});
copyFileSync(original, join(destination, 'original.wav'));
const takes = seeds.map((seed, i) => {
  const {output,...run} = reports[2*i];
  const {audio, ...edit} = reports[2*i+1];
  assert.equal(run.processID, reports[0].processID);
  assert.equal(run.model,'Qwen3-TTS-12Hz-0.6B-CustomVoice-4bit');
  assert.equal(run.speaker,'Vivian');
  assert.equal(run.speakerID,3065);
  assert.equal(run.languageID,2055);
  assert.equal(run.seed,seed);
  assert.equal(run.text,target.text);
  assert.equal(run.reusedWeights,i>0);
  assert(run.sandbox && !run.networkClient && [1,13].includes(run.outsideReadErrno));
  assert.equal(realpathSync(output),join(container,'probe-'+i+'.wav'));
  assert.equal(JSON.parse(readFileSync(join(container,'probe-'+i+'.json'))).id,run.id);
  const source = 'source-'+seed+'.wav', file = 'take-'+seed+'.wav';
  const wav = readFileSync(output);
  const pcmSHA256 = checkWav(wav,run);
  writeFileSync(join(destination,source),wav);
  const path = realpathSync(fileURLToPath(audio));
  assert.equal(path,join(container,file));
  assert.equal(Math.round(edit.start*24000), target.lower);
  assert.equal(Math.round(edit.end*24000),edit.newEnd);
  copyFileSync(path,join(destination,file));
  console.log('seed',seed,'elapsed',edit.elapsed.toFixed(2),'s','timeline delta',(edit.newEnd-target.upper)/24000,'s');
  return {seed,file,source,run,pcmSHA256,...edit};
});
assert.equal(new Set(takes.map(t=>t.pcmSHA256)).size,seeds.length);
const report = {verifiedAt:new Date(),entitlements,before:'original.wav',number:target.number,paragraph:target.paragraph,
  originalText:target.text,text:target.text,previousText:previous.text,nextText:next.text,contextStart:previous.lower,
  contextEnd:next.upper,start:target.lower,end:target.upper,takes};
writeFileSync(join(destination,'report.json'),JSON.stringify(report,null,2)+'\n');
execFileSync('/usr/bin/codesign',['--verify','--deep','--strict',app]);
