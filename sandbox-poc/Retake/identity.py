"""From sandbox-poc: ../.venv-mlx/bin/python -B Retake/identity.py dist/retake-results"""

import argparse
import json
import sys
from pathlib import Path

import numpy as np
import soundfile as sf

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from compare_voices import BASE, cached_base, load_encoder, mel_spectrogram, mx, unit
from Longform.identity import TARGET, references, rounded


RATE = 24000
WINDOW = RATE // 100
MARGIN = 120 * RATE // 1000


def segment(audio, begin, end, encoder):
    """Read only this interval. Keep the in-sentence pauses and original level."""
    if not 0 <= begin < end <= audio.frames:
        raise ValueError(f"Invalid interval [{begin}, {end}) for {audio.name}")
    audio.seek(begin)
    x = audio.read(end - begin, dtype="float32")
    if x.size != end - begin or x.size < WINDOW:
        raise ValueError(f"Truncated or too short: {audio.name} [{begin}, {end})")
    # Sample-aligned 10 ms running energy. -50 dBFS in amplitude is 1e-5 in power.
    integral = np.cumsum(np.r_[0., x.astype(np.float64) ** 2])
    active = np.flatnonzero(integral[WINDOW:] - integral[:-WINDOW] >= WINDOW * 1e-5)
    if not active.size:
        raise ValueError(f"Silent interval in {audio.name} [{begin}, {end})")
    left = max(0, int(active[0]) + WINDOW // 2 - MARGIN)
    right = min(x.size, int(active[-1]) + WINDOW // 2 + 1 + MARGIN)
    if right - left < RATE // 2:
        raise ValueError(f"Less than 0.5 seconds to assess in {audio.name} [{begin}, {end})")
    mel = mel_spectrogram(mx.array(x[left:right]))
    vector = encoder(mel)[0].astype(mx.float32)
    return unit(np.asarray(vector, dtype=np.float64)), [begin + left, begin + right]


def identify(vector, centroids):
    scores = {name: float(vector @ ref) for name, ref in centroids.items()}
    best = max(scores, key=scores.get)
    other = max((name for name in scores if name != TARGET), key=scores.get)
    if sum(scores[best] - score < 1e-9 for score in scores.values()) > 1:
        best = None
    return {
        "nearest": best, "isVivian": best == TARGET, "vivian": rounded(scores[TARGET]),
        "bestOther": other, "bestOtherCosine": rounded(scores[other]),
        "margin": rounded(scores[TARGET] - scores[other]),
    }


def evaluate(folder, report):
    base = cached_base()
    encoder = load_encoder(base)
    centroids, files, prompts = references(encoder, folder.parent / "custom-results")
    start, end = report["start"], report["end"]
    if not report["takes"]:
        raise ValueError("Missing replacement takes")

    def measure(name, stop):
        path = (folder / name).resolve()
        if not path.is_relative_to(folder) or path.suffix.lower() != ".wav":
            raise ValueError(f"Expected a WAV file in the results directory: {name}")
        with sf.SoundFile(path) as audio:
            if audio.samplerate != RATE or audio.channels != 1 or audio.subtype != "PCM_16":
                raise ValueError(f"Expected mono PCM16 at 24 kHz: {name}")
            previous, a = segment(audio, report["contextStart"], start, encoder)
            current, b = segment(audio, start, stop, encoder)
            following, c = segment(audio, stop, report["contextEnd"] + stop - end, encoder)
        comparisons = np.array([current @ previous, current @ following, current @ centroids[TARGET]])
        row = {
            "file": name, "intervals": {"previous": a, "target": b, "next": c},
            "toPrevious": rounded(comparisons[0]), "toNext": rounded(comparisons[1]),
            **identify(current, centroids),
            "previous": identify(previous, centroids), "next": identify(following, centroids),
        }
        return row, current, comparisons

    original, old, baseline = measure(report["before"], end)
    takes = []
    for take in report["takes"]:
        row, vector, comparisons = measure(take["file"], take["newEnd"])
        delta = comparisons - baseline
        row.update(seed=take["seed"], toOriginal=rounded(vector @ old),
                   deltaPrevious=rounded(delta[0]), deltaNext=rounded(delta[1]), deltaVivian=rounded(delta[2]))
        takes.append(row)
    return {
        "number": report["number"], "target": TARGET, "sampleRate": RATE,
        "encoder": BASE + " / ECAPA-TDNN", "revision": base.name, "referenceFiles": files,
        "referenceTextOverlap": [k for k in ("previousText", "originalText", "text", "nextText")
                                 if report[k] in prompts],
        "method": "Each [start,end) interval uses a 10 ms RMS gate at -50 dBFS and up to 120 ms "
                  "of existing audio on each side. All positions are samples in the indicated file. "
                  "Cosine to nine unit centroids (8 references each). Ties are misses. "
                  "Margin = Vivian minus strongest alternative. Deltas are take minus original.",
        "limits": "Related encoder. Text, duration and pauses affect scores. No listening-quality threshold.",
        "original": original, "takes": takes,
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    folder = parser.parse_args().directory.resolve()
    result = evaluate(folder, json.loads((folder / "report.json").read_text(encoding="utf-8")))
    output = folder / "identity.json"
    output.write_text(json.dumps(result, ensure_ascii=False, indent=2, allow_nan=False) + "\n", encoding="utf-8")
    for row in [result["original"], *result["takes"]]:
        print(row["file"], row["nearest"], "Vivian", row["vivian"],
              "previous", row["toPrevious"], "next", row["toNext"], "original", row.get("toOriginal"))
    print(output)
