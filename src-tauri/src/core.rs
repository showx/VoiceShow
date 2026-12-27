//! Native application state and experiment queue. No HTTP server is involved.
use base64::{engine::general_purpose::STANDARD, Engine};
use chrono::Utc;
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::{collections::HashSet, fs, path::{Component, Path, PathBuf}, process::{Command, Stdio}, sync::{atomic::{AtomicBool, Ordering}, Arc, Condvar, Mutex}, thread, time::{Duration, Instant}};
use uuid::Uuid;

#[path = "narration.rs"]
mod narration;
use narration::Narration;

#[derive(Clone, Debug)]
pub struct GenerateRequest {
    pub reference_path: PathBuf,
    pub reference_text: String,
    pub text: String,
    pub language: String,
    pub seed: u64,
    pub speed: f64,
    pub output_path: PathBuf,
}

pub trait ModelRuntime: Send + Sync {
    fn health(&self, provider_id: &str) -> Result<Value, String>;
    fn generate(&self, provider_id: &str, request: GenerateRequest) -> Result<(), String>;
    fn stop(&self, provider_id: &str) -> Result<(), String>;
    fn shutdown(&self);
}

pub struct Core {
    directory: PathBuf,
    ffmpeg: PathBuf,
    runtime: Arc<dyn ModelRuntime>,
    gate: Mutex<()>,
    wake: Condvar,
    stopping: AtomicBool,
    speech_gate: Mutex<()>,
    cancel_speech: AtomicBool,
}

fn err(error: impl std::fmt::Display) -> String { error.to_string() }
fn id() -> String { Uuid::new_v4().simple().to_string() }
fn now() -> String { Utc::now().to_rfc3339() }
fn string(value: &Value, key: &str) -> String { value[key].as_str().unwrap_or_default().to_owned() }
fn active(value: &Value) -> bool { matches!(value["status"].as_str(), Some("running" | "queued")) }
fn public(mut value: Value) -> Value { if let Some(object) = value.as_object_mut() { object.remove("provider_snapshots"); } value }
fn bounded_text(body: &Value, key: &str, minimum: usize, maximum: usize) -> Result<String, String> {
    let value = body[key].as_str().ok_or_else(|| format!("缺少文本字段：{key}"))?.trim();
    if !(minimum..=maximum).contains(&value.chars().count()) { return Err(format!("{key} 需要 {minimum}–{maximum} 个字符。")); }
    Ok(value.to_owned())
}

fn catalog() -> Vec<Value> {
    vec![
        json!({"id":"qwen3-0.6b","name":"Qwen3-TTS · 0.6B","description":"Apple MLX 轻量基线，首次实验时自动加载。","model_id":"mlx-community/Qwen3-TTS-12Hz-0.6B-Base-4bit","enabled":true,"connected":null,"kind":"desktop","docs_url":"https://github.com/Blaizzy/mlx-audio"}),
        json!({"id":"qwen3-1.7b","name":"Qwen3-TTS · 1.7B","description":"Apple MLX 完整模型，使用同一参考声音对比。","model_id":"mlx-community/Qwen3-TTS-12Hz-1.7B-Base-4bit","enabled":true,"connected":null,"kind":"desktop","docs_url":"https://github.com/QwenLM/Qwen3-TTS"}),
        json!({"id":"f5-tts","name":"F5-TTS · MPS","description":"官方 F5-TTS v1，Apple MPS 推理，按需安装。","model_id":"F5TTS_v1_Base","enabled":true,"connected":null,"kind":"desktop","docs_url":"https://github.com/SWivid/F5-TTS"}),
    ]
}

fn prompts() -> Value {
    json!([
        {"id":"daily","title":"日常对话","category":"自然度","text":"今天阳光很好，我们一起去公园走走吧。路上还可以顺便买一杯咖啡。"},
        {"id":"narration","title":"长句叙述","category":"稳定性","text":"在城市还没有醒来的清晨，他推开窗，看见远处的山被薄雾轻轻笼罩，街角的早餐店已经亮起了温暖的灯。"},
        {"id":"emotion","title":"情绪与停顿","category":"表现力","text":"真的吗？这也太让人惊喜了！不过……我还是有一点担心。你能再和我说说吗？"},
        {"id":"numbers","title":"数字与日期","category":"清晰度","text":"请在二零二六年十一月四日下午三点半到达，订单金额是一千二百三十四元五角六分。"},
        {"id":"tongue","title":"绕口令","category":"咬字","text":"四是四，十是十，十四是十四，四十是四十。黑化肥发灰，灰化肥发黑。"},
        {"id":"mixed","title":"中英混合","category":"多语言","text":"欢迎来到 VoiceShow。我们正在 Mac 上对比不同的声音模型，看看哪一个更适合你的 podcast。"},
        {"id":"english","title":"English reading","category":"多语言","text":"Every voice tells a story. Take a deep breath, slow down, and let the words find their own rhythm."}
    ])
}

impl Core {
    pub fn new(directory: PathBuf, ffmpeg: PathBuf, runtime: Arc<dyn ModelRuntime>) -> Result<Arc<Self>, String> {
        fs::create_dir_all(directory.join("audio")).map_err(err)?;
        let directory = fs::canonicalize(directory).map_err(err)?;
        let core = Arc::new(Self {
            directory, ffmpeg, runtime, gate: Mutex::new(()), wake: Condvar::new(),
            stopping: AtomicBool::new(false), speech_gate: Mutex::new(()), cancel_speech: AtomicBool::new(false),
        });
        let conn = core.connect()?;
        conn.execute("CREATE TABLE IF NOT EXISTS documents (kind TEXT NOT NULL,id TEXT NOT NULL,body TEXT NOT NULL,PRIMARY KEY(kind,id))", []).map_err(err)?;
        // Close initialization handles before the worker can open the same file.
        drop(conn);
        for mut provider in catalog() {
            if let Some(existing) = core.get("provider", provider["id"].as_str().unwrap())? { provider["enabled"] = existing["enabled"].as_bool().unwrap_or(true).into(); }
            core.put("provider", &provider)?;
        }
        for mut experiment in core.all("experiment")? {
            if experiment["status"] == "running" {
                for run in experiment["runs"].as_array_mut().ok_or("实验记录已损坏")? {
                    if active(run) { run["status"] = "failed".into(); run["error"] = "应用在生成期间关闭，任务已中断。请创建新实验重试。".into(); }
                }
                experiment["status"] = if experiment["runs"].as_array().unwrap().iter().any(|r| r["status"] == "completed") { "partial" } else { "failed" }.into();
                core.put("experiment", &experiment)?;
            }
        }
        let queue = Arc::clone(&core);
        thread::Builder::new().name("voiceshow-experiments".into()).spawn(move || queue.worker()).map_err(err)?;
        Ok(core)
    }

