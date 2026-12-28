"""Nonmusical mono signal for local and Mac output tests, with silent gaps."""
from array import array
import math
import pathlib
import random
import wave

rate = 48000
out = pathlib.Path(".build/Level check.wav")
# Hold the same frequency through a level change. After a silent second
# use a separate high-frequency tone to verify the position of the peak.
def tone(magnitude, hz):
    samples = array("h")
    for i in range(rate):
        envelope = min(1, i / 160, (rate-1-i) / 160)
        samples.append(round(32767 * envelope * magnitude * math.sin(2 * math.pi * hz * i / rate)))
    return samples


data = array("h")
for magnitude, hz in [(0, 0), (.018, 320), (.40, 320), (0, 0), (.16, 4800)]:
    data.extend(tone(magnitude, hz))

rng = random.Random(493)
# Multiple simultaneous test frequencies and noisy transients.
tones = [(102, .28), (251, .09), (673, .19), (1381, .04), (3317, .12), (7241, .055), (11027, .025)]
for level in [.8, .34, .18, .46, .92, .16, .42, .2] * 2 + [.68, .32, .57, .04]:
    for i in range(rate // 4):
        t = i / rate
        envelope = level * min(1, i / 220) * math.exp(-t * 17)
        noise = rng.uniform(-1, 1)
        burst = sum(a * math.sin(2 * math.pi * f * t) for f, a in tones)
        bed = .50 * min(1, i / 220, (rate // 4 - i) / 220)
        sample = (.5 * envelope + bed) * burst + .15 * envelope * noise
        data.append(round(32767 * (sample + .003 * noise)))
# Hold 100 Hz for one second at the level of the louder 320 Hz test.
data[7 * rate:8 * rate] = tone(.40, 100)
# Show a low tone moving between distinct measured bands without a canned ramp.
for start, freq in [(5*rate,30), (13*rate//2,63)]:
    length = rate//2
    data[start:start+length] = array("h", (round(x*min(1,(length-i-1)/200)) for i,x in enumerate(tone(.26,freq)[:length])))
with wave.open(str(out), "wb") as output:
    output.setparams((1, 2, rate, 0, "NONE", ""))
    output.writeframes(data.tobytes())
