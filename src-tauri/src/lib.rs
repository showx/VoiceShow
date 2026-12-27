pub mod core;
pub mod models;

use std::{path::{Path, PathBuf}, sync::Arc};
use serde_json::Value;
use tauri::Manager;
use tauri_plugin_dialog::DialogExt;
use crate::core::Core;
use crate::models::{ModelManager, RuntimeConfig};

#[tauri::command]
async fn desktop_api(state: tauri::State<'_, Arc<Core>>, method: String, path: String, body: Option<Value>) -> Result<Value, String> {
    let core = state.inner().clone();
    tauri::async_runtime::spawn_blocking(move || core.request(&method, &path, body.unwrap_or(Value::Null)))
        .await.map_err(|e| e.to_string())?
}

#[tauri::command]
async fn read_audio(state: tauri::State<'_, Arc<Core>>, path: String) -> Result<tauri::ipc::Response, String> {
    let core = state.inner().clone();
    tauri::async_runtime::spawn_blocking(move || core.read_audio(&path).map(tauri::ipc::Response::new))
        .await.map_err(|e| e.to_string())?
}

#[tauri::command]
async fn export_experiment(app: tauri::AppHandle, state: tauri::State<'_, Arc<Core>>, id: String) -> Result<Option<String>, String> {
    let core = state.inner().clone();
    tauri::async_runtime::spawn_blocking(move || {
        let export = core.request("GET", &format!("/experiments/{id}/export"), Value::Null)?;
        let filename = export["filename"].as_str().ok_or("无效的导出文件名")?;
        let content = export["content"].as_str().ok_or("无效的导出内容")?;
        let Some(path) = app.dialog().file().add_filter("CSV 表格", &["csv"]).set_file_name(filename).blocking_save_file() else { return Ok(None) };
        let path = path.into_path().map_err(|e| e.to_string())?;
        std::fs::write(&path, content).map_err(|e| format!("无法保存：{e}"))?;
        Ok(Some(path.to_string_lossy().to_string()))
    }).await.map_err(|e| e.to_string())?
}

#[tauri::command]
async fn save_narration(app: tauri::AppHandle, state: tauri::State<'_, Arc<Core>>, request: tauri::ipc::Request<'_>) -> Result<Option<String>, String> {
    // Use the exact bytes the user previewed, without encoding a long track as JSON.
    let tauri::ipc::InvokeBody::Raw(data) = request.body() else { return Err("缺少配音文件。".into()) };
    let header = |key| request.headers().get(key).and_then(|h| h.to_str().ok()).unwrap_or_default();
    let id = header("x-narration-id");
    if id.len() != 32 || !id.bytes().all(|c| c.is_ascii_hexdigit()) { return Err("无效的配音记录。".into()); }
    let (ext, label) = match header("x-format") {
        "wav" if data.len() <= 64 * 1024 * 1024 && data.starts_with(b"RIFF") && data.get(8..12) == Some(b"WAVE") => ("wav", "WAV 音频"),
        "srt" if !data.is_empty() && data.len() <= 128 * 1024 && std::str::from_utf8(data).is_ok() => ("srt", "SRT 字幕"),
        _ => return Err("导出文件格式或大小不正确。".into()),
    };
    let core = state.inner().clone();
    let id = id.to_owned();
    let bytes = data.clone();
    tauri::async_runtime::spawn_blocking(move || {
        let record = core.request("GET", &format!("/experiments/{id}"), Value::Null)?;
        let title = record["name"].as_str().unwrap_or("配音").replace(['/', ':', '\\', '\0'], "_");
        let filename = format!("{}-{}.{ext}", title.trim_start_matches('.'), &id[..6]);
        let Some(path) = app.dialog().file().add_filter(label, &[ext]).set_file_name(filename).blocking_save_file() else { return Ok(None) };
        let path = path.into_path().map_err(|e| e.to_string())?;
        std::fs::write(&path, bytes).map_err(|e| format!("无法保存：{e}"))?;
        Ok(Some(path.to_string_lossy().into_owned()))
    }).await.map_err(|e| e.to_string())?
}

#[tauri::command]
async fn open_model_docs(state: tauri::State<'_, Arc<Core>>, provider_id: String) -> Result<(), String> {
    let providers = state.request("GET", "/providers", Value::Null)?;
    let provider = providers.as_array().and_then(|items| items.iter().find(|p| p["id"] == provider_id)).ok_or("未知模型")?;
    let url = provider["docs_url"].as_str().ok_or("无模型文档")?;
    if !url.starts_with("https://github.com/") && !url.starts_with("https://huggingface.co/") { return Err("不支持此文档地址。".into()); }
    std::process::Command::new("/usr/bin/open").arg(url).spawn().map_err(|e| e.to_string())?;
    Ok(())
}

fn copy_directory(from: &Path, to: &Path) -> std::io::Result<()> {
    std::fs::create_dir_all(to)?;
    for entry in std::fs::read_dir(from)? {
        let entry = entry?;
        if entry.file_type()?.is_symlink() { continue; }
        let target = to.join(entry.file_name());
        if entry.file_type()?.is_dir() { copy_directory(&entry.path(), &target)?; }
        else { std::fs::copy(entry.path(), target)?; }
    }
    Ok(())
}

fn configure(app: &tauri::AppHandle) -> Result<Arc<Core>, Box<dyn std::error::Error>> {
    let repository = PathBuf::from(env!("CARGO_MANIFEST_DIR")).parent().unwrap().to_path_buf();
    let data = std::env::var_os("VOICESHOW_DATA_DIR").map(PathBuf::from).unwrap_or(app.path().app_data_dir()?);
    std::fs::create_dir_all(&data)?;
    let old_data = repository.join("data");
    // Existing web experiments are retained on the first native launch only.
    if std::env::var_os("VOICESHOW_DATA_DIR").is_none() && !data.join("voiceshow.sqlite3").exists() && old_data.join("voiceshow.sqlite3").exists() {
        copy_directory(&old_data, &data)?;
    }
    let resources = app.path().resource_dir()?.join("runtime");
    let config = if !cfg!(debug_assertions) {
        RuntimeConfig {
            project_root: resources.clone(),
            python_mlx: resources.join("python-mlx/bin/python3"),
            python_f5: resources.join("python-f5/bin/python3"),
            ffmpeg: resources.join("bin/ffmpeg"),
        }
    } else {
        RuntimeConfig { project_root: repository.clone(), python_mlx: repository.join(".venv-mlx/bin/python"), python_f5: repository.join(".venv-f5/bin/python"), ffmpeg: PathBuf::from("/opt/homebrew/bin/ffmpeg") }
    };
    let ffmpeg = config.ffmpeg.clone();
    let runtime = Arc::new(ModelManager::new(config, data.join("logs")));
    Core::new(data, ffmpeg, runtime).map_err(|e| std::io::Error::other(e).into())
}

pub fn run() {
    let app = tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .setup(|app| { app.manage(configure(app.handle())?); Ok(()) })
        .invoke_handler(tauri::generate_handler![desktop_api, read_audio, export_experiment, save_narration, open_model_docs])
        .on_window_event(|window, event| {
            if matches!(event, tauri::WindowEvent::CloseRequested { .. }) { window.app_handle().exit(0); }
        })
        .build(tauri::generate_context!())
        .expect("无法启动 VoiceShow 桌面应用");
    app.run(|handle, event| {
        if matches!(event, tauri::RunEvent::Exit | tauri::RunEvent::ExitRequested { .. }) {
            handle.state::<Arc<Core>>().shutdown();
        }
    });
}
