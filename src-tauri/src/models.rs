//! App-owned model processes. No HTTP ports or independently started servers.
use crate::core::{GenerateRequest, ModelRuntime};
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    fs::{self, OpenOptions},
    io::{BufRead, BufReader, Write},
    path::{Path, PathBuf},
    process::{Child, ChildStdin, Command, Stdio},
    sync::{atomic::{AtomicBool, AtomicU64, Ordering}, mpsc, Arc, Mutex, MutexGuard, TryLockError},
    thread,
    time::Duration,
};

#[derive(Clone)]
pub struct RuntimeConfig {
    pub project_root: PathBuf,
    pub python_mlx: PathBuf,
    pub python_f5: PathBuf,
    pub ffmpeg: PathBuf,
}

struct ModelSpec {
    engine: &'static str,
    model_id: &'static str,
    f5: bool,
}

fn specification(provider_id: &str) -> Result<ModelSpec, String> {
    match provider_id {
        "qwen3-0.6b" => Ok(ModelSpec { engine: "qwen", model_id: "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-4bit", f5: false }),
        "qwen3-1.7b" => Ok(ModelSpec { engine: "qwen", model_id: "mlx-community/Qwen3-TTS-12Hz-1.7B-Base-4bit", f5: false }),
        "f5-tts" => Ok(ModelSpec { engine: "f5", model_id: "F5TTS_v1_Base", f5: true }),
        _ => Err("找不到这个模型。".into()),
    }
}

/// Process control has its own lock: stopping never waits for a blocked reply.
struct ProcessControl {
    child: Mutex<Child>,
}

impl ProcessControl {
    fn alive(&self) -> bool {
        self.child.lock().ok().and_then(|mut child| child.try_wait().ok()).is_some_and(|status| status.is_none())
    }

    fn terminate(&self) {
        if let Ok(mut child) = self.child.lock() {
            if matches!(child.try_wait(), Ok(None)) {
                #[cfg(unix)]
                unsafe {
                    // Each worker starts a new process group. This also collects
                    // FFmpeg children if the app closes during normalization.
                    libc::kill(-(child.id() as libc::pid_t), libc::SIGKILL);
                }
                #[cfg(not(unix))]
                let _ = child.kill();
                // Fallback also covers a worker that failed before group setup.
                let _ = child.kill();
                let _ = child.wait();
            }
        }
    }
}

struct Channel {
    input: ChildStdin,
    output: mpsc::Receiver<Result<String, String>>,
}

struct Worker {
    process: Arc<ProcessControl>,
    channel: Mutex<Channel>,
}

impl Worker {
    fn request(&self, payload: Value, timeout: Duration) -> Result<Value, String> {
        let channel = self.channel.lock().map_err(|_| "模型通信状态异常，请重新启动应用。".to_string())?;
        self.request_with_channel(channel, payload, timeout)
    }

    fn request_with_channel(&self, mut channel: MutexGuard<'_, Channel>, payload: Value, timeout: Duration) -> Result<Value, String> {
        let expected_id = payload["id"].clone();
        let line = serde_json::to_vec(&payload).map_err(|error| error.to_string())?;
        channel.input.write_all(&line).and_then(|_| channel.input.write_all(b"\n")).and_then(|_| channel.input.flush())
            .map_err(|_| "模型进程已退出，请重试生成；详细原因可查看模型日志。".to_string())?;
        let raw = match channel.output.recv_timeout(timeout) {
            Ok(Ok(line)) => line,
            Ok(Err(error)) => return Err(error),
            Err(mpsc::RecvTimeoutError::Timeout) => {
                self.process.terminate();
                return Err("模型响应超时，进程已停止。首次下载可能较慢，请检查网络后重试。".into());
            }
            Err(_) => return Err("模型进程已退出，请查看应用数据目录中的模型日志。".into()),
        };
        let response: Value = serde_json::from_str(&raw).map_err(|_| {
            self.process.terminate();
            "模型返回了无法读取的结果，请查看模型日志。".to_string()
        })?;
        if response["id"] != expected_id {
            self.process.terminate();
            return Err("模型响应与请求不匹配，已停止进程以避免错误记录。".into());
        }
        if response["ok"].as_bool() != Some(true) {
            return Err(response["error"].as_str().unwrap_or("模型生成失败，请查看模型日志。").to_string());
        }
        Ok(response)
    }
}