    fn connect(&self) -> Result<Connection, String> {
        let conn = Connection::open(self.directory.join("voiceshow.sqlite3")).map_err(err)?;
        conn.busy_timeout(Duration::from_secs(10)).map_err(err)?;
        conn.pragma_update(None, "journal_mode", "WAL").map_err(err)?;
        Ok(conn)
    }
    fn get(&self, kind: &str, key: &str) -> Result<Option<Value>, String> {
        let result: Option<String> = self.connect()?.query_row("SELECT body FROM documents WHERE kind=? AND id=?", params![kind,key], |r| r.get(0)).optional().map_err(err)?;
        result.map(|v| serde_json::from_str(&v).map_err(err)).transpose()
    }
    fn require(&self, kind: &str, key: &str) -> Result<Value, String> { self.get(kind, key)?.ok_or_else(|| "找不到这条记录。".into()) }
    fn all(&self, kind: &str) -> Result<Vec<Value>, String> {
        let conn = self.connect()?;
        let mut query = conn.prepare("SELECT body FROM documents WHERE kind=? ORDER BY rowid DESC").map_err(err)?;
        let rows = query.query_map([kind], |r| r.get::<_, String>(0)).map_err(err)?;
        rows.map(|r| serde_json::from_str(&r.map_err(err)?).map_err(err)).collect()
    }
    fn put(&self, kind: &str, value: &Value) -> Result<(), String> {
        self.connect()?.execute("INSERT INTO documents(kind,id,body) VALUES(?,?,?) ON CONFLICT(kind,id) DO UPDATE SET body=excluded.body", params![kind, value["id"].as_str().ok_or("缺少记录 ID")?, value.to_string()]).map_err(err)?;
        Ok(())
    }
    fn delete(&self, kind: &str, key: &str) -> Result<(), String> { self.connect()?.execute("DELETE FROM documents WHERE kind=? AND id=?", params![kind,key]).map_err(err)?; Ok(()) }

    fn audio_path(&self, url: &str) -> Result<PathBuf, String> {
        let relative = url.strip_prefix("/api/audio/").ok_or("无效音频地址")?;
        if relative.is_empty() || Path::new(relative).components().any(|c| !matches!(c, Component::Normal(_))) { return Err("无效音频地址".into()); }
        let path = self.directory.join("audio").join(relative);
        if path.exists() && !fs::canonicalize(&path).map_err(err)?.starts_with(self.directory.join("audio")) { return Err("无效音频地址".into()); }
        Ok(path)
    }

    // Audio identifiers are also stored in earlier libraries. Resolve them here
    // and return the original bytes through Tauri's binary IPC response.
    pub fn read_audio(&self, url: &str) -> Result<Vec<u8>, String> {
        let path = self.audio_path(url)?;
        if path.extension().and_then(|e| e.to_str()) != Some("wav") {
            return Err("找不到音频。".into());
        }
        if fs::metadata(&path).map_err(err)?.len() > 64 * 1024 * 1024 {
            return Err("音频文件过大。".into());
        }
        fs::read(path).map_err(err)
    }

