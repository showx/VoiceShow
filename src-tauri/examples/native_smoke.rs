//! Real packaged-runtime integration check; never writes to the user's library.
use base64::{engine::general_purpose::STANDARD, Engine};
use serde_json::{json, Value};
use std::{path::PathBuf, sync::Arc, time::{Duration, Instant}};
use voiceshow_desktop::{core::Core, models::{ModelManager, RuntimeConfig}};

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let runtime = std::fs::canonicalize(PathBuf::from(args.get(1).expect("runtime directory"))).unwrap();
    let reference = PathBuf::from(args.get(2).expect("reference WAV"));
    let temp = tempfile::tempdir().unwrap();
    let models = Arc::new(ModelManager::new(RuntimeConfig {
        project_root: runtime.clone(), python_mlx: runtime.join("python-mlx/bin/python3"),
        python_f5: runtime.join("python-f5/bin/python3"), ffmpeg: runtime.join("bin/ffmpeg"),
    }, temp.path().join("logs")));
    let core = Core::new(temp.path().to_path_buf(), runtime.join("bin/ffmpeg"), models).unwrap();
    let sample = core.request("POST", "/samples", json!({
        "name":"原生链路验证 · 系统合成参考", "filename":"reference.wav",
        "reference_text":"你好，欢迎来到声音实验室。今天我们一起测试不同声音的表现。",
        "file_base64":STANDARD.encode(std::fs::read(reference).unwrap()),
    })).unwrap();
    let experiment = core.request("POST", "/experiments", json!({
        "name":"Rust 原生双模型验证", "sample_id": sample["id"],
        "provider_ids":["qwen3-0.6b","qwen3-1.7b"],
        "texts":["你好，这是 Rust 桌面应用直接生成的测试声音。"],
        "language":"Chinese","seed":42,"speed":1.0,"repeats":1,
    })).unwrap();
    let path = format!("/experiments/{}", experiment["id"].as_str().unwrap());
    let started = Instant::now();
    let result = loop {
        let result = core.request("GET", &path, Value::Null).unwrap();
        if !matches!(result["status"].as_str(), Some("queued" | "running")) { break result; }
        assert!(started.elapsed() < Duration::from_secs(900), "generation timed out");
        std::thread::sleep(Duration::from_millis(300));
    };
    core.shutdown();
    assert_eq!(result["status"], "completed", "{result:#}");
    for run in result["runs"].as_array().unwrap() {
        assert!(run["duration_seconds"].as_f64().unwrap() > 0.);
        assert!(run["ratings"]["similarity"].is_null());
        println!("{}: {} seconds, {} seconds elapsed", run["provider_name"],run["duration_seconds"],run["elapsed_seconds"]);
    }
    let export = core.request("GET", &(path + "/export"), Value::Null).unwrap();
    assert!(export["content"].as_str().unwrap().contains("reference_text"));
    println!("PASS: packaged Python/MLX + bundled FFmpeg + native Rust queue + both Qwen models, no HTTP.");
}
