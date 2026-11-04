import { invoke, isTauri } from '@tauri-apps/api/core';

export const isDesktop = isTauri();
export type Ratings = { similarity: number | null; naturalness: number | null; clarity: number | null; notes: string };
export type Voice = { id: string; name: string; filename: string; reference_text: string; duration_seconds: number; sample_rate: number; audio_url: string; created_at: string };
export type Provider = { id: string; name: string; description: string; model_id: string; base_url: string; enabled: boolean; connected: boolean | null; kind: string; docs_url: string; runtime_status?: 'missing' | 'ready' | 'loaded' | 'busy'; runtime_message?: string };
export type Run = { id: string; provider_id: string; provider_name: string; text: string; text_index: number; repeat_index: number; status: string; seed: number; speed: number; audio_url: string | null; duration_seconds: number | null; elapsed_seconds: number | null; rtf: number | null; error: string | null; ratings: Ratings };
export type Experiment = { id: string; name: string; sample_id: string; sample_name: string; reference_audio_url: string; created_at: string; status: string; language: string; seed: number; speed: number; repeats: number; runs: Run[] };
export type Prompt = { id: string; title: string; category: string; text: string };

export async function api<T>(path: string, options?: RequestInit): Promise<T> {
  if (isDesktop) {
    let body: unknown = null;
    if (options?.body instanceof FormData) {
      const file = options.body.get('file');
      if (!(file instanceof File)) throw new Error('请选择参考音频。');
      if (file.size > 32 * 1024 * 1024) throw new Error('音频文件不能超过 32 MB。');
      body = { name: String(options.body.get('name') || ''), reference_text: String(options.body.get('reference_text') || ''), filename: file.name, file_base64: await encodeFile(file) };
    } else if (typeof options?.body === 'string') body = JSON.parse(options.body);
    return desktopInvoke<T>('desktop_api', { method: options?.method || 'GET', path, body });
  }
  const response = await fetch(`/api${path}`, { ...options, headers: options?.body instanceof FormData ? options.headers : { 'Content-Type': 'application/json', ...options?.headers } });
  if (!response.ok) {
    const body = await response.json().catch(() => ({}));
    const detail = body.detail;
    throw new Error(typeof detail === 'string' ? detail : Array.isArray(detail) ? detail.map((e: {msg: string}) => e.msg).join('；') : `请求失败 (${response.status})`);
  }
  return response.status === 204 ? undefined as T : response.json();
}

async function encodeFile(file: File): Promise<string> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onerror = () => reject(new Error('无法读取这段音频，请重新选择文件。'));
    reader.onload = () => resolve(String(reader.result).split(',')[1] || '');
    reader.readAsDataURL(file);
  });
}

export async function desktopInvoke<T>(command: string, args?: Record<string, unknown>): Promise<T> {
  try { return await invoke<T>(command, args); }
  catch (error) {
    const message = error instanceof Error ? error.message : typeof error === 'string' ? error : error && typeof error === 'object' && 'detail' in error ? String(error.detail) : '桌面操作失败，请重试。';
    throw new Error(message);
  }
}

export async function audioBlob(path: string, signal?: AbortSignal): Promise<Blob> {
  if (isDesktop && path.startsWith('/api/audio/')) {
    const encoded = await desktopInvoke<string>('read_audio', { path });
    if (signal?.aborted) throw new DOMException('Cancelled', 'AbortError');
    const binary = atob(encoded);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
    return new Blob([bytes], { type: 'audio/wav' });
  }
  const response = await fetch(path, { signal });
  if (!response.ok) throw new Error('无法读取音频，请重试。');
  return response.blob();
}

export async function exportExperiment(id: string): Promise<string | null> {
  if (isDesktop) return desktopInvoke<string | null>('export_experiment', { id });
  const response = await fetch(`/api/experiments/${id}/export`);
  if (!response.ok) throw new Error('导出失败，请重试。');
  const url = URL.createObjectURL(await response.blob());
  const link = document.createElement('a');
  link.href = url; link.download = `voiceshow-${id}.csv`; link.click();
  window.setTimeout(() => URL.revokeObjectURL(url), 1000);
  return 'CSV';
}
export const post = <T,>(path: string, body?: unknown) => api<T>(path, { method: 'POST', body: body === undefined ? undefined : JSON.stringify(body) });
export const patch = <T,>(path: string, body: unknown) => api<T>(path, { method: 'PATCH', body: JSON.stringify(body) });
export const active = (status: string) => status === 'queued' || status === 'running';
export const statusNames: Record<string, string> = { queued: '等待中', running: '生成中', completed: '已完成', partial: '部分完成', failed: '失败', cancelled: '已取消' };
export const fmtDate = (date: string) => new Date(date.endsWith('Z') || /[+-]\d\d:\d\d$/.test(date) ? date : `${date}Z`).toLocaleString('zh-CN', { month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit' });
export const fmtDuration = (seconds: number | null) => seconds == null ? '—' : `${seconds.toFixed(1)}s`;
