import { invoke, type InvokeArgs, type InvokeOptions } from '@tauri-apps/api/core';

export type Ratings = { similarity: number | null; naturalness: number | null; clarity: number | null; notes: string };
export type Voice = { id: string; name: string; filename: string; reference_text: string; duration_seconds: number; sample_rate: number; audio_url: string; created_at: string };
export type Provider = { id: string; name: string; description: string; model_id: string; enabled: boolean; connected: boolean | null; kind: 'desktop'; docs_url: string; runtime_status?: 'missing' | 'ready' | 'loaded' | 'busy' | 'error'; runtime_message?: string };
export type Run = { id: string; provider_id: string; provider_name: string; text: string; text_index: number; repeat_index: number; status: string; seed: number; speed: number; audio_url: string | null; duration_seconds: number | null; elapsed_seconds: number | null; rtf: number | null; error: string | null; ratings: Ratings };
export type Narration = { pause_ms: number; system_voice?: 'Tingting' | 'Samantha' | 'Meijia' | 'Sinji' };
export type Experiment = { narration?: Narration; id: string; name: string; sample_id: string; sample_name: string; reference_audio_url: string; created_at: string; status: string; language: string; seed: number; speed: number; repeats: number; runs: Run[] };
export type Prompt = { id: string; title: string; category: string; text: string };

type Operation = { method?: 'GET' | 'POST' | 'PATCH' | 'PUT' | 'DELETE'; body?: unknown };

export function api<T>(path: string, { method = 'GET', body = null }: Operation = {}): Promise<T> {
  return desktopInvoke<T>('desktop_api', { method, path, body });
}

export const post = <T,>(path: string, body?: unknown) => api<T>(path, { method: 'POST', body });
export const patch = <T,>(path: string, body: unknown) => api<T>(path, { method: 'PATCH', body });

export async function importVoice(file: File, name: string, referenceText: string): Promise<Voice> {
  if (!file.size || file.size > 32 * 1024 * 1024) throw new Error('音频文件为空或超过 32 MB。');
  return post<Voice>('/samples', {
    name, reference_text: referenceText, filename: file.name, file_base64: await encodeFile(file),
  });
}

async function encodeFile(file: File): Promise<string> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onerror = () => reject(new Error('无法读取这段音频，请重新选择文件。'));
    reader.onload = () => resolve(String(reader.result).split(',')[1] || '');
    reader.readAsDataURL(file);
  });
}

export async function desktopInvoke<T>(command: string, args?: InvokeArgs, options?: InvokeOptions): Promise<T> {
  try { return await invoke<T>(command, args, options); }
  catch (error) {
    const message = error instanceof Error ? error.message : typeof error === 'string' ? error : error && typeof error === 'object' && 'detail' in error ? String(error.detail) : '桌面操作失败，请重试。';
    throw new Error(message);
  }
}

export async function audioBlob(path: string, signal?: AbortSignal): Promise<Blob> {
  signal?.throwIfAborted();
  const bytes = await desktopInvoke<ArrayBuffer>('read_audio', { path });
  signal?.throwIfAborted();
  return new Blob([bytes], { type: 'audio/wav' });
}

export function exportExperiment(id: string): Promise<string | null> {
  return desktopInvoke<string | null>('export_experiment', { id });
}

export async function saveNarration(record: Experiment, format: 'wav' | 'srt', blob: Blob) {
  return desktopInvoke<string | null>('save_narration', await blob.arrayBuffer(), {
    headers: { 'x-narration-id': record.id, 'x-format': format },
  });
}

export const active = (status: string) => status === 'queued' || status === 'running';
export const statusNames: Record<string, string> = { queued: '等待中', running: '生成中', completed: '已完成', partial: '部分完成', failed: '失败', cancelled: '已取消' };
export const fmtDate = (date: string) => new Date(date.endsWith('Z') || /[+-]\d\d:\d\d$/.test(date) ? date : `${date}Z`).toLocaleString('zh-CN', { month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit' });
export const fmtDuration = (seconds: number | null) => seconds == null ? '—' : `${seconds.toFixed(1)}s`;
