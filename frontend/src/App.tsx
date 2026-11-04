import { useCallback, useEffect, useRef, useState } from 'react';
import type { FormEvent, ReactNode } from 'react';
import { Activity, ArrowDownToLine, ArrowRight, AudioLines, AudioWaveform, Check, CheckCheck, CheckCircle2, ChevronDown, ChevronRight, CircleHelp, Cpu, Eye, FileAudio, FlaskConical, Headphones, Info, Layers3, LoaderCircle, Menu, Mic, Monitor, Pencil, Play, Plug, Plus, RefreshCw, ShieldCheck, SlidersHorizontal, Sparkles, Square, Trash2, Upload, X } from 'lucide-react';
import { active, api, audioBlob, desktopInvoke, exportExperiment, fmtDate, fmtDuration, isDesktop, patch, post, statusNames } from './api';
import type { Experiment, Prompt, Provider, Ratings, Run, Voice } from './api';

type Page = 'workspace' | 'voices' | 'evaluate' | 'models';
type Toast = { id: number; message: string; error?: boolean };
const navigation = [
  { id: 'workspace' as Page, label: '实验工作台', sub: 'WORKSPACE', icon: FlaskConical },
  { id: 'voices' as Page, label: '声音素材', sub: 'VOICE LIBRARY', icon: AudioLines },
  { id: 'evaluate' as Page, label: '盲听评测', sub: 'EVALUATION', icon: Headphones },
  { id: 'models' as Page, label: isDesktop ? '本机模型' : '模型连接', sub: 'MODEL CONNECTIONS', icon: Plug },
];
const completed = (run: Run) => run.status === 'completed';
const rated = (run: Run) => run.ratings.similarity != null && run.ratings.naturalness != null && run.ratings.clarity != null;
const mean = (numbers: number[]) => numbers.length ? numbers.reduce((a, b) => a + b, 0) / numbers.length : null;
const modelCommand = (id: string) => id === 'qwen3-0.6b' ? 'npm run model:qwen-small' : id === 'qwen3-1.7b' ? 'npm run model:qwen-large' : 'npm run model:f5';

function WaveMark({ small = false }: { small?: boolean }) { return <span className={`wave-mark ${small ? 'small' : ''}`} aria-hidden="true">{[13, 24, 34, 19, 11].map((h, i) => <i key={i} style={{ height: small ? h * .55 : h }} />)}</span>; }
function Status({ status }: { status: string }) { return <span className={`status status-${status}`}>{active(status) ? <LoaderCircle size={11} className={status === 'running' ? 'spin' : ''} /> : <i />}{statusNames[status] || status}</span>; }
function Empty({ icon, title, body, action }: { icon: ReactNode; title: string; body: string; action?: ReactNode }) { return <div className="empty-state"><div className="empty-icon">{icon}</div><h3>{title}</h3><p>{body}</p>{action}</div>; }
function SectionTitle({ number, title, caption, extra }: { number: string; title: string; caption?: string; extra?: ReactNode }) { return <div className="section-heading"><div className="section-label"><span className="step-number">{number}</span><h2>{title}</h2>{caption && <span className="section-caption">{caption}</span>}</div>{extra}</div>; }
function AudioPlayer({ src, label = '音频', compact = false }: { src: string; label?: string; compact?: boolean }) {
  const needsFile = isDesktop && src.startsWith('/api/audio/');
  const [resolved, setResolved] = useState(needsFile ? '' : src);
  const [error, setError] = useState('');
  const [retry, setRetry] = useState(0);
  useEffect(() => {
    if (!needsFile) { setResolved(src); setError(''); return; }
    let cancelled = false; let objectUrl = ''; const controller = new AbortController();
    setResolved(''); setError('');
    audioBlob(src, controller.signal).then(blob => { if (!cancelled) { objectUrl = URL.createObjectURL(blob); setResolved(objectUrl); } }).catch(err => { if (!cancelled) setError(err instanceof Error ? err.message : '无法读取音频'); });
    return () => { cancelled = true; controller.abort(); if (objectUrl) URL.revokeObjectURL(objectUrl); };
  }, [src, needsFile, retry]);
  if (error) return <button type="button" className="small-button danger" onClick={() => setRetry(r => r + 1)}>{error} · 重试</button>;
  if (!resolved) return <span className="audio-loading"><LoaderCircle size={14} className="spin" />正在读取音频…</span>;
  return <audio controls preload="metadata" className={compact ? 'audio compact' : 'audio'} src={resolved} aria-label={label} />;
}
function ExportButton({ id, notify, children = '导出 CSV' }: { id: string; notify: Notify; children?: ReactNode }) {
  const [busy, setBusy] = useState(false);
  async function save() { setBusy(true); try { const path = await exportExperiment(id); if (path) notify(isDesktop ? `已保存：${path}` : 'CSV 已导出'); } catch (error) { notify((error as Error).message, true); } finally { setBusy(false); } }
  return <button type="button" className="small-button" disabled={busy} onClick={() => void save()}>{busy ? <LoaderCircle size={13} className="spin" /> : <ArrowDownToLine size={13} />}{children}</button>;
}

