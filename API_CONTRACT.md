# VoiceShow desktop IPC (v0.2)

The macOS window invokes Tauri commands directly. No sockets or HTTP server are required.
`desktop_api({method, path, body})` dispatches the operations below in Rust.
The verbs and paths are internal operation names. Bodies are objects, IDs are strings
and failures reject the invocation with a user-facing message.

## Voices
- `GET /samples` → `Sample[]`
- `POST /samples` with `{file_base64, filename, name, reference_text}` → `Sample`. The audio must fit within 32 MiB before encoding.
- `PATCH /samples/{id}` with `{name?, reference_text?}` → `Sample`
- `DELETE /samples/{id}` → null. Active jobs must release the sample first.
- A sample contains `{id,name,filename,reference_text,duration_seconds,sample_rate,audio_url,created_at}`.
- `read_audio({path})` returns raw WAV bytes as an ArrayBuffer. Pass the stored `audio_url` or `reference_audio_url` unchanged. The `/api/audio/` prefix is retained for existing libraries and resolves inside the app's audio directory.

## Models
- `GET /providers` → `Provider[]` for `qwen3-0.6b`, `qwen3-1.7b` and `f5-tts`.
- `PUT /providers/{id}` with `{enabled:boolean}` → `Provider`
- `POST /providers/{id}/test` → `{ok:boolean,message:string}`
- `POST /providers/{id}/unload` releases an idle model and returns `{ok:true,message:string}`.
- A provider contains `{id,name,description,model_id,enabled,connected:boolean|null,kind:"desktop",docs_url}`. The list includes `runtime_status` and `runtime_message` from the local worker check.
- `open_model_docs({providerId})` opens the selected model's documentation in the default browser only on explicit request.
- Rust launches local workers on the user's Mac and exchanges JSON lines over stdin/stdout. Only the workers load model weights.

## Narration

Narration shares the local experiment queue, persistence, cancellation, deletion and audio routes. The UI lists records with a `narration` object separately and omits them from evaluation.

- `POST /experiments` accepts an optional `narration` object. When present, `pause_ms` is a required integer from 0 to 2000, with one provider, one repetition and 1–60 texts. The same per-text and total character limits apply. The response retains the object.
- For a system voice use `sample_id: ""`, `provider_ids: ["macos"]` and set `narration.system_voice` to `Tingting`, `Sinji`, `Meijia` or `Samantha`. Both `reference_audio_url` and `reference_text` are empty. The model catalog is unchanged. For a clone, omit `system_voice` and provide a real sample ID and model.
- The UI joins completed mono 16-bit PCM WAV segments at a common sample rate in script order. It adds silence between clips and calculates one UTF-8 SRT cue per clip from the sample counts. File export requires every clip. The final WAV is limited to 64 MiB.
- The Tauri command `save_narration` accepts the raw preview bytes with `x-narration-id` and `x-format` (`wav` or `srt`) headers. A native save dialog returns a path on success or null on cancellation.

## Experiments
- `GET /experiments` → `Experiment[]` newest first, include runs.
- `POST /experiments` JSON `{name,sample_id,provider_ids:string[],texts:string[],language:"Chinese"|"English"|"Auto",seed:number,speed:number,repeats:number}` → `Experiment`. Each provider × text × repeat becomes a run; providers execute serially to avoid memory pressure. A queue persists on disk. Interrupted runs fail on restart. Jobs with any completed runs become partial.
- `GET /experiments/{id}` → `Experiment`
- `POST /experiments/{id}/cancel` → `Experiment`
- `DELETE /experiments/{id}` → null. Cancel active jobs first.
- `GET /experiments/{id}/export` → `{filename,content}`. The window uses `export_experiment({id})` to save CSV via a native dialog and receives the path or null on cancellation.
- Experiment: `{id,name,sample_id,sample_name,reference_audio_url,created_at,status:"queued"|"running"|"completed"|"partial"|"failed"|"cancelled",language,seed,speed,repeats,runs:Run[]}`
- Run: `{id,provider_id,provider_name,text,text_index,repeat_index,status:"queued"|"running"|"completed"|"failed"|"cancelled",seed,speed,audio_url:string|null,duration_seconds:number|null,elapsed_seconds:number|null,rtf:number|null,error:string|null,ratings:{similarity:number|null,naturalness:number|null,clarity:number|null,notes:string}}`
- `PATCH /runs/{id}/ratings` JSON `{similarity:1..5|null,naturalness:1..5|null,clarity:1..5|null,notes:string}` → Run. Scores are human entered; no invented automatic similarity.

## Utilities
- `GET /health` → `{status:"ok",version:string,mode:"desktop",data_dir:string,system_voices:boolean}`. The flag indicates macOS speech tool availability. Individual voice installation can vary.
- `GET /prompts` → `[{id,title,category,text}]` curated Chinese and English challenge sentences.
- UI polls active experiments every 2 seconds. Do not seed fake scores, completed runs or cloned audio. Empty states guide the real workflow.