impl Drop for Worker {
    fn drop(&mut self) { self.process.terminate(); }
}

pub struct ModelManager {
    config: RuntimeConfig,
    logs_dir: PathBuf,
    workers: Mutex<HashMap<String, Arc<Worker>>>,
    next_request: AtomicU64,
    closing: AtomicBool,
}

impl ModelManager {
    pub fn new(config: RuntimeConfig, logs_dir: PathBuf) -> Self {
        Self { config, logs_dir, workers: Mutex::new(HashMap::new()), next_request: AtomicU64::new(1), closing: AtomicBool::new(false) }
    }

    fn worker(&self, provider_id: &str) -> Result<Arc<Worker>, String> {
        if self.closing.load(Ordering::SeqCst) { return Err("应用正在关闭。".into()); }
        let mut workers = self.workers.lock().map_err(|_| "模型管理状态异常。".to_string())?;
        if self.closing.load(Ordering::SeqCst) { return Err("应用正在关闭。".into()); }
        if let Some(worker) = workers.get(provider_id) {
            if worker.process.alive() { return Ok(Arc::clone(worker)); }
        }
        let worker = Arc::new(self.spawn(provider_id)?);
        workers.insert(provider_id.to_string(), Arc::clone(&worker));
        Ok(worker)
    }

    fn spawn(&self, provider_id: &str) -> Result<Worker, String> {
        let spec = specification(provider_id)?;
        let python = if spec.f5 { &self.config.python_f5 } else { &self.config.python_mlx };
        if !python.is_file() {
            return Err(if spec.f5 { "F5 模型运行环境尚未安装，请先按项目说明安装 F5；Qwen 模型可以直接使用。" } else { "找不到随应用提供的 Qwen 运行环境，请重新安装完整的 VoiceShow 应用。" }.into());
        }
        if !self.config.ffmpeg.is_file() { return Err("找不到音频处理组件 FFmpeg，请重新安装完整应用。".into()); }
        if !self.config.project_root.join("model_bridge/worker.py").is_file() { return Err("应用缺少模型运行文件，请重新安装完整应用。".into()); }
        fs::create_dir_all(&self.logs_dir).map_err(|error| format!("无法创建模型日志目录：{error}"))?;
        let log_path = self.logs_dir.join(format!("{provider_id}.log"));
        let log = OpenOptions::new().create(true).append(true).open(&log_path).map_err(|error| format!("无法打开模型日志：{error}"))?;
        let mut paths = vec![self.config.ffmpeg.parent().unwrap_or_else(|| Path::new("/usr/bin")).to_path_buf()];
        if let Some(path) = std::env::var_os("PATH") { paths.extend(std::env::split_paths(&path)); }
        paths.extend([PathBuf::from("/usr/bin"), PathBuf::from("/bin")]);
        let path = std::env::join_paths(paths).map_err(|error| error.to_string())?;
        let mut command = Command::new(python);
        command.args(["-u", "-m", "model_bridge.worker", "--engine", spec.engine, "--model", spec.model_id, "--parent-pid", &std::process::id().to_string()])
            .current_dir(&self.config.project_root)
            .env("PATH", path)
            .env("PYTHONPATH", &self.config.project_root)
            .env_remove("PYTHONHOME")
            // A signed .app must stay unchanged after running the workers.
            .env("PYTHONDONTWRITEBYTECODE", "1")
            .env("PYTHONUNBUFFERED", "1")
            .env("PYTHONUTF8", "1")
            .env("PYTORCH_ENABLE_MPS_FALLBACK", "1")
            .env("TOKENIZERS_PARALLELISM", "false")
            .env("HF_HUB_DISABLE_TELEMETRY", "1")
            .stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::from(log));
        #[cfg(unix)]
        {
            use std::os::unix::process::CommandExt;
            command.process_group(0);
        }
        let mut child = command.spawn().map_err(|error| format!("无法启动本机模型：{error}"))?;
        let input = child.stdin.take().ok_or("无法建立模型输入通道。")?;
        let output = child.stdout.take().ok_or("无法建立模型输出通道。")?;
        let process = Arc::new(ProcessControl { child: Mutex::new(child) });
        let (sender, receiver) = mpsc::channel();
        thread::spawn(move || {
            for line in BufReader::new(output).lines() {
                let result = line.map_err(|error| format!("模型输出读取失败：{error}"));
                let failed = result.is_err();
                if sender.send(result).is_err() || failed { return; }
            }
            let _ = sender.send(Err("模型进程已结束。若非主动停止，请查看模型日志。".into()));
        });
        Ok(Worker { process, channel: Mutex::new(Channel { input, output: receiver }) })
    }

    fn id(&self) -> u64 { self.next_request.fetch_add(1, Ordering::Relaxed) }
}