    pub fn request(&self, method: &str, path: &str, body: Value) -> Result<Value, String> {
        // Runtime health may load/check another process. It must not hold the DB gate.
        let parts: Vec<&str> = path.trim_matches('/').split('/').collect();
        if method == "GET" && parts.as_slice() == ["providers"] {
            let mut providers: Vec<Value> = { let _guard = self.gate.lock().map_err(err)?; catalog().iter().map(|p| self.require("provider", p["id"].as_str().unwrap())).collect::<Result<_,_>>()? };
            for provider in &mut providers {
                match self.runtime.health(provider["id"].as_str().unwrap()) {
                    Ok(health) => {
                        let status = health["status"].as_str().unwrap_or("ready");
                        provider["connected"] = (status != "missing" && status != "error" && health["available"].as_bool().unwrap_or(true)).into();
                        provider["runtime_status"] = status.into();
                        provider["runtime_message"] = health["message"].clone();
                    },
                    Err(message) => { provider["connected"] = false.into(); provider["runtime_status"] = "error".into(); provider["runtime_message"] = message.into(); },
                }
            }
            return Ok(providers.into());
        }
        if parts.len() == 3 && parts[0] == "providers" && method == "POST" {
            let provider = { let _guard = self.gate.lock().map_err(err)?; self.require("provider", parts[1])? };
            if parts[2] == "test" {
                let result = match self.runtime.health(parts[1]) {
                    Ok(health) => {
                        let ready = health["status"] != "missing" && health["status"] != "error" && health["available"].as_bool().unwrap_or(true);
                        json!({"ok":ready,"message":health["message"].as_str().unwrap_or(if ready {"模型运行环境可用，开始实验时会自动加载。"} else {"模型运行环境尚未准备好。"})})
                    },
                    Err(message) => json!({"ok":false,"message":message}),
                };
                let _guard = self.gate.lock().map_err(err)?;
                let mut current = self.require("provider", parts[1])?;
                current["connected"] = result["ok"].clone(); self.put("provider", &current)?;
                return Ok(result);
            }
            if parts[2] == "unload" {
                { let _guard = self.gate.lock().map_err(err)?;
                    if self.all("experiment")?.iter().any(|e| active(e) && e["runs"].as_array().map(|runs| runs.iter().any(|r| r["provider_id"] == provider["id"] && active(r))).unwrap_or(false)) { return Err("模型正在用于实验，请先等待或取消实验。".into()); }
                }
                self.runtime.stop(parts[1])?;
                return Ok(json!({"ok":true,"message":"模型内存已释放，下次实验会自动加载。"}));
            }
        }
        let _guard = self.gate.lock().map_err(err)?;
        match (method, parts.as_slice()) {
            ("GET", ["health"]) => Ok(json!({"status":"ok","version":"0.2.0","mode":"desktop","data_dir":self.directory,"system_voices":cfg!(target_os = "macos") && Path::new("/usr/bin/say").is_file()})),
            ("GET", ["prompts"]) => Ok(prompts()),
            ("GET", ["samples"]) => Ok(self.all("sample")?.into()),
            ("POST", ["samples"]) => self.upload(&body),
            ("PATCH", ["samples", key]) => {
                let mut sample = self.require("sample", key)?;
                if body.get("name").is_some() { sample["name"] = bounded_text(&body, "name", 1, 80)?.into(); }
                if body.get("reference_text").is_some() { sample["reference_text"] = bounded_text(&body, "reference_text", 0, 2000)?.into(); }
                self.put("sample", &sample)?; Ok(sample)
            },
            ("DELETE", ["samples", key]) => {
                let sample = self.require("sample", key)?;
                if self.all("experiment")?.iter().any(|e| e["sample_id"] == *key && active(e)) { return Err("这段声音正在用于实验，请先取消实验。".into()); }
                self.delete("sample", key)?; let _ = fs::remove_file(self.audio_path(&string(&sample,"audio_url"))?); Ok(Value::Null)
            },
            ("PUT", ["providers", key]) => {
                let mut provider = self.require("provider", key)?;
                if let Some(enabled) = body.get("enabled") { provider["enabled"] = enabled.as_bool().ok_or("enabled 需要布尔值")?.into(); }
                self.put("provider", &provider)?; Ok(provider)
            },
            ("GET", ["experiments"]) => Ok(self.all("experiment")?.into_iter().map(public).collect::<Vec<_>>().into()),
            ("POST", ["experiments"]) => self.create_experiment(&body),
            ("GET", ["experiments", key]) => Ok(public(self.require("experiment",key)?)),
            ("POST", ["experiments", key, "cancel"]) => {
                let mut experiment = self.require("experiment", key)?;
                if active(&experiment) {
                    let speaking = experiment["status"] == "running" && experiment["narration"]["system_voice"].is_string();
                    experiment["status"] = "cancelled".into();
                    for run in experiment["runs"].as_array_mut().ok_or("实验记录已损坏")? { if active(run) { run["status"] = "cancelled".into(); run["error"] = "实验已取消。".into(); } }
                    self.put("experiment", &experiment)?;
                    if speaking { self.cancel_speech.store(true, Ordering::Release); }
                }
                Ok(public(experiment))
            },
            ("DELETE", ["experiments", key]) => {
                if active(&self.require("experiment", key)?) { return Err("请先取消实验，再删除记录。".into()); }
                self.delete("experiment",key)?;
                let path = self.audio_path(&format!("/api/audio/experiments/{key}/reference.wav"))?;
                if let Some(directory) = path.parent() { let _ = fs::remove_dir_all(directory); }
                Ok(Value::Null)
            },
            ("PATCH", ["runs", key, "ratings"]) => self.rate(key, &body),
            ("GET", ["experiments", key, "export"]) => self.export(key),
            _ => Err(format!("未知操作：{method} {path}")),
        }
    }

    fn upload(&self, body: &Value) -> Result<Value, String> {
        let name = bounded_text(body,"name",1,80)?;
        let reference_text = body.get("reference_text").and_then(Value::as_str).unwrap_or_default().trim();
        if reference_text.chars().count() > 2000 { return Err("参考文本不能超过 2000 字。".into()); }
        let encoded = body["file_base64"].as_str().ok_or("请选择音频文件。")?;
        if encoded.len() > 45*1024*1024 { return Err("音频文件不能超过 32 MB。".into()); }
        let bytes = STANDARD.decode(encoded).map_err(|_| "音频内容格式不正确。")?;
        if bytes.is_empty() || bytes.len() > 32*1024*1024 { return Err("音频文件为空或超过 32 MB。".into()); }
        let key = id();
        let incoming = self.directory.join(".incoming"); fs::create_dir_all(&incoming).map_err(err)?;
        let source = incoming.join(&key);
        let audio_url = format!("/api/audio/samples/{key}.wav");
        let target = self.audio_path(&audio_url)?;
        fs::create_dir_all(target.parent().unwrap()).map_err(err)?;
        fs::write(&source, bytes).map_err(err)?;
        let result = (|| {
            self.normalize(&source, &target)?;
            let (duration, rate) = inspect_wav(&target)?;
            let filename = body["filename"].as_str().unwrap_or("recording.wav");
            let filename = Path::new(filename).file_name().and_then(|f| f.to_str()).unwrap_or("recording.wav");
            let sample = json!({"id":key,"name":name,"filename":filename.chars().take(200).collect::<String>(),"reference_text":reference_text,"duration_seconds":duration,"sample_rate":rate,"audio_url":audio_url,"created_at":now()});
            self.put("sample", &sample)?; Ok(sample)
        })();
        let _ = fs::remove_file(source);
        if result.is_err() { let _ = fs::remove_file(target); }
        result
    }

