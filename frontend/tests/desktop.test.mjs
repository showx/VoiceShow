import assert from 'node:assert/strict';
import { test } from 'node:test';
import { api, audioBlob, exportExperiment, post, saveNarration } from '../src/api.ts';

// Capture the native command boundary, including binary invoke options.
function capture(t, handler) {
  globalThis.window = { __TAURI_INTERNALS__: { invoke: handler } };
  t.after(() => { delete globalThis.window; });
  t.mock.method(globalThis, 'fetch', () => assert.fail('Unexpected network request'));
}

test('desktop operations pass objects directly and surface local errors', async t => {
  const calls = [];
  capture(t, async (cmd, args) => {
    calls.push([cmd, args]);
    if (args.method === 'DELETE') throw '请先取消实验。';
    return { status: 'ok' };
  });
  assert.equal((await api('/health')).status, 'ok');
  const body = { texts: ['你好！'], narration: { pause_ms: 300, system_voice: 'Tingting' } };
  await post('/experiments', body);
  await api('/providers/qwen3-0.6b', { method: 'PUT', body: { enabled: false } });
  assert.deepEqual(calls, [
    ['desktop_api', { method: 'GET', path: '/health', body: null }],
    ['desktop_api', { method: 'POST', path: '/experiments', body }],
    ['desktop_api', { method: 'PUT', path: '/providers/qwen3-0.6b', body: { enabled: false } }],
  ]);
  await assert.rejects(api('/experiments/1', { method: 'DELETE' }), /请先取消实验/);
});

test('stored audio identifiers resolve through binary IPC, aborts discard pending reads', async t => {
  const path = '/api/audio/samples/old.wav';
  const bytes = Uint8Array.of(0, 128, 255);
  const pending = new AbortController();
  let reads = 0;
  capture(t, async (cmd, args) => {
    assert.equal(cmd, 'read_audio');
    assert.deepEqual(args, { path });
    if (++reads === 2) pending.abort();
    return bytes.buffer;
  });
  const blob = await audioBlob(path);
  assert.equal(blob.type, 'audio/wav');
  assert.deepEqual(new Uint8Array(await blob.arrayBuffer()), bytes);
  await assert.rejects(audioBlob(path, pending.signal), { name: 'AbortError' });
  await assert.rejects(audioBlob(path, pending.signal), { name: 'AbortError' });
  assert.equal(reads, 2);
});

test('native exports preserve preview bytes, format, record ID and dialog cancellation', async t => {
  const id = 'ab'.repeat(16);
  const calls = [];
  capture(t, async (...args) => { calls.push(args); return null; });
  const data = new Blob(['字幕内容']);
  for (const format of ['srt', 'wav']) {
    assert.equal(await saveNarration({ id }, format, data), null);
    assert.deepEqual(calls.pop(), [
      'save_narration', await data.arrayBuffer(),
      { headers: { 'x-narration-id': id, 'x-format': format } },
    ]);
  }
  assert.equal(await exportExperiment(id), null);
  assert.deepEqual(calls.pop(), ['export_experiment', { id }, undefined]);
});
