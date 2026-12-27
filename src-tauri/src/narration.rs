//! System narration bypasses the reference-based model workers.
use super::{err, Core};
use serde::Deserialize;
use serde_json::Value;
use std::{
    fs,
    io::Write,
    path::Path,
    process::{Command, Stdio},
    sync::atomic::Ordering,
    thread,
    time::{Duration, Instant},
};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Narration {
    pause_ms: u16,
    pub system_voice: Option<Voice>,
}

impl Narration {
    pub fn parse(body: &Value) -> Result<Option<Self>, String> {
        let Some(options) = body.get("narration").filter(|v| !v.is_null()) else {
            return Ok(None);
        };
        let options: Self = serde_json::from_value(options.clone())
            .map_err(|_| "请检查配音停顿时长和系统声音选项。")?;
        if options.pause_ms > 2000 {
            return Err("段间停顿应在 0–2000 毫秒之间。".into());
        }
        Ok(Some(options))
    }
}

#[derive(Clone, Copy, Deserialize)]
pub(super) enum Voice {
    Tingting,
    Samantha,
    Meijia,
    Sinji,
}

impl Voice {
    pub fn names(self) -> (&'static str, &'static str) {
        match self {
            Self::Tingting => ("Tingting", "婷婷"),
            Self::Samantha => ("Samantha", "Samantha"),
            Self::Meijia => ("Meijia", "美佳"),
            Self::Sinji => ("Sinji", "善怡"),
        }
    }
}

impl Core {
    pub(super) fn speak(
        &self,
        voice: Voice,
        text: &str,
        speed: f64,
        output: &Path,
    ) -> Result<(), String> {
        // Shutdown waits here until both the child and its temporary files are gone.
        let _guard = self.speech_gate.lock().map_err(err)?;
        let source = output.with_extension("aiff");
        let mut say = Command::new("/usr/bin/say");
        say.args(["-v", voice.names().0, "-o"])
            .arg(&source)
            .args(["-f", "-"]);
        // Keep script contents out of argv and disable embedded [[speech commands]].
        let text = text.replace('[', "［");
        let result = self
            .speech_command(say, Some(&text), "系统配音失败，请检查此声音是否已安装。")
            .and_then(|_| {
                let mut ffmpeg = Command::new(&self.ffmpeg);
                ffmpeg
                    .args(["-nostdin", "-v", "error", "-y", "-i"])
                    .arg(&source);
                if speed != 1.0 {
                    ffmpeg.arg("-af").arg(format!("atempo={speed}"));
                }
                ffmpeg
                    .args(["-ac", "1", "-ar", "24000", "-c:a", "pcm_s16le"])
                    .arg(output);
                self.speech_command(ffmpeg, None, "无法转换系统配音，请检查音频处理组件。")
            });
        let _ = fs::remove_file(source);
        if result.is_err() {
            let _ = fs::remove_file(output);
        }
        result
    }

    fn speech_command(
        &self,
        mut cmd: Command,
        text: Option<&str>,
        failure: &str,
    ) -> Result<(), String> {
        let cancelled =
            || self.stopping.load(Ordering::Acquire) || self.cancel_speech.load(Ordering::Acquire);
        if cancelled() {
            return Err("配音已取消。".into());
        }
        let mut child = cmd
            .stdin(if text.is_some() {
                Stdio::piped()
            } else {
                Stdio::null()
            })
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|e| format!("{failure}（{e}）"))?;
        let result = (|| {
            if let (Some(text), Some(mut input)) = (text, child.stdin.take()) {
                // Validated segments contain at most 500 characters and fit the pipe.
                input.write_all(text.as_bytes()).map_err(|_| failure)?;
            }
            let started = Instant::now();
            loop {
                if cancelled() {
                    return Err("配音已取消。".into());
                }
                if let Some(status) = child.try_wait().map_err(err)? {
                    return if status.success() {
                        Ok(())
                    } else {
                        Err(failure.to_owned())
                    };
                }
                if started.elapsed() > Duration::from_secs(60) {
                    return Err("系统配音超时，请尝试缩短段落。".into());
                }
                thread::sleep(Duration::from_millis(20));
            }
        })();
        if result.is_err() {
            let _ = child.kill();
            let _ = child.wait();
        }
        result
    }
}
