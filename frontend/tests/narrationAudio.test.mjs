import assert from 'node:assert/strict';
import test from 'node:test';
import { composeNarration } from '../src/narrationAudio.ts';

function chunk(id, bytes) {
  const header = Buffer.alloc(8);
  header.write(id);
  header.writeUInt32LE(bytes.length, 4);
  return Buffer.concat([header, bytes, Buffer.alloc(bytes.length % 2)]);
}

function wave(samples, rate = 24000, metadata = false) {
  const format = Buffer.alloc(16);
  format.writeUInt16LE(1, 0);
  format.writeUInt16LE(1, 2);
  format.writeUInt32LE(rate, 4);
  format.writeUInt32LE(rate * 2, 8);
  format.writeUInt16LE(2, 12);
  format.writeUInt16LE(16, 14);
  const pcm = Buffer.alloc(samples.length * 2);
  samples.forEach((sample, index) => pcm.writeInt16LE(sample, index * 2));
  const parts = [Buffer.from('WAVE'), chunk('fmt ', format)];
  if (metadata) parts.push(chunk('LIST', Buffer.from('INFO')), chunk('JUNK', Buffer.alloc(3)));
  parts.push(chunk('data', pcm));
  if (metadata) parts.push(chunk('JUNK', Buffer.alloc(10)));
  return chunk('RIFF', Buffer.concat(parts));
}

const clip = (bytes, text = '旁白') => ({ text, audio: new Blob([bytes]) });
const samples = (length, value) => Array(length).fill(value);

test('joins only PCM data, inserts one gap and aligns waveform and subtitle timing', async () => {
  const a = samples(240, -32768);
  const b = samples(240, 16384);
  const result = await composeNarration([
    clip(wave(a, 24000, true), '你好。'),
    clip(wave(b), '  第二句\r\n\r\nhere.  '),
  ], 10);
  assert.equal(result.wav.type, 'audio/wav');
  assert.deepEqual(Buffer.from(await result.wav.arrayBuffer()), wave([...a, ...samples(240, 0), ...b]));
  assert.equal(result.duration, 0.03);
  assert.deepEqual(result.cues, [
    { text: '你好。', start: 0, end: 0.01 },
    { text: '第二句 here.', start: 0.02, end: 0.03 },
  ]);
  assert.equal(await result.srt.text(),
    '1\r\n00:00:00,000 --> 00:00:00,010\r\n你好。\r\n\r\n' +
    '2\r\n00:00:00,020 --> 00:00:00,030\r\n第二句 here.\r\n\r\n');
  assert.deepEqual(result.peaks, [...samples(60, 1), ...samples(60, 0), ...samples(60, 0.5)]);
});

test('supports one segment, silence and a zero-length pause', async () => {
  const bytes = wave(samples(8000, 0), 8000);
  const single = await composeNarration([clip(bytes)], 2000);
  assert.deepEqual(Buffer.from(await single.wav.arrayBuffer()), bytes);
  assert.deepEqual(single.peaks, samples(180, 0));
  const joined = await composeNarration([clip(bytes), clip(bytes)], 0);
  assert.equal(joined.duration, 2);
  assert.equal(joined.cues[0].end, joined.cues[1].start);
});

test('counts whole frames across all segments without rounding each duration to milliseconds', async () => {
  const item = clip(wave(samples(2206, 12000), 22050));
  const result = await composeNarration(Array(60).fill(item), 5);
  // Each 5 ms pause at 22050 Hz is rounded to 110 samples.
  assert.equal(result.duration, (2206 * 60 + 110 * 59) / 22050);
  assert.match(await result.srt.text(), /60\r\n00:00:06,197 --> 00:00:06,297/);
});

test('rejects empty input, empty text, invalid pauses and mixed sample rates', async () => {
  const bytes = wave(samples(240, 100));
  await assert.rejects(composeNarration([], 0), /片段/);
  await assert.rejects(composeNarration([clip(bytes, '   ')], 0), /文案为空/);
  for (const gap of [-1, 2001, 1.5, NaN]) {
    await assert.rejects(composeNarration([clip(bytes)], gap), /停顿/);
  }
  await assert.rejects(composeNarration([clip(bytes), clip(wave(samples(160, 100), 16000))], 0), /第 2 段.*采样率/);
});

test('rejects truncated, empty, ambiguous and unsupported WAV data', async () => {
  const bytes = wave(samples(24, 1));
  const truncated = Buffer.from(bytes);
  truncated.writeUInt32LE(1024, 40);
  const duplicate = chunk('RIFF', Buffer.concat([bytes.subarray(8), bytes.subarray(36)]));
  for (const input of [Buffer.alloc(0), wave([]), bytes.subarray(0, -1), truncated, duplicate]) {
    await assert.rejects(composeNarration([clip(input)], 0), /已损坏/);
  }
  for (const [offset, value] of [[20, 3], [22, 2], [34, 8]]) {
    const unsupported = Buffer.from(bytes);
    unsupported.writeUInt16LE(value, offset);
    await assert.rejects(composeNarration([clip(unsupported)], 0), /格式不支持/);
  }
});
