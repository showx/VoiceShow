"""Reproduce the reviewed boundaries for this specific version of 最后一班渡船."""
import hashlib
import json
import re
import wave
from array import array
from pathlib import Path

here = Path(__file__).resolve().parents[1]
root = here.parent / 'dist' / 'long-results'
src = root / 'vivian.wav'
assert hashlib.sha256(src.read_bytes()).hexdigest() == '5e41fa3d9085568ac30bb755fb73a182ef8134a44bf2644ed69704a659b23ef8'
with wave.open(str(src)) as f:
    pcm = array('h', f.readframes(f.getnframes()))
report = json.loads((root / 'report.json').read_text())
# Centiseconds in each untrimmed two-sentence take. Located by comparing the
# local ASR word timings to the low-energy intervals in the original waveform.
quiet = [(413,454),(647,730),(474,527),(523,575),(566,659),(278,349),
         (526,577),(451,510),(529,574),(379,477),(472,534),(313,409),
         (558,622),(355,404),(465,548),(378,467),(453,500),(518,562),
         (295,363),(604,728),(497,531),(534,599),(610,677),(466,509)]
regions = report['books']['grouped']['regions']
assert len(quiet) == len(regions)
lines = []
edge = 0
for i, (reg, (a, b)) in enumerate(zip(regions, quiet)):
    parts = re.findall('[^。！？]+[。！？]', report['runs'][reg['index']]['text'])
    assert len(parts) == 2
    middle = reg['offset'] - reg['keepStart'] + (a+b) * 120
    # Prefer a quiet zero crossing within 10 ms of the midpoint of the pause.
    middle = min(range(middle-240,middle+241),key=lambda j:(abs(pcm[j-1])+abs(pcm[j]),abs(j-middle)))
    after = regions[i+1] if i+1 < len(regions) else None
    end = after['offset'] - after['insertBefore']//2 if after else len(pcm)
    for text, stop in zip(parts, (middle, end)):
        assert edge < stop
        if stop < len(pcm): assert max(abs(x) for x in pcm[stop-1:stop+1]) <= 12
        lines.append(dict(number=len(lines)+1,paragraph=reg['paragraph'],text=text,lower=edge,upper=stop))
        edge = stop
assert ''.join(l['text'] for l in lines) == ''.join((root/'essay.txt').read_text().split())
(here/'lines.json').write_text('[\n' + ',\n'.join(json.dumps(l,ensure_ascii=False) for l in lines) + '\n]\n')
