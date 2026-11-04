"""Shared real inference engine, independent of HTTP and desktop transports."""
from __future__ import annotations
from io import BytesIO
import logging
from pathlib import Path
import shutil
import subprocess
import tempfile

logger = logging.getLogger("voiceshow.model")


class ModelWorker:
    def __init__(self, engine: str, model_id: str):
        self.engine = engine
        self.model_id = model_id
        self.model = None
        self.loading = False
        self.last_error: str | None = None

    def load(self):
        if self.model is not None:
            return self.model
        self.loading = True
        self.last_error = None
        try:
            if self.engine == "qwen":
                from mlx_audio.tts.utils import load_model

                self.model = load_model(self.model_id)
            elif self.engine == "f5":
                import torch
                from f5_tts.api import F5TTS

                if not torch.backends.mps.is_available():
                    raise RuntimeError("F5-TTS 的 MPS 后端不可用；请在 Apple 芯片 Mac 上运行。")
                self.model = F5TTS(model=self.model_id, device="mps")
            else:
                raise ValueError(f"未知模型引擎：{self.engine}")
            return self.model
        except Exception as error:
            self.last_error = str(error)
            raise
        finally:
            self.loading = False

    def synthesize(self, reference: bytes, reference_text: str, text: str,
                   language: str, seed: int, speed: float) -> bytes:
        import numpy as np
        import soundfile as sf

        if not shutil.which("ffmpeg"):
            raise ValueError("未找到 FFmpeg，请运行 brew install ffmpeg。")
        with tempfile.TemporaryDirectory(prefix="voiceshow-model-") as directory:
            directory = Path(directory)
            source = directory / "reference.input"
            canonical = directory / "reference.wav"
            source.write_bytes(reference)
            result = subprocess.run(
                ["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", str(source),
                 "-t", "31", "-ac", "1", "-ar", "24000", "-c:a", "pcm_s16le", str(canonical)],
                capture_output=True, timeout=30,
            )
            if result.returncode:
                raise ValueError("参考文件不是可解码的音频。")
            info = sf.info(canonical)
            max_seconds = 12 if self.engine == "f5" else 30
            if not 2 <= info.duration <= max_seconds:
                raise ValueError(f"参考音频需为 2–{max_seconds} 秒。建议录制 5–10 秒清晰、无配乐的声音。")
            reference_wave, _ = sf.read(canonical, dtype="float32")
            if not np.isfinite(reference_wave).all() or float(np.max(np.abs(reference_wave))) < 0.0001:
                raise ValueError("参考音频接近静音，请检查麦克风或更换含清晰人声的录音。")
            if self.engine == "f5" and language == "English":
                # F5 infers language from text. It does not have a language selector.
                logger.info("F5-TTS determines language from the provided text.")

            model = self.load()
            if self.engine == "qwen":
                import mlx.core as mx

                mx.random.seed(seed)
                chunks = []
                sample_rate = model.sample_rate
                lang_code = {"Chinese": "chinese", "English": "english", "Auto": "auto"}[language]
                for output in model.generate(
                    text=text, ref_audio=str(canonical), ref_text=reference_text,
                    lang_code=lang_code, max_tokens=2048, stream=False,
                ):
                    chunks.append(np.asarray(output.audio).reshape(-1))
                    sample_rate = getattr(output, "sample_rate", sample_rate)
                if not chunks:
                    raise RuntimeError("模型未返回音频。请检查输入文本和参考音频。")
                waveform = np.concatenate(chunks)
                mx.clear_cache()
            else:
                waveform, sample_rate, _ = model.infer(
                    ref_file=str(canonical), ref_text=reference_text,
                    gen_text=text, nfe_step=32, cfg_strength=2.0,
                    speed=1.0, seed=seed, remove_silence=False,
                )
                waveform = np.asarray(waveform).reshape(-1)
            if not len(waveform) or not np.isfinite(waveform).all():
                raise RuntimeError("模型输出为空或包含无效音频数据。")
            output_path = directory / "generated.wav"
            sf.write(output_path, waveform, sample_rate, subtype="PCM_16")
            if speed != 1.0:
                adjusted = directory / "adjusted.wav"
                adjusted_result = subprocess.run(
                    ["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", str(output_path),
                     "-af", f"atempo={speed}", "-c:a", "pcm_s16le", str(adjusted)],
                    capture_output=True, timeout=60,
                )
                if adjusted_result.returncode:
                    raise RuntimeError("输出语速后处理失败。")
                output_path = adjusted
            # Validate before returning: callers never receive JSON or corrupt bytes as WAV.
            final_audio = output_path.read_bytes()
            if sf.info(BytesIO(final_audio)).duration <= 0:
                raise RuntimeError("生成的 WAV 无有效时长。")
            return final_audio

