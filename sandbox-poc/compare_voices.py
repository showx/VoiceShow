"""Offline host-side comparison of probe WAVs, using only the Base ECAPA encoder.

.venv-mlx/bin/python -B sandbox-poc/compare_voices.py sandbox-poc/dist/custom-results
"""

import argparse
import hashlib
import json
import os
from collections import defaultdict
from itertools import combinations
from pathlib import Path

os.environ["HF_HUB_OFFLINE"] = "1"

import mlx.core as mx
import numpy as np
import soundfile as sf
from mlx_audio.tts.models.qwen3_tts.config import Qwen3TTSSpeakerEncoderConfig
from mlx_audio.tts.models.qwen3_tts.qwen3_tts import mel_spectrogram
from mlx_audio.tts.models.qwen3_tts.speaker_encoder import Qwen3TTSSpeakerEncoder


BASE = "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-4bit"


def cached_base():
    hub = Path(os.environ.get("HF_HOME", "~/.cache/huggingface")).expanduser() / "hub"
    root = Path(os.environ.get("HF_HUB_CACHE", hub)) / ("models--" + BASE.replace("/", "--"))
    return root / "snapshots" / (root / "refs/main").read_text().strip()


def load_encoder(folder):
    config = json.loads((folder / "config.json").read_text())
    if config.get("tts_model_type") != "base" or config.get("tts_model_size") != "0b6":
        raise ValueError("Expected a local Qwen3-TTS 0.6B Base snapshot")
    encoder = Qwen3TTSSpeakerEncoder(Qwen3TTSSpeakerEncoderConfig(**config["speaker_encoder_config"]))
    # MLX loads tensors lazily. sanitize selects only speaker_encoder.* keys.
    weights = encoder.sanitize(mx.load(str(folder / "model.safetensors")))
    encoder.load_weights(list(weights.items()), strict=True)
    encoder.eval()
    return encoder


def unit(vector):
    norm = np.linalg.norm(vector)
    if not np.isfinite(norm) or norm < 1e-12:
        raise ValueError("Invalid speaker embedding")
    return vector / norm


def embed(encoder, directory, run):
    path = (directory / run["file"]).resolve()
    if not path.is_relative_to(directory) or path.suffix.lower() != ".wav":
        raise ValueError(f"Expected a WAV file inside the results directory: {path}")
    with sf.SoundFile(path) as f:
        if f.channels != 1 or f.samplerate != 24000 or f.subtype != "PCM_16" or f.frames < 12000:
            raise ValueError(f"Expected at least 0.5 s of mono PCM16 at 24 kHz: {path}")
        pcm = f.read(dtype="int16")
    digest = hashlib.sha256(pcm.astype("<i2", copy=False).tobytes()).hexdigest()
    if run.get("pcmSHA256", digest) != digest or run.get("sampleCount", pcm.size) != pcm.size:
        raise ValueError(f"Audio does not match report: {path}")
    audio = pcm.astype(np.float32) / 32768
    if np.sqrt(np.mean(audio**2)) <= 0.001:
        raise ValueError(f"Near-silent waveform: {path}")
    vector = encoder(mel_spectrogram(mx.array(audio)))[0].astype(mx.float32)
    return unit(np.asarray(vector, dtype=np.float64)), digest


def stats(scores):
    if not scores:
        return {"pairs": 0}
    return {"pairs": len(scores), **{
        key: round(float(fn(scores)), 5)
        for key, fn in (("mean", np.mean), ("median", np.median), ("min", min), ("max", max))
    }}


def classify(samples, speakers):
    # Withhold every seed of the test sentence across all speakers. Each
    # remaining sentence contributes one mean vector per candidate voice.
    references = {speaker: defaultdict(list) for speaker in speakers}
    for (speaker, text, _), (v, _) in samples.items():
        references[speaker][text].append(v)
    matches, failures = [], []
    if len(speakers) > 1:
        for (speaker, text, _), (v, file) in samples.items():
            scores = {}
            for other, groups in references.items():
                refs = [np.mean(vectors, axis=0) for t, vectors in groups.items() if t != text]
                if refs:
                    scores[other] = float(v @ unit(np.mean(refs, axis=0)))
            if len(scores) != len(speakers):
                continue
            best = max(scores, key=scores.get)
            margin = scores[speaker] - max(s for k, s in scores.items() if k != speaker)
            if sum(abs(s - scores[best]) < 1e-9 for s in scores.values()) > 1:
                best = None  # Equal scores cannot identify a speaker.
            match = {"file": file, "expected": speaker, "nearest": best,
                     "ownMinusBestOther": round(margin, 5)}
            matches.append(match)
            if speaker != best:
                refs = {s: [f for (voice, t, _), (_, f) in samples.items() if voice == s and t != text]
                        for s in (speaker, best) if s is not None}
                failures.append({**match, "referenceFiles": refs})
    correct = sum(m["expected"] == m["nearest"] for m in matches)
    return {"tested": len(matches), "correct": correct, "skipped": len(samples) - len(matches),
            "accuracy": round(correct / len(matches), 5) if matches else None,
            "falseMatches": failures, "matches": matches}


