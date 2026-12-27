"""Compare exact PCM outside the replacement and listen to identical spans."""
import hashlib
import json
from pathlib import Path
import sys
import numpy as np
import soundfile as sf

root = Path(sys.argv[1])
report = json.loads((root/'report.json').read_text())
rate = 24000
lo, hi = report['start'], report['end']
left, right = report['contextStart'], report['contextEnd']

def read(name):
    with sf.SoundFile(root/name) as f:
        assert (f.samplerate, f.channels, f.subtype) == (rate, 1, 'PCM_16')
        return f.read(dtype='int16')

def write(name, x):
    sf.write(root/name, x, rate, subtype='PCM_16')
    assert np.array_equal(read(name), x)

def voice(x):
    # 10 ms windows. Use the same threshold relative to each line's 90th percentile.
    samples = x.astype(float) / 32768
    p = np.add.reduceat(samples ** 2, np.arange(0, len(x), 240)) / 240
    if len(x) % 240:
        p[-1] *= 240 / (len(x) % 240)
    active = np.flatnonzero(p > max(1e-7, np.sort(p)[9 * len(p)//10]*.001))
    return int(active[0]*240), int(min(len(x), (active[-1]+1)*240)), 10*np.log10(p[active].mean())

def digest(x):
    return hashlib.sha256(x.tobytes()).hexdigest()

master = read(report['before'])
original = master[lo:hi]
prev = voice(master[left:lo])
following = voice(master[hi:right])
def measure(current):
    a, b, db = voice(current)
    return {
        'samples': len(current), 'seconds': len(current)/rate, 'activeSeconds': (b-a)/rate,
        'leftPause': (lo-left-prev[1]+a)/rate, 'rightPause': (len(current)-b+following[0])/rate,
        'db': db, 'deltaFromPreviousDB': db - prev[2], 'deltaToNextDB': following[2] - db,
        'leftStepPCM': abs(int(current[0])-int(master[lo-1])),
        'rightStepPCM': abs(int(current[-1])-int(master[hi])),
        'peak': float(np.max(np.abs(current.astype(float))))/32768,
    }

summary = {'original':measure(original), 'prefixSamples':lo, 'suffixSamples':len(master)-hi,
           'prefixSHA256':digest(master[:lo]), 'suffixSHA256':digest(master[hi:]), 'takes':[]}
write('context-original.wav',master[left:right])
takes = {}
for take in report['takes']:
    seed = take['seed']
    output = read(take['file'])
    end = take['newEnd']
    delta = end - hi
    assert len(output) == len(master)+delta
    assert np.array_equal(master[:lo], output[:lo]) and np.array_equal(master[hi:],output[end:])
    target = output[lo:end]
    assert not np.array_equal(target, original)
    # Confirm that the replacement contains the newly inferred samples at their
    # native speed, apart from a constant gain and fades in the outer padding.
    fresh = read(take['source'])
    assert digest(fresh) == take['pcmSHA256']
    start, stop, _ = voice(fresh)
    oldStart, oldStop, _ = voice(original)
    change = oldStop-oldStart-(stop-start)
    adjust = int(change/2)
    if abs(change)>rate*.18 or min(oldStart,len(original)-oldStop)+adjust < rate*.10:
        adjust=0
    pos = oldStart+adjust
    rendered = target[pos:pos+stop-start].astype(float)
    assert np.max(np.abs(rendered - fresh[start:stop].astype(float)*10**(take['gainDB']/20))) <= .500001
    stats = measure(target)
    assert max(stats['leftStepPCM'],stats['rightStepPCM']) <= 12 and stats['peak'] < 1
    summary['takes'].append(dict(seed=seed,deltaSamples=delta,prefixExact=True,suffixExact=True,**stats))
    takes[seed] = output[left:right+delta]
    write(f'context-{seed}.wav',takes[seed])
    write(f'line-{seed}.wav',target)
assert len(takes[42]) == right-left
write('line-original.wav',original)
write('comparison.wav', np.concatenate((master[left:right], np.zeros(19200,dtype='int16'), takes[42])))
(root/'audit.json').write_text(json.dumps(summary,indent=2,allow_nan=False)+'\n')
for a in [summary['original'], *summary['takes']]:
    print(a.get('seed','before'),{k:round(v,4) for k,v in a.items() if k not in ('seed','prefixExact','suffixExact')})
print('PASS outside samples per take',lo + len(master)-hi)
