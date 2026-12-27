import { useEffect, useRef, useState } from 'react';
import { ArrowDownToLine, Captions, LoaderCircle, Pause, Play, Square, Trash2 } from 'lucide-react';
import { active, api, audioBlob, fmtDate, post, saveNarration, statusNames, type Experiment } from './api';
import { composeNarration, type NarrationAudio } from './narrationAudio';

type Feedback = (message: string, error?: boolean) => void;
type Props = { record: Experiment; records: Experiment[]; onSelect: (id: string) => void; notify: Feedback; onRefresh: () => Promise<void> };

export function NarrationHistory({ record, records, onSelect, notify, onRefresh }: Props) {
  const [confirm, setConfirm] = useState(false);
  const [busy, setBusy] = useState(false);
  const running = active(record.status);
  const done = record.runs.filter(r => r.status === 'completed').length;
  const error = record.runs.find(r => r.status === 'failed');

  async function remove() {
    setBusy(true);
    try {
      if (running) await post(`/experiments/${record.id}/cancel`);
      else await api(`/experiments/${record.id}`, { method: 'DELETE' });
      await onRefresh();
      notify(running ? '已取消配音，当前计算可能需要片刻才能结束。' : '配音记录已删除');
    } catch (e) { notify((e as Error).message, true); }
    finally { setBusy(false); setConfirm(false); }
  }

  return <>
    <div className="record-toolbar">
      <select value={record.id} onChange={e => onSelect(e.target.value)} aria-label="选择配音记录">
        {records.map((r, i) => <option key={r.id} value={r.id}>#{records.length - i}　{fmtDate(r.created_at)} · {r.name} · {r.sample_name} · {statusNames[r.status]}</option>)}
      </select>
      <span>{record.runs.length} 段　·　{record.speed}×　·　停顿 {(record.narration!.pause_ms / 1000).toFixed(1)} 秒</span>
      {running ? <button type="button" className="small-button danger" disabled={busy} onClick={remove}><Square size={12} />取消生成</button>
        : confirm ? <div className="inline-confirm">
          <button type="button" className="text-button danger" disabled={busy} onClick={remove}>确认删除配音？</button>
          <button type="button" className="text-button" onClick={() => setConfirm(false)}>保留</button>
        </div> : <button type="button" className="icon-button" aria-label="删除配音记录" title="删除配音记录" onClick={() => setConfirm(true)}><Trash2 size={15} /></button>}
    </div>
    {record.status === 'completed' ? <Preview record={record} notify={notify} /> : <>
      <div className="record-state" role="status">
        {running && <LoaderCircle size={16} className="spin" />}
        <strong>{statusNames[record.status]} · {done} / {record.runs.length} 段</strong>
        {running && <progress value={done} max={record.runs.length} />}
        {error && <p className="studio-error">第 {error.text_index + 1} 段失败　{error.error}</p>}
        {!running && <p>配音未完成。可点击「用这份文案」修改后重新生成。</p>}
      </div>
      <div className="cue-list">{record.runs.map(r => <div className="cue-row" key={r.id}>
        <span>{String(r.text_index + 1).padStart(2, '0')}</span><p>{r.text}</p><small>{statusNames[r.status]}</small>
      </div>)}</div>
    </>}
  </>;
}

async function loadTrack(record: Experiment, signal: AbortSignal) {
  const clips = [];
  let size = 0;
  for (const run of record.runs) {
    if (!run.audio_url || run.status !== 'completed') throw new Error(`第 ${run.text_index + 1} 段音频缺失，请重新生成。`);
    const audio = await audioBlob(run.audio_url, signal);
    size += audio.size;
    if (size > 64 * 1024 * 1024 + 1024 * record.runs.length) throw new Error('配音文件超过 64 MB，请分批生成。');
    clips.push({ text: run.text, audio });
  }
  return composeNarration(clips, record.narration!.pause_ms);
}

// The parent is keyed by record ID. Polls return fresh objects for the same
// immutable, finished recording and must not interrupt playback.
function Preview({ record, notify }: { record: Experiment; notify: Feedback }) {
  const [source] = useState(record);
  const [track, setTrack] = useState<NarrationAudio | null>(null);
  const [error, setError] = useState('');
  const [retry, setRetry] = useState(0);
  useEffect(() => {
    const controller = new AbortController();
    loadTrack(source, controller.signal).then(result => {
      if (!controller.signal.aborted) setTrack(result);
    }).catch(e => { if (!controller.signal.aborted) setError(e.message); });
    return () => controller.abort();
  }, [source, retry]);

  if (error) return <div className="record-state"><p role="alert" className="studio-error">{error}</p>
    <button type="button" className="small-button" onClick={() => { setError(''); setRetry(v => v + 1); }}>重试</button>
  </div>;
  if (!track) return <div className="record-state" role="status"><LoaderCircle size={16} className="spin" />正在拼接配音和字幕…</div>;
  return <Player record={record} track={track} notify={notify} />;
}

function clock(seconds: number) {
  const pad = (n: number) => String(Math.floor(n)).padStart(2, '0');
  return `${pad(seconds / 60)}:${pad(seconds % 60)}`;
}

function Player({ record, track, notify }: { record: Experiment; track: NarrationAudio; notify: Feedback }) {
  const audio = useRef<HTMLAudioElement>(null);
  const list = useRef<HTMLDivElement>(null);
  const [playing, setPlaying] = useState(false);
  const [time, setTime] = useState(0);
  const [saving, setSaving] = useState<'wav' | 'srt' | null>(null);
  const cue = track.cues.findIndex(c => c.start <= time && c.end > time);
  useEffect(() => {
    const element = audio.current!;
    const url = URL.createObjectURL(track.wav);
    element.src = url;
    return () => { element.pause(); URL.revokeObjectURL(url); };
  }, [track]);

  useEffect(() => {
    const parent = list.current;
    const row = parent?.children[cue] as HTMLElement | undefined;
    if (!playing || !parent || !row) return;
    if (row.offsetTop < parent.scrollTop || row.offsetTop + row.offsetHeight > parent.scrollTop + parent.clientHeight) {
      parent.scrollTop = row.offsetTop;
    }
  }, [cue, playing]);

  function play(start?: number) {
    const element = audio.current!;
    if (start !== undefined) { element.currentTime = start; setTime(start); }
    else if (!element.paused) { element.pause(); return; }
    void element.play().catch(e => { if (e.name !== 'AbortError') notify('播放失败，请重新打开这条配音记录。', true); });
  }

  async function save(format: 'wav' | 'srt') {
    setSaving(format);
    try {
      const path = await saveNarration(record, format, track[format]);
      if (path) notify(`已保存：${path}`);
    } catch (e) { notify((e as Error).message, true); }
    finally { setSaving(null); }
  }

  return <>
    <div className="track-row">
      <audio ref={audio} preload="auto" onPlay={() => setPlaying(true)} onPause={() => setPlaying(false)}
        onTimeUpdate={e => setTime(e.currentTarget.currentTime)} />
      <button type="button" className="track-play" aria-label={playing ? '暂停配音' : '播放配音'} onClick={() => play()}>
        {playing ? <Pause size={17} fill="currentColor" /> : <Play size={17} fill="currentColor" />}
      </button>
      <div className="track-wave">
        <svg viewBox="0 0 720 50" preserveAspectRatio="none" aria-hidden="true">
          {track.peaks.map((v, i) => <rect key={i} x={4*i} y={24 - v*23} width="2.5" height={2 + v*46} rx="1"
            fill={i / track.peaks.length < time / track.duration ? 'var(--orange)' : '#929fac'} />)}
        </svg>
        <input type="range" min={0} max={track.duration} step="0.01" value={time} aria-label="配音进度"
          aria-valuetext={clock(time)} onChange={e => { const v = Number(e.target.value); audio.current!.currentTime = v; setTime(v); }} />
      </div>
      <span>{clock(time)} / {clock(track.duration)}</span>
      <div className="track-export">
        <button type="button" className="primary-button" disabled={!!saving} onClick={() => void save('wav')}>
          {saving === 'wav' ? <LoaderCircle size={15} className="spin" /> : <ArrowDownToLine size={15} />}导出 WAV
        </button>
        <button type="button" className="outline-button" disabled={!!saving} onClick={() => void save('srt')}>
          {saving === 'srt' ? <LoaderCircle size={15} className="spin" /> : <Captions size={16} />}导出 SRT
        </button>
      </div>
    </div>
    <div className="cue-list" ref={list}>{track.cues.map((c, i) =>
      <button type="button" className="cue-row" key={i} aria-current={i === cue} onClick={() => play(c.start)} title="从这句开始播放">
        <span>{clock(c.start)}</span><p>{c.text}</p>{i === cue && playing ? <span className="live-dot" aria-label="播放中" /> : <Play size={12} />}
      </button>
    )}</div>
  </>;
}