    fn normalize(&self, source: &Path, target: &Path) -> Result<(), String> {
        let mut child = Command::new(&self.ffmpeg).args(["-nostdin","-v","error","-y","-i"]).arg(source).args(["-map","0:a:0","-vn","-ac","1","-ar","24000","-c:a","pcm_s16le","-t","31"]).arg(target).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).spawn().map_err(|e| format!("无法启动音频转换工具：{e}"))?;
        let started = Instant::now();
        loop {
            if let Some(status) = child.try_wait().map_err(err)? { if !status.success() { return Err("无法读取这段音频，请尝试 WAV、MP3、M4A 或 WebM。".into()); } break; }
            if started.elapsed() > Duration::from_secs(30) { let _ = child.kill(); let _ = child.wait(); return Err("音频处理超时，请尝试较短的录音。".into()); }
            thread::sleep(Duration::from_millis(20));
        }
        let (duration, _) = inspect_wav(target)?;
        if !(2.0..=30.0).contains(&duration) { return Err("参考音频需要在 2–30 秒之间。".into()); }
        let mut wav = hound::WavReader::open(target).map_err(err)?;
        let mut energy = 0f64; let mut count = 0;
        for sample in wav.samples::<i16>() { let sample = sample.map_err(err)? as f64; energy += sample * sample; count += 1; }
        if count == 0 || (energy / count as f64).sqrt() < 10.0 { return Err("这段录音接近静音，请重新录制清晰人声。".into()); }
        Ok(())
    }

    fn create_experiment(&self, body: &Value) -> Result<Value, String> {
        let name = bounded_text(body,"name",1,100)?;
        let narration = Narration::parse(body)?;
        let system_voice = narration.as_ref().and_then(|n| n.system_voice);
        let sample_id = body["sample_id"].as_str().ok_or("请选择参考声音。")?;
        let ids = body["provider_ids"].as_array().ok_or("请选择模型。")?;
        if narration.is_some() && (ids.len() != 1 || body.get("repeats").is_some_and(|n| n != 1)) {
            return Err("配音只能使用一个声音来源，每段生成一次。".into());
        }
        if ids.is_empty() || ids.len() > 3 { return Err("请选择 1–3 个模型。".into()); }
        let (sample, providers) = if let Some(voice) = system_voice {
            if ids[0] != "macos" || !sample_id.is_empty() {
                return Err("系统配音请使用 macOS 声音，并留空参考声音。".into());
            }
            let (model, label) = voice.names();
            let sample = json!({"id":"","name":label,"reference_text":""});
            let provider = json!({"id":"macos","name":"macOS 系统语音","model_id":model});
            (sample, vec![provider])
        } else {
            if ids.iter().any(|id| id == "macos") { return Err("请在配音时指定系统语音。".into()); }
            let sample = self.require("sample", sample_id)?;
            if string(&sample,"reference_text").trim().is_empty() { return Err("请先为参考声音填写准确的转录文本。".into()); }
            let mut seen = HashSet::new(); let mut providers = Vec::new();
            for key in ids {
                let key = key.as_str().ok_or("模型 ID 不正确。")?;
                if !seen.insert(key) { return Err("请勿重复选择模型。".into()); }
                let provider = self.require("provider",key)?;
                if provider["enabled"] != true { return Err("选择的模型已停用，请先启用。".into()); }
                if key == "f5-tts" && sample["duration_seconds"].as_f64().unwrap_or(0.0) > 12.0 { return Err("F5-TTS 的参考声音不能超过 12 秒。".into()); }
                providers.push(provider);
            }
            (sample, providers)
        };
        let texts = body["texts"].as_array().ok_or("请输入测试文本。")?;
        if narration.is_some() {
            if !(1..=60).contains(&texts.len()) { return Err("配音文案需要 1–60 段。".into()); }
        } else if texts.is_empty() || texts.len()>10 { return Err("测试文本需要 1–10 条。".into()); }
        let texts: Result<Vec<_>, _> = texts.iter().map(|value| value.as_str().map(str::trim).filter(|s| !s.is_empty() && s.chars().count()<=500).ok_or("每条文本需要 1–500 个字符。")).collect();
        let texts = texts?;
        if texts.iter().map(|s| s.chars().count()).sum::<usize>() > 3000 { return Err("测试文本总长度不能超过 3000 字。".into()); }
        let language = body["language"].as_str().unwrap_or("Chinese");
        if !["Chinese","English","Auto"].contains(&language) { return Err("目标语言不正确。".into()); }
        let seed = match body.get("seed") { Some(v) => v.as_u64().ok_or("随机种子需要非负整数。")?, None => 42 };
        let speed = match body.get("speed") { Some(v) => v.as_f64().ok_or("输出语速需要数字。")?, None => 1.0 };
        let repeats = match body.get("repeats") { Some(v) => v.as_u64().ok_or("重复次数需要整数。")?, None => 1 };
        if seed>2147483644 || !(0.5..=2.0).contains(&speed) || !(1..=3).contains(&repeats) { return Err("请检查随机种子、输出语速与重复次数。".into()); }
        if self.all("experiment")?.iter().filter(|e| active(e)).count() >= 10 { return Err("已有 10 个实验等待运行，请稍后添加。".into()); }
        let key = id();
        let directory = self.directory.join("audio").join("experiments").join(&key);
        fs::create_dir_all(&directory).map_err(err)?;
        let result = (|| {
            let reference_url = if system_voice.is_some() {
                String::new()
            } else {
                fs::copy(self.audio_path(&string(&sample,"audio_url"))?, directory.join("reference.wav")).map_err(err)?;
                format!("/api/audio/experiments/{key}/reference.wav")
            };
            let mut runs = Vec::new();
            for (text_index, text) in texts.iter().enumerate() { for repeat in 0..repeats { for provider in &providers {
                runs.push(json!({"id":id(),"provider_id":provider["id"],"provider_name":provider["name"],"text":text,"text_index":text_index,"repeat_index":repeat,"status":"queued","seed":seed+repeat,"speed":speed,"audio_url":null,"duration_seconds":null,"elapsed_seconds":null,"rtf":null,"error":null,"ratings":{"similarity":null,"naturalness":null,"clarity":null,"notes":""}}));
            } } }
            let snapshots: serde_json::Map<String, Value> = providers.into_iter().map(|p| (string(&p,"id"),p)).collect();
            let mut experiment = json!({"id":key,"name":name,"sample_id":sample["id"],"sample_name":sample["name"],"reference_text":sample["reference_text"],"reference_audio_url":reference_url,"created_at":now(),"status":"queued","language":language,"seed":seed,"speed":speed,"repeats":repeats,"provider_snapshots":snapshots,"runs":runs});
            if narration.is_some() { experiment["narration"] = body["narration"].clone(); }
            self.put("experiment", &experiment)?; self.wake.notify_one(); Ok(public(experiment))
        })();
        if result.is_err() { let _ = fs::remove_dir_all(directory); }
        result
    }

    fn rate(&self, key: &str, body: &Value) -> Result<Value, String> {
        let mut ratings = json!({"similarity":null,"naturalness":null,"clarity":null,"notes":""});
        for dimension in ["similarity","naturalness","clarity"] {
            if let Some(value) = body.get(dimension).filter(|v| !v.is_null()) {
                let number = value.as_u64().filter(|n| (1..=5).contains(n)).ok_or("评分需要 1–5 的整数或留空。")?; ratings[dimension] = number.into();
            }
        }
        if let Some(notes) = body.get("notes") { let notes = notes.as_str().ok_or("备注需要文本。")?; if notes.chars().count()>2000 { return Err("备注不能超过 2000 字。".into()); } ratings["notes"] = notes.into(); }
        for mut experiment in self.all("experiment")? {
            if let Some(run) = experiment["runs"].as_array_mut().and_then(|runs| runs.iter_mut().find(|r| r["id"] == key)) {
                if run["status"] != "completed" { return Err("只有成功生成的音频可以评分。".into()); }
                run["ratings"] = ratings; let result = run.clone(); self.put("experiment", &experiment)?; return Ok(result);
            }
        }
        Err("找不到这条生成结果。".into())
    }

    fn export(&self, key: &str) -> Result<Value, String> {
        let experiment = self.require("experiment", key)?;
        let header = ["experiment_id","experiment","created_at","sample","reference_text","language","provider","model_id","text_index","repeat_index","text","seed","speed","status","duration_seconds","elapsed_seconds","rtf","similarity","naturalness","clarity","notes","error"];
        let mut csv = format!("\u{feff}{}\r\n", header.join(","));
        for run in experiment["runs"].as_array().ok_or("实验记录已损坏")? {
            let fields = vec![&experiment["id"],&experiment["name"],&experiment["created_at"],&experiment["sample_name"],&experiment["reference_text"],&experiment["language"],&run["provider_name"],&experiment["provider_snapshots"][string(run,"provider_id")]["model_id"],&run["text_index"],&run["repeat_index"],&run["text"],&run["seed"],&run["speed"],&run["status"],&run["duration_seconds"],&run["elapsed_seconds"],&run["rtf"],&run["ratings"]["similarity"],&run["ratings"]["naturalness"],&run["ratings"]["clarity"],&run["ratings"]["notes"],&run["error"]];
            csv.push_str(&fields.into_iter().map(csv_field).collect::<Vec<_>>().join(",")); csv.push_str("\r\n");
        }
        Ok(json!({"filename":format!("voiceshow-{key}.csv"),"content":csv}))
    }

    fn worker(&self) {
        while !self.stopping.load(Ordering::Acquire) {
            let key = {
                let guard = match self.gate.lock() { Ok(g) => g, Err(_) => return };
                let next = self.all("experiment").unwrap_or_default().into_iter().rev().find(|e| e["status"] == "queued");
                match next {
                    Some(experiment) => Some(string(&experiment,"id")),
                    None => { let _ = self.wake.wait_timeout(guard,Duration::from_secs(1)); None }
                }
            };
            if let Some(key) = key {
                if let Err(message) = self.execute(&key) {
                    if let Ok(_guard) = self.gate.lock() { if let Ok(mut experiment) = self.require("experiment",&key) { if active(&experiment) {
                        experiment["status"] = "failed".into();
                        if let Some(runs) = experiment["runs"].as_array_mut() { for run in runs { if active(run) { run["status"] = "failed".into(); run["error"] = message.clone().into(); } } }
                        let _ = self.put("experiment",&experiment);
                    } } }
                }
            }
        }
    }

    fn execute(&self, key: &str) -> Result<(), String> {
        let original = {
            let _guard = self.gate.lock().map_err(err)?;
            let mut experiment = self.require("experiment",key)?;
            if experiment["status"] != "queued" || self.stopping.load(Ordering::Acquire) { return Ok(()); }
            // This worker is serial. Only a cancellation of a running job can
            // interrupt the current system voice, never one waiting in line.
            self.cancel_speech.store(false, Ordering::Release);
            experiment["status"] = "running".into(); self.put("experiment", &experiment)?; experiment
        };
        let system_voice = Narration::parse(&original)?.and_then(|n| n.system_voice);
        for pending in original["runs"].as_array().ok_or("实验记录已损坏")? {
            let (output_url, output_path) = {
                let _guard = self.gate.lock().map_err(err)?;
                let Some(mut experiment) = self.get("experiment",key)? else { return Ok(()); };
                if !active(&experiment) || self.stopping.load(Ordering::Acquire) { return Ok(()); }
                let run_index = experiment["runs"].as_array().unwrap().iter().position(|r| r["id"] == pending["id"]).ok_or("生成任务已丢失")?;
                if experiment["runs"][run_index]["status"] != "queued" { continue; }
                experiment["runs"][run_index]["status"] = "running".into();
                let run = &experiment["runs"][run_index];
                let output_url = format!("/api/audio/experiments/{key}/{}.wav",string(run,"id"));
                let output_path = self.audio_path(&output_url)?;
                self.put("experiment", &experiment)?;
                (output_url, output_path)
            };
            let started = Instant::now();
            let text = string(pending,"text");
            let speed = pending["speed"].as_f64().unwrap_or(1.0);
            let result = if let Some(voice) = system_voice {
                self.speak(voice, &text, speed, &output_path)
            } else {
                let request = GenerateRequest {
                    reference_path: self.audio_path(&string(&original,"reference_audio_url"))?,
                    reference_text: string(&original,"reference_text"),
                    language: string(&original,"language"),
                    seed: pending["seed"].as_u64().unwrap_or(42),
                    text, speed, output_path: output_path.clone(),
                };
                self.runtime.generate(&string(pending,"provider_id"), request)
            }.and_then(|_| inspect_wav(&output_path));
            let elapsed = started.elapsed().as_secs_f64();
            let _guard = self.gate.lock().map_err(err)?;
            let Some(mut experiment) = self.get("experiment",key)? else { let _=fs::remove_file(output_path); return Ok(()); };
            if !active(&experiment) || self.stopping.load(Ordering::Acquire) { let _=fs::remove_file(output_path); return Ok(()); }
            let run = experiment["runs"].as_array_mut().unwrap().iter_mut().find(|r| r["id"] == pending["id"]).ok_or("生成任务已丢失")?;
            run["elapsed_seconds"] = json!(rounded(elapsed,1000.0));
            match result {
                Ok((duration,_)) => { run["status"]="completed".into();run["audio_url"]=output_url.into();run["duration_seconds"]=json!(duration);run["rtf"]=json!(rounded(elapsed/duration,10000.0)); },
                Err(message) => { run["status"]="failed".into();run["error"]=message.into();let _=fs::remove_file(output_path); },
            }
            self.put("experiment",&experiment)?;
        }
        let _guard = self.gate.lock().map_err(err)?;
        if let Some(mut experiment) = self.get("experiment",key)? { if active(&experiment) {
            let runs=experiment["runs"].as_array().ok_or("实验记录已损坏")?;
            let success=runs.iter().filter(|r| r["status"]=="completed").count();
            experiment["status"]=if success==runs.len(){"completed"}else if success>0{"partial"}else{"failed"}.into();
            self.put("experiment",&experiment)?;
        } }
        Ok(())
    }

    pub fn shutdown(&self) {
        if self.stopping.swap(true,Ordering::AcqRel) { return; }
        self.wake.notify_all();
        if let Ok(_guard)=self.gate.lock() { if let Ok(experiments)=self.all("experiment") { for mut experiment in experiments { if active(&experiment) {
            experiment["status"]="cancelled".into();
            if let Some(runs)=experiment["runs"].as_array_mut() { for run in runs { if active(run) {run["status"]="cancelled".into();run["error"]="应用已关闭，任务已停止。".into();} } }
            let _=self.put("experiment",&experiment);
        } } } }
        // Wait for any interrupted say/FFmpeg process to be reaped before returning.
        drop(self.speech_gate.lock());
        self.runtime.shutdown();
    }
}

