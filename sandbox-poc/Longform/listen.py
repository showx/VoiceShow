"""Make a local audition page. The browser reads the adjacent WAVs directly."""
import json
from pathlib import Path

folder = Path(__file__).resolve().parent.parent / "dist" / "long-results"
def load(name):
    return json.loads((folder / name).read_text())

report = load("report.json")
timings = load("timing.json")
paragraphs = [s.strip() for s in (folder / "essay.txt").read_text().splitlines() if s.strip()]
data = {"paragraphs": paragraphs, "tracks": []}
for variant, title in [("grouped", "两句一组"), ("single", "逐句生成")]:
    book = report["books"][variant]
    joins = timings[variant]["joins"]
    for raw in [False, True]:
        label = title + " · " + ("直接拼接" if raw else "调整停顿")
        mid, pause = ("rawMid", "rawPause") if raw else ("mid", "pause")
        breaks = [[round(j[mid], 3), round(j[pause], 3)] for j in joins if j["paragraphBreak"]]
        assert len(breaks) == len(paragraphs) - 1
        data["tracks"].append(dict(label=label, file=book["rawPath" if raw else "path"], cuts=[[0,0]] + breaks))
template = Path(__file__).with_name("listen.html").read_text()
payload = json.dumps(data, ensure_ascii=False).replace("<", r"\u003c")
(folder / "index.html").write_text(template.replace("/* data */null", payload))