impl ModelRuntime for ModelManager {
    fn health(&self, provider_id: &str) -> Result<Value, String> {
        let worker = self.worker(provider_id)?;
        let channel = match worker.channel.try_lock() {
            Ok(channel) => channel,
            Err(TryLockError::WouldBlock) => return Ok(json!({"ok":true,"available":true,"status":"busy","message":"模型正在生成，进程运行正常。"})),
            Err(TryLockError::Poisoned(_)) => return Err("模型通信状态异常，请重新启动应用。".into()),
        };
        // Retain the try_lock guard across the ping. Releasing and reacquiring
        // here would let inference win the race and block the UI's status call.
        let mut result = worker.request_with_channel(channel, json!({"id":self.id(),"command":"health"}), Duration::from_secs(30))?;
        if result["model_id"].as_str() != Some(specification(provider_id)?.model_id) {
            worker.process.terminate();
            return Err("运行中的模型身份不匹配。".into());
        }
        result["available"] = true.into();
        result["status"] = if result["loaded"].as_bool() == Some(true) { "loaded" } else { "ready" }.into();
        Ok(result)
    }

    fn generate(&self, provider_id: &str, request: GenerateRequest) -> Result<(), String> {
        let worker = self.worker(provider_id)?;
        let result = worker.request(json!({
            "id":self.id(), "command":"synthesize",
            "reference_path":request.reference_path, "reference_text":request.reference_text,
            "text":request.text,"language":request.language,"seed":request.seed,
            "speed":request.speed,"output_path":request.output_path,
        }), Duration::from_secs(900))?;
        if result["model_id"].as_str() != Some(specification(provider_id)?.model_id) {
            worker.process.terminate();
            return Err("生成结果的模型身份不匹配。".into());
        }
        Ok(())
    }

    fn stop(&self, provider_id: &str) -> Result<(), String> {
        specification(provider_id)?;
        let worker = self.workers.lock().map_err(|_| "模型管理状态异常。".to_string())?.remove(provider_id);
        if let Some(worker) = worker { worker.process.terminate(); }
        Ok(())
    }

    fn shutdown(&self) {
        self.closing.store(true, Ordering::SeqCst);
        if let Ok(mut workers) = self.workers.lock() {
            for (_, worker) in workers.drain() { worker.process.terminate(); }
        }
    }
}

impl Drop for ModelManager {
    fn drop(&mut self) { self.shutdown(); }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::time::Instant;
    use tempfile::TempDir;

