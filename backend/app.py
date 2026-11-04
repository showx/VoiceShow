from __future__ import annotations

import asyncio
from array import array
import csv
import io
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import time
import uuid
import wave
from contextlib import asynccontextmanager
from datetime import datetime, timezone
from pathlib import Path
from typing import Literal
from urllib.parse import urlsplit

import httpx
from fastapi import FastAPI, File, Form, HTTPException, UploadFile
from fastapi.exceptions import RequestValidationError
from fastapi.responses import FileResponse, JSONResponse, Response
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, ConfigDict, Field, field_validator

ROOT = Path(__file__).resolve().parent.parent
ACTIVE = {"queued", "running"}
MAX_UPLOAD = 32 * 1024 * 1024
MAX_OUTPUT = 64 * 1024 * 1024
PROVIDERS = [
    {"id": "qwen3-0.6b", "name": "Qwen3-TTS · 0.6B", "description": "Apple 芯片 · MLX 4-bit，适合快速迭代和低内存设备。", "model_id": "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-4bit", "base_url": "http://127.0.0.1:8010", "enabled": True, "connected": None, "kind": "bridge", "docs_url": "https://github.com/Blaizzy/mlx-audio"},
    {"id": "qwen3-1.7b", "name": "Qwen3-TTS · 1.7B", "description": "Apple 芯片 · MLX 4-bit，用同一参考声音比较更大模型的效果。", "model_id": "mlx-community/Qwen3-TTS-12Hz-1.7B-Base-4bit", "base_url": "http://127.0.0.1:8011", "enabled": True, "connected": None, "kind": "bridge", "docs_url": "https://github.com/QwenLM/Qwen3-TTS"},
    {"id": "f5-tts", "name": "F5-TTS · MPS", "description": "官方 F5-TTS_v1_Base，使用 Apple MPS 推理，比较另一条开源克隆路线。", "model_id": "F5TTS_v1_Base", "base_url": "http://127.0.0.1:8012", "enabled": True, "connected": None, "kind": "bridge", "docs_url": "https://github.com/SWivid/F5-TTS"},
]
PROMPTS = [
    {"id": "daily", "title": "日常对话", "category": "自然度", "text": "今天阳光很好，我们一起去公园走走吧。路上还可以顺便买一杯咖啡。"},
    {"id": "narration", "title": "长句叙述", "category": "稳定性", "text": "在城市还没有醒来的清晨，他推开窗，看见远处的山被薄雾轻轻笼罩，街角的早餐店已经亮起了温暖的灯。"},
    {"id": "emotion", "title": "情绪与停顿", "category": "表现力", "text": "真的吗？这也太让人惊喜了！不过……我还是有一点担心。你能再和我说说吗？"},
    {"id": "numbers", "title": "数字与日期", "category": "清晰度", "text": "请在二零二六年十一月四日下午三点半到达，订单金额是一千二百三十四元五角六分。"},
    {"id": "tongue", "title": "绕口令", "category": "咬字", "text": "四是四，十是十，十四是十四，四十是四十。黑化肥发灰，灰化肥发黑。"},
    {"id": "mixed", "title": "中英混合", "category": "多语言", "text": "欢迎来到 VoiceShow。我们正在 Mac 上对比不同的声音模型，看看哪一个更适合你的 podcast。"},
    {"id": "english", "title": "English reading", "category": "多语言", "text": "Every voice tells a story. Take a deep breath, slow down, and let the words find their own rhythm."},
]


def now() -> str:
    return datetime.now(timezone.utc).isoformat()


def uid() -> str:
    return uuid.uuid4().hex


