import { useEffect, useMemo, useRef, useState, type FormEvent } from 'react';
import { AudioLines, AudioWaveform, Captions, FileText, History, LoaderCircle, Mic, Plus, RotateCcw, SlidersHorizontal, Trash2, Undo2, Upload } from 'lucide-react';
import { active, post, type Experiment, type Narration, type Provider, type Voice } from './api';
import { examples, narrationName, prepareScript, type SplitMode } from './narrationScript';
import { NarrationHistory } from './NarrationHistory';
import './narration.css';

const speakers = {
  Tingting: '婷婷 · 普通话',
  Sinji: '善怡 · 粤语',
  Meijia: '美佳 · 台湾华语',
  Samantha: 'Samantha · 美式英语',
};

type Draft = {
  text: string; mode: SplitMode; speed: number; pause: number;
  custom: boolean; speaker: keyof typeof speakers; sampleId: string; providerId: string;
};
const initialDraft: Draft = {
  text: examples[0].text, mode: 'sentence', speed: 1, pause: 300,
  custom: false, speaker: 'Tingting', sampleId: '', providerId: 'qwen3-0.6b',
};

const draftKey = 'voiceshow-narration-draft';
function readDraft(): Draft {
  try {
    const saved = JSON.parse(localStorage.getItem(draftKey) || '{}');
    return { ...initialDraft, ...saved };
  } catch { return initialDraft; }
}

type StudioProps = {
  voices: Voice[]; providers: Provider[]; records: Experiment[]; loading: boolean;
  systemVoices: boolean; addedVoiceId: string; onAddVoice: () => void;
  onEdit: (voice: Voice) => void; onModels: () => void;
  onRefresh: () => Promise<void>; notify: (message: string, error?: boolean) => void;
};