fn rounded(value:f64, scale:f64)->f64 {(value*scale).round()/scale}
fn inspect_wav(path:&Path)->Result<(f64,u32),String> {
    let metadata=fs::metadata(path).map_err(|_|"模型未返回音频。")?;
    if metadata.len()>64*1024*1024 {return Err("模型返回的音频超过 64 MB。".into());}
    let mut wav=hound::WavReader::open(path).map_err(|_|"模型返回的内容不是有效 WAV。")?;
    let spec=wav.spec();
    if spec.channels==0 || spec.channels>8 || !(8000..=192000).contains(&spec.sample_rate) || wav.duration()==0 {return Err("WAV 参数或时长无效。".into());}
    let duration=wav.duration() as f64/spec.sample_rate as f64;
    // Reading every sample verifies truncated payloads, not just a plausible header.
    if spec.sample_format==hound::SampleFormat::Float {for sample in wav.samples::<f32>() {if !sample.map_err(err)?.is_finite(){return Err("WAV 包含无效数据。".into());}}}
    else {for sample in wav.samples::<i32>() {sample.map_err(err)?;}}
    Ok((rounded(duration,1000.0),spec.sample_rate))
}
fn csv_field(value:&Value)->String {
    let mut value=if value.is_null(){String::new()}else if let Some(text)=value.as_str(){text.to_owned()}else{value.to_string()};
    if value.trim_start().starts_with(['=','+','-','@']) {value.insert(0,'\'');}
    format!("\"{}\"",value.replace('"',"\"\""))
}