export default function App() {
  const [page, setPage] = useState<Page>('workspace');
  const [voices, setVoices] = useState<Voice[]>([]);
  const [providers, setProviders] = useState<Provider[]>([]);
  const [experiments, setExperiments] = useState<Experiment[]>([]);
  const [prompts, setPrompts] = useState<Prompt[]>([]);
  const [initialLoading, setInitialLoading] = useState(true);
  const [connected, setConnected] = useState(false);
  const [loadError, setLoadError] = useState('');
  const [toasts, setToasts] = useState<Toast[]>([]);
  const [voiceModal, setVoiceModal] = useState<Voice | 'new' | null>(null);
  const [mobileOpen, setMobileOpen] = useState(false);
  const [focusExperiment, setFocusExperiment] = useState<string | null>(null);
  const [ratingDrafts, setRatingDrafts] = useState<Record<string, Ratings>>(() => { try { return JSON.parse((isDesktop ? localStorage : sessionStorage).getItem('voiceshow-rating-drafts') || '{}'); } catch { return {}; } });
  const saveDraft = (id: string, value: Ratings | null) => setRatingDrafts(old => { const next = { ...old }; if (value) next[id] = value; else delete next[id]; return next; });
  useEffect(() => { try { (isDesktop ? localStorage : sessionStorage).setItem('voiceshow-rating-drafts', JSON.stringify(ratingDrafts)); } catch { /* Drafts remain in memory if browser storage is full. */ } }, [ratingDrafts]);
  const notify = useCallback((message: string, error = false) => { const id = Date.now() + Math.random(); setToasts(t => [...t, { id, message, error }]); window.setTimeout(() => setToasts(t => t.filter(v => v.id !== id)), 5500); }, []);
  const refresh = useCallback(async () => {
    try {
      const [v, p, e, t] = await Promise.all([api<Voice[]>('/samples'), api<Provider[]>('/providers'), api<Experiment[]>('/experiments'), api<Prompt[]>('/prompts')]);
      setVoices(v); setProviders(p); setExperiments(e); setPrompts(t); setConnected(true); setLoadError('');
    } catch (error) { setConnected(false); setLoadError(error instanceof Error ? error.message : '无法连接本地服务'); }
    finally { setInitialLoading(false); }
  }, []);
  useEffect(() => { void refresh(); }, [refresh]);
  useEffect(() => {
    const interval = window.setInterval(async () => {
      try { const [records, models] = await Promise.all([api<Experiment[]>('/experiments'), isDesktop ? api<Provider[]>('/providers') : Promise.resolve(null)]); setExperiments(records); if (models) setProviders(models); setConnected(true); }
      catch { setConnected(false); }
    }, experiments.some(e => active(e.status)) ? 2000 : 10000);
    return () => window.clearInterval(interval);
  }, [experiments.some(e => active(e.status))]);
  const navigate = (next: Page) => { setPage(next); setMobileOpen(false); };
  const allRuns = experiments.flatMap(e => e.runs);
  const modelCount = providers.filter(p => p.connected).length;
  const handleRunUpdate = (run: Run) => setExperiments(old => old.map(e => ({ ...e, runs: e.runs.map(r => r.id === run.id ? run : r) })));
  const evaluate = (id: string) => { setFocusExperiment(id); navigate('evaluate'); };

  return <div className="app-shell">
    {mobileOpen && <button className="sidebar-backdrop" aria-label="收起导航" onClick={() => setMobileOpen(false)} />}
    <aside className={`sidebar ${mobileOpen ? 'open' : ''}`}>
      <a className="brand" href="#" onClick={e => { e.preventDefault(); navigate('workspace'); }}><span className="brand-symbol"><WaveMark small /></span><span>VoiceShow<span className="brand-caption">声音实验室</span></span></a>
      <div className="sidebar-label">YOUR SOUND. YOUR EXPERIMENT.</div>
      <nav aria-label="主导航">{navigation.map(item => <button key={item.id} aria-label={item.label} title={item.label} className={`nav-item ${page === item.id ? 'active' : ''}`} onClick={() => navigate(item.id)}><item.icon size={19} strokeWidth={1.7} /><span>{item.label}</span>{page === item.id && <span className="nav-active-dot" />}{item.id === 'voices' && voices.length > 0 && <span className="nav-count">{voices.length}</span>}</button>)}</nav>
      <div className="sidebar-research"><div className="tiny-eyebrow"><Sparkles size={13} /> A BETTER WAY TO LISTEN</div><p>找到属于你的<br />好声音。</p><div className="sidebar-wave" aria-hidden="true">{Array.from({ length: 30 }, (_, i) => <i key={i} style={{ height: 5 + Math.abs(Math.sin(i * 1.37)) * (28 - Math.abs(i - 15)) }} />)}</div></div>
      <div className="sidebar-bottom"><div className="local-icon"><Monitor size={17} /></div><div><strong>{isDesktop ? '本机桌面应用' : '本机实验室'}</strong><span><i className="live-dot" /> LOCAL WORKSPACE</span></div><ShieldCheck size={16} /></div>
    </aside>
    <div className="main-shell">
      <header className="topbar"><div className="breadcrumb"><button className="icon-button mobile-menu" onClick={() => setMobileOpen(true)} aria-label="展开导航"><Menu size={20} /></button><span>声音实验室</span><ChevronRight size={13} /><strong>{navigation.find(n => n.id === page)?.label}</strong></div><div className="topbar-right"><span className="local-pill"><span className={`live-dot ${!connected ? 'offline' : ''}`} />{connected ? (isDesktop ? '本机工作区已就绪' : '本地服务已连接') : initialLoading ? '正在读取' : (isDesktop ? '工作区读取失败' : '本地服务未连接')}</span><div className="topbar-divider" /><span className="version">{isDesktop ? 'DESKTOP' : 'v0.1'}</span><span className="avatar">VS</span></div></header>
      <main>
        {loadError && <div className="connection-alert"><Info size={17} /><span>{isDesktop ? '无法读取本机工作区：' : '无法连接本地服务：'}{loadError}</span><button onClick={() => void refresh()}><RefreshCw size={13} /> 重试</button></div>}
        {page === 'workspace' && <Workspace voices={voices} providers={providers} experiments={experiments} prompts={prompts} loading={initialLoading} onUpload={() => setVoiceModal('new')} onModels={() => navigate('models')} notify={notify} onRefresh={refresh} onEvaluate={evaluate} />}
        {page === 'voices' && <VoiceLibrary voices={voices} loading={initialLoading} onUpload={() => setVoiceModal('new')} onEdit={setVoiceModal} onRefresh={refresh} notify={notify} />}
        {page === 'evaluate' && <Evaluation experiments={experiments} initialId={focusExperiment} onUpdate={handleRunUpdate} drafts={ratingDrafts} onDraft={saveDraft} notify={notify} onWorkspace={() => navigate('workspace')} />}
        {page === 'models' && <Models providers={providers} onRefresh={refresh} notify={notify} />}
      </main>
      <footer className="page-footer"><span>VoiceShow <span>·</span> 让好声音，经得起比较。</span><span><ShieldCheck size={12} /> 参考声音与实验记录保存在本机 <span className="footer-counter">{modelCount}/{providers.length} MODELS · {allRuns.filter(completed).length} TAKES</span></span></footer>
    </div>
    <div className="toast-stack" aria-live="polite">{toasts.map(t => <div key={t.id} className={`toast ${t.error ? 'error' : ''}`}>{t.error ? <Info size={18} /> : <CheckCircle2 size={18} />}<span>{t.message}</span><button className="icon-button" aria-label="关闭提示" onClick={() => setToasts(v => v.filter(x => x.id !== t.id))}><X size={14} /></button></div>)}</div>
    {voiceModal && <VoiceDialog voice={voiceModal === 'new' ? null : voiceModal} onClose={() => setVoiceModal(null)} onSaved={() => { setVoiceModal(null); void refresh(); }} notify={notify} />}
  </div>;
}

type Notify = (message: string, error?: boolean) => void;
type WorkspaceProps = { voices: Voice[]; providers: Provider[]; experiments: Experiment[]; prompts: Prompt[]; loading: boolean; onUpload: () => void; onModels: () => void; notify: Notify; onRefresh: () => Promise<void>; onEvaluate: (id: string) => void };