class Store:
    def __init__(self, directory: Path):
        self.directory = directory
        self.audio = directory / "audio"
        self.audio.mkdir(parents=True, exist_ok=True)
        self.db = directory / "voiceshow.sqlite3"
        with self.connect() as conn:
            conn.execute("CREATE TABLE IF NOT EXISTS documents (kind TEXT NOT NULL, id TEXT NOT NULL, body TEXT NOT NULL, PRIMARY KEY(kind,id))")
        for provider in PROVIDERS:
            current = self.get("provider", provider["id"])
            catalog = dict(provider)
            if current:
                # Catalog identity follows the installed app, while connection settings
                # remain user-owned. A prior health check is not a current connection.
                catalog["base_url"] = current.get("base_url", catalog["base_url"])
                catalog["enabled"] = current.get("enabled", catalog["enabled"])
            catalog["connected"] = None
            self.put("provider", catalog)

    def connect(self):
        conn = sqlite3.connect(self.db, timeout=10)
        conn.execute("PRAGMA journal_mode=WAL")
        return conn

    def get(self, kind: str, key: str):
        with self.connect() as conn:
            row = conn.execute("SELECT body FROM documents WHERE kind=? AND id=?", (kind, key)).fetchone()
        return json.loads(row[0]) if row else None

    def all(self, kind: str):
        with self.connect() as conn:
            rows = conn.execute("SELECT body FROM documents WHERE kind=? ORDER BY rowid DESC", (kind,)).fetchall()
        return [json.loads(row[0]) for row in rows]

    def put(self, kind: str, document: dict):
        with self.connect() as conn:
            conn.execute("INSERT INTO documents(kind,id,body) VALUES(?,?,?) ON CONFLICT(kind,id) DO UPDATE SET body=excluded.body", (kind, document["id"], json.dumps(document, ensure_ascii=False)))

    def delete(self, kind: str, key: str):
        with self.connect() as conn:
            conn.execute("DELETE FROM documents WHERE kind=? AND id=?", (kind, key))

    def require(self, kind: str, key: str):
        document = self.get(kind, key)
        if document is None:
            raise HTTPException(404, "找不到这条记录。")
        return document

    def audio_path(self, url: str) -> Path:
        path = (self.audio / url.removeprefix("/api/audio/")).resolve()
        if not path.is_relative_to(self.audio.resolve()):
            raise HTTPException(404, "找不到音频。")
        return path


class StrictModel(BaseModel):
    model_config = ConfigDict(extra="forbid")


class SamplePatch(StrictModel):
    name: str | None = Field(None, min_length=1, max_length=80)
    reference_text: str | None = Field(None, max_length=2000)

    @field_validator("name")
    @classmethod
    def clean_name(cls, value):
        if value is not None and not value.strip():
            raise ValueError("声音名称不能为空")
        return value.strip() if value is not None else value


class ProviderUpdate(StrictModel):
    base_url: str = Field(max_length=2000)
    enabled: bool = True

    @field_validator("base_url")
    @classmethod
    def valid_url(cls, value: str):
        value = value.strip().rstrip("/")
        parsed = urlsplit(value)
        if parsed.scheme not in {"http", "https"} or not parsed.hostname or parsed.username or parsed.password or parsed.query or parsed.fragment:
            raise ValueError("请输入不带账号、查询参数的 HTTP / HTTPS 服务地址")
        return value


class ExperimentCreate(StrictModel):
    name: str = Field(min_length=1, max_length=100)
    sample_id: str
    provider_ids: list[str] = Field(min_length=1, max_length=3)
    texts: list[str] = Field(min_length=1, max_length=10)
    language: Literal["Chinese", "English", "Auto"] = "Chinese"
    seed: int = Field(42, ge=0, le=2147483644)
    speed: float = Field(1, ge=0.5, le=2)
    repeats: int = Field(1, ge=1, le=3)

    @field_validator("name")
    @classmethod
    def valid_name(cls, value):
        if not value.strip():
            raise ValueError("实验名称不能为空")
        return value.strip()

    @field_validator("texts")
    @classmethod
    def valid_texts(cls, values):
        values = [v.strip() for v in values]
        if any(not v or len(v) > 500 for v in values):
            raise ValueError("每条文本应包含 1–500 个字符")
        if sum(map(len, values)) > 3000:
            raise ValueError("单次实验的文本总长度不能超过 3000 字")
        return values

    @field_validator("provider_ids")
    @classmethod
    def unique_ids(cls, values):
        if len(set(values)) != len(values):
            raise ValueError("请勿重复选择模型")
        return values


class Ratings(StrictModel):
    similarity: int | None = Field(None, ge=1, le=5)
    naturalness: int | None = Field(None, ge=1, le=5)
    clarity: int | None = Field(None, ge=1, le=5)
    notes: str = Field("", max_length=2000)