#[cfg(test)]
mod tests {
    use super::*;
    struct MockRuntime { delay:Duration, calls:Mutex<Vec<String>> }
    impl ModelRuntime for MockRuntime {
        fn health(&self,_:&str)->Result<Value,String>{Ok(json!({"status":"ready","available":true}))}
        fn generate(&self,provider:&str,r:GenerateRequest)->Result<(),String>{self.calls.lock().unwrap().push(provider.into());thread::sleep(self.delay);write_wave(&r.output_path,1.0);Ok(())}
        fn stop(&self,_:&str)->Result<(),String>{Ok(())}
        fn shutdown(&self){}
    }
    fn write_wave(path:&Path,seconds:f64){
        let mut wave=hound::WavWriter::create(path,hound::WavSpec{channels:1,sample_rate:24000,bits_per_sample:16,sample_format:hound::SampleFormat::Int}).unwrap();
        for i in 0..(24000.0*seconds) as usize{wave.write_sample(((i as f64*440.0*std::f64::consts::TAU/24000.0).sin()*8000.0) as i16).unwrap();}wave.finalize().unwrap();
    }
    fn app(delay:Duration)->(tempfile::TempDir,Arc<Core>,Arc<MockRuntime>){
        let directory=tempfile::tempdir().unwrap();let runtime=Arc::new(MockRuntime{delay,calls:Mutex::new(Vec::new())});
        let ffmpeg=if Path::new("/opt/homebrew/bin/ffmpeg").exists(){PathBuf::from("/opt/homebrew/bin/ffmpeg")}else{PathBuf::from("ffmpeg")};
        let app=Core::new(directory.path().to_owned(),ffmpeg,runtime.clone()).unwrap();(directory,app,runtime)
    }
    fn upload(app:&Core)->Value{let path=app.directory.join("fixture.wav");write_wave(&path,3.0);app.request("POST","/samples",json!({"name":"参考声音","reference_text":"你好，欢迎。","filename":"fixture.wav","file_base64":STANDARD.encode(fs::read(path).unwrap())})).unwrap()}
    fn experiment(app:&Core,sample:&Value)->Value{app.request("POST","/experiments",json!({"name":"=SUM(A1)","sample_id":sample["id"],"provider_ids":["qwen3-0.6b","qwen3-1.7b"],"texts":["你好。"],"language":"Chinese","seed":42,"speed":1.0,"repeats":1})).unwrap()}
    fn wait(app:&Core,key:&str)->Value{let started=Instant::now();loop{let value=app.request("GET",&format!("/experiments/{key}"),Value::Null).unwrap();if !active(&value){return value;}assert!(started.elapsed()<Duration::from_secs(10));thread::sleep(Duration::from_millis(20));}}
    fn system_script() -> Value {
        json!({
            "name":"一段配音", "sample_id":"", "provider_ids":["macos"], "texts":["早上好，欢迎收听今天的天气预报。"],
            "narration":{"pause_ms":350,"system_voice":"Tingting"}
        })
    }
    #[test]
    fn narration_validates_voice_and_segment_limits() {
        let (_dir, app, _) = app(Duration::ZERO);
        for changes in [
            json!({"sample_id":"not-empty"}), json!({"provider_ids":["qwen3-0.6b"]}),
            json!({"provider_ids":["macos","qwen3-0.6b"]}), json!({"repeats":2}),
            json!({"texts":[]}), json!({"texts":vec!["段";61]}),
            json!({"texts":["字".repeat(501)]}), json!({"texts":vec!["字".repeat(500);7]}),
            json!({"narration":{"pause_ms":500}}),
            json!({"narration":{"pause_ms":500,"system_voice":"unknown"}}),
            json!({"narration":{"pause_ms":2001,"system_voice":"Tingting"}}),
            json!({"narration":{"pause_ms":0.1,"system_voice":"Tingting"}}),
            json!({"narration":{"pause_ms":-1,"system_voice":"Tingting"}}),
        ] {
            let mut body = system_script();
            body.as_object_mut().unwrap().extend(changes.as_object().unwrap().clone());
            assert!(app.request("POST", "/experiments", body).is_err(), "{changes}");
        }
        assert!(app.all("experiment").unwrap().is_empty());
        app.shutdown();
    }
    #[test]
    fn narration_keeps_reference_and_allows_sixty_segments_only_in_narration_mode() {
        let (_dir, app, runtime) = app(Duration::ZERO);
        let sample = upload(&app);
        let mut body = json!({"name":"长文", "sample_id":sample["id"], "provider_ids":["qwen3-0.6b"], "texts":vec!["字".repeat(50);60]});
        assert!(app.request("POST", "/experiments", body.clone()).is_err());
        body["narration"] = json!({"pause_ms":2000});
        let exp = app.request("POST", "/experiments", body).unwrap();
        let result = wait(&app, &string(&exp,"id"));
        assert_eq!(result["status"], "completed");
        assert_eq!(result["narration"], json!({"pause_ms":2000}));
        assert_eq!(result["runs"][59]["text_index"], 59);
        assert_eq!(runtime.calls.lock().unwrap().len(), 60);
        assert!(app.audio_path(&string(&result, "reference_audio_url")).unwrap().is_file());
        app.shutdown();
    }
    #[test]
    fn narration_cancel_only_interrupts_its_own_job() {
        let (_dir, app, runtime) = app(Duration::ZERO);
        let sample = upload(&app);
        // Block precisely before the worker could launch a real speech process.
        let guard = app.speech_gate.lock().unwrap();
        let first = app.request("POST", "/experiments", system_script()).unwrap();
        let key = string(&first, "id");
        let start = Instant::now();
        while app.require("experiment", &key).unwrap()["runs"][0]["status"] != "running" {
            assert!(start.elapsed() < Duration::from_secs(5));
            thread::sleep(Duration::from_millis(10));
        }
        let second = app.request("POST", "/experiments", system_script()).unwrap();
        let queued = string(&second, "id");
        app.request("POST", &format!("/experiments/{queued}/cancel"), Value::Null).unwrap();
        assert!(!app.cancel_speech.load(Ordering::Acquire));
        app.request("POST", &format!("/experiments/{key}/cancel"), Value::Null).unwrap();
        assert!(app.cancel_speech.load(Ordering::Acquire));
        drop(guard);
        let next = experiment_result(&app, &sample).unwrap();
        assert_eq!(wait(&app, &string(&next, "id"))["status"], "completed");
        assert_eq!(runtime.calls.lock().unwrap().len(), 1);
        for id in [key, queued] {
            assert_eq!(wait(&app, &id)["status"], "cancelled");
            let directory = app.directory.join("audio/experiments").join(id);
            assert_eq!(fs::read_dir(directory).unwrap().count(), 0);
        }
        app.shutdown();
    }
    #[cfg(target_os = "macos")]
    #[test]
    fn narration_system_voice_creates_real_pcm_without_reference_or_model() {
        let (_dir, app, runtime) = app(Duration::ZERO);
        assert_eq!(app.request("GET", "/health", Value::Null).unwrap()["system_voices"], true);
        let mut body = system_script();
        let mut duration = 0.0;
        for speed in [1.0, 1.5] {
            body["speed"] = json!(speed);
            let exp = app.request("POST", "/experiments", body.clone()).unwrap();
            let key = string(&exp, "id");
            let result = wait(&app, &key);
            let run = &result["runs"][0];
            assert_eq!(result["status"], "completed", "{run}");
            assert_eq!(result["narration"], body["narration"]);
            assert_eq!(result["sample_name"], "婷婷");
            assert_eq!(result["reference_audio_url"], "");
            assert_eq!(run["provider_id"], "macos");
            let path = app.audio_path(&string(run, "audio_url")).unwrap();
            let mut wav = hound::WavReader::open(&path).unwrap();
            let spec = wav.spec();
            assert_eq!((spec.channels, spec.sample_rate, spec.bits_per_sample), (1, 24000, 16));
            assert!(wav.samples::<i16>().any(|s| s.unwrap().unsigned_abs() > 100));
            assert_eq!(fs::read_dir(path.parent().unwrap()).unwrap().count(), 1);
            let seconds = run["duration_seconds"].as_f64().unwrap();
            if speed == 1.0 { duration = seconds; }
            else { assert!((duration / seconds - speed).abs() < 0.1); }
            app.request("DELETE", &format!("/experiments/{key}"), Value::Null).unwrap();
            assert!(!path.exists());
        }
        assert!(runtime.calls.lock().unwrap().is_empty());
        assert!(app.all("sample").unwrap().is_empty());
        assert_eq!(app.all("provider").unwrap().len(), catalog().len());
        app.shutdown();
    }
    #[test]
    fn native_batch_persists_audio_scores_and_reference_snapshot(){
        let (_dir,app,runtime)=app(Duration::from_millis(10));let sample=upload(&app);let exp=experiment(&app,&sample);let key=string(&exp,"id");let result=wait(&app,&key);
        assert_eq!(result["status"],"completed");assert_eq!(runtime.calls.lock().unwrap().len(),2);assert_eq!(result["runs"][0]["duration_seconds"],1.0);
        let run=&result["runs"][0];assert!(run["ratings"]["similarity"].is_null());
        app.request("PATCH",&format!("/runs/{}/ratings",string(run,"id")),json!({"similarity":5,"naturalness":4,"clarity":3,"notes":"=danger"})).unwrap();
        let csv=app.request("GET",&format!("/experiments/{key}/export"),Value::Null).unwrap();let content=csv["content"].as_str().unwrap();assert!(content.contains("'=SUM(A1)"));assert!(content.contains("你好，欢迎。"));
        app.request("DELETE",&format!("/samples/{}",string(&sample,"id")),Value::Null).unwrap();assert!(app.audio_path(&string(&result,"reference_audio_url")).unwrap().exists());
        let url = string(run, "audio_url");
        let bytes = app.read_audio(&url).unwrap();
        assert!(bytes.starts_with(b"RIFF"));
        assert_eq!(bytes, fs::read(app.audio_path(&url).unwrap()).unwrap());
        app.shutdown();
    }
    #[test]
    fn cancelled_work_cannot_overwrite_state_or_leave_output(){
        let (_dir,app,runtime)=app(Duration::from_millis(200));let sample=upload(&app);let exp=experiment(&app,&sample);let key=string(&exp,"id");
        while runtime.calls.lock().unwrap().is_empty(){thread::sleep(Duration::from_millis(10));}
        app.request("POST",&format!("/experiments/{key}/cancel"),Value::Null).unwrap();thread::sleep(Duration::from_millis(300));
        let result=wait(&app,&key);assert_eq!(result["status"],"cancelled");assert_eq!(runtime.calls.lock().unwrap().len(),1);assert!(result["runs"].as_array().unwrap().iter().all(|r|r["audio_url"].is_null()));
        assert_eq!(fs::read_dir(app.directory.join("audio").join("experiments").join(key)).unwrap().count(),1);app.shutdown();
    }
    #[test]
    fn invalid_input_and_path_traversal_are_rejected(){
        let (_dir,app,_runtime)=app(Duration::ZERO);
        for url in ["/api/audio/../voiceshow.sqlite3", "/api/audio/../private.wav", "https://example.com/clip.wav", "/etc/hosts"] {
            assert!(app.read_audio(url).is_err());
        }
        let sample=upload(&app);assert!(app.request("POST","/experiments",json!({"name":"x","sample_id":sample["id"],"provider_ids":["qwen3-0.6b"],"texts":["x"],"speed":3})).is_err());
        app.request("PUT","/providers/qwen3-0.6b",json!({"enabled":false})).unwrap();assert!(experiment_result(&app,&sample).is_err());app.shutdown();
    }
    #[test]
    fn browser_webm_without_duration_is_decoded_before_validation(){
        let (_dir,app,_runtime)=app(Duration::ZERO);let path=app.directory.join("browser-reference.wav");write_wave(&path,3.0);
        let output=Command::new(&app.ffmpeg).args(["-v","error","-i"]).arg(&path).args(["-c:a","libopus","-f","webm","pipe:1"]).output().unwrap();assert!(output.status.success());
        let sample=app.request("POST","/samples",json!({"name":"浏览器录音","reference_text":"测试。","filename":"recording.webm","file_base64":STANDARD.encode(output.stdout)})).unwrap();
        assert!((sample["duration_seconds"].as_f64().unwrap()-3.0).abs()<0.02);app.shutdown();
    }
    #[test]
    fn legacy_database_records_and_interrupted_jobs_are_preserved(){
        let dir=tempfile::tempdir().unwrap();let db=Connection::open(dir.path().join("voiceshow.sqlite3")).unwrap();
        db.execute("CREATE TABLE documents(kind TEXT NOT NULL,id TEXT NOT NULL,body TEXT NOT NULL,PRIMARY KEY(kind,id))",[]).unwrap();
        let sample=json!({"id":"old-sample","name":"旧声音","reference_text":"旧文本","audio_url":"/api/audio/samples/old.wav","duration_seconds":3.0,"sample_rate":24000});
        let old=json!({"id":"old-experiment","status":"running","name":"旧实验","runs":[{"id":"one","status":"completed","ratings":{"similarity":4}},{"id":"two","status":"running","audio_url":null}]});
        for (kind,key,value) in [("sample","old-sample",sample.clone()),("experiment","old-experiment",old)] {db.execute("INSERT INTO documents VALUES(?,?,?)",params![kind,key,value.to_string()]).unwrap();}
        drop(db);
        let runtime=Arc::new(MockRuntime{delay:Duration::ZERO,calls:Mutex::new(Vec::new())});let app=Core::new(dir.path().to_owned(),"ffmpeg".into(),runtime).unwrap();
        assert_eq!(app.request("GET","/samples",Value::Null).unwrap()[0],sample);
        let recovered=app.request("GET","/experiments/old-experiment",Value::Null).unwrap();assert_eq!(recovered["status"],"partial");assert_eq!(recovered["runs"][0]["ratings"]["similarity"],4);assert_eq!(recovered["runs"][1]["status"],"failed");app.shutdown();
    }
    fn experiment_result(app:&Core,sample:&Value)->Result<Value,String>{app.request("POST","/experiments",json!({"name":"x","sample_id":sample["id"],"provider_ids":["qwen3-0.6b"],"texts":["x"]}))}
}
