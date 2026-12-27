"""Build a local listening page and two PCM montages after verification."""
import hashlib
import json
import wave
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent / "dist" / "custom-results"


def join_clips(target, clips):
    """Preserve PCM, including the model's own pauses. Insert 400 ms between clips."""
    with wave.open(str(ROOT / target), "wb") as out:
        out.setparams((1, 2, 24000, 0, "NONE", "not compressed"))
        for index, clip in enumerate(clips):
            with wave.open(str(ROOT / clip["file"]), "rb") as src:
                assert src.getparams()[:4] == (1, 2, 24000, clip["sampleCount"])
                data = src.readframes(src.getnframes())
                assert hashlib.sha256(data).hexdigest() == clip["pcmSHA256"]
            if index:
                out.writeframesraw(bytes(9600 * 2))
            out.writeframesraw(data)


def main():
    report = json.loads((ROOT / "report.json").read_text())
    scores = json.loads((ROOT / "voices.json").read_text())
    samples = {}
    for item in report["runs"]:
        key = item["speaker"], item["text"], item["seed"]
        original = samples.setdefault(key, item)
        assert original["pcmSHA256"] == item["pcmSHA256"]
    voices = list(dict.fromkeys(v for v, _, _ in samples))
    texts = list(dict.fromkeys(t for _, t, _ in samples))
    seeds = sorted({s for _, _, s in samples})
    assert len(voices) == 9 and len(texts) == 4 and seeds == [42, 137]
    assert len(samples) == scores["uniqueConditions"] == 72
    assert len(scores["repeats"]) == 10 and all(r["samePCM"] for r in scores["repeats"])
    join_clips("vivian-four.wav", [samples["Vivian", t, 42] for t in texts])
    join_clips("nine-voices.wav", [samples[v, texts[2], 42] for v in voices])
    transcript_path = ROOT / "transcripts.json"
    transcripts = json.loads(transcript_path.read_text()) if transcript_path.exists() else {}
    similarity = [scores["perSpeaker"][v]["sameVoiceDifferentTextSameSeed"]["mean"] for v in voices]
    base = ROOT / "base"
    if (base / "voices.json").exists():
        baseline = json.loads((base / "report.json").read_text())["runs"]
        base_scores = json.loads((base / "voices.json").read_text())
        voices.append("Base")
        similarity.append(base_scores["cosine"]["sameVoiceDifferentTextSameSeed"]["mean"])
        for clip in baseline:
            samples["Base", clip["text"], clip["seed"]] = dict(clip, file="base/" + clip["file"])
        if (base / "transcripts.json").exists():
            for file, phrase in json.loads((base / "transcripts.json").read_text()).items():
                transcripts["base/" + file] = phrase
    data = {
        "voices": voices, "texts": texts, "seeds": seeds,
        "clips": {s: [[{k: samples[v, t, s][k] for k in ("file", "audioSeconds")} for t in texts]
                      for v in voices] for s in seeds},
        "similarity": similarity, "transcripts": transcripts,
        "same": scores["cosine"]["sameVoiceDifferentTextSameSeed"]["mean"],
        "different": scores["cosine"]["differentVoiceSameTextSameSeed"]["mean"],
        "matches": scores["leaveOneTextOut"]["correct"],
        "caveat": "　".join(
            f"仅用种子 {s} 作参照时，匹配正确 {scores['perSeed'][str(s)]['leaveOneTextOut']['correct']} / 36。"
            for s in seeds
        ),
    }
    html = (HERE / "listen.html").read_text()
    payload = json.dumps(data, ensure_ascii=False).replace("<", r"\u003c")
    (ROOT / "index.html").write_text(html.replace("/* data */null", payload))


if __name__ == "__main__":
    main()
