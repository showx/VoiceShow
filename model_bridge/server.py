"""Real Apple Silicon inference bridge for Qwen3-TTS/MLX and F5-TTS/MPS.

Heavy model packages are optional and imported on the single inference thread.
No fallback audio is generated when a model fails.
"""

from __future__ import annotations

import argparse
import asyncio
from concurrent.futures import ThreadPoolExecutor
from contextlib import asynccontextmanager
from io import BytesIO
import logging
from pathlib import Path
import shutil
import subprocess
import tempfile
from typing import Annotated

from fastapi import FastAPI, File, Form, HTTPException, UploadFile
from fastapi.responses import Response

logger = logging.getLogger("voiceshow.model")
MAX_UPLOAD = 20 * 1024 * 1024


from .inference import ModelWorker


def create_app(engine="qwen", model_id=None, preload=False):
    model_id = model_id or ("F5TTS_v1_Base" if engine == "f5" else "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-4bit")
    worker = ModelWorker(engine, model_id)
    executor = ThreadPoolExecutor(max_workers=1, thread_name_prefix="voiceshow-inference")

    @asynccontextmanager
    async def lifespan(app):
        if preload:
            try:
                await asyncio.get_running_loop().run_in_executor(executor, worker.load)
            except Exception:
                logger.exception("模型预加载失败，可查看 /health 或稍后重试生成。")
        yield
        executor.shutdown(wait=False, cancel_futures=True)

    app = FastAPI(title="VoiceShow Local Model Bridge", version="0.1.0", lifespan=lifespan)

    @app.get("/health")
    async def health():
        return {
            "status": "ok" if worker.last_error is None else "error",
            "engine": engine, "model_id": model_id,
            "loaded": worker.model is not None, "loading": worker.loading,
            "error": worker.last_error,
            "device": "MLX" if engine == "qwen" else "MPS",
            "speed_mode": "ffmpeg_atempo_postprocess",
        }

    @app.post("/synthesize")
    async def synthesize(
        reference_audio: Annotated[UploadFile, File()],
        reference_text: Annotated[str, Form(min_length=1, max_length=2000)],
        text: Annotated[str, Form(min_length=1, max_length=1000)],
        language: Annotated[str, Form()] = "Chinese",
        seed: Annotated[int, Form(ge=0, le=2147483647)] = 42,
        speed: Annotated[float, Form(ge=0.5, le=2)] = 1.0,
    ):
        if language not in {"Chinese", "English", "Auto"}:
            raise HTTPException(422, "language 需为 Chinese、English 或 Auto。")
        if not reference_text.strip() or not text.strip():
            raise HTTPException(422, "参考转录与测试文本不能为空。")
        reference = await reference_audio.read(MAX_UPLOAD + 1)
        await reference_audio.close()
        if not reference or len(reference) > MAX_UPLOAD:
            raise HTTPException(413, "参考音频为空或超过 20 MB。")
        try:
            audio = await asyncio.get_running_loop().run_in_executor(
                executor, worker.synthesize, reference, reference_text.strip(), text.strip(), language, seed, speed,
            )
            return Response(audio, media_type="audio/wav", headers={"Content-Disposition": 'inline; filename="generated.wav"'})
        except ValueError as error:
            raise HTTPException(422, str(error)) from error
        except Exception as error:
            logger.exception("真实模型推理失败")
            raise HTTPException(503, f"模型推理失败：{str(error)[:600]}。请查看模型终端日志。") from error

    return app


if __name__ == "__main__":
    import uvicorn

    parser = argparse.ArgumentParser(description="VoiceShow Apple Silicon inference bridge")
    parser.add_argument("--engine", choices=["qwen", "f5"], default="qwen")
    parser.add_argument("--model", default=None)
    parser.add_argument("--port", type=int, default=8010)
    parser.add_argument("--preload", action="store_true", help="Download and load weights before accepting requests")
    args = parser.parse_args()
    model_id = args.model or ("F5TTS_v1_Base" if args.engine == "f5" else "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-4bit")
    uvicorn.run(create_app(args.engine, model_id, args.preload), host="127.0.0.1", port=args.port)