function Workspace({ voices, providers, experiments, prompts, loading, onUpload, onModels, notify, onRefresh, onEvaluate }: WorkspaceProps) {
  const [draft] = useState(() => { try { return JSON.parse((isDesktop ? localStorage : sessionStorage).getItem('voiceshow-workspace-draft') || '{}') as Partial<{ sampleId: string; selected: string[]; text: string; name: string; speed: number; seed: number; repeats: number; language: string }>; } catch { return {}; } });
  const [sampleId, setSampleId] = useState(draft.sampleId || '');
  const [selected, setSelected] = useState<string[]>(draft.selected || ['qwen3-0.6b']);
  const [text, setText] = useState(draft.text ?? '你好，欢迎来到 VoiceShow 声音实验室。让每一个声音，都保留自己的温度。');
  const [name, setName] = useState(draft.name || '');
  const [speed, setSpeed] = useState(draft.speed ?? 1);
  const [seed, setSeed] = useState(draft.seed ?? 42);
  const [repeats, setRepeats] = useState(draft.repeats ?? 1);
  const [language, setLanguage] = useState(draft.language || 'Chinese');
  useEffect(() => { try { (isDesktop ? localStorage : sessionStorage).setItem('voiceshow-workspace-draft', JSON.stringify({ sampleId, selected, text, name, speed, seed, repeats, language })); } catch { /* Keep the form available even when browser storage is full. */ } }, [sampleId, selected, text, name, speed, seed, repeats, language]);
  const [launching, setLaunching] = useState(false);
  const [promptOpen, setPromptOpen] = useState(false);
  const [historyOpen, setHistoryOpen] = useState<string | null>(null);
  const [editingTranscript, setEditingTranscript] = useState(false);
  const [transcript, setTranscript] = useState('');
  const resultRef = useRef<HTMLDivElement>(null);
  useEffect(() => { if (loading) return; if (!voices.some(v => v.id === sampleId)) setSampleId(voices[0]?.id || ''); }, [voices, sampleId, loading]);
  const enabledProviderIds = providers.filter(p => p.enabled).map(p => p.id).join(',');
  useEffect(() => { if (!providers.length) return; setSelected(old => old.filter(id => providers.some(p => p.id === id && p.enabled))); }, [enabledProviderIds]);
  const voice = voices.find(v => v.id === sampleId);
  useEffect(() => { setTranscript(voice?.reference_text || ''); setEditingTranscript(false); }, [voice?.id, voice?.reference_text]);
  const texts = text.split('\n').map(t => t.trim()).filter(Boolean);
  const totalRuns = texts.length * selected.length * repeats;
  const allRuns = experiments.flatMap(e => e.runs);
  async function launch(event: FormEvent) {
    event.preventDefault();
    if (!voice) { onUpload(); return; }
    if (!voice.reference_text.trim()) { setEditingTranscript(true); notify('请先补充参考音频的准确转录文本。', true); return; }
    if (!selected.length || !texts.length) { notify('请选择至少一个模型，并输入测试文本。', true); return; }
    if (texts.length > 10 || texts.some(t => t.length > 500) || texts.join('').length > 3000) { notify('最多10条测试文本，每条最多500字、合计最多3000字。', true); return; }
    if (!Number.isInteger(seed) || seed < 0 || seed > 2147483644) { notify('随机种子应是0至2147483644之间的整数。', true); return; }
    setLaunching(true);
    try {
      const experiment = await post<Experiment>('/experiments', { name: name.trim() || `声音对比实验 ${String(experiments.length + 1).padStart(2, '0')}`, sample_id: sampleId, provider_ids: selected, texts, language, speed, seed, repeats });
      await onRefresh(); setHistoryOpen(experiment.id); setName(''); notify(`实验已加入队列，共 ${experiment.runs.length} 条音频。`); window.setTimeout(() => resultRef.current?.scrollIntoView({ behavior: 'smooth', block: 'start' }), 100);
    } catch (error) { notify((error as Error).message, true); }
    finally { setLaunching(false); }
  }
  async function saveTranscript() {
    if (!voice) return;
    try { await patch(`/samples/${voice.id}`, { reference_text: transcript }); await onRefresh(); setEditingTranscript(false); notify('参考文本已更新'); } catch (error) { notify((error as Error).message, true); }
  }
  const stats = [{ label: '声音素材', value: String(voices.length).padStart(2, '0'), unit: '个声音', icon: AudioLines }, { label: isDesktop ? '可使用模型' : '已连接模型', value: String(providers.filter(p => p.connected).length).padStart(2, '0'), unit: `/ ${providers.length} 个模型`, icon: Cpu }, { label: '实验记录', value: String(experiments.length).padStart(2, '0'), unit: '组实验', icon: FlaskConical }, { label: '已完成听评', value: String(allRuns.filter(rated).length).padStart(2, '0'), unit: '条音频', icon: Headphones }];
  return <>
    <div className="page-heading"><div><div className="eyebrow"><span /> VOICE CLONING WORKSPACE</div><h1>让声音，值得被听见<span className="title-period">.</span></h1><p>从一段参考声音开始，探索、比较，找到更出色的声音克隆。</p></div><span className="device-badge"><Cpu size={16} /><span>为 Apple Silicon 准备</span></span></div>
    <div className="stats-grid">{stats.map((s, i) => <div className="stat" key={s.label}><div className="stat-top"><span>{s.label}</span><s.icon size={16} /></div><div className="stat-value">{loading ? '—' : s.value}<span>{s.unit}</span></div><span className="stat-index">0{i + 1}</span></div>)}</div>
    <form onSubmit={launch} className="workspace-grid">
      <div className="form-column">
        <section className="panel voice-panel"><SectionTitle number="01" title="参考声音" caption="REFERENCE VOICE" extra={<button type="button" className="text-button" onClick={onUpload}><Plus size={14} />添加声音</button>} />
          {voice ? <div className="reference-content"><div className="selected-voice"><div className="sample-symbol"><AudioWaveform size={25} /></div><div className="selected-voice-main"><label className="sr-only" htmlFor="reference-voice">参考声音</label><div className="select-wrap"><select id="reference-voice" value={sampleId} onChange={e => setSampleId(e.target.value)}>{voices.map(v => <option value={v.id} key={v.id}>{v.name}</option>)}</select><ChevronDown size={14} /></div><span>{fmtDuration(voice.duration_seconds)} <i>·</i> {(voice.sample_rate / 1000).toFixed(0)} kHz <i>·</i> 参考音频</span></div><span className="tiny-tag">REFERENCE</span></div><AudioPlayer src={voice.audio_url} label={`参考声音：${voice.name}`} /><div className="transcript"><div className="field-label">参考文本<span>与音频内容保持一致</span><button className="icon-button" type="button" aria-label="编辑参考文本" onClick={() => setEditingTranscript(!editingTranscript)}><Pencil size={13} /></button></div>{editingTranscript ? <><textarea value={transcript} onChange={e => setTranscript(e.target.value)} rows={3} aria-label="参考音频转录文本" /><button type="button" className="small-button" onClick={() => void saveTranscript()}>保存参考文本</button></> : <p className={!voice.reference_text ? 'muted' : ''}>{voice.reference_text || '尚未填写。请补充音频中准确的说话内容。'}</p>}</div></div> : <button type="button" className="reference-dropzone" onClick={onUpload}><span className="upload-orbit"><Upload size={22} /></span><strong>放入第一段参考声音</strong><span>上传音频，或直接录制你的声音</span><small>建议 5–10 秒 · 人声清晰 · 无背景音乐</small></button>}
        </section>
        <section className="panel text-panel"><SectionTitle number="02" title="测试文本" caption="WHAT SHOULD IT SAY?" extra={<button className="text-button" type="button" onClick={() => setPromptOpen(!promptOpen)}><Layers3 size={14} />测试句库<ChevronDown size={12} /></button>} />
          {promptOpen && <div className="prompt-library">{prompts.length === 0 ? <p className="muted">句库正在加载，或直接输入下方文本。</p> : prompts.map(prompt => <button type="button" key={prompt.id} onClick={() => { setText(t => `${t.trim()}${t.trim() ? '\n' : ''}${prompt.text}`); setPromptOpen(false); }}><span>{prompt.title}</span><small>{prompt.category}</small><Plus size={13} /></button>)}</div>}
          <div className="text-editor"><textarea value={text} onChange={e => setText(e.target.value)} placeholder="每行一条测试，最多10条、每条500字、合计3000字。" aria-label="测试文本，一行一条" rows={4} maxLength={3000} /><div className="editor-toolbar"><span><CircleHelp size={12} /> 每行一条 · 最多10条 · 每条500字</span><span>{texts.length} 条文本 <i>·</i> {text.length} 字</span></div></div>
          <div className="prompt-shortcuts"><span>试一试</span>{prompts.slice(0, 3).map(p => <button type="button" key={p.id} onClick={() => setText(p.text)}>{p.title}<ArrowRight size={11} /></button>)}</div>
        </section>
        <section className="panel model-select-panel"><SectionTitle number="03" title="参与对比的模型" caption="SELECT MODELS" extra={<button type="button" className="text-button" onClick={onModels}>{isDesktop ? '管理模型' : '管理连接'}<ArrowRight size={13} /></button>} />
          <div className="model-options">{providers.map((p, i) => <label key={p.id} className={`model-option ${selected.includes(p.id) ? 'selected' : ''} ${!p.enabled ? 'disabled' : ''}`}><input type="checkbox" checked={selected.includes(p.id)} disabled={!p.enabled} onChange={e => setSelected(v => e.target.checked ? [...v, p.id] : v.filter(id => id !== p.id))} /><span className={`model-monogram model-${i}`}>{p.id.startsWith('qwen') ? 'Q₃' : 'F₅'}</span><span className="model-option-text"><strong>{p.name}</strong><span>{p.id === 'qwen3-0.6b' ? '轻量基线 · MLX' : p.id === 'qwen3-1.7b' ? '完整模型 · MLX' : '扩散式模型 · MPS'}</span></span><span className={`check-box ${selected.includes(p.id) ? 'checked' : ''}`}>{selected.includes(p.id) && <Check size={12} />}</span><span className={`connection-caption ${p.connected ? 'online' : ''}`}><i />{!p.enabled ? '已停用' : p.connected ? '已连接' : '待连接'}</span></label>)}</div>
          <div className="model-footnote"><Info size={13} />{isDesktop ? '所选模型由应用按需加载，首次使用可到「本机模型」检查。' : '模型需要单独启动本机服务。首次使用请前往「模型连接」。'}</div>
        </section>
      </div>
      <aside className="experiment-column"><section className="panel parameters-panel"><div className="side-panel-heading"><div><SlidersHorizontal size={16} /><h2>实验设置</h2></div><span>CONFIGURATION</span></div><div className="parameters-body"><label className="input-label">实验名称<span>选填</span><input value={name} onChange={e => setName(e.target.value)} placeholder={`声音对比实验 ${String(experiments.length + 1).padStart(2, '0')}`} maxLength={100} /></label><label className="input-label">目标语言<select value={language} onChange={e => setLanguage(e.target.value)}><option value="Chinese">中文 · Chinese</option><option value="English">英语 · English</option><option value="Auto">自动识别 · Auto</option></select></label><div className="parameter-divider" /><label className="input-label range-label">输出语速<output>{speed.toFixed(2)}<span> ×</span></output><input type="range" min="0.5" max="2" step="0.05" value={speed} onChange={e => setSpeed(Number(e.target.value))} /><span className="range-ends"><span>0.5×</span><span>1.0×</span><span>2.0×</span></span></label><p className="parameter-tip">变速后处理，不代表模型原生语速控制。</p><div className="parameter-row"><label className="input-label">随机种子<input type="number" min="0" max="2147483644" value={seed} onChange={e => setSeed(Number(e.target.value))} required /></label><label className="input-label">重复次数<select value={repeats} onChange={e => setRepeats(Number(e.target.value))}>{[1, 2, 3].map(v => <option value={v} key={v}>{v} 次</option>)}</select></label></div><p className="parameter-tip">重复实验逐次递增种子，便于观察稳定性。</p></div><div className="experiment-summary"><div><span>本次实验</span><strong>{selected.length} <small>模型</small><X size={10} />{texts.length} <small>文本</small><X size={10} />{repeats} <small>次</small></strong></div><div className="take-total"><span>预计生成</span><strong>{totalRuns}<small> 条音频</small></strong></div><button type="submit" className="primary-button launch-button" disabled={launching || loading || !selected.length || !texts.length || totalRuns > 60}>{launching ? <LoaderCircle size={17} className="spin" /> : <Play size={16} fill="currentColor" />}{launching ? '正在创建实验…' : !voice ? '添加声音，开始实验' : '开始克隆实验'}<ArrowRight size={16} /></button>{totalRuns > 60 && <p className="error-text">请减少组合，一次最多 60 条音频。</p>}<p className="queue-tip"><Activity size={12} />模型串行生成，减少本机内存压力</p></div></section><div className="listening-note"><div className="note-icon"><Headphones size={21} /></div><div className="tiny-eyebrow">LISTEN FIRST, DECIDE LATER.</div><h3>优秀的克隆，<br />不止是「听起来像」。</h3><p>保持相同文本与参考音频，<br />从相似度、自然度和清晰度<br />三个维度，听见模型的差异。</p><button type="button" className="text-button" onClick={() => experiments.length ? onEvaluate(experiments[0].id) : notify('先生成一组音频，就能开始盲听评测。')}>了解盲听评测<ArrowRight size={13} /></button></div></aside>
    </form>
    <section className="experiment-history" ref={resultRef}><div className="history-title"><div><h2>实验记录 <span>{experiments.length}</span></h2><p>每一次探索，都有迹可循。</p></div><button className="outline-button small" onClick={() => void onRefresh()}><RefreshCw size={13} />刷新记录</button></div>{experiments.length === 0 ? <div className="panel history-empty"><div className="history-empty-symbol"><FlaskConical size={22} /></div><div><h3>第一场声音实验，等你开始</h3><p>完成上方设置后，生成的音频与参数会自动保存在这里。</p></div><span className="empty-lines" aria-hidden="true"><i /><i /><i /><i /><i /><i /><i /></span></div> : <div className="history-list">{experiments.map(e => <ExperimentCard key={e.id} experiment={e} open={historyOpen === e.id} onToggle={() => setHistoryOpen(historyOpen === e.id ? null : e.id)} onRefresh={onRefresh} onEvaluate={onEvaluate} notify={notify} />)}</div>}</section>
  </>;
}

