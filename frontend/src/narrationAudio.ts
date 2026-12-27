export type NarrationAudio = {
  wav: Blob;
  srt: Blob;
  cues: { text: string; start: number; end: number }[];
  duration: number;
  peaks: number[];
};

const maxBytes = 64 * 1024 * 1024;
const headerBytes = 44;

// FFmpeg can insert LIST and other metadata before the PCM payload. Each RIFF
// chunk starts on an even byte, including after an odd-sized metadata chunk.
function readPcm(buffer: ArrayBuffer, number: number) {
  const view = new DataView(buffer);
  const tag = (offset: number) => String.fromCharCode(...new Uint8Array(buffer, offset, 4));
  const invalid = new Error(`第 ${number} 段 WAV 音频为空或已损坏，请重新生成。`);
  if (buffer.byteLength < headerBytes || tag(0) !== 'RIFF' || tag(8) !== 'WAVE' ||
      view.getUint32(4, true) + 8 !== buffer.byteLength) throw invalid;

  let rate = 0;
  let pcm: Uint8Array<ArrayBuffer> | undefined;
  for (let offset = 12; offset < buffer.byteLength;) {
    const start = offset + 8;
    if (start > buffer.byteLength) throw invalid;
    const size = view.getUint32(offset + 4, true);
    const next = start + size + size % 2;
    if (next > buffer.byteLength) throw invalid;
    if (tag(offset) === 'fmt ') {
      if (rate || size < 16) throw invalid;
      rate = view.getUint32(start + 4, true);
      if (view.getUint16(start, true) !== 1 || view.getUint16(start + 2, true) !== 1 ||
          view.getUint16(start + 14, true) !== 16 || rate < 8000 || rate > 192000) {
        throw new Error(`第 ${number} 段音频格式不支持，请使用单声道 16 位 PCM WAV。`);
      }
      if (view.getUint16(start + 12, true) !== 2 || view.getUint32(start + 8, true) !== rate * 2) throw invalid;
    } else if (tag(offset) === 'data') {
      if (pcm || !size || size % 2) throw invalid;
      pcm = new Uint8Array(buffer, start, size);
    }
    offset = next;
  }
  if (!rate || !pcm) throw invalid;
  return { rate, pcm };
}

function wavHeader(rate: number, size: number) {
  const bytes = new Uint8Array(headerBytes);
  const view = new DataView(bytes.buffer);
  const encoder = new TextEncoder();
  bytes.set(encoder.encode('RIFF'), 0);
  view.setUint32(4, size + 36, true);
  bytes.set(encoder.encode('WAVEfmt '), 8);
  view.setUint32(16, 16, true);
  view.setUint16(20, 1, true); // PCM
  view.setUint16(22, 1, true); // Mono
  view.setUint32(24, rate, true);
  view.setUint32(28, rate * 2, true);
  view.setUint16(32, 2, true);
  view.setUint16(34, 16, true);
  bytes.set(encoder.encode('data'), 36);
  view.setUint32(40, size, true);
  return bytes;
}

function waveform(parts: Uint8Array[], frames: number) {
  const peaks = Array<number>(180).fill(0);
  let frame = 0;
  for (const part of parts) {
    const view = new DataView(part.buffer, part.byteOffset, part.byteLength);
    for (let i = 0; i < part.length; i += 2) {
      const bin = Math.floor(frame++ * peaks.length / frames);
      peaks[bin] = Math.max(peaks[bin], Math.abs(view.getInt16(i, true)));
    }
  }
  const max = Math.max(1, ...peaks);
  return peaks.map(peak => peak / max);
}

function timestamp(frame: number, rate: number) {
  const ms = Math.round(frame * 1000 / rate);
  const pad = (n: number, width = 2) => String(n).padStart(width, '0');
  return `${pad(Math.floor(ms / 3600000))}:${pad(Math.floor(ms / 60000) % 60)}:${pad(Math.floor(ms / 1000) % 60)},${pad(ms % 1000, 3)}`;
}

export async function composeNarration(clips: { text: string; audio: Blob }[], pauseMs: number): Promise<NarrationAudio> {
  if (!clips.length) throw new Error('没有可合成的配音片段。');
  if (!Number.isInteger(pauseMs) || pauseMs < 0 || pauseMs > 2000) throw new Error('段间停顿需要在 0–2000 毫秒之间。');
  const tooLarge = new Error('配音文件超过 64 MB，请分批生成。');
  const parts: Uint8Array<ArrayBuffer>[] = [];
  const cues: NarrationAudio['cues'] = [];
  const subtitles: string[] = [];
  let silence = new Uint8Array();
  let rate = 0;
  let frames = 0;
  for (const [index, clip] of clips.entries()) {
    const text = clip.text.trim().replace(/\s*[\r\n]+\s*/g, ' ');
    if (!text) throw new Error(`第 ${index + 1} 段文案为空，请补充内容。`);
    if (clip.audio.size > maxBytes) throw tooLarge;
    const segment = readPcm(await clip.audio.arrayBuffer(), index + 1);
    if (index === 0) {
      rate = segment.rate;
      silence = new Uint8Array(Math.round(rate * pauseMs / 1000) * 2);
    } else {
      if (rate !== segment.rate) throw new Error(`第 ${index + 1} 段音频的采样率与首段不一致，请重新生成。`);
      parts.push(silence);
      frames += silence.length / 2;
    }
    // Count actual frames, including the rounded pause, to avoid subtitle drift.
    const start = frames;
    frames += segment.pcm.length / 2;
    if (frames * 2 + headerBytes > maxBytes) throw tooLarge;
    parts.push(segment.pcm);
    cues.push({ text, start: start / rate, end: frames / rate });
    subtitles.push(`${index + 1}\r\n${timestamp(start, rate)} --> ${timestamp(frames, rate)}\r\n${text}\r\n\r\n`);
  }
  return {
    wav: new Blob([wavHeader(rate, frames * 2), ...parts], { type: 'audio/wav' }),
    srt: new Blob(subtitles, { type: 'application/x-subrip;charset=utf-8' }),
    cues,
    duration: frames / rate,
    peaks: waveform(parts, frames),
  };
}
