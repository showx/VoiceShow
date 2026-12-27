import test from 'node:test';
import assert from 'node:assert/strict';
import { narrationName, prepareScript } from '../src/narrationScript.ts';

test('sentence mode respects decimals, quotes, paragraphs and English', () => {
  const result = prepareScript(' 他说：“圆周率约为 3.14。”真有意思！\r\n\r\nReady? Let’s go.\n再见', 'sentence');
  assert.deepEqual(result.texts, ['他说：“圆周率约为 3.14。”', '真有意思！', 'Ready?', 'Let’s go.', '再见']);
  assert.equal(result.error, '');
});

test('line mode keeps punctuation intact and skips blank lines', () => {
  assert.deepEqual(prepareScript('你好。世界！ \n \n 结尾', 'line').texts, ['你好。世界！', '结尾']);
  assert.deepEqual(prepareScript('  ', 'line').texts, []);
});

test('validate character and segment limits without silently cutting pasted text', () => {
  assert.equal(prepareScript('🐳'.repeat(500), 'line').error, '');
  assert.match(prepareScript('鲸'.repeat(501), 'line').error, /500/);
  assert.match(prepareScript('鲸'.repeat(3001), 'line').error, /3000/);
  assert.equal(prepareScript(Array(60).fill('鲸'.repeat(50)).join('\n'), 'line').error, '');
  assert.equal(prepareScript('早。'.repeat(60), 'sentence').error, '');
  assert.match(prepareScript('早。'.repeat(61), 'sentence').error, /60/);
  assert.equal(narrationName('晚安。'), '晚安');
  assert.equal(narrationName('。'), '未命名配音');
});
