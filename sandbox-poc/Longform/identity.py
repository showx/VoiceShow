"""From sandbox-poc: ../.venv-mlx/bin/python -B Longform/identity.py dist/long-results"""

import argparse
import json
import sys
from collections import defaultdict
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from compare_voices import BASE, cached_base, embed, load_encoder, stats, unit


TARGET = "Vivian"
VARIANTS = ("grouped", "single")


def report(folder):
    return json.loads((folder / "report.json").read_text(encoding="utf-8"))["runs"]


def references(encoder, folder):
    # Retries and reverse-order switchbacks are not independent observations.
    unique = defaultdict(dict)
    for r in report(folder):
        unique[r["speaker"]].setdefault((r["text"], r["seed"]), r)
    prompts = {t for t, _ in unique[TARGET]}
    expected = {(t, seed) for t in prompts for seed in (42, 137)}
    if len(unique) != 9 or len(prompts) != 4 or any(set(items) != expected for items in unique.values()):
        raise ValueError("Expected 9 voices, each with the same 4 prompts and seeds 42 and 137")
    centroids, files, hashes = {}, {}, set()
    for speaker, items in unique.items():
        vectors = []
        for r in items.values():
            v, digest = embed(encoder, folder, r)
            if digest in hashes:
                raise ValueError(f"Duplicate reference audio: {r['file']}")
            hashes.add(digest)
            vectors.append(v)
        centroids[speaker] = unit(np.mean(vectors, axis=0))
        files[speaker] = [r["file"] for r in items.values()]
    return centroids, files, prompts


def rounded(value):
    return round(float(value), 5)


def summarize(indices, similarity, clips, scores):
    if not indices:
        return {"count": 0}
    sub = similarity[np.ix_(indices, indices)]
    first, last = indices[0], indices[-1]
    return {
        "count": len(indices),
        "first": clips[first]["file"], "last": clips[last]["file"],
        "pairwise": stats(sub[np.triu_indices(len(indices), 1)].tolist()),
        "adjacent": stats(np.diag(sub, 1).tolist()),
        "firstToLast": rounded(similarity[first, last]) if first != last else None,
        "meanVivian": rounded(np.mean(scores[indices])),
        "minVivian": rounded(np.min(scores[indices])),
        "correct": sum(clips[i]["nearest"] == TARGET for i in indices),
    }


def analyze(runs, directory, encoder, centroids, prompts, thirds):
    names = list(centroids)
    target = names.index(TARGET)
    refs = np.stack(list(centroids.values()))
    clips, vectors, skipped, seen = [], [], [], set()
    for run in runs:
        if run["speaker"] != TARGET:
            raise ValueError(f"Expected {TARGET}, got {run['speaker']} for {run['file']}")
        path = (directory / run["file"]).resolve()
        if path in seen:
            skipped.append(run["file"])
            continue
        seen.add(path)
        vector, _ = embed(encoder, directory, run)
        vectors.append(vector)
        clips.append({"paragraph": run["paragraph"], "file": run["file"],
                      "referenceTextOverlap": run["text"] in prompts})
    if not clips:
        raise ValueError("Missing a long-form test variant")

    vectors = np.stack(vectors)
    similarity = np.clip(vectors @ vectors.T, -1, 1)
    scores = vectors @ refs.T
    margins = []
    for i, (clip, row) in enumerate(zip(clips, scores)):
        best = int(np.argmax(row))
        other = max((j for j in range(len(names)) if j != target), key=row.__getitem__)
        margin = row[target] - row[other]
        margins.append(margin)
        tie = np.count_nonzero(row[best] - row < 1e-9) > 1
        clip.update(
            vivian=rounded(row[target]), nearest=None if tie else names[best],
            bestOther=names[other], bestOtherCosine=rounded(row[other]), margin=rounded(margin),
            toFirst=rounded(similarity[i, 0]) if i else None,
            toPrevious=rounded(similarity[i, i-1]) if i else None,
        )

    def summary(paragraphs):
        indices = [i for i, clip in enumerate(clips) if clip["paragraph"] in paragraphs]
        return summarize(indices, similarity, clips, scores[:, target])

    paragraphs = list(dict.fromkeys(c["paragraph"] for c in clips))
    first = [i for i, c in enumerate(clips) if c["paragraph"] in thirds["early"]]
    last = [i for i, c in enumerate(clips) if c["paragraph"] in thirds["late"]]
    return {
        "overall": summary(set(paragraphs)),
        "thirds": {name: summary(group) for name, group in thirds.items()},
        "earlyVsLate": stats(similarity[np.ix_(first, last)].ravel().tolist()),
        "paragraphs": {p: summary({p}) for p in paragraphs},
        "weakestMargin": clips[int(np.argmin(margins))],
        "lowestVivian": clips[int(np.argmin(scores[:, target]))],
        "falseMatches": [clip for clip in clips if clip["nearest"] != TARGET],
        "skippedDuplicateFiles": skipped,
        "clips": clips,
    }


def evaluate(directory):
    runs = report(directory)
    selected = {v: [r for r in runs if r.get("variant") == v] for v in VARIANTS}
    paragraphs = list(dict.fromkeys(r["paragraph"] for r in selected["grouped"]))
    if not paragraphs or any(type(p) is not int or p < 1 for p in paragraphs):
        raise ValueError("Expected positive paragraph numbers in grouped runs")
    if {r["paragraph"] for r in selected["single"]} != set(paragraphs):
        raise ValueError("Grouped and single runs must cover the same paragraphs")
    # Match narrative positions even when grouping changes the number of files.
    thirds = {k: v.tolist() for k, v in zip(("early", "middle", "late"), np.array_split(paragraphs, 3))}
    base = cached_base()
    encoder = load_encoder(base)
    centroids, files, prompts = references(encoder, directory.parent / "custom-results")
    return {
        "encoder": BASE + " / ECAPA-TDNN", "revision": base.name,
        "target": TARGET, "referenceFiles": files, "paragraphThirds": thirds,
        "method": "Cosine of unit embeddings. Nine normalized mean references, 8 clips each. "
                  "Nearest by cosine, ties count as misses. Margin = Vivian minus best alternative. "
                  "Each file counts once per variant, in report order. Thirds split by paragraph.",
        "limits": "Related encoder, descriptive only. Clip lengths, prompts and dialects can affect scores. "
                  "No calibrated quality or identity threshold.",
        **{v: analyze(selected[v], directory, encoder, centroids, prompts, thirds) for v in VARIANTS},
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    folder = parser.parse_args().directory.resolve()
    result = evaluate(folder)
    output = folder / "identity.json"
    output.write_text(json.dumps(result, indent=2, ensure_ascii=False, allow_nan=False) + "\n", encoding="utf-8")
    for variant in VARIANTS:
        summary = result[variant]["overall"]
        print(variant, f"{summary['correct']}/{summary['count']} nearest {TARGET}", summary)
    print(output)
