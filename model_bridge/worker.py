"""Desktop-only JSON-lines worker. Uses stdin/stdout, never opens a socket."""
from __future__ import annotations

import argparse
import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import time
import traceback
import wave

MAX_REFERENCE_BYTES = 20 * 1024 * 1024


def main() -> None:
    parser = argparse.ArgumentParser(description="VoiceShow desktop inference worker")
    parser.add_argument("--engine", choices=("qwen", "f5"), required=True)
    parser.add_argument("--model", required=True)
    parser.add_argument("--parent-pid", type=int)
    args = parser.parse_args()

    # Redirect both Python print() and native-library writes to stderr. Preserve
    # a dedicated descriptor for the protocol so model progress cannot corrupt it.
    protocol = os.fdopen(os.dup(sys.stdout.fileno()), "w", buffering=1, encoding="utf-8")
    sys.stdout.flush()
    os.dup2(sys.stderr.fileno(), sys.stdout.fileno())
    sys.stdout = sys.stderr

    if args.parent_pid:
        def monitor_parent():
            while True:
                time.sleep(2)
                if os.getppid() != args.parent_pid:
                    os._exit(0)
        threading.Thread(target=monitor_parent, daemon=True).start()

    from .inference import ModelWorker
    worker = ModelWorker(args.engine, args.model)

    def reply(payload):
        protocol.write(json.dumps(payload, ensure_ascii=False, allow_nan=False) + "\n")
        protocol.flush()

    for raw in sys.stdin:
        request_id = None
        try:
            if len(raw) > 65536:
                raise ValueError("模型请求内容过长。")
            request = json.loads(raw)
            if not isinstance(request, dict):
                raise ValueError("模型请求必须为 JSON 对象。")
            request_id = request.get("id")
            command = request.get("command")
            if command == "shutdown":
                reply({"id": request_id, "ok": True})
                break
            if command == "health":
                packages = ("mlx_audio", "soundfile") if args.engine == "qwen" else ("f5_tts", "torch", "soundfile")
                missing = [name for name in packages if importlib.util.find_spec(name) is None]
                if missing:
                    raise RuntimeError("模型环境缺少依赖：" + ", ".join(missing))
                reply({"id": request_id, "ok": True, "model_id": args.model,
                       "loaded": worker.model is not None,
                       "message": "模型已加载，可直接生成。" if worker.model is not None else "模型环境已就绪，首次生成将自动加载权重。"})
                continue
            if command != "synthesize":
                raise ValueError("不支持的模型命令。")
            reference = Path(request["reference_path"])
            output = Path(request["output_path"])
            if not reference.is_absolute() or not output.is_absolute():
                raise ValueError("音频路径必须是绝对路径。")
            if reference.resolve() == output.resolve():
                raise ValueError("生成结果不能覆盖参考音频。")
            if not reference.is_file() or not 0 < reference.stat().st_size <= MAX_REFERENCE_BYTES:
                raise ValueError("参考音频不存在、为空或超过 20 MB。")
            reference_text = request.get("reference_text", "").strip()
            text = request.get("text", "").strip()
            if not reference_text or len(reference_text) > 2000 or not text or len(text) > 1000:
                raise ValueError("请提供有效的参考转录和测试文本。")
            language = request.get("language", "Chinese")
            if language not in ("Chinese", "English", "Auto"):
                raise ValueError("不支持的语言选项。")
            seed, speed = request.get("seed", 42), request.get("speed", 1.0)
            if not isinstance(seed, int) or not 0 <= seed <= 2147483647:
                raise ValueError("随机种子不符合要求。")
            if not isinstance(speed, (int, float)) or not 0.5 <= speed <= 2.0:
                raise ValueError("输出语速应为 0.5–2.0。")
            started = time.perf_counter()
            audio = worker.synthesize(reference.read_bytes(), reference_text, text, language, seed, speed)
            output.parent.mkdir(parents=True, exist_ok=True)
            # Keep interrupted requests from leaving a partial playable result.
            descriptor, temporary = tempfile.mkstemp(prefix=".voiceshow-", suffix=".wav", dir=output.parent)
            try:
                with os.fdopen(descriptor, "wb") as destination:
                    destination.write(audio)
                with wave.open(temporary, "rb") as wav:
                    duration = wav.getnframes() / wav.getframerate()
                    rate = wav.getframerate()
                os.replace(temporary, output)
            finally:
                Path(temporary).unlink(missing_ok=True)
            reply({"id": request_id, "ok": True, "model_id": args.model,
                   "duration_seconds": duration, "sample_rate": rate,
                   "elapsed_seconds": time.perf_counter() - started})
        except Exception as error:
            traceback.print_exc(file=sys.stderr)
            reply({"id": request_id, "ok": False, "error": str(error)[:2000]})


if __name__ == "__main__":
    main()
