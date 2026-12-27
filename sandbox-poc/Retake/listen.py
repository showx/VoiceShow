"""Create a file:// listening sheet. All audio stays next to index.html."""
from pathlib import Path
import json
import html

root = Path(__file__).resolve().parent.parent / "dist" / "retake-results"
def load(name):
    return json.loads((root / f"{name}.json").read_text())

report, audit, identity = (load(n) for n in ('report', 'audit', 'identity'))
page = '''<!doctype html>
<html lang="zh-CN">
<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>VoiceShow · Vivian 单句重录对比</title>
<style>
:root{font:16px/1.65 system-ui,sans-serif;color:#252722;background:#f8f7f3;--hot:#ad4116;--line:#dedfd8}
body{margin:0}main{max-width:890px;margin:auto;padding:26px 4vw 72px}
header,nav,footer,.links{display:flex;align-items:center;gap:14px;justify-content:space-between;flex-wrap:wrap}
header{color:#5b6056;font-size:14px}header b{font-size:21px;letter-spacing:-.5px;color:#242621}
h1{margin:24px 0 4px;font-size:28px}p{margin:4px 0 16px;color:#67685e}a{color:var(--hot);text-underline-offset:4px}
blockquote{margin:20px 0;padding:14px 22px;background:white;border-left:4px solid #dd6e3a;line-height:1.9}
blockquote div{color:#626459}blockquote b{font-size:21px;color:#9b3914}
section{border-top:1px solid var(--line);margin-top:14px}
article{display:grid;grid-template-columns:1fr 1.4fr 120px;align-items:center;gap:16px;border-bottom:1px solid var(--line);padding:16px 4px}
article.playing{background:#f8e8db}audio{width:100%;height:42px}strong,small{display:block}
small{color:#626459;font-size:14px;font-variant-numeric:tabular-nums}
.links{font-size:14px;justify-content:flex-end}footer{font-size:14px;margin-top:16px;justify-content:start}
select{font:inherit;font-size:15px;border:1px solid #b7b8b2;background:white;color:inherit;border-radius:8px;padding:6px 10px}
@media(max-width:720px){article{grid-template-columns:1fr auto;gap:6px}audio{grid-row:2;grid-column:1/-1}blockquote{padding:12px}blockquote b{font-size:18px}}
</style>
<main>
<header><b>VoiceShow</b><span>最后一班渡船 · 第 6 段 · 第 24 句</span></header>
<h1>Vivian 单句重录对比</h1>
<p>建议先听原声和种子 42，留意“分明”的起音和“倒影”之后的停顿。</p>
'''
page += f'''<blockquote><div>{html.escape(report["previousText"])}</div>
<b>{html.escape(report["text"])}</b><div>{html.escape(report["nextText"])}</div></blockquote>
<nav><label>试听范围　<select id="mode"><option value="context">带前后各一句</option><option value="line">仅听中间一句</option></select></label>
<a href="comparison.wav">连续听原声和 42 版</a></nav><section>'''
for timing, score in zip([audit["original"], *audit["takes"]], [identity["original"], *identity["takes"]]):
    key = timing.get("seed", "original")
    if key == "original":
        title, shift = "原声", "原始时间点"
    else:
        assert key == score["seed"]
        delta = timing["deltaSamples"] / 24000
        title = f"种子 {key}"
        shift = "后文时间点不变" if not delta else f"后文{'提前' if delta<0 else '推后'} {abs(delta):.2f} 秒"
    page += f'''<article><div><strong>{title}</strong><small>本句 {timing['seconds']:.2f} 秒 · {shift}</small></div>
<audio data-key="{key}" aria-label="{title}" controls preload="metadata" src="context-{key}.wav"></audio>
<div class="links"><a href="{score['file']}">听整篇</a><a download href="{score['file']}">保存</a></div></article>'''
page += '''</section>
<p><small>只生成中间一句，前后原声逐采样保留。变更超过可调整的停顿时，后文随新句长度整体移动。</small></p>
<footer><a href="audit.json">采样校验</a><a href="identity.json">音色分析</a><a href="speech.json">听写对照</a></footer></main>
<script>
const players = [...document.querySelectorAll("audio")];
for(const audio of players){
  audio.onplay=()=>{
    players.forEach(other=>{if(other!==audio)other.pause()});
    audio.closest("article").classList.add("playing");
  };
  audio.onpause=()=>audio.closest("article").classList.remove("playing");
}
document.querySelector("#mode").onchange=event=>{
  for(const audio of players){
    audio.pause();
    audio.src=event.target.value+"-"+audio.dataset.key+".wav";
    audio.closest("article").classList.remove("playing");
  }
};
</script></html>'''
(root / 'index.html').write_text(page)
