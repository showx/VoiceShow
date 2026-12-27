// Host-side verification only. Neither Node nor the control file ships in the app.
import { strict as assert } from 'node:assert';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync, readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';

export function verifyBundle(root, app, binary) {
  execFileSync('/usr/bin/codesign', ['--verify', '--deep', '--strict', app]);
  const plist = execFileSync('/usr/bin/codesign', ['-d', '--entitlements', '-', '--xml', app]);
  const entitlements = JSON.parse(execFileSync('/usr/bin/plutil', ['-convert', 'json', '-o', '-', '-'], { input: plist }));
  assert.deepEqual(entitlements, { 'com.apple.security.app-sandbox': true });
  assert.deepEqual(readdirSync(join(app, 'Contents/MacOS')), [binary]);
  assert.deepEqual(readdirSync(join(app, 'Contents/Frameworks')).sort(), ['libjaccl.dylib', 'libmlx.dylib']);
  assert(!readdirSync(app, { recursive: true }).some(f => /python|ffmpeg|\.py$/i.test(f)));
  const control = join(root, 'outside-control.txt');
  const marker = 'Outside the app sandbox\n';
  try { writeFileSync(control, marker, { flag: 'wx', mode: 0o644 }); }
  catch (err) { if (err.code !== 'EEXIST') throw err; }
  assert.equal(readFileSync(control, 'utf8'), marker);
  assert(statSync(control).isFile());
  return entitlements;
}

export function checkWav(data, report) {
  const tag = pos => data.toString('ascii', pos, pos + 4);
  assert.equal(tag(0), 'RIFF');
  assert.equal(tag(8), 'WAVE');
  assert.equal(data.readUInt32LE(4) + 8, data.length);
  let fmt, pcm;
  for (let i = 12; i + 8 <= data.length;) {
    const length = data.readUInt32LE(i + 4);
    const start = i + 8;
    assert(start + length <= data.length);
    if (tag(i) === 'fmt ') fmt = data.subarray(start, start + length);
    if (tag(i) === 'data') pcm = data.subarray(start, start + length);
    i = start + length + (length % 2);
  }
  assert(fmt && pcm);
  assert.equal(fmt.readUInt16LE(0), 1);
  assert.equal(fmt.readUInt16LE(2), 1);
  assert.equal(fmt.readUInt32LE(4), 24000);
  assert.equal(fmt.readUInt16LE(14), 16);
  assert.equal(pcm.length, report.sampleCount * 2);
  assert.equal(pcm.length / 48000, report.audioSeconds);
  assert(report.audioSeconds > 0.5 && report.audioSeconds <= 24);
  let energy = 0;
  for (let i = 0; i < pcm.length; i += 2) energy += (pcm.readInt16LE(i) / 32767) ** 2;
  const rms = Math.sqrt(energy / report.sampleCount);
  assert(rms > 0.001 && Math.abs(rms - report.rms) < 0.0001);
  return createHash('sha256').update(pcm).digest('hex');
}