function ExperimentCard({ experiment: e, open, onToggle, onRefresh, onEvaluate, notify }: { experiment: Experiment; open: boolean; onToggle: () => void; onRefresh: () => Promise<void>; onEvaluate: (id: string) => void; notify: Notify }) {
  const [busy, setBusy] = useState(false);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const done = e.runs.filter(completed).length;
  const terminal = e.runs.filter(r => !active(r.status)).length;
  async function action(kind: 'cancel' | 'delete') { setBusy(true); try { if (kind === 'cancel') await post(`/experiments/${e.id}/cancel`); else await api(`/experiments/${e.id}`, { method: 'DELETE' }); await onRefresh(); notify(kind === 'cancel' ? '已停止后续任务，当前模型计算可能仍需片刻结束' : '实验记录已删除'); } catch (error) { notify((error as Error).message, true); } finally { setBusy(false); setConfirmDelete(false); } }
  return <article className={`panel experiment-card ${open ? 'expanded' : ''}`}><button className="experiment-row" onClick={onToggle} aria-expanded={open}><span className="experiment-icon"><FlaskConical size={18} /></span><div className="experiment-identity"><strong>{e.name}</strong><span>{e.sample_name}<i>·</i>{new Set(e.runs.map(r => r.provider_id)).size} 个模型<i>·</i>{fmtDate(e.created_at)}</span></div><div className="experiment-count"><strong>{done}<span> / {e.runs.length}</span></strong><small>生成完成</small></div><Status status={e.status} /><ChevronDown size={16} className={open ? 'rotate' : ''} /></button>{active(e.status) && <div className="experiment-progress"><i style={{ width: `${terminal / Math.max(e.runs.length, 1) * 100}%` }} /></div>}{open && <div className="experiment-details"><div className="experiment-detail-toolbar"><div className="experiment-params"><span>SEED {e.seed}</span><span>{e.speed.toFixed(2)}×</span><span>{e.language}</span></div><div>{done > 0 && <><ExportButton id={e.id} notify={notify}>CSV</ExportButton><button className="small-button" onClick={() => onEvaluate(e.id)}><Headphones size={13} />盲听评测</button></>}{active(e.status) ? <button className="small-button danger" disabled={busy} onClick={() => void action('cancel')}><Square size={11} />取消生成</button> : confirmDelete ? <><span className="delete-question">删除记录及音频？</span><button className="small-button danger" disabled={busy} onClick={() => void action('delete')}>确认删除</button><button className="small-button" onClick={() => setConfirmDelete(false)}>保留</button></> : <button className="icon-button" title="删除实验" aria-label="删除实验" onClick={() => setConfirmDelete(true)}><Trash2 size={14} /></button>}</div></div><div className="run-list">{e.runs.map(run => <div className="run-row" key={run.id}><div className="run-heading"><strong>{run.provider_name}</strong><span>文本 {run.text_index + 1} / 第 {run.repeat_index + 1} 次</span><Status status={run.status} /></div><p className="run-text">{run.text}</p>{run.audio_url && <AudioPlayer src={run.audio_url} label={`${run.provider_name} 生成结果`} compact />}{run.error && <div className="run-error"><Info size={13} />{run.error}</div>}{run.status === 'completed' && <div className="run-metrics"><span>音频 {fmtDuration(run.duration_seconds)}</span><span>总耗时 {fmtDuration(run.elapsed_seconds)}</span><span title="总耗时 / 输出音频时长；包含连接、加载、传输与后处理">RTF {run.rtf == null ? '—' : run.rtf.toFixed(2)}</span></div>}</div>)}</div></div>}</article>;
}