def compare(runs, encoder, directory):
    samples, digests, repeats = {}, {}, []
    mandarin = set()
    for run in runs:
        key = run["speaker"], run["text"], run["seed"]
        v, digest = embed(encoder, directory, run)
        if key in samples:
            first, file = samples[key]
            repeats.append({"files": [file, run["file"]], "samePCM": digest == digests[key],
                            "cosine": round(float(first @ v), 5)})
        else:
            samples[key] = v, run["file"]
            digests[key] = digest
            if run.get("codecLanguage") == "chinese":
                mandarin.add(key)

    speakers = sorted({s for s, _, _ in samples})
    seeds = sorted({seed for _, _, seed in samples})
    categories = ("sameVoiceDifferentText", "differentVoiceSameText", "differentVoiceDifferentText",
                  "sameVoiceSameTextDifferentSeed", "sameVoiceDifferentTextSameSeed",
                  "differentVoiceSameTextSameSeed")
    totals = {k: [] for k in categories}
    mandarin_pairs = {k: [] for k in categories}
    by_voice = {s: {k: [] for k in categories} for s in speakers}
    by_seed = {seed: {k: [] for k in categories[:3]} for seed in seeds}
    by_voice_pair = defaultdict(list)
    pairs = []
    for ((a, t, seed), (v, left)), ((b, u, other_seed), (w, right)) in combinations(samples.items(), 2):
        score = float(v @ w)
        if a == b:
            group = "sameVoiceDifferentText" if t != u else "sameVoiceSameTextDifferentSeed"
        else:
            group = "differentVoiceSameText" if t == u else "differentVoiceDifferentText"
        pairs.append({"left": left, "right": right, "cosine": round(score, 5),
                      "group": group, "sameSeed": seed == other_seed})
        groups = [group]
        if seed == other_seed:
            by_seed[seed][group].append(score)
            if a != b and t == u:
                by_voice_pair[tuple(sorted((a, b)))].append(score)
            if group + "SameSeed" in totals:
                groups.append(group + "SameSeed")
        for k in groups:
            totals[k].append(score)
            if (a, t, seed) in mandarin and (b, u, other_seed) in mandarin:
                mandarin_pairs[k].append(score)
            for speaker in {a, b}:
                by_voice[speaker][k].append(score)

    def summarize(groups):
        return {k: stats(scores) for k, scores in groups.items()}

    return {
        "encoder": BASE + " / ECAPA-TDNN",
        "scope": "Related model, descriptive cosine scores only. No quality or identity threshold.",
        "sampling": "First run per (speaker, text, seed). SameSeed groups are subsets. Pairs are not independent.",
        "runs": len(runs), "uniqueConditions": len(samples), "texts": len({t for _, t, _ in samples}),
        "repeats": repeats, "cosine": summarize(totals),
        "sameMandarinToken": {
            "speakers": sorted({key[0] for key in mandarin}),
            "cosine": summarize(mandarin_pairs),
            "leaveOneTextOut": classify({k: samples[k] for k in samples if k in mandarin},
                                        sorted({k[0] for k in mandarin})),
        },
        "perSpeaker": {s: summarize(groups) for s, groups in by_voice.items()},
        "perSeed": {
            seed: {"cosine": summarize(groups), "leaveOneTextOut": classify(
                {key: sample for key, sample in samples.items() if key[2] == seed}, speakers)}
            for seed, groups in by_seed.items()
        },
        "voicePairsSameTextSameSeed": [
            {"speakers": [a, b], **stats(scores)} for (a, b), scores in sorted(by_voice_pair.items())
        ],
        "leaveOneTextOut": classify(samples, speakers),
        "pairScores": pairs,
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("results", type=Path, help="Directory containing report.json and WAV files")
    parser.add_argument("--base", type=Path, help="Local Base snapshot directory (defaults to HF cache)")
    args = parser.parse_args()
    folder = args.results.resolve()
    runs = json.loads((folder / "report.json").read_text())["runs"]
    if not runs:
        parser.error("Empty results report")
    result = compare(runs, load_encoder(args.base or cached_base()), folder)
    print(json.dumps(result, ensure_ascii=False, indent=2, allow_nan=False))