def normalize_audio(source: Path, target: Path) -> tuple[float, int]:
    if not shutil.which("ffmpeg") or not shutil.which("ffprobe"):
        raise HTTPException(503, "缺少 FFmpeg。请先安装：brew install ffmpeg")
    try:
        probe = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=codec_type", "-of", "json", str(source)], capture_output=True, check=True, timeout=15)
        info = json.loads(probe.stdout)
        if not any(s.get("codec_type") == "audio" for s in info.get("streams", [])):
            raise HTTPException(400, "文件中没有可读取的音轨。")
        target.parent.mkdir(parents=True, exist_ok=True)
        # Browser MediaRecorder WebM often has no container duration. Measure the
        # decoded frames instead, and decode one second beyond the limit so long
        # recordings are rejected rather than silently accepted after trimming.
        subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", str(source), "-vn", "-ac", "1", "-ar", "24000", "-c:a", "pcm_s16le", "-t", "31", str(target)], capture_output=True, check=True, timeout=30)
        with wave.open(str(target), "rb") as wav:
            if wav.getnframes() == 0:
                raise HTTPException(400, "音频内容为空。")
            actual_duration = wav.getnframes() / wav.getframerate()
            if not 2 <= actual_duration <= 30:
                raise HTTPException(400, "转换后的参考音频需要在 2–30 秒之间，请重新选择录音。")
            samples = array("h", wav.readframes(wav.getnframes()))
            if sys.byteorder != "little":
                samples.byteswap()
            rms = (sum(v * v for v in samples) / len(samples)) ** 0.5
            if rms < 10:
                raise HTTPException(400, "这段录音接近静音，请重新录制清晰、音量正常的参考声音。")
            return round(actual_duration, 3), wav.getframerate()
    except HTTPException:
        raise
    except (subprocess.SubprocessError, ValueError, KeyError, wave.Error):
        raise HTTPException(400, "无法读取这段音频，请尝试 WAV、MP3、M4A、FLAC 或 WebM 格式。") from None


def inspect_wav(content: bytes) -> tuple[float, int]:
    if len(content) < 44:
        raise ValueError("模型未返回有效音频。")
    try:
        with wave.open(io.BytesIO(content), "rb") as wav:
            frames, rate = wav.getnframes(), wav.getframerate()
            if not 8000 <= rate <= 192000 or frames <= 0 or wav.getnchannels() > 8:
                raise ValueError("模型返回的 WAV 参数无效。")
            expected = frames * wav.getnchannels() * wav.getsampwidth()
            if len(wav.readframes(frames)) != expected:
                raise ValueError("模型返回的音频不完整。")
            return round(frames / rate, 3), rate
    except (wave.Error, EOFError):
        raise ValueError("模型返回的内容不是有效的 PCM WAV 音频，请检查桥接服务。") from None


async def verify_provider(client: httpx.AsyncClient, provider: dict) -> dict:
    response = await client.get(provider["base_url"] + "/health")
    if response.status_code != 200:
        raise ValueError(f"模型健康检查返回 HTTP {response.status_code}，请检查模型服务。")
    try:
        payload = response.json()
    except ValueError:
        raise ValueError("模型健康接口未返回有效 JSON，请检查服务地址。") from None
    if not isinstance(payload, dict) or payload.get("status") not in {"ok", "ready", "loading"}:
        raise ValueError("模型服务尚未就绪，请检查服务地址和模型日志。")
    actual = payload.get("model_id")
    expected = provider["model_id"]
    if not isinstance(actual, str) or not actual.strip():
        raise ValueError("模型服务未报告 model_id，无法确认实际模型。请升级 VoiceShow 桥接服务后重试。")
    # Bridges may return a local model directory instead of the Hub repository ID.
    if actual.rstrip("/").rsplit("/", 1)[-1] != expected.rstrip("/").rsplit("/", 1)[-1]:
        raise ValueError(f"模型不匹配：此连接需要 {expected}，服务实际加载 {actual}。请检查模型启动参数和端口。")
    return payload