function VoiceLibrary({ voices, loading, onUpload, onEdit, onRefresh, notify }: { voices: Voice[]; loading: boolean; onUpload: () => void; onEdit: (voice: Voice) => void; onRefresh: () => Promise<void>; notify: Notify }) {
  const [deleting, setDeleting] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  async function remove(id: string) { setBusy(true); try { await api(`/samples/${id}`, { method: 'DELETE' }); await onRefresh(); setDeleting(null); notify('声音素材已删除'); } catch (error) { notify((error as Error).message, true); } finally { setBusy(false); } }
  return <><div className="page-heading"><div><div className="eyebrow"><span /> YOUR VOICE COLLECTION</div><h1>从一段好声音开始<span className="title-period">.</span></h1><p>管理参考音频与准确转录，让每一次对比都有一致的起点。</p></div><button className="primary-button" onClick={onUpload}><Plus size={16} />添加声音</button></div><div className="library-banner"><div className="library-banner-icon"><Mic size={25} /></div><div><strong>参考音频越干净，实验越有价值。</strong><p>建议使用 5–10 秒的单人干声，保持自然语气，避免混响、音乐和长时间静音。</p></div><span className="tiny-tag">QUALITY IN, QUALITY OUT.</span></div><div className="section-topline"><h2>声音素材 <span>{voices.length}</span></h2><span>请使用你本人或已获授权的声音</span></div>{loading ? <Empty icon={<LoaderCircle className="spin" />} title="正在读取声音素材" body="连接本机实验室…" /> : voices.length === 0 ? <div className="panel"><Empty icon={<AudioWaveform size={29} />} title="还没有参考声音" body="上传一段现有音频，或用麦克风录制第一段声音。" action={<button className="primary-button" onClick={onUpload}><Upload size={15} />添加声音素材</button>} /></div> : <div className="voice-grid">{voices.map((v, i) => <article className="panel voice-card" key={v.id}><div className="voice-card-head"><span className={`voice-color color-${i % 3}`}><AudioWaveform size={23} /></span><span className="tiny-tag">VOICE {String(i + 1).padStart(2, '0')}</span><button className="icon-button" aria-label={`编辑 ${v.name}`} onClick={() => onEdit(v)}><Pencil size={14} /></button></div><h3>{v.name}</h3><div className="voice-file-info"><span>{fmtDuration(v.duration_seconds)}</span><i />{(v.sample_rate / 1000).toFixed(0)} kHz<i />{fmtDate(v.created_at)}</div><AudioPlayer src={v.audio_url} label={v.name} compact /><div className="voice-transcript"><span>参考文本</span><p>{v.reference_text || '尚未填写转录文本，请在实验前补充。'}</p></div><div className="voice-card-footer"><span title={v.filename}><FileAudio size={12} />{v.filename}</span>{deleting === v.id ? <div className="inline-confirm"><button className="text-button danger" disabled={busy} onClick={() => void remove(v.id)}>确认删除</button><button className="text-button" onClick={() => setDeleting(null)}>保留</button></div> : <button className="icon-button" aria-label={`删除 ${v.name}`} onClick={() => setDeleting(v.id)}><Trash2 size={14} /></button>}</div></article>)}<button className="voice-add-card" onClick={onUpload}><span><Plus size={25} /></span><strong>添加新的参考声音</strong><small>音频上传 / 麦克风录制</small></button></div>}</>;
}

function VoiceDialog({ voice, onClose, onSaved, notify }: { voice: Voice | null; onClose: () => void; onSaved: () => void; notify: Notify }) {
  const [file, setFile] = useState<File | null>(null);
  const [name, setName] = useState(voice?.name || '');
  const [referenceText, setReferenceText] = useState(voice?.reference_text || '');
  const [recording, setRecording] = useState(false);
  const [recordSeconds, setRecordSeconds] = useState(0);
  const [saving, setSaving] = useState(false);
  const [dragOver, setDragOver] = useState(false);
  const [preview, setPreview] = useState<string | null>(null);
  const recorder = useRef<MediaRecorder | null>(null);
  const stream = useRef<MediaStream | null>(null);
  const fileInput = useRef<HTMLInputElement>(null);
  const dialogRef = useRef<HTMLDivElement>(null);
  const closeRef = useRef(onClose); const savingRef = useRef(saving);
  closeRef.current = onClose; savingRef.current = saving;
  useEffect(() => { const listener = (e: KeyboardEvent) => { if (e.key === 'Escape' && !savingRef.current) closeRef.current(); if (e.key === 'Tab' && dialogRef.current) { const elements = dialogRef.current.querySelectorAll<HTMLElement>('button:not(:disabled), input:not(:disabled), textarea:not(:disabled), audio'); const first = elements[0], last = elements[elements.length - 1]; if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last?.focus(); } else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first?.focus(); } } }; document.addEventListener('keydown', listener); const prior = document.activeElement as HTMLElement; dialogRef.current?.querySelector<HTMLInputElement>('input')?.focus(); const oldOverflow = document.body.style.overflow; document.body.style.overflow = 'hidden'; return () => { document.body.style.overflow = oldOverflow; document.removeEventListener('keydown', listener); prior?.focus(); }; }, []);
  useEffect(() => { if (!file) { setPreview(null); return; } const url = URL.createObjectURL(file); setPreview(url); return () => URL.revokeObjectURL(url); }, [file]);
  useEffect(() => { if (!recording) return; const timer = setInterval(() => setRecordSeconds(s => s + 1), 1000); return () => clearInterval(timer); }, [recording]);
  useEffect(() => () => { if (recorder.current?.state === 'recording') recorder.current.stop(); stream.current?.getTracks().forEach(t => t.stop()); }, []);
  const chooseFile = (next?: File) => { if (!next) return; setFile(next); if (!name) setName(next.name.replace(/\.[^.]+$/, '')); };
  async function startRecording() {
    try {
      if (!navigator.mediaDevices?.getUserMedia || !window.MediaRecorder) throw new Error(isDesktop ? '当前系统窗体尚不支持录音，请使用音频上传。' : '当前浏览器不支持录音，请使用音频上传。');
      stream.current = await navigator.mediaDevices.getUserMedia({ audio: true });
      const type = ['audio/webm;codecs=opus', 'audio/mp4', 'audio/webm'].find(t => MediaRecorder.isTypeSupported(t));
      recorder.current = new MediaRecorder(stream.current, type ? { mimeType: type } : undefined);
      const chunks: BlobPart[] = [];
      recorder.current.ondataavailable = e => { if (e.data.size) chunks.push(e.data); };
      recorder.current.onstop = () => { const mime = recorder.current?.mimeType || 'audio/webm'; const suffix = mime.includes('mp4') ? 'm4a' : mime.includes('ogg') ? 'ogg' : 'webm'; const blob = new Blob(chunks, { type: mime }); chooseFile(new File([blob], `录音-${Date.now()}.${suffix}`, { type: mime })); stream.current?.getTracks().forEach(t => t.stop()); setRecording(false); };
      setRecordSeconds(0); recorder.current.start(); setRecording(true);
    } catch (error) { stream.current?.getTracks().forEach(t => t.stop()); const message = error instanceof DOMException && (error.name === 'NotAllowedError' || error.name === 'PermissionDeniedError') ? (isDesktop ? '麦克风访问未获允许，请在系统设置 → 隐私与安全性 → 麦克风中允许 VoiceShow。' : '麦克风访问未获允许，请检查浏览器权限。') : (error as Error).message || '无法访问麦克风，请尝试上传音频。'; notify(message, true); }
  }
  async function save(event: FormEvent) {
    event.preventDefault(); if (!voice && !file) { notify('请选择音频文件，或先录制一段声音。', true); return; }
    setSaving(true);
    try { if (voice) await patch(`/samples/${voice.id}`, { name, reference_text: referenceText }); else { const form = new FormData(); form.append('file', file!); form.append('name', name); form.append('reference_text', referenceText); await api('/samples', { method: 'POST', body: form }); } notify(voice ? '声音资料已更新' : '参考声音已添加'); onSaved(); } catch (error) { notify((error as Error).message, true); } finally { setSaving(false); }
  }
  return <div className="modal-backdrop" onMouseDown={e => { if (e.target === e.currentTarget && !saving) onClose(); }}><div className="modal voice-modal" ref={dialogRef} role="dialog" aria-modal="true" aria-labelledby="voice-dialog-title"><div className="modal-header"><div><span className="eyebrow">VOICE LIBRARY</span><h2 id="voice-dialog-title">{voice ? '编辑参考声音' : '添加参考声音'}</h2></div><button className="icon-button" aria-label="关闭" onClick={onClose} disabled={saving}><X size={19} /></button></div><form onSubmit={save}><div className="modal-body">{!voice && <><input ref={fileInput} type="file" accept="audio/*,.wav,.mp3,.m4a,.flac,.ogg,.webm" className="sr-only" onChange={e => chooseFile(e.target.files?.[0])} aria-label="选择参考音频文件" /><button type="button" className={`dialog-dropzone ${dragOver ? 'drag-over' : ''} ${file ? 'has-file' : ''}`} disabled={recording || saving} onClick={() => fileInput.current?.click()} onDragOver={e => { e.preventDefault(); setDragOver(true); }} onDragLeave={() => setDragOver(false)} onDrop={e => { e.preventDefault(); setDragOver(false); chooseFile(e.dataTransfer.files[0]); }}>{file ? <FileAudio size={25} /> : <Upload size={25} />}<strong>{file ? file.name : '点击上传，或将音频拖到这里'}</strong><span>{file ? `${(file.size / 1024 / 1024).toFixed(2)} MB · 点击更换文件` : 'WAV / MP3 / M4A / FLAC / WEBM'}</span></button><div className="record-option"><span>也可以直接录制</span><button type="button" className={`outline-button ${recording ? 'recording-button' : ''}`} disabled={saving} onClick={() => recording ? recorder.current?.stop() : void startRecording()}>{recording ? <Square size={12} fill="currentColor" /> : <Mic size={14} />}{recording ? `停止录音 · ${recordSeconds}s` : '使用麦克风'}</button></div>{preview && <AudioPlayer src={preview} label="待上传音频预览" />}</>}{voice && <AudioPlayer src={voice.audio_url} label={voice.name} />}<label className="input-label">声音名称<input required maxLength={80} value={name} onChange={e => setName(e.target.value)} placeholder="例如：我的声音 · 自然语气" /></label><label className="input-label">参考音频转录<span>请逐字填写音频中说的话</span><textarea rows={4} required value={referenceText} onChange={e => setReferenceText(e.target.value)} placeholder="准确的参考文本能帮助模型还原声音。" maxLength={2000} /></label><div className="form-notice"><Info size={14} />建议 5–10 秒的清晰人声。仅使用本人或已获授权的声音。</div></div><div className="modal-footer"><button type="button" className="outline-button" onClick={onClose} disabled={saving}>取消</button><button type="submit" className="primary-button" disabled={saving || recording}>{saving ? <LoaderCircle size={15} className="spin" /> : <Check size={15} />}{saving ? '正在处理音频…' : voice ? '保存修改' : '保存声音'}</button></div></form></div></div>;
}

