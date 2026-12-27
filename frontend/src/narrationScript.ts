export const examples = [
  { name: '短视频旁白', text: '想把傍晚的海边拍得更有电影感？\n试试把手机放低，让镜头贴近沙滩。\n等海浪退去，天空的颜色就落在了脚下。' },
  { name: '教程解说', text: '在 Mac 上，怎样只录下屏幕的一小块区域？\n同时按下 Shift、Command 和数字五。\n选择录制所选部分，拖动边框，再点一下录制。' },
  { name: '播客开场', text: '欢迎收听《小城散步》，我是小雨。\n这期节目，我们从一座老车站出发，沿着河岸往南走。\n穿过桥下的集市，你会听到一家修表店里的故事。' },
];

export type SplitMode = 'sentence' | 'line';
const sentences = new Intl.Segmenter('zh', { granularity: 'sentence' });

export function prepareScript(text: string, mode: SplitMode) {
  const lines = text.split(/\r\n?|\n/).map(line => line.trim()).filter(Boolean);
  const count = Array.from(lines.join('')).length;
  if (count > 3000) return { texts: [], count, error: '文案超过 3000 字，请分批生成。' };
  const texts = mode === 'line' ? lines : lines.flatMap(line =>
    Array.from(sentences.segment(line), part => part.segment.trim()).filter(Boolean)
  );
  const long = texts.findIndex(line => Array.from(line).length > 500);
  let error = '';
  if (texts.length > 60) error = '一次最多生成 60 段，请合并短句或分批生成。';
  else if (long !== -1) error = `第 ${long + 1} 段超过 500 字，请在段内换行。`;
  return { texts, count, error };
}

export function narrationName(first: string) {
  return Array.from(first).slice(0, 22).join('').replace(/[，。！？、,.!?\s]+$/u, '') || '未命名配音';
}
