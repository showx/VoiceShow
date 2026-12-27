"""Check both in-app assemblies against their exact source PCM; create listening excerpts."""
import hashlib
import json
import sys
from pathlib import Path

import numpy as np
import soundfile as sf

root = Path(sys.argv[1])
rate = 24000
manifest = json.loads((root / 'report.json').read_text())


def read(file):
    with sf.SoundFile(root / file) as f:
        assert f.samplerate == rate and f.channels == 1 and f.subtype == 'PCM_16'
        return f.read(dtype='int16')


def save(file, clips):
    samples = []
    for clip in clips:
        if samples:
            samples.append(np.zeros(int(.6 * rate), dtype='int16'))
        # Short fades only at the excerpt edges. Interior joins are untouched.
        pcm = clip.astype('float64')
        ramp = np.linspace(0, 1, rate // 32)
        pcm[:len(ramp)] *= ramp
        pcm[-len(ramp):] *= ramp[::-1]
        samples.append(np.rint(pcm).astype('int16'))
    sf.write(root / file, np.concatenate(samples), rate, subtype='PCM_16')


def stats(seq):
    return {k: round(float(fn(seq)), 4) for k, fn in
            [('mean', np.mean), ('median', np.median), ('min', min), ('max', max)]} if seq else {}


def level(pcm):
    # Independent 10 ms frames, ignore frames 30 dB below the 90th percentile.
    frames = pcm.astype('float64').reshape(-1, 240) / 32768
    energy = np.mean(frames ** 2, axis=1)
    active = np.flatnonzero(energy > max(np.sort(energy)[len(energy) * 9 // 10] * 0.001, 1e-7))
    return int(active[0] * 240), int((active[-1]+1)*240), 10*np.log10(energy[active].mean())


def interior_pause(raw, region):
    # Bound the listening excerpt at a pause inside the adjacent sentences.
    first = region['rawOffset'] + region['activeStart']
    stop = region['rawOffset'] + region['activeEnd']
    frames = raw[first:stop].astype(float).reshape(-1, 240) / 32768
    quiet = np.mean(frames**2, axis=1) <= 10**(region['thresholdDB']/10)
    edges = np.diff(quiet.astype(int), prepend=0, append=0)
    spans = [(b-a, a+b) for a,b in zip(np.flatnonzero(edges == 1), np.flatnonzero(edges == -1))
             if b-a >= 20 and .2 <= (a+b)/(2*len(quiet)) <= .8]
    return int(first + max(spans)[1] * 120) if spans else None


def inspect(variant, book):
    raw = read(book['rawPath'])
    rendered = read(book['path'])
    assert (raw.size, rendered.size) == (book['rawSamples'], book['samples'])
    rows = book['regions']
    joins, levels, corrected = [], [], []
    offset = raw_offset = 0
    for i, row in enumerate(rows):
        run = manifest['runs'][row['index']]
        assert run['variant'] == variant
        data = read(run['file'])
        assert hashlib.sha256(data.tobytes()).hexdigest() == run['pcmSHA256']
        assert np.array_equal(raw[raw_offset:raw_offset+data.size], data)
        raw_offset += data.size
        a, b, db = level(data)
        assert (a, b) == (row['activeStart'], row['activeEnd'])
        assert abs(db - row['activeDB']) < 1e-6
        left, right = row['keepStart'], row['keepEnd']
        assert left <= a < b <= right
        start, end = row['offset'], row['offset'] + right - left
        assert start == offset + row['insertBefore'] and not rendered[offset:start].any()
        adjusted = rendered[start:end]
        gain = 10**(row['gainDB']/20)
        expected = data[left:right].astype(float) * gain
        fade = row['fadeSamples']
        if fade:
            ramp = (1 - np.cos(np.pi * np.arange(fade)/fade))/2
            expected[:fade] *= ramp
            expected[-fade:] *= ramp[::-1]
        # Swift and NumPy may round half-integer samples differently.
        assert np.abs(expected-adjusted).max() <= 0.500001
        levels.append(db)
        corrected.append(level(adjusted)[2])
        if i:
            last = rows[i-1]
            raw_end = last['rawOffset'] + last['activeEnd']
            raw_next = row['rawOffset'] + a
            end_voice = last['offset'] + last['activeEnd'] - last['keepStart']
            next_voice = start + a - left
            joins.append({
                'left': i, 'right': i + 1, 'paragraph': row['paragraph'],
                'paragraphBreak': row['paragraph'] != last['paragraph'],
                'rawPause': (raw_next - raw_end)/rate, 'pause': (next_voice - end_voice)/rate,
                'rawMid': (raw_next + raw_end)/(2*rate), 'mid': (next_voice + end_voice)/(2*rate),
                'rawLevelDelta': round(abs(levels[-1] - levels[-2]), 4),
                'levelDelta': round(abs(corrected[-1]-corrected[-2]), 4),
                'seamStep': int(max(abs(int(rendered[k])-int(rendered[k-1])) for k in [offset, start])),
            })
        offset = end
    assert offset == rendered.size and raw_offset == raw.size
    summary = {'rawSeconds': raw.size / rate, 'seconds': rendered.size / rate,
               'peak': float(np.max(np.abs(rendered.astype(float))) / 32768),
               'maxSeamStepPCM': max(j['seamStep'] for j in joins),
               'rawLevelDelta': stats([j['rawLevelDelta'] for j in joins]),
               'levelDelta': stats([j['levelDelta'] for j in joins])}
    for key, flag in [('betweenParagraphs', True), ('withinParagraph', False)]:
        relevant = [j for j in joins if j['paragraphBreak'] == flag]
        summary[key] = {'count': len(relevant), **{k: stats([j[k] for j in relevant]) for k in ('rawPause','pause')}}
    print(variant, summary)
    if variant == 'grouped':
        save('early-middle-late.wav', [rendered[r['offset']:r['offset']+r['keepEnd']-r['keepStart']]
                                      for r in (rows[0], rows[len(rows)//2], rows[-1])])
        # Longest raw gap at a paragraph break, then longest within a paragraph.
        selected = [max((j for j in joins if j['paragraphBreak'] == flag), key=lambda j: j['rawPause'])
                    for flag in [True, False]]
        summary['abLeftRegions'] = [j['left'] for j in selected]
        clips = []
        for j in selected:
            left, right = rows[j['left']-1], rows[j['right']-1]
            begin, finish = interior_pause(raw, left), interior_pause(raw, right)
            for samples, mid, gap in ((raw, j['rawMid'], j['rawPause']), (rendered, j['mid'], j['pause'])):
                if begin is not None and finish is not None:
                    def position(at, region):
                        return at if samples is raw else at - region['rawOffset'] + region['offset'] - region['keepStart']
                    clips.append(samples[position(begin,left):position(finish,right)])
                else:
                    clips.append(samples[max(0,round((mid-gap/2-3)*rate)):round((mid+gap/2+3)*rate)])
        save('joins-ab.wav', clips)
    return {'summary': summary, 'joins': joins}


results = {k: inspect(k, v) for k, v in manifest['books'].items()}
(root / 'timing.json').write_text(json.dumps(results, ensure_ascii=False, indent=2) + '\n')