function Models({ providers, onRefresh, notify }: { providers: Provider[]; onRefresh: () => Promise<void>; notify: Notify }) {
  if (isDesktop) return <DesktopModels providers={providers} onRefresh={onRefresh} notify={notify} />;
  return <><div className="page-heading"><div><div className="eyebrow"><span /> OPEN MODELS, LOCAL INFERENCE</div><h1>连接模型，开始探索<span className="title-period">.</span></h1><p>模型在本机独立运行，实验台负责把它们放到同一个起跑线上。</p></div><span className="device-badge"><Cpu size={16} />Apple Silicon / Local</span></div><div className="setup-guide"><div className="setup-guide-icon"><Plug size={21} /></div><div><strong>首次使用？先准备模型环境，再启动一个服务。</strong><p>Qwen 使用 MLX，F5 使用 PyTorch MPS。首次生成会下载并加载模型权重，建议先运行轻量版进行基线实验。</p><div className="setup-commands"><span>Qwen 环境 <code>npm run model:setup</code></span><span>F5 环境 <code>npm run model:setup:f5</code></span></div></div></div><div className="models-grid">{providers.map((provider, i) => <ModelConnection key={provider.id} provider={provider} index={i} onRefresh={onRefresh} notify={notify} />)}</div><div className="panel method-note"><div className="method-note-icon"><CircleHelp size={22} /></div><div><h3>怎样比较，才算公平？</h3><p>使用同一段参考声音、同一组测试文本与输出语速。先盲听评分，再看模型名；把音色相似度、自然度、清晰度分别记录。RTF 为总耗时除以输出时长，包含首次加载、传输与后处理，不能直接视为模型原生推理速度。</p><p>随机种子在同一模型内用于复现；不同模型的种子数值相同，并不意味着相同的采样过程。选择模型前请核查其许可证与使用范围。</p></div></div></>;
}

function DesktopModels({ providers, onRefresh, notify }: { providers: Provider[]; onRefresh: () => Promise<void>; notify: Notify }) {
  return <><div className="page-heading"><div><div className="eyebrow"><span /> LOCAL MODEL LIBRARY</div><h1>本机模型，随时开声<span className="title-period">.</span></h1><p>选择模型后即可开始实验，应用会自动加载所需的推理引擎。</p></div><span className="device-badge"><Cpu size={16} />Apple Silicon · 桌面版</span></div><div className="setup-guide"><div className="setup-guide-icon"><Cpu size={22} /></div><div><strong>打开应用，直接开始你的声音实验。</strong><p>生成时按需加载模型，退出应用时自动关闭推理进程。首次使用尚未缓存的模型时会下载权重；暂时不用的模型可以释放内存。</p></div></div><div className="models-grid">{providers.map((provider, index) => <DesktopModelCard key={provider.id} provider={provider} index={index} onRefresh={onRefresh} notify={notify} />)}</div><div className="panel method-note"><div className="method-note-icon"><CircleHelp size={22} /></div><div><h3>怎样比较，才算公平？</h3><p>使用同一段参考声音、同一组测试文本与输出语速。先盲听评分，再揭晓模型名；把音色相似度、自然度、清晰度分别记录。第一次生成包含模型加载时间，建议预热一次再比较速度。</p><p>Qwen 使用 Apple MLX，F5 使用 PyTorch MPS。F5 是可选扩展，需要具备相应运行环境；缺失时会显示准备结果。</p></div></div></>;
}

function DesktopModelCard({ provider: p, index, onRefresh, notify }: { provider: Provider; index: number; onRefresh: () => Promise<void>; notify: Notify }) {
  const [enabled, setEnabled] = useState(p.enabled);
  const [busy, setBusy] = useState<'save' | 'prepare' | 'unload' | null>(null);
  const [result, setResult] = useState<{ ok: boolean; message: string } | null>(null);
  useEffect(() => setEnabled(p.enabled), [p.enabled]);
  const stateLabel = p.runtime_status === 'busy' ? '正在生成' : p.runtime_status === 'loaded' ? '已加载' : p.runtime_status === 'missing' ? '尚未安装' : p.connected ? '可使用' : '待准备';
  async function action(kind: 'save' | 'prepare' | 'unload') {
    setBusy(kind); setResult(null);
    try {
      if (kind === 'save') {
        await api(`/providers/${p.id}`, { method: 'PUT', body: JSON.stringify({ enabled }) });
        notify('模型选择已保存');
      } else if (kind === 'prepare') {
        const checked = await post<{ ok: boolean; message: string }>(`/providers/${p.id}/test`);
        setResult(checked); notify(checked.message, !checked.ok);
      } else {
        await post(`/providers/${p.id}/unload`);
        notify('这组模型占用的内存已释放，需要时会自动重新加载。');
      }
      await onRefresh();
    } catch (error) { const message = (error as Error).message; setResult({ ok: false, message }); notify(message, true); }
    finally { setBusy(null); }
  }
  async function openDocs() { try { await desktopInvoke('open_model_docs', { providerId: p.id }); } catch (error) { notify((error as Error).message, true); } }
  return <article className="panel connection-card desktop-model-card"><div className="connection-card-header"><span className={`model-monogram model-${index}`}>{p.id.startsWith('qwen') ? 'Q₃' : 'F₅'}</span><div><span className="tiny-eyebrow">{p.id.startsWith('qwen') ? 'QWEN · APPLE MLX' : 'F5 · APPLE MPS'}</span><h2>{p.name}</h2></div><span className={`connection-status ${p.connected ? 'online' : ''}`}><i />{stateLabel}</span></div><p className="connection-description">{p.description}</p><div className="model-repo"><Layers3 size={13} /><code>{p.model_id}</code></div><div className="connection-settings"><div className="desktop-runtime-note"><Cpu size={16} /><div><strong>{p.runtime_status === 'loaded' ? '模型已在内存中' : '应用自动管理'}</strong><p>{p.runtime_message || (p.connected ? '可以直接加入实验，首次生成时按需加载。' : '点击准备模型，检查本机运行环境。')}</p></div></div><label className="toggle-label"><span>允许参与实验</span><input type="checkbox" checked={enabled} onChange={e => setEnabled(e.target.checked)} disabled={!!busy} /><span className="toggle"><i /></span></label><div className="connection-actions"><button className="outline-button" disabled={!!busy || enabled === p.enabled} onClick={() => void action('save')}>保存设置</button><button className="secondary-button" disabled={!!busy} onClick={() => void action('prepare')}>{busy === 'prepare' ? <LoaderCircle size={14} className="spin" /> : <CheckCircle2 size={14} />}{busy === 'prepare' ? '正在准备…' : '准备模型'}</button></div><button className="desktop-unload-button" disabled={!!busy || !p.connected || p.runtime_status === 'busy'} onClick={() => void action('unload')}>{busy === 'unload' ? <LoaderCircle size={14} className="spin" /> : <Square size={12} />}释放模型内存</button>{result && <div className={`test-result ${result.ok ? 'ok' : ''}`}>{result.ok ? <CheckCircle2 size={14} /> : <Info size={14} />}<span>{result.message}</span></div>}</div><button className="model-doc-link desktop-doc-button" onClick={() => void openDocs()}>查看模型说明<ArrowRight size={12} /></button></article>;
}