class ExperimentWorker:
    def __init__(self, store: Store, transport=None):
        self.store = store
        self.transport = transport
        self.event = asyncio.Event()
        self.running_id: str | None = None
        self.running_task: asyncio.Task | None = None
        self.stopping = False

    def recover(self):
        for exp in self.store.all("experiment"):
            if exp["status"] == "running":
                exp["status"] = "failed"
                for run in exp["runs"]:
                    if run["status"] in ACTIVE:
                        run.update(status="failed", error="本地服务在生成期间关闭，任务已中断。请创建新实验重试。")
                self.store.put("experiment", exp)

    async def loop(self):
        while not self.stopping:
            candidates = [e for e in reversed(self.store.all("experiment")) if e["status"] == "queued"]
            if not candidates:
                self.event.clear()
                try:
                    await asyncio.wait_for(self.event.wait(), timeout=2)
                except asyncio.TimeoutError:
                    pass
                continue
            self.running_id = candidates[0]["id"]
            self.running_task = asyncio.create_task(self.execute(self.running_id))
            try:
                await self.running_task
            except asyncio.CancelledError:
                if self.stopping:
                    raise
            except Exception:
                exp = self.store.get("experiment", self.running_id)
                if exp and exp["status"] != "cancelled":
                    exp["status"] = "failed"
                    for run in exp["runs"]:
                        if run["status"] in ACTIVE:
                            run.update(status="failed", error="实验执行异常，请查看本地服务日志后重试。")
                    self.store.put("experiment", exp)
            finally:
                self.running_id = None
                self.running_task = None

    async def execute(self, experiment_id):
        exp = self.store.require("experiment", experiment_id)
        if exp["status"] != "queued":
            return
        exp["status"] = "running"
        self.store.put("experiment", exp)
        verified_providers = set()
        for pending in exp["runs"]:
            fresh = self.store.get("experiment", experiment_id)
            if not fresh or fresh["status"] == "cancelled":
                return
            run = next(r for r in fresh["runs"] if r["id"] == pending["id"])
            if run["status"] != "queued":
                continue
            run["status"] = "running"
            self.store.put("experiment", fresh)
            provider = fresh["provider_snapshots"][run["provider_id"]]
            started = time.perf_counter()
            try:
                reference = self.store.audio_path(fresh["reference_audio_url"])
                async with httpx.AsyncClient(timeout=httpx.Timeout(900, connect=10), transport=self.transport, trust_env=False) as client:
                    if provider["id"] not in verified_providers:
                        await verify_provider(client, provider)
                        verified_providers.add(provider["id"])
                    with reference.open("rb") as file:
                        async with client.stream("POST", provider["base_url"] + "/synthesize", files={"reference_audio": ("reference.wav", file, "audio/wav")}, data={"reference_text": fresh["reference_text"], "text": run["text"], "language": fresh["language"], "seed": str(run["seed"]), "speed": str(run["speed"])}) as response:
                            if response.status_code != 200:
                                body = (await response.aread())[:2000]
                                try:
                                    detail = json.loads(body).get("detail", "")
                                except (ValueError, AttributeError):
                                    detail = ""
                                raise ValueError(f"模型服务返回 HTTP {response.status_code}。{str(detail)[:300]}")
                            chunks, size = [], 0
                            async for chunk in response.aiter_bytes():
                                size += len(chunk)
                                if size > MAX_OUTPUT:
                                    raise ValueError("模型返回的音频超过 64 MB，已停止接收。")
                                chunks.append(chunk)
                elapsed = round(time.perf_counter() - started, 3)
                content = b"".join(chunks)
                duration, _ = inspect_wav(content)
                if duration <= 0:
                    raise ValueError("模型返回的音频时长为零。")
                # Re-read after the await: cancellation or ratings may have changed the record.
                fresh = self.store.get("experiment", experiment_id)
                if not fresh or fresh["status"] == "cancelled":
                    return
                run = next(r for r in fresh["runs"] if r["id"] == pending["id"])
                audio_url = f"/api/audio/experiments/{experiment_id}/{run['id']}.wav"
                self.store.audio_path(audio_url).write_bytes(content)
                run.update(status="completed", audio_url=audio_url, elapsed_seconds=elapsed, duration_seconds=duration, rtf=round(elapsed / duration, 4))
                self.store.put("experiment", fresh)
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                fresh = self.store.get("experiment", experiment_id)
                if not fresh or fresh["status"] == "cancelled":
                    return
                run = next(r for r in fresh["runs"] if r["id"] == pending["id"])
                if isinstance(exc, httpx.ConnectError):
                    error = f"无法连接 {provider['name']}。请先启动对应的模型服务，再到「模型连接」测试地址。"
                elif isinstance(exc, httpx.TimeoutException):
                    error = "模型响应超时（最长 15 分钟）。首次加载模型较慢，请检查模型服务和可用内存。"
                elif isinstance(exc, ValueError):
                    error = str(exc)
                else:
                    error = f"模型生成失败：{type(exc).__name__}。请查看模型服务终端日志。"
                run.update(status="failed", error=error, elapsed_seconds=round(time.perf_counter() - started, 3))
                self.store.put("experiment", fresh)
        fresh = self.store.get("experiment", experiment_id)
        if fresh and fresh["status"] != "cancelled":
            completed = sum(r["status"] == "completed" for r in fresh["runs"])
            fresh["status"] = "completed" if completed == len(fresh["runs"]) else "partial" if completed else "failed"
            self.store.put("experiment", fresh)


