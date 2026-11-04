"""Integration checks with a real WAV reference and an isolated mock model service.

Run: .venv/bin/python -m unittest discover -s backend/tests -v
"""

import asyncio
import csv
import io
import json
import math
import os
import struct
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch as patch_environment
import wave
from pathlib import Path

import httpx
from fastapi.testclient import TestClient

# Isolate the default ASGI app created during import, as well as each test app.
# Running tests must not update the real workspace's catalog/connection state.
_module_data = tempfile.TemporaryDirectory(prefix="voiceshow-tests-")
unittest.addModuleCleanup(_module_data.cleanup)
with patch_environment.dict(os.environ, {"VOICESHOW_DATA_DIR": _module_data.name}):
    from backend.app import PROVIDERS, Store, create_app


def healthy_model(request):
    model_ids = {8010: PROVIDERS[0]["model_id"], 8011: PROVIDERS[1]["model_id"], 8012: PROVIDERS[2]["model_id"]}
    return httpx.Response(200, json={"status": "ok", "model_id": model_ids[request.url.port]})


def wav_bytes(seconds=3, channels=1, rate=24000):
    stream = io.BytesIO()
    with wave.open(stream, "wb") as wav:
        wav.setnchannels(channels)
        wav.setsampwidth(2)
        wav.setframerate(rate)
        frames = bytearray()
        for i in range(int(seconds * rate)):
            frames.extend(struct.pack("<h", int(math.sin(i * 440 * 2 * math.pi / rate) * 8000)) * channels)
        wav.writeframes(frames)
    return stream.getvalue()


class ApiTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.directory = Path(self.temp.name)
        self.calls = []
        self.active = 0
        self.max_active = 0

        async def service(request):
            if request.url.path == "/health":
                return healthy_model(request)
            self.calls.append(request)
            self.active += 1
            self.max_active = max(self.max_active, self.active)
            try:
                await asyncio.sleep(0.01)
                return httpx.Response(200, content=wav_bytes(1.5), headers={"content-type": "audio/wav"})
            finally:
                self.active -= 1

        self.service = service
        self.client = self.make_client(service)
        self.client.__enter__()

    def make_client(self, handler):
        self.app = create_app(self.directory, transport=httpx.MockTransport(handler))
        return TestClient(self.app)

    def tearDown(self):
        self.client.__exit__(None, None, None)
        self.temp.cleanup()

    def sample(self, seconds=3, **fields):
        data = {"name": "参考声音", "reference_text": "今天阳光很好。", **fields}
        response = self.client.post("/api/samples", files={"file": ("original.wav", wav_bytes(seconds, channels=2, rate=44100), "audio/wav")}, data=data)
        self.assertEqual(response.status_code, 201, response.text)
        return response.json()

    def experiment(self, sample, **fields):
        data = {"name": "对比实验", "sample_id": sample["id"], "provider_ids": ["qwen3-0.6b"], "texts": ["你好，世界。"], "language": "Chinese", "seed": 42, "speed": 1, "repeats": 1, **fields}
        response = self.client.post("/api/experiments", json=data)
        self.assertEqual(response.status_code, 201, response.text)
        return response.json()

    def wait_done(self, experiment_id):
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            result = self.client.get(f"/api/experiments/{experiment_id}").json()
            if result["status"] not in {"queued", "running"}:
                return result
            time.sleep(0.02)
        self.fail("experiment did not finish")

    def test_upload_normalization_and_validation(self):
        sample = self.sample()
        self.assertEqual(sample["sample_rate"], 24000)
        self.assertEqual(sample["duration_seconds"], 3)
        audio = self.client.get(sample["audio_url"])
        with wave.open(io.BytesIO(audio.content)) as wav:
            self.assertEqual(wav.getnchannels(), 1)
            self.assertEqual(wav.getframerate(), 24000)
        invalid = self.client.post("/api/samples", files={"file": ("bad.wav", b"not audio")}, data={"name": "bad"})
        self.assertEqual(invalid.status_code, 400)
        short = self.client.post("/api/samples", files={"file": ("short.wav", wav_bytes(.5))}, data={"name": "short"})
        self.assertEqual(short.status_code, 400)
        silent_stream = io.BytesIO()
        with wave.open(silent_stream, "wb") as wav:
            wav.setnchannels(1)
            wav.setsampwidth(2)
            wav.setframerate(24000)
            wav.writeframes(b"\0" * 3 * 24000 * 2)
        silent = self.client.post("/api/samples", files={"file": ("silent.wav", silent_stream.getvalue())}, data={"name": "silent"})
        self.assertEqual(silent.status_code, 400)
        self.assertIn("静音", silent.json()["detail"])
        patched = self.client.patch(f"/api/samples/{sample['id']}", json={"name": "新的名称"})
        self.assertEqual(patched.json()["name"], "新的名称")
        self.assertEqual(self.client.get("/api/audio/%2e%2e/voiceshow.sqlite3").status_code, 404)

    def test_batch_serial_synthesis_ratings_csv_and_reference_snapshot(self):
        sample = self.sample()
        exp = self.experiment(sample, name="=SUM(A1)", provider_ids=["qwen3-0.6b", "qwen3-1.7b"], texts=["短句。", "另一个句子。"], repeats=2)
        result = self.wait_done(exp["id"])
        self.assertEqual(result["status"], "completed", result)
        self.assertEqual(len(result["runs"]), 8)
        self.assertEqual(self.max_active, 1)
        self.assertEqual(len(self.calls), 8)
        self.assertTrue(all(r["ratings"]["similarity"] is None for r in result["runs"]))
        for run in result["runs"]:
            self.assertEqual(run["duration_seconds"], 1.5)
            self.assertIsNotNone(run["rtf"])
            self.assertEqual(self.client.get(run["audio_url"]).status_code, 200)
        request_bytes = self.calls[0].content
        for field in (b'name="reference_audio"', b'name="reference_text"', b'name="text"', b'name="seed"', b'name="speed"'):
            self.assertIn(field, request_bytes)
        self.assertNotIn("provider_snapshots", result)
        run = result["runs"][0]
        rating = self.client.patch(f"/api/runs/{run['id']}/ratings", json={"similarity": 5, "naturalness": 4, "clarity": 3, "notes": "=danger"})
        self.assertEqual(rating.status_code, 200)
        csv_response = self.client.get(f"/api/experiments/{exp['id']}/export")
        rows = list(csv.reader(io.StringIO(csv_response.content.decode("utf-8-sig"))))
        self.assertEqual(len(rows), 9)
        self.assertEqual(rows[1][1], "'=SUM(A1)")
        self.assertIn("'=danger", rows[1])
        self.assertEqual(rows[1][rows[0].index("reference_text")], "今天阳光很好。")
        self.assertEqual(self.client.delete(f"/api/samples/{sample['id']}").status_code, 204)
        self.assertEqual(self.client.get(result["reference_audio_url"]).status_code, 200)
        self.assertEqual(self.client.get(sample["audio_url"]).status_code, 404)
        self.assertEqual(self.client.delete(f"/api/experiments/{exp['id']}").status_code, 204)
        self.assertEqual(self.client.get(result["reference_audio_url"]).status_code, 404)

    def test_streaming_webm_without_duration_metadata(self):
        for seconds, expected_status in [(3, 201), (.5, 400), (31.5, 400)]:
            with self.subTest(seconds=seconds):
                # Pipe output is non-seekable, like MediaRecorder, so FFmpeg
                # cannot write a finalized WebM duration into its header.
                encoded = subprocess.run(["ffmpeg", "-v", "error", "-i", "pipe:0", "-c:a", "libopus", "-f", "webm", "pipe:1"], input=wav_bytes(seconds), capture_output=True, check=True, timeout=15).stdout
                probe_file = self.directory / "recording.webm"
                probe_file.write_bytes(encoded)
                probe = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "json", str(probe_file)], capture_output=True, check=True, timeout=10)
                self.assertNotIn("duration", json.loads(probe.stdout).get("format", {}))
                response = self.client.post("/api/samples", files={"file": ("recording.webm", encoded, "audio/webm")}, data={"name": "浏览器录音", "reference_text": "测试"})
                self.assertEqual(response.status_code, expected_status, response.text)
                if expected_status == 201:
                    self.assertAlmostEqual(response.json()["duration_seconds"], seconds, places=1)
                    self.assertEqual(response.json()["sample_rate"], 24000)
                else:
                    self.assertIn("2–30", response.json()["detail"])

    def test_invalid_model_response_becomes_partial(self):
        self.client.__exit__(None, None, None)

        async def service(request):
            if request.url.path == "/health":
                return healthy_model(request)
            if request.url.port == 8011:
                return httpx.Response(200, content=b"not a wav")
            return httpx.Response(200, content=wav_bytes(1))

        self.client = self.make_client(service)
        self.client.__enter__()
        sample = self.sample()
        result = self.wait_done(self.experiment(sample, provider_ids=["qwen3-0.6b", "qwen3-1.7b"])["id"])
        self.assertEqual(result["status"], "partial")
        failed = next(r for r in result["runs"] if r["status"] == "failed")
        self.assertIn("音频", failed["error"])
        self.assertIsNone(failed["audio_url"])
        self.assertEqual(self.client.patch(f"/api/runs/{failed['id']}/ratings", json={"similarity": 5}).status_code, 409)

    def test_cancel_during_request_does_not_write_audio_and_queue_continues(self):
        self.client.__exit__(None, None, None)
        count = 0

        async def service(request):
            nonlocal count
            if request.url.path == "/health":
                return healthy_model(request)
            count += 1
            if count == 1:
                await asyncio.sleep(30)
            return httpx.Response(200, content=wav_bytes(1))

        self.client = self.make_client(service)
        self.client.__enter__()
        sample = self.sample()
        first = self.experiment(sample)
        deadline = time.monotonic() + 5
        while count < 1 and time.monotonic() < deadline:
            time.sleep(.01)
        self.assertEqual(count, 1)
        self.assertEqual(self.client.delete(f"/api/samples/{sample['id']}").status_code, 409)
        self.assertEqual(self.client.delete(f"/api/experiments/{first['id']}").status_code, 409)
        self.assertEqual(self.client.post(f"/api/experiments/{first['id']}/cancel").json()["status"], "cancelled")
        second = self.experiment(sample)
        self.assertEqual(self.wait_done(second["id"])["status"], "completed")
        cancelled = self.client.get(f"/api/experiments/{first['id']}").json()
        self.assertEqual(cancelled["status"], "cancelled")
        self.assertIsNone(cancelled["runs"][0]["audio_url"])

    def test_provider_configuration_and_experiment_validation(self):
        self.assertTrue(self.client.post("/api/providers/qwen3-0.6b/test").json()["ok"])
        bad = self.client.put("/api/providers/qwen3-0.6b", json={"base_url": "file:///tmp", "enabled": True})
        self.assertEqual(bad.status_code, 422)
        sample = self.sample(reference_text="")
        request = {"name": "test", "sample_id": sample["id"], "provider_ids": ["qwen3-0.6b"], "texts": ["text"]}
        self.assertEqual(self.client.post("/api/experiments", json=request).status_code, 422)
        self.client.patch(f"/api/samples/{sample['id']}", json={"reference_text": "参考原文"})
        request["texts"] = [" "]
        self.assertEqual(self.client.post("/api/experiments", json=request).status_code, 422)
        request["texts"] = ["text"]
        request["provider_ids"] = ["missing"]
        self.assertEqual(self.client.post("/api/experiments", json=request).status_code, 404)

    def test_restart_marks_interrupted_task_and_preserves_records(self):
        self.app.state.store.put("experiment", {"id": "interrupted", "status": "running", "runs": [{"status": "running"}, {"status": "completed"}]})
        self.client.__exit__(None, None, None)
        self.client = self.make_client(self.service)
        self.client.__enter__()
        exp = self.client.get("/api/experiments/interrupted").json()
        self.assertEqual(exp["status"], "failed")
        self.assertIn("中断", exp["runs"][0]["error"])
        self.assertEqual(exp["runs"][1]["status"], "completed")

    def test_model_identity_mismatch_is_rejected_before_synthesis(self):
        self.client.__exit__(None, None, None)
        synth_calls = []

        async def service(request):
            if request.url.path == "/health":
                return httpx.Response(200, json={"status": "ok", "model_id": "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-4bit"})
            synth_calls.append(request)
            return httpx.Response(200, content=wav_bytes(1))

        self.client = self.make_client(service)
        self.client.__enter__()
        test = self.client.post("/api/providers/qwen3-1.7b/test").json()
        self.assertFalse(test["ok"])
        self.assertIn("模型不匹配", test["message"])
        good = self.client.post("/api/providers/qwen3-0.6b/test").json()
        self.assertTrue(good["ok"])
        sample = self.sample()
        result = self.wait_done(self.experiment(sample, provider_ids=["qwen3-1.7b"])["id"])
        self.assertEqual(result["status"], "failed")
        self.assertIn("模型不匹配", result["runs"][0]["error"])
        self.assertEqual(len(synth_calls), 0)

    def test_missing_model_identity_is_rejected_before_synthesis(self):
        self.client.__exit__(None, None, None)
        synth_calls = []

        async def service(request):
            if request.url.path == "/health":
                return httpx.Response(200, json={"status": "ok"})
            synth_calls.append(request)
            return httpx.Response(200, content=wav_bytes(1))

        self.client = self.make_client(service)
        self.client.__enter__()
        test = self.client.post("/api/providers/qwen3-0.6b/test").json()
        self.assertFalse(test["ok"])
        self.assertIn("model_id", test["message"])
        sample = self.sample()
        result = self.wait_done(self.experiment(sample)["id"])
        self.assertEqual(result["status"], "failed")
        self.assertIn("model_id", result["runs"][0]["error"])
        self.assertEqual(len(synth_calls), 0)

    def test_catalog_metadata_updates_without_overwriting_user_configuration(self):
        store = self.app.state.store
        old = store.require("provider", "f5-tts")
        old.update(name="F5-TTS · MLX", model_id="lucasnewman/f5-tts-mlx", description="outdated", docs_url="https://example.com/old", kind="outdated", base_url="http://127.0.0.1:9012", enabled=False, connected=True)
        store.put("provider", old)
        sample = self.sample()
        sample_before = store.require("sample", sample["id"])
        store.put("experiment", {"id": "retained-history", "status": "completed", "runs": []})
        migrated = Store(self.directory)
        provider = migrated.require("provider", "f5-tts")
        self.assertEqual(provider["name"], "F5-TTS · MPS")
        self.assertEqual(provider["model_id"], "F5TTS_v1_Base")
        self.assertEqual(provider["kind"], "bridge")
        self.assertEqual(provider["docs_url"], "https://github.com/SWivid/F5-TTS")
        self.assertEqual(provider["base_url"], "http://127.0.0.1:9012")
        self.assertFalse(provider["enabled"])
        self.assertIsNone(provider["connected"])
        self.assertEqual(migrated.require("sample", sample["id"]), sample_before)
        self.assertTrue(migrated.audio_path(sample["audio_url"]).is_file())
        self.assertEqual(migrated.require("experiment", "retained-history"), {"id": "retained-history", "status": "completed", "runs": []})


if __name__ == "__main__":
    unittest.main()