function ModelConnection({ provider: p, index, onRefresh, notify }: { provider: Provider; index: number; onRefresh: () => Promise<void>; notify: Notify }) {
  const [url, setUrl] = useState(p.base_url);
  const [enabled, setEnabled] = useState(p.enabled);
  const [busy, setBusy] = useState(false);
  const [testResult, setTestResult] = useState<{ ok: boolean; message: string } | null>(null);
  const [copied, setCopied] = useState(false);
  useEffect(() => { setUrl(p.base_url); setEnabled(p.enabled); }, [p.base_url, p.enabled]);
  const dirty = url !== p.base_url || enabled !== p.enabled;
  async function save(test: boolean) {
    setBusy(true); setTestResult(null);
    try { await api(`/providers/${p.id}`, { method: 'PUT', body: JSON.stringify({ base_url: url.trim().replace(/\/+$/, ''), enabled }) }); if (test) { const result = await post<{ ok: boolean; message: string }>(`/providers/${p.id}/test`); setTestResult(result); notify(result.message, !result.ok); } else notify('模型连接已保存'); await onRefresh(); } catch (error) { const message = (error as Error).message; setTestResult({ ok: false, message }); notify(message, true); } finally { setBusy(false); }
  }
  async function copyCommand() { try { await navigator.clipboard.writeText(modelCommand(p.id)); setCopied(true); setTimeout(() => setCopied(false), 2000); } catch { notify('无法复制，请手动选择命令。', true); } }
  return <article className="panel connection-card"><div className="connection-card-header"><span className={`model-monogram model-${index}`}>{p.id.startsWith('qwen') ? 'Q₃' : 'F₅'}</span><div><span className="tiny-eyebrow">{p.id.startsWith('qwen') ? 'QWEN · MLX' : 'F5 · PYTORCH MPS'}</span><h2>{p.name}</h2></div><span className={`connection-status ${p.connected ? 'online' : ''}`}><i />{p.connected ? (isDesktop ? '可使用' : '已连接') : (isDesktop ? '待准备' : '待连接')}</span></div><p className="connection-description">{p.description}</p><div className="model-repo"><Layers3 size={13} /><code>{p.model_id}</code></div><div className="connection-settings"><label className="input-label">服务地址<input type="url" value={url} onChange={e => setUrl(e.target.value)} placeholder="http://127.0.0.1:8010" aria-label={`${p.name} 服务地址`} /></label><label className="toggle-label"><span>允许参与实验</span><input type="checkbox" checked={enabled} onChange={e => setEnabled(e.target.checked)} /><span className="toggle"><i /></span></label><div className="connection-actions"><button className="outline-button" disabled={busy || !dirty} onClick={() => void save(false)}>保存设置</button><button className="secondary-button" disabled={busy} onClick={() => void save(true)}>{busy ? <LoaderCircle size={14} className="spin" /> : <Activity size={14} />}测试连接</button></div>{testResult && <div className={`test-result ${testResult.ok ? 'ok' : ''}`}>{testResult.ok ? <CheckCircle2 size={14} /> : <Info size={14} />}<span>{testResult.message}</span></div>}</div><div className="model-start"><span>本机启动命令</span><button onClick={() => void copyCommand()} title="复制启动命令"><code>{modelCommand(p.id)}</code>{copied ? <CheckCheck size={14} /> : <span className="copy-symbol">复制</span>}</button></div><a href={p.docs_url} target="_blank" rel="noreferrer" className="model-doc-link">查看模型官方说明<ArrowRight size={12} /></a></article>;
}

function shuffled<T>(items: T[]): T[] { const result = [...items]; for (let i = result.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [result[i], result[j]] = [result[j], result[i]]; } return result; }

