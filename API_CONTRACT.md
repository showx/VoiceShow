# Desktop transport (v0.2)

The default application uses Tauri IPC, with no HTTP server. `desktop_api({method,path,body})` mirrors the routes below without `/api`; sample uploads use `{file_base64,filename,name,reference_text}`. `read_audio({path})` returns a base64 WAV, `export_experiment({id})` opens the native save dialog, and `open_model_docs({providerId})` opens an allowlisted model source. `POST /providers/{id}/unload` releases the app-owned model. The prior HTTP interface below remains for optional web development only.

# VoiceShow local API contract

All JSON paths begin `/api`. Frontend dev port 5178 proxies to FastAPI 8790.
Errors are `{ "detail": "human-readable Chinese message" }`. All IDs are strings.

## Voices
- `GET /samples` → `Sample[]`
- `POST /samples` multipart: `file`, `name`, `reference_text` → `Sample` (201).
- `PATCH /samples/{id}` JSON `{name?, reference_text?}` → `Sample`
- `DELETE /samples/{id}` → 204, reject if an active experiment uses it.
- Sample: `{id,name,filename,reference_text,duration_seconds,sample_rate,audio_url,created_at}`. Audio URLs begin `/api/audio/`.

## Models
- `GET /providers` → `Provider[]`
- `PUT /providers/{id}` JSON `{base_url,enabled}` → `Provider`
- `POST /providers/{id}/test` → `{ok:boolean,message:string}` (connection failures are also 200).
- Provider: `{id,name,description,model_id,base_url,enabled,connected:boolean|null,kind:"bridge",docs_url}`.
- Defaults: `qwen3-0.6b` at `http://127.0.0.1:8010`, `qwen3-1.7b` at `http://127.0.0.1:8011`, `f5-tts` at `http://127.0.0.1:8012`.
- Bridge `GET /health` JSON `{status:"ok",model_id:string,loaded:boolean}`; model identity must match the configured provider (a local model directory with the same basename is accepted). `POST /synthesize` multipart `reference_audio` (WAV file), `reference_text`, `text`, `language` (`Chinese|English|Auto`), `seed` (integer), `speed` (float). Returns a WAV file. Bridge handles speed postprocessing.

## Experiments
- `GET /experiments` → `Experiment[]` newest first, include runs.
- `POST /experiments` JSON `{name,sample_id,provider_ids:string[],texts:string[],language:"Chinese"|"English"|"Auto",seed:number,speed:number,repeats:number}` → Experiment (201). Each provider × text × repeat becomes a run; providers execute serially to avoid memory pressure. A queue persists on disk. Jobs interrupted by restart become failed with a clear explanation.
- `GET /experiments/{id}` → `Experiment`
- `POST /experiments/{id}/cancel` → `Experiment`
- `DELETE /experiments/{id}` → 204; active jobs require cancel first.
- `GET /experiments/{id}/export` → CSV file.
- Experiment: `{id,name,sample_id,sample_name,reference_audio_url,created_at,status:"queued"|"running"|"completed"|"partial"|"failed"|"cancelled",language,seed,speed,repeats,runs:Run[]}`
- Run: `{id,provider_id,provider_name,text,text_index,repeat_index,status:"queued"|"running"|"completed"|"failed"|"cancelled",seed,speed,audio_url:string|null,duration_seconds:number|null,elapsed_seconds:number|null,rtf:number|null,error:string|null,ratings:{similarity:number|null,naturalness:number|null,clarity:number|null,notes:string}}`
- `PATCH /runs/{id}/ratings` JSON `{similarity:1..5|null,naturalness:1..5|null,clarity:1..5|null,notes:string}` → Run. Scores are human entered; no invented automatic similarity.

## Utilities
- `GET /health` → `{status:"ok",version:string}`.
- `GET /prompts` → `[{id,title,category,text}]` curated Chinese and English challenge sentences.
- UI polls active experiments every 2 seconds. Do not seed fake scores, completed runs or cloned audio. Empty states guide the real workflow.