export function NarrationStudio({ voices, providers, records, loading, systemVoices, addedVoiceId, onAddVoice, onEdit, onModels, onRefresh, notify }: StudioProps) {
  const [draft, setDraft] = useState(readDraft);
  const [previous, setPrevious] = useState<Pick<Draft, 'text' | 'mode'> | null>(null);
  const [launching, setLaunching] = useState(false);
  const [selected, setSelected] = useState('');
  const [preview, setPreview] = useState(false);
  const file = useRef<HTMLInputElement>(null);
  const editor = useRef<HTMLTextAreaElement>(null);
  const output = useRef<HTMLElement>(null);
  const { text, mode, speed, pause, speaker } = draft;
  const { count, texts, error } = useMemo(() => prepareScript(text, mode), [text, mode]);
  const custom = draft.custom || (!loading && !systemVoices);
  const voice = voices.find(v => v.id === draft.sampleId) ?? voices[0];
  const usable = providers.filter(p => p.enabled && p.connected);
  const model = usable.find(p => p.id === draft.providerId) ?? usable[0];
  const current = records.find(r => r.id === selected) ?? records[0];
  const showScript = preview || !current;

  useEffect(() => {
    try { localStorage.setItem(draftKey, JSON.stringify(draft)); }
    catch { /* Editing remains available without storage. */ }
  }, [draft]);
  useEffect(() => {
    if (addedVoiceId) setDraft(d => ({ ...d, sampleId: addedVoiceId, custom: true }));
  }, [addedVoiceId]);

  function change(fields: Partial<Draft>, undo = false) {
    if ('text' in fields) setPrevious(undo ? { text, mode } : null);
    setDraft(d => ({ ...d, ...fields }));
    if ('text' in fields || 'mode' in fields) setPreview(true);
  }

  async function importText(source: File) {
    try {
      if (source.size > 64 * 1024) throw new Error('文件过大，请导入不超过 3000 字的 UTF-8 文本。');
      const value = new TextDecoder('utf-8', { fatal: true }).decode(await source.arrayBuffer());
      if (!value.trim() || value.includes('\0')) throw new Error('请导入有内容的纯文本文件。');
      change({ text: value }, true);
    } catch (e) { notify(e instanceof TypeError ? '请将文案另存为 UTF-8 文本后导入。' : (e as Error).message, true); }
  }

  function reuse(record: Experiment) {
    change({ text: record.runs.map(r => r.text).join('\n'), mode: 'line' }, true);
    editor.current?.focus();
    editor.current?.scrollIntoView({ block: 'center', behavior: 'smooth' });
  }

  function showRecord(id: string) {
    setSelected(id);
    setPreview(false);
    requestAnimationFrame(() => output.current?.scrollIntoView({ block: 'nearest', behavior: 'smooth' }));
  }

  async function generate(event: FormEvent) {
    event.preventDefault();
    if (loading || !texts.length || error || launching) return;
    if (custom && !voice) return onAddVoice();
    if (custom && !voice.reference_text.trim()) return onEdit(voice);
    if (custom && !model) return onModels();
    const duplicate = records.find(r => active(r.status) && r.narration?.pause_ms === pause &&
      r.speed === speed && r.sample_id === (custom ? voice.id : '') &&
      (custom ? r.runs[0].provider_id === model.id : r.narration.system_voice === speaker) &&
      r.runs.length === texts.length && r.runs.every((run, i) => run.text === texts[i]));
    if (duplicate) {
      showRecord(duplicate.id);
      notify('这份配音已在队列中，可以在下方查看进度。');
      return;
    }
    const narration: Narration = { pause_ms: pause };
    if (!custom) narration.system_voice = speaker;
    setLaunching(true);
    try {
      const record = await post<Experiment>('/experiments', {
        name: narrationName(texts[0]), texts, narration, speed, repeats: 1, seed: 42,
        sample_id: custom ? voice.id : '', provider_ids: [custom ? model.id : 'macos'],
        language: custom ? 'Auto' : speaker === 'Samantha' ? 'English' : 'Chinese',
      });
      await onRefresh();
      showRecord(record.id);
    } catch (e) { notify((e as Error).message, true); }
    finally { setLaunching(false); }
  }

  const action = custom && !voice ? '添加我的声音' : custom && !voice.reference_text.trim() ? '补充声音转录'
    : custom && !model ? '前往设置模型' : '生成配音';

  return <div className="studio">
    <div className="page-heading">
      <div><div className="eyebrow"><span /> VOICEOVER STUDIO</div>
        <h1>文案配音<span className="title-period">.</span></h1>
        <p>给短视频、教程或播客配上旁白，导出 WAV 音频和 SRT 字幕。</p>
      </div>
      <div className="studio-motif" aria-hidden="true">{Array.from({ length: 89 }, (_, i) => {
        const peak = (center: number, width: number) => Math.exp(-(((i - center) / width) ** 2));
        const envelope = 12 * peak(14, 7) + 35 * peak(31, 6) + 57 * peak(48, 8) + 22 * peak(68, 9);
        return <i key={i} style={{ height: 3 + envelope * (.64 + .36 * Math.cos(i * 1.39)), opacity: .24 + envelope / 75 }} />;
      })}</div>
    </div>
    <form className="studio-form" onSubmit={generate}>
      <section className="panel script-panel">
        <div className="studio-head">
          <h2><FileText size={17} />配音文案</h2>
          <div>
            <input type="file" ref={file} hidden accept=".txt,text/plain" aria-label="导入文本文件" onChange={e => {
              const source = e.target.files?.[0];
              if (source) void importText(source);
              e.target.value = '';
            }} />
            <button type="button" className="text-button" onClick={() => file.current?.click()}><Upload size={14} />导入 TXT</button>
            {previous && <button type="button" className="text-button" onClick={() => change(previous)}><Undo2 size={14} />撤销</button>}
            <button type="button" disabled={!text} className="text-button" onClick={() => { change({ text: '' }, true); editor.current?.focus(); }}><Trash2 size={14} />清空</button>
          </div>
        </div>
        <div className="script-body">
          <div className="script-examples"><span>示例</span>{examples.map(example =>
            <button type="button" key={example.name} aria-pressed={text === example.text} onClick={() => { if (text !== example.text) change({ text: example.text }, true); }}>{example.name}</button>)}</div>
          <textarea aria-label="配音文案" ref={editor} placeholder="粘贴或输入你想读出来的文字…" value={text}
            onChange={e => change({ text: e.target.value })}
            onKeyDown={e => {
              if (e.metaKey && e.key === 'Enter' && !e.nativeEvent.isComposing && !e.repeat) {
                e.preventDefault();
                e.currentTarget.form?.requestSubmit();
              }
            }} />
          {error && <p role="alert" className="studio-error">{error}</p>}
          <div className="script-foot">
            <select value={mode} aria-label="文案分段方式" onChange={e => change({ mode: e.target.value as SplitMode })}>
              <option value="sentence">按句分段</option><option value="line">按换行分段</option>
            </select>
            <span>{texts.length} 段　·　{count} / 3000 字</span>
          </div>
        </div>
      </section>
      <section className="panel studio-settings">
        <div className="studio-head">
          <h2><SlidersHorizontal size={17} />声音设置</h2>
          <button className="text-button" type="button" onClick={onAddVoice}><Plus size={14} />添加声音</button>
        </div>
        <div className="settings-body">
          {systemVoices && <div className="source-switch">
            <button type="button" aria-pressed={!custom} onClick={() => change({ custom: false })}>系统声音</button>
            <button type="button" aria-pressed={custom} onClick={() => change({ custom: true })}>我的声音</button>
          </div>}
          {!custom ? <div className="speaker-picker">
            <AudioLines size={20} />
            <select aria-label="系统声音" value={speaker} onChange={e => change({ speaker: e.target.value as Draft['speaker'] })}>
              {Object.entries(speakers).map(([id, label]) => <option value={id} key={id}>{label}</option>)}
            </select>
          </div> : <>
            {voice ? <div className="speaker-picker">
              <Mic size={18} />
              <select aria-label="我的声音" value={voice.id} onChange={e => change({ sampleId: e.target.value })}>
                {voices.map(v => <option key={v.id} value={v.id}>{v.name}</option>)}
              </select>
            </div> : <p className="setting-note">录制或导入 5–10 秒清晰人声，填写录音原文，就能用自己的声音读文案。</p>}
            {voice && (model ? <select aria-label="配音模型" value={model.id} onChange={e => change({ providerId: e.target.value })}>
              {usable.map(p => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select> : <p className="setting-note">请先启用可用的克隆模型。</p>)}
          </>}
          <Slider label="语速" display={speed.toFixed(2) + '×'} min={0.5} max={2} step={0.05} value={speed} onChange={v => change({ speed: v })} />
          <Slider label="段间停顿" display={(pause / 1000).toFixed(1) + ' 秒'} min={0} max={2000} step={100} value={pause} onChange={v => change({ pause: v })} />
          <button type="submit" className="primary-button generate" aria-keyshortcuts="Meta+Enter"
            title={`${action} (⌘↵)`} disabled={launching || loading || !texts.length || !!error}>
            {launching ? <LoaderCircle size={17} className="spin" /> : <AudioWaveform size={18} />}{launching ? '正在提交…' : action}
          </button>
        </div>
      </section>
    </form>
    <section className="panel studio-output" ref={output}>
      <div className="studio-head">
        <div className="output-switch">
          <button type="button" aria-pressed={showScript} onClick={() => setPreview(true)}><Captions size={18} />字幕预览</button>
          {records.length > 0 && <button type="button" aria-pressed={!showScript} onClick={() => setPreview(false)}>
            <History size={16} />配音记录 <span>{records.length}</span>{records.some(r => active(r.status)) && <LoaderCircle className="spin" size={14} />}
          </button>}
        </div>
        {showScript ? <span className="studio-caption">每段生成一条字幕</span> :
          <button className="text-button" type="button" onClick={() => reuse(current)}><RotateCcw size={14} />用这份文案</button>}
      </div>
      {showScript ? <div className="cue-list">
        {!error && texts.length ? texts.map((line, i) => <div key={i} className="cue-row">
          <span>{String(i + 1).padStart(2, '0')}</span><p>{line}</p>
        </div>) : <p className="studio-empty">{error || '输入文案后，可在这里检查字幕分段。'}</p>}
      </div> : <NarrationHistory key={current.id} record={current} records={records} onSelect={setSelected} notify={notify} onRefresh={onRefresh} />}
    </section>
  </div>;
}

function Slider({ label, min, max, step, value, display, onChange }: {
  label: string; min: number; max: number; step: number; value: number; display: string; onChange: (v: number) => void;
}) {
  return <label className="studio-slider">
    {label}<output>{display}</output>
    <input aria-label={label} aria-valuetext={display} type="range" min={min} max={max} step={step} value={value}
      style={{ backgroundSize: `${100 * (value - min) / (max - min)}% 100%` }} onChange={e => onChange(Number(e.target.value))} />
  </label>;
}