function Evaluation({ experiments, initialId, onUpdate, drafts, onDraft, notify, onWorkspace }: { experiments: Experiment[]; initialId: string | null; onUpdate: (run: Run) => void; drafts: Record<string, Ratings>; onDraft: (id: string, value: Ratings | null) => void; notify: Notify; onWorkspace: () => void }) {
  const available = experiments.filter(e => !active(e.status) && e.runs.some(completed));
  const [selectedId, setSelectedId] = useState(initialId || '');
  const [groupKey, setGroupKey] = useState('');
  const [reveal, setReveal] = useState(false);
  const orderCache = useRef<Map<string, string[]>>(new Map());
  useEffect(() => { if (initialId && available.some(e => e.id === initialId)) { setSelectedId(initialId); setGroupKey(''); setReveal(false); } }, [initialId]);
  useEffect(() => { if (!available.some(e => e.id === selectedId)) setSelectedId(available[0]?.id || ''); }, [selectedId, available]);
  const selected = available.find(e => e.id === selectedId);
  const groups = new Map<string, Run[]>();
  selected?.runs.filter(completed).forEach(run => { const key = `${run.text_index}-${run.repeat_index}`; groups.set(key, [...(groups.get(key) || []), run]); });
  const currentKey = groups.has(groupKey) ? groupKey : [...groups.keys()][0] || '';
  const currentGroup = groups.get(currentKey) || [];
  const cacheKey = `${selectedId}:${currentKey}`;
  const currentIds = currentGroup.map(r => r.id).sort().join(',');
  const cachedOrder = orderCache.current.get(cacheKey);
  if (!cachedOrder || [...cachedOrder].sort().join(',') !== currentIds) orderCache.current.set(cacheKey, shuffled(currentGroup.map(r => r.id)));
  const runs = (orderCache.current.get(cacheKey) || []).map(id => currentGroup.find(r => r.id === id)!).filter(Boolean);
  const hasUnsaved = runs.some(run => !!drafts[run.id]);
  const allRated = runs.length > 0 && runs.every(rated) && !hasUnsaved;
  useEffect(() => { setReveal(false); }, [cacheKey, currentIds]);
  const fullyRatedRuns = selected?.runs.filter(r => completed(r) && rated(r)) || [];
  const modelScores = [...new Set(fullyRatedRuns.map(r => r.provider_id))].map(id => { const modelRuns = fullyRatedRuns.filter(r => r.provider_id === id); return { name: modelRuns[0].provider_name, count: modelRuns.length, similarity: mean(modelRuns.map(r => r.ratings.similarity!)), naturalness: mean(modelRuns.map(r => r.ratings.naturalness!)), clarity: mean(modelRuns.map(r => r.ratings.clarity!)), rtf: mean(modelRuns.flatMap(r => r.rtf == null ? [] : [r.rtf])) }; });
  function changeGroup(key: string) { setGroupKey(key); setReveal(false); }
  return <><div className="page-heading"><div><div className="eyebrow"><span /> HEAR THE DIFFERENCE</div><h1>先听声音，再看答案<span className="title-period">.</span></h1><p>隐藏模型身份，独立评估每一条声音，让判断回到耳朵本身。</p></div><span className="device-badge"><Eye size={16} />盲听模式</span></div>{available.length === 0 ? <div className="panel"><Empty icon={<Headphones size={30} />} title="准备好耳朵，等待第一组声音" body="先在实验工作台生成一组音频，等待实验结束后，即可开始盲听对比。" action={<button className="primary-button" onClick={onWorkspace}><FlaskConical size={15} />前往实验工作台<ArrowRight size={14} /></button>} /></div> : <><div className="panel evaluation-selector"><label className="input-label">选择实验<select value={selectedId} onChange={e => { setSelectedId(e.target.value); setGroupKey(''); setReveal(false); }}>{available.map(e => <option value={e.id} key={e.id}>{e.name} · {fmtDate(e.created_at)}</option>)}</select></label><label className="input-label">对比组<select value={currentKey} onChange={e => changeGroup(e.target.value)}>{[...groups.entries()].map(([key, group]) => <option value={key} key={key}>文本 {group[0].text_index + 1} · 第 {group[0].repeat_index + 1} 次 · {group.length} 条声音</option>)}</select></label><div className="evaluation-progress"><span>本组评分</span><strong>{runs.filter(rated).length}<small> / {runs.length}</small></strong></div></div>{selected && <div className="evaluation-reference"><span className="reference-label"><AudioLines size={16} />参考声音</span><AudioPlayer src={selected.reference_audio_url} label="盲听参考声音" compact /><span className="reference-note">先熟悉参考声音的音色与说话习惯</span></div>}<div className="evaluation-text"><span>本组测试文本</span><p>“{runs[0]?.text}”</p></div><div className="blind-guidance"><span className="blind-mode-label"><ShieldCheck size={13} />{reveal ? '模型身份已揭晓' : '模型身份已隐藏 · 顺序已打乱'}</span><span>1 较差 <i>→</i> 5 优秀 · 评分由你独立填写</span></div><div className="blind-grid">{runs.map((run, index) => <BlindCard key={run.id} run={run} label={String.fromCharCode(65 + index)} reveal={reveal} onUpdate={onUpdate} draft={drafts[run.id]} onDraft={onDraft} notify={notify} />)}</div>{Object.keys(drafts).length > 0 && <p className="draft-notice"><Info size={12} />未保存的评分草稿会保留在当前工作区，切换对比组后可以继续填写。</p>}<div className="reveal-bar"><div><span className="reveal-icon"><Eye size={20} /></span><div><strong>{reveal ? '看看谁更接近你的理想声音' : allRated ? '评分已完成，准备揭晓？' : '先给每条音频完成三个维度的评分'}</strong><p>{reveal ? '下方汇总仅基于本实验已完成的人工评分。' : '保存所有评分后，即可查看模型身份与本次实验的听评汇总。'}</p></div></div><button className="primary-button" disabled={!allRated || reveal} onClick={() => setReveal(true)}>{reveal ? <CheckCheck size={16} /> : <Eye size={16} />}{reveal ? '身份已揭晓' : '揭晓模型身份'}</button></div>{reveal && <section className="panel score-panel"><div className="section-heading"><div className="section-label"><span className="step-number"><Headphones size={13} /></span><h2>本实验听评汇总</h2><span className="section-caption">HUMAN RATINGS</span></div><ExportButton id={selectedId} notify={notify} /></div><div className="table-scroll"><table className="score-table"><thead><tr><th>模型</th><th>已评音频</th><th>音色相似度</th><th>自然度</th><th>清晰度</th><th>平均 RTF</th></tr></thead><tbody>{modelScores.map(score => <tr key={score.name}><td>{score.name}</td><td>{score.count} 条</td><td>{score.similarity?.toFixed(2)}<small> / 5</small></td><td>{score.naturalness?.toFixed(2)}<small> / 5</small></td><td>{score.clarity?.toFixed(2)}<small> / 5</small></td><td>{score.rtf?.toFixed(2) || '—'}</td></tr>)}</tbody></table></div><p className="score-note"><Info size={12} />仅汇总三个维度均已打分的音频。评分是个人主观判断，不是自动生成的模型能力排名。RTF 包含加载和后处理。</p></section>}</>}</>;
}

function BlindCard({ run, label, reveal, onUpdate, draft, onDraft, notify }: { run: Run; label: string; reveal: boolean; onUpdate: (run: Run) => void; draft?: Ratings; onDraft: (id: string, value: Ratings | null) => void; notify: Notify }) {
  const ratings = draft || run.ratings;
  const dirty = !!draft;
  const [saving, setSaving] = useState(false);
  const [blobUrl, setBlobUrl] = useState<string | null>(null);
  const [audioError, setAudioError] = useState(false);
  const [audioRetry, setAudioRetry] = useState(0);
  useEffect(() => {
    let cancelled = false; let objectUrl: string | null = null; const controller = new AbortController();
    if (run.audio_url) audioBlob(run.audio_url, controller.signal).then(blob => { if (!cancelled) { objectUrl = URL.createObjectURL(blob); setBlobUrl(objectUrl); } }).catch(() => { if (!cancelled) setAudioError(true); });
    return () => { cancelled = true; controller.abort(); if (objectUrl) URL.revokeObjectURL(objectUrl); };
  }, [run.audio_url, audioRetry]);
  const dimensions: { key: keyof Omit<Ratings, 'notes'>; label: string; help: string }[] = [{ key: 'similarity', label: '音色相似度', help: '与参考声音有多相似？' }, { key: 'naturalness', label: '自然度', help: '语气与韵律是否自然？' }, { key: 'clarity', label: '清晰度', help: '发音是否清楚、准确？' }];
  function update(key: keyof Ratings, value: number | string) { onDraft(run.id, { ...ratings, [key]: value }); }
  async function save() { setSaving(true); try { const saved = await patch<Run>(`/runs/${run.id}/ratings`, ratings); onUpdate(saved); onDraft(run.id, null); notify(`声音 ${label} 的评分已保存`); } catch (error) { notify((error as Error).message, true); } finally { setSaving(false); } }
  return <article className={`panel blind-card ${rated(run) && !dirty ? 'is-rated' : ''}`}><div className="blind-card-header"><div className="blind-letter">{label}</div><div><span className="tiny-eyebrow">{reveal ? 'MODEL REVEALED' : 'ANONYMOUS VOICE'}</span><h3>{reveal ? run.provider_name : `声音 ${label}`}</h3></div>{rated(run) && !dirty ? <CheckCircle2 size={18} className="rated-check" /> : <Headphones size={18} className="muted" />}</div><div className="blind-audio">{blobUrl ? <AudioPlayer src={blobUrl} label={`声音 ${label}`} compact /> : audioError ? <button className="small-button danger" onClick={() => { setAudioError(false); setAudioRetry(s => s + 1); }}>音频加载失败，点击重试</button> : <span className="audio-loading"><LoaderCircle size={14} className="spin" />准备音频…</span>}</div><div className="rating-dimensions">{dimensions.map(d => <fieldset className="rating-dimension" key={d.key}><legend>{d.label}<span>{d.help}</span></legend><div className="rating-buttons">{[1, 2, 3, 4, 5].map(value => <button type="button" key={value} className={ratings[d.key] === value ? 'selected' : ''} aria-label={`${d.label} ${value} 分`} aria-pressed={ratings[d.key] === value} disabled={saving} onClick={() => update(d.key, value)}>{value}</button>)}</div></fieldset>)}</div><label className="rating-notes">听感备注<textarea rows={2} disabled={saving} value={ratings.notes} onChange={e => update('notes', e.target.value)} placeholder="哪里出色，哪里还可以更好…" maxLength={2000} /></label><button className={`save-rating ${rated(run) && !dirty ? 'saved' : ''}`} disabled={saving || !dirty || ratings.similarity == null || ratings.naturalness == null || ratings.clarity == null} onClick={() => void save()}>{saving ? <LoaderCircle size={14} className="spin" /> : rated(run) && !dirty ? <CheckCheck size={14} /> : <Check size={14} />}{saving ? '正在保存…' : rated(run) && !dirty ? '评分已保存' : '保存评分'}</button>{reveal && <div className="revealed-metrics"><span>耗时 {fmtDuration(run.elapsed_seconds)}</span><span>RTF {run.rtf?.toFixed(2) || '—'}</span></div>}</article>;
}