def public_experiment(exp: dict):
    return {key: value for key, value in exp.items() if key != "provider_snapshots"}


def create_app(data_dir: str | Path | None = None, *, transport=None) -> FastAPI:
    directory = Path(data_dir or os.environ.get("VOICESHOW_DATA_DIR", ROOT / "data")).expanduser().resolve()
    store = Store(directory)
    worker = ExperimentWorker(store, transport)

    @asynccontextmanager
    async def lifespan(app):
        worker.recover()
        for provider in store.all("provider"):
            provider["connected"] = None
            store.put("provider", provider)
        task = asyncio.create_task(worker.loop())
        try:
            yield
        finally:
            worker.stopping = True
            task.cancel()
            if worker.running_task:
                worker.running_task.cancel()
            try:
                await task
            except asyncio.CancelledError:
                pass

    app = FastAPI(title="VoiceShow", version="0.1.0", lifespan=lifespan)
    app.state.store = store
    app.state.worker = worker

    @app.exception_handler(RequestValidationError)
    async def validation_error(_request, exc):
        errors = exc.errors()
        message = str(errors[0].get("msg", "请检查输入内容")) if errors else "请检查输入内容"
        return JSONResponse(status_code=422, content={"detail": f"输入不符合要求：{message}"})

    @app.get("/api/health")
    def health():
        return {"status": "ok", "version": "0.1.0"}

    @app.get("/api/prompts")
    def prompts():
        return PROMPTS

    @app.get("/api/samples")
    def samples():
        return store.all("sample")

    @app.post("/api/samples", status_code=201)
    async def upload_sample(file: UploadFile = File(...), name: str = Form(...), reference_text: str = Form("")):
        if not name.strip() or len(name.strip()) > 80 or len(reference_text) > 2000:
            raise HTTPException(422, "声音名称需要 1–80 字，参考文本不能超过 2000 字。")
        sample_id = uid()
        incoming = directory / ".incoming"
        incoming.mkdir(exist_ok=True)
        source = incoming / sample_id
        target = store.audio / "samples" / f"{sample_id}.wav"
        try:
            size = 0
            with source.open("wb") as stream:
                while chunk := await file.read(1024 * 1024):
                    size += len(chunk)
                    if size > MAX_UPLOAD:
                        raise HTTPException(413, "音频文件不能超过 32 MB。")
                    stream.write(chunk)
            if not size:
                raise HTTPException(400, "上传的文件为空。")
            duration, sample_rate = await asyncio.to_thread(normalize_audio, source, target)
            sample = {"id": sample_id, "name": name.strip(), "filename": Path(file.filename or "recording.wav").name[:200], "reference_text": reference_text.strip(), "duration_seconds": duration, "sample_rate": sample_rate, "audio_url": f"/api/audio/samples/{sample_id}.wav", "created_at": now()}
            store.put("sample", sample)
            return sample
        except Exception:
            target.unlink(missing_ok=True)
            raise
        finally:
            source.unlink(missing_ok=True)
            await file.close()

    @app.patch("/api/samples/{sample_id}")
    async def update_sample(sample_id: str, patch: SamplePatch):
        sample = store.require("sample", sample_id)
        sample.update(patch.model_dump(exclude_none=True))
        store.put("sample", sample)
        return sample

    @app.delete("/api/samples/{sample_id}", status_code=204)
    async def delete_sample(sample_id: str):
        sample = store.require("sample", sample_id)
        if any(e["sample_id"] == sample_id and e["status"] in ACTIVE for e in store.all("experiment")):
            raise HTTPException(409, "这段声音正在用于实验，请先取消实验。")
        store.delete("sample", sample_id)
        store.audio_path(sample["audio_url"]).unlink(missing_ok=True)
        return Response(status_code=204)

    @app.get("/api/providers")
    def providers():
        by_id = {p["id"]: p for p in store.all("provider")}
        return [by_id[p["id"]] for p in PROVIDERS]

    @app.put("/api/providers/{provider_id}")
    async def update_provider(provider_id: str, config: ProviderUpdate):
        provider = store.require("provider", provider_id)
        provider.update(config.model_dump(), connected=None)
        store.put("provider", provider)
        return provider

    @app.post("/api/providers/{provider_id}/test")
    async def test_provider(provider_id: str):
        provider = store.require("provider", provider_id)
        try:
            async with httpx.AsyncClient(timeout=8, transport=transport, trust_env=False) as client:
                await verify_provider(client, provider)
            result = {"ok": True, "message": "模型服务连接正常。首次生成可能需要加载或下载权重。"}
        except httpx.ConnectError:
            result = {"ok": False, "message": "无法连接，请先启动对应模型服务并检查端口。"}
        except httpx.TimeoutException:
            result = {"ok": False, "message": "连接超时，请检查模型服务是否正在启动。"}
        except ValueError as exc:
            result = {"ok": False, "message": str(exc)}
        except Exception:
            result = {"ok": False, "message": "该地址不是可用的 VoiceShow 模型桥接服务，请检查地址和服务日志。"}
        current = store.require("provider", provider_id)
        if current["base_url"] == provider["base_url"]:
            current["connected"] = result["ok"]
            store.put("provider", current)
        else:
            result = {"ok": False, "message": "服务地址在测试期间已更改，请重新测试。"}
        return result

    @app.get("/api/experiments")
    def experiments():
        return [public_experiment(exp) for exp in store.all("experiment")]

    @app.post("/api/experiments", status_code=201)
    async def create_experiment(config: ExperimentCreate):
        sample = store.require("sample", config.sample_id)
        if not sample["reference_text"].strip():
            raise HTTPException(422, "请先为参考声音填写准确的原文，克隆模型需要用它匹配参考录音。")
        if "f5-tts" in config.provider_ids and sample["duration_seconds"] > 12:
            raise HTTPException(422, "F5-TTS 的参考声音需在 2–12 秒之间，请选择更短的参考录音。")
        selected = [store.require("provider", pid) for pid in config.provider_ids]
        if any(not provider["enabled"] for provider in selected):
            raise HTTPException(422, "选择的模型已停用，请先在「模型连接」启用。")
        if sum(e["status"] in ACTIVE for e in store.all("experiment")) >= 10:
            raise HTTPException(429, "已有 10 个实验等待运行，请等待完成后再添加。")
        experiment_id = uid()
        audio_dir = store.audio / "experiments" / experiment_id
        audio_dir.mkdir(parents=True)
        try:
            shutil.copyfile(store.audio_path(sample["audio_url"]), audio_dir / "reference.wav")
            exp = {"id": experiment_id, "name": config.name, "sample_id": sample["id"], "sample_name": sample["name"], "reference_audio_url": f"/api/audio/experiments/{experiment_id}/reference.wav", "reference_text": sample["reference_text"], "created_at": now(), "status": "queued", "language": config.language, "seed": config.seed, "speed": config.speed, "repeats": config.repeats, "provider_snapshots": {p["id"]: p for p in selected}, "runs": []}
            for index, text in enumerate(config.texts):
                for repeat in range(config.repeats):
                    for provider in selected:
                        exp["runs"].append({"id": uid(), "provider_id": provider["id"], "provider_name": provider["name"], "text": text, "text_index": index, "repeat_index": repeat, "status": "queued", "seed": config.seed + repeat, "speed": config.speed, "audio_url": None, "duration_seconds": None, "elapsed_seconds": None, "rtf": None, "error": None, "ratings": {"similarity": None, "naturalness": None, "clarity": None, "notes": ""}})
            store.put("experiment", exp)
        except Exception:
            shutil.rmtree(audio_dir, ignore_errors=True)
            raise
        worker.event.set()
        return public_experiment(exp)

    @app.get("/api/experiments/{experiment_id}")
    def get_experiment(experiment_id: str):
        return public_experiment(store.require("experiment", experiment_id))

    @app.post("/api/experiments/{experiment_id}/cancel")
    async def cancel_experiment(experiment_id: str):
        exp = store.require("experiment", experiment_id)
        if exp["status"] in ACTIVE:
            exp["status"] = "cancelled"
            for run in exp["runs"]:
                if run["status"] in ACTIVE:
                    run.update(status="cancelled", error="实验已取消。")
            store.put("experiment", exp)
            if worker.running_id == experiment_id and worker.running_task:
                worker.running_task.cancel()
        return public_experiment(exp)

    @app.delete("/api/experiments/{experiment_id}", status_code=204)
    async def delete_experiment(experiment_id: str):
        exp = store.require("experiment", experiment_id)
        if exp["status"] in ACTIVE:
            raise HTTPException(409, "请先取消正在进行的实验，再删除记录。")
        store.delete("experiment", experiment_id)
        shutil.rmtree(store.audio / "experiments" / experiment_id, ignore_errors=True)
        return Response(status_code=204)

    @app.patch("/api/runs/{run_id}/ratings")
    async def rate_run(run_id: str, ratings: Ratings):
        for exp in store.all("experiment"):
            for run in exp["runs"]:
                if run["id"] == run_id:
                    if run["status"] != "completed":
                        raise HTTPException(409, "只有成功生成的音频可以评分。")
                    run["ratings"] = ratings.model_dump()
                    store.put("experiment", exp)
                    return run
        raise HTTPException(404, "找不到这条生成结果。")

    @app.get("/api/experiments/{experiment_id}/export")
    def export_experiment(experiment_id: str):
        exp = store.require("experiment", experiment_id)
        output = io.StringIO(newline="")
        writer = csv.writer(output)
        writer.writerow(["experiment_id", "experiment", "created_at", "sample", "reference_text", "language", "provider", "model_id", "text_index", "repeat_index", "text", "seed", "speed", "status", "duration_seconds", "elapsed_seconds", "rtf", "similarity", "naturalness", "clarity", "notes", "error"])
        # Prevent spreadsheet formula interpretation of user-provided text.
        def safe(value):
            if isinstance(value, str) and value.lstrip().startswith(("=", "+", "-", "@", "\t", "\r")):
                return "'" + value
            return value
        for run in exp["runs"]:
            writer.writerow([safe(v) for v in [exp["id"], exp["name"], exp["created_at"], exp["sample_name"], exp["reference_text"], exp["language"], run["provider_name"], exp["provider_snapshots"][run["provider_id"]]["model_id"], run["text_index"], run["repeat_index"], run["text"], run["seed"], run["speed"], run["status"], run["duration_seconds"], run["elapsed_seconds"], run["rtf"], run["ratings"]["similarity"], run["ratings"]["naturalness"], run["ratings"]["clarity"], run["ratings"]["notes"], run["error"]]])
        return Response(content=output.getvalue().encode("utf-8-sig"), media_type="text/csv; charset=utf-8", headers={"Content-Disposition": f'attachment; filename="voiceshow-{experiment_id}.csv"'})

    @app.get("/api/audio/{audio_path:path}")
    def audio_file(audio_path: str):
        path = store.audio_path("/api/audio/" + audio_path)
        if not path.is_file() or path.suffix != ".wav":
            raise HTTPException(404, "找不到音频。")
        return FileResponse(path, media_type="audio/wav", filename=path.name, content_disposition_type="inline")

    static_directory = next((p for p in [ROOT / "frontend" / "dist", ROOT / "dist"] if (p / "index.html").exists()), None)
    if static_directory:
        app.mount("/assets", StaticFiles(directory=static_directory / "assets"), name="assets")

        @app.get("/{path:path}")
        def frontend(path: str):
            if path == "api" or path.startswith("api/"):
                raise HTTPException(404, "找不到这个接口。")
            target = (static_directory / path).resolve()
            if target.is_relative_to(static_directory.resolve()) and target.is_file():
                return FileResponse(target)
            return FileResponse(static_directory / "index.html")
    return app


app = create_app()