    fn fixture() -> (TempDir, Arc<ModelManager>) {
        let directory = tempfile::tempdir().unwrap();
        fs::create_dir_all(directory.path().join("model_bridge")).unwrap();
        fs::write(directory.path().join("model_bridge/__init__.py"), "").unwrap();
        // A real child process, but no downloads or model inference in unit tests.
        fs::write(directory.path().join("model_bridge/worker.py"), r#"
import sys, json, os, time
from pathlib import Path
for line in sys.stdin:
    r = json.loads(line)
    if r['command'] == 'synthesize':
        Path('entered-generation').write_text('ready')
        time.sleep(60)
    print(json.dumps({'id':r['id'], 'ok':True, 'model_id':'mlx-community/Qwen3-TTS-12Hz-0.6B-Base-4bit','pid':os.getpid()}), flush=True)
"#).unwrap();
        let manager = Arc::new(ModelManager::new(RuntimeConfig {
            project_root: directory.path().to_path_buf(),
            python_mlx: PathBuf::from("/usr/bin/python3"),
            python_f5: directory.path().join("missing-f5-python"),
            ffmpeg: PathBuf::from("/usr/bin/true"),
        }, directory.path().join("logs")));
        (directory, manager)
    }

    fn alive(pid: u32) -> bool { unsafe { libc::kill(pid as libc::pid_t, 0) == 0 } }

    #[test]
    fn stop_reaps_child_and_next_request_restarts_it() {
        let (_directory, manager) = fixture();
        let first = manager.health("qwen3-0.6b").unwrap()["pid"].as_u64().unwrap() as u32;
        assert!(alive(first));
        manager.stop("qwen3-0.6b").unwrap();
        assert!(!alive(first), "stopped worker must be reaped");
        let next = manager.health("qwen3-0.6b").unwrap()["pid"].as_u64().unwrap() as u32;
        assert_ne!(first, next);
        assert!(alive(next));
        manager.shutdown();
        assert!(!alive(next));
        assert!(manager.health("qwen3-0.6b").is_err());
    }

    #[test]
    fn stop_interrupts_blocked_generation_without_waiting_for_channel_lock() {
        let (directory, manager) = fixture();
        let running = Arc::clone(&manager);
        let output = directory.path().join("output.wav");
        let reference = directory.path().join("reference.wav");
        let (sender, receiver) = mpsc::channel();
        thread::spawn(move || {
            let result = running.generate("qwen3-0.6b", GenerateRequest {
                reference_path: reference, reference_text: "测试".into(), text: "BLOCK".into(),
                language: "Chinese".into(), seed:42, speed:1.0, output_path: output,
            });
            sender.send(result).unwrap();
        });
        let deadline = Instant::now() + Duration::from_secs(5);
        while !directory.path().join("entered-generation").exists() && Instant::now() < deadline {
            thread::sleep(Duration::from_millis(20));
        }
        assert!(directory.path().join("entered-generation").exists());
        let health_started = Instant::now();
        assert_eq!(manager.health("qwen3-0.6b").unwrap()["status"], "busy");
        assert!(health_started.elapsed() < Duration::from_secs(1));
        manager.stop("qwen3-0.6b").unwrap();
        assert!(receiver.recv_timeout(Duration::from_secs(2)).expect("stop must unblock inference").is_err());
        assert!(manager.health("qwen3-0.6b").is_ok());
    }

    #[test]
    fn protocol_timeout_kills_and_reaps_worker() {
        let (_directory, manager) = fixture();
        let pid = manager.health("qwen3-0.6b").unwrap()["pid"].as_u64().unwrap() as u32;
        let worker = manager.worker("qwen3-0.6b").unwrap();
        let result = worker.request(json!({"id":99,"command":"synthesize"}), Duration::from_millis(50));
        assert!(result.unwrap_err().contains("超时"));
        assert!(!alive(pid));
    }

    #[test]
    fn unavailable_f5_reports_missing_environment() {
        let (_directory, manager) = fixture();
        assert!(manager.health("f5-tts").unwrap_err().contains("尚未安装"));
        assert!(manager.health("unknown-model").is_err());
    }
}
