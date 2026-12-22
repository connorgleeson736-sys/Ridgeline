# "Where the Signal Don't Go": the flight's own song. Liquid drum and bass, 174 bpm, E minor; the drop lands as the camera clears Bevan Col.
# python song.py <samples dir> <out.wav> [stems dir]   (samples: see README, Song)
import sys, glob, re, os, numpy as np, soundfile as sf
from scipy.signal import resample_poly, butter, sosfilt, fftconvolve
from pedalboard import Pedalboard, Compressor, HighpassFilter, LowpassFilter, HighShelfFilter, LowShelfFilter, PeakFilter, Reverb, Delay, Chorus, Limiter, Distortion, Gain
from voice import Singer, SR
D, OUT = sys.argv[1], sys.argv[2]; STEMS = sys.argv[3] if len(sys.argv) > 3 else None
BPM = 174; U = 60 / BPM / 4; BAR = 16 * U; CMP = 4 * BAR; SECS = 49.24 + CMP; N = int(SECS * SR); rng = np.random.default_rng(7); T = np.arange(N) / SR
hz = lambda m: 440 * 2 ** ((m - 69) / 12); at = lambda bar, u=0: (bar - 1) * BAR + u * U   # bars count from 1
def add(bus, y, t, g=1.0, pan=0.0):
    i = int(round(t * SR)); y = np.atleast_2d(y); y = np.vstack([y, y]) if y.shape[0] == 1 else y
    if i < 0: y = y[:, -i:]; i = 0
    n = min(y.shape[1], N - i)
    if n > 0: bus[0, i:i + n] += y[0, :n] * g * np.cos((pan + 1) * np.pi / 4) * 1.414; bus[1, i:i + n] += y[1, :n] * g * np.sin((pan + 1) * np.pi / 4) * 1.414
bus = lambda: np.zeros((2, N)); fx = lambda b, *p: Pedalboard(list(p))(b.astype(np.float32), SR).astype(np.float64)
def filt(x, f, kind='low', o=2): return sosfilt(butter(o, np.clip(np.array(f) / (SR / 2), 1e-5, 0.999), kind, output='sos'), x)
def curve(pts): p = np.array(pts, float); return np.interp(T, p[:, 0], p[:, 1])
def sweep(x, f):
    """Low-pass whose cutoff f (Hz, one per sample) moves: blocks cross-faded."""
    H = 1024; w = np.hanning(2 * H + 1)[:-1]; o = np.zeros_like(x); P = np.pad(x, ((0, 0), (H, 2 * H))); fr = np.fft.rfftfreq(2 * H, 1 / SR); O = np.zeros_like(P)
    for i in range(0, P.shape[1] - 2 * H, H):
        c = f[min(max(i - H + H, 0), N - 1)]; g = 1 / np.sqrt(1 + (fr / c) ** 6); O[:, i:i + 2 * H] += np.fft.irfft(np.fft.rfft(P[:, i:i + 2 * H] * w) * g)
    return O[:, H:H + x.shape[1]]
# ---- Recorded instruments ----
NOTE = {'C': 0, 'C#': 1, 'D': 2, 'D#': 3, 'E': 4, 'F': 5, 'F#': 6, 'G': 7, 'G#': 8, 'A': 9, 'A#': 10, 'B': 11}
class Sampler:
    def __init__(s, pattern, rx, octave=1):
        s.f = {}; s.c = {}
        for f in glob.glob(pattern):
            m = re.search(rx, os.path.basename(f))
            if m: s.f[NOTE[m[1]] + 12 * (int(m[2]) + octave)] = f
    def note(s, m, d, rel=0.25):
        k = min(s.f, key=lambda q: abs(q - m))
        if k not in s.c:
            x, r = sf.read(s.f[k], always_2d=True); x = x.T; x = np.vstack([x[0], x[-1]]); x = resample_poly(x, SR, r, axis=1) if r != SR else x; e = np.abs(x).max(0); x = x[:, max(0, np.argmax(e > 0.02 * e.max()) - 60):]; s.c[k] = x / (np.abs(x[:, :SR]).max() + 1e-9)
        x = s.c[k]; q = 2 ** ((m - k) / 12); n = min(int((d + rel) * SR), int((x.shape[1] - 2) / q)); i = np.arange(n) * q; j = i.astype(int); w = i - j; y = x[:, j] * (1 - w) + x[:, j + 1] * w; r = min(int(rel * SR), n); y[:, -r:] *= np.linspace(1, 0, r) ** 1.5; return y
grand = Sampler(f'{D}/piano/*.ogg', r'^([A-G]#?)(\d)v'); violins = Sampler(f'{D}/violins/*_v2.wav', r'_([A-G]#?)(\d)_v'); cellos = Sampler(f'{D}/cellos/*_v3_1.wav', r'_([A-G]#?)(\d)_v')
# ---- Harmony: E minor, C, G, D ----
ROOT = [40, 36, 43, 38]; CH = [[52, 59, 62, 66, 67], [48, 55, 59, 64, 67], [55, 59, 62, 66, 71], [50, 57, 62, 64, 66]]; TOP = [71, 67, 74, 66]; chord = lambda b: (b - 1 if b < 19 else b + 1) % 4   # the first drop is fourteen bars: the tune starts again at bar 19
# ---- Piano: a rolling figure with a tune on top ----
piano = bus(); FIG = [0, 2, 1, 3, 2, 4, 3, 1]
TUNE = {1: [(0, 71), (6, 74), (12, 76)], 2: [(0, 79), (6, 78), (12, 74)], 3: [(0, 74), (6, 71), (12, 74)], 0: [(0, 78), (6, 76), (12, 74)]}
def play(b, lvl, tune=True, drive=1.0, half=False):
    c = CH[chord(b)]; h = lambda: rng.uniform(-.004, .006)
    add(piano, grand.note(ROOT[chord(b)], BAR * .98), at(b) + abs(h()), .42 * lvl); add(piano, grand.note(ROOT[chord(b)] + 12, BAR * .98), at(b), .26 * lvl)
    for i, k in enumerate(FIG):
        if half and i % 2: continue
        add(piano, grand.note(c[k % len(c)] + (12 if k == 4 else 0), U * 5), at(b, i * 2) + abs(h()), (.30 if i % 4 == 0 else .2) * lvl * drive, -.25 + .1 * k)
    if tune:
        for u, m in TUNE[(chord(b) + 1) % 4]: add(piano, grand.note(m + 12, U * 9), at(b, u) + abs(h()), .30 * lvl, .15)
def stab(b, lvl):
    c = CH[chord(b)]
    for u, g in ((0, 1), (6, .75), (10, .85), (13, .5)):
        for m in c[1:]: add(piano, grand.note(m + 12, U * 3, .12), at(b, u), .2 * lvl * g, rng.uniform(-.4, .4))
# ---- Supersaw, strings ----
def saw(m, d, voices=7, spread=.16, seed=0):
    n = int(d * SR); t = np.arange(n) / SR; o = np.zeros((2, n)); r = np.random.default_rng(seed + int(m * 10))
    for v in range(voices):
        f = hz(m + spread * (v - (voices - 1) / 2) / ((voices - 1) / 2)); p = (f * t + r.random()) % 1; dt = f / SR; w = 2 * p - 1; k = p < dt; w[k] -= (p[k] / dt - 1) * (1 - p[k] / dt) * -1 + 0; q = 2 * p - 1 - np.where(p < dt, 2 * p / dt - (p / dt) ** 2 - 1, np.where(p > 1 - dt, ((p - 1) / dt) ** 2 + 2 * (p - 1) / dt + 1, 0)); x = v / (voices - 1) if voices > 1 else .5; o[0] += q * np.cos(x * np.pi / 2); o[1] += q * np.sin(x * np.pi / 2)
    return o / voices
def env(n, a, r): e = np.ones(n); i = max(1, int(a * SR)); j = max(1, int(r * SR)); e[:i] *= np.linspace(0, 1, i); e[-j:] *= np.linspace(1, 0, j); return e
pads = bus(); strings = bus()
def pad(b, lvl, bars=1):
    for m in CH[chord(b)] + [TOP[chord(b)] + 12]:
        y = saw(m + 12, BAR * bars + .06, seed=b); add(pads, y * env(y.shape[1], .012, .06), at(b), .2 * lvl)
def bow(b, lvl, hi=True):
    for m in [ROOT[chord(b)] + 12, CH[chord(b)][1]]: y = cellos.note(m, BAR * 1.02, .3); add(strings, y * env(y.shape[1], .12, .2), at(b) - .05, .34 * lvl, .3)
    if hi:
        for m, p in ((TOP[chord(b)] + 12, -.35), (CH[chord(b)][3] + 12, -.1)): y = violins.note(m, BAR * 1.02, .35); add(strings, y * env(y.shape[1], .14, .25), at(b) - .06, .3 * lvl, p)
# ---- Drums ----
def kick():
    n = int(.30 * SR); t = np.arange(n) / SR; f = 49 + 165 * np.exp(-t / .013) + 40 * np.exp(-t / .05); y = np.sin(2 * np.pi * np.cumsum(f) / SR) * np.exp(-t / .105); c = filt(rng.standard_normal(n), [1800, 7000], 'band') * np.exp(-t / .004); return np.tanh((y * 1.5 + c * .5) * 1.7) * env(n, .0005, .04)
def snare(k=1.0):
    n = int(.34 * SR); t = np.arange(n) / SR; b = np.sin(2 * np.pi * (188 * t + 1.7 * (1 - np.exp(-t / .012)))) * np.exp(-t / .062) + .55 * np.sin(2 * np.pi * 331 * t) * np.exp(-t / .045); w = rng.standard_normal(n); nz = filt(w, [900, 11000], 'band') * (.75 * np.exp(-t / .055) + .3 * np.exp(-t / .16)); cr = filt(w, 4500, 'high') * np.exp(-t / .012); return np.tanh((b * 1.25 + nz * .8 * k + cr * .5) * 1.5) * env(n, .0004, .05)
def hat(d=.03, lo=7500):
    n = int(max(.05, d * 6) * SR); t = np.arange(n) / SR; m = sum(np.sign(np.sin(2 * np.pi * f * t + i)) for i, f in enumerate((3127, 4211, 5333, 6421, 8123, 9377))) / 6; return filt(m * .6 + rng.standard_normal(n) * .7, lo, 'high') * np.exp(-t / d) * env(n, .0006, .01)
def crash(d=1.4):
    n = int(d * 2.2 * SR); t = np.arange(n) / SR; L = [filt(rng.standard_normal(n) + .4 * sum(np.sin(2 * np.pi * f * t) for f in rng.uniform(3000, 9000, 14)) / 4, 3200, 'high') * np.exp(-t / (d * .42)) for _ in (0, 1)]; return np.vstack(L) * .4
K, S1, S2 = kick(), snare(), snare(1.35); drums = bus(); kicks = bus(); room = bus(); trig = []
def k_(b, u, g=1.0): add(kicks, K, at(b, u), .92 * g); trig.append((at(b, u), g))
def s_(b, u, g=1.0): y = S1 if rng.random() < .5 else S2; add(drums, y, at(b, u), .78 * g); add(room, y, at(b, u), .3 * g); (g > .6) and trig.append((at(b, u), .55))
def beat(b, lvl=1.0, fill=False, ride=False):
    k_(b, 0, lvl); k_(b, 10, lvl * .95); s_(b, 4, lvl); s_(b, 12, lvl)
    if b % 2 == 0: k_(b, 7, lvl * .55)
    for u, g in ((7, .16), (9, .22), (15, .2)) if b % 2 else ((6, .13), (9, .24), (14, .18), (15, .14)): s_(b, u, g * lvl)
    for u in range(16): add(drums, hat(.016 if u % 4 else .03), at(b, u) + (.006 if u % 2 else 0), lvl * (.20 if u % 4 == 2 else .12 if u % 2 == 0 else .07) * rng.uniform(.85, 1.1), .25 if u % 2 else -.1)
    for u in (2, 6, 10, 14): add(drums, hat(.075, 6500), at(b, u), lvl * .13, -.3)
    if ride:
        for u in range(0, 16, 2): add(drums, hat(.11, 5200), at(b, u), lvl * (.13 if u % 4 == 0 else .08), .4)
    if fill:
        for i, u in enumerate((12, 13, 14, 14.5, 15, 15.5)): s_(b, u, lvl * (.35 + .09 * i))
# ---- Bass: a clean low note, and a growl over it ----
sub = bus(); reese = bus()
def bass(b, pat, lvl=1.0):
    r = ROOT[chord(b)]; r = r - 12 if r > 41 else r
    for u, d, o in pat:
        n = int(d * U * SR); t = np.arange(n) / SR; m = r + o; gl = np.exp(-t / .018) * (1.5 if u else 0); p = np.cumsum(hz(m + gl)) / SR; e = env(n, .004, .02); y = np.sin(2 * np.pi * p); add(sub, np.tanh(y * 1.35) * e, at(b, u), .52 * lvl)
        q = sum(((hz(m + 12) * k * t + s) % 1) * 2 - 1 for k, s in ((1, 0), (1.007, .3), (.9925, .6))) / 3; q2 = sum(((hz(m + 12) * k * t + s) % 1) * 2 - 1 for k, s in ((1.004, .1), (.997, .8), (1.011, .4))) / 3; add(reese, np.vstack([q, q2]) * e, at(b, u), .34 * lvl)
ROLL = [[(0, 5.6, 0), (6, 3.6, 0), (10, 3.6, 0), (14, 1.8, 7)], [(0, 5.6, 0), (6, 1.8, 12), (8, 1.8, 0), (10, 5.6, 0)]]
# ---- The voice ----
lead = bus(); harm = bus(); chop = bus(); talk = bus(); V = Singer(D)
HOOK = [('tˈAk', [(59, 4)], 0, None), ('mˈi', [(62, 4)], 4, None), ('ˈʌp', [(64, 12)], 8, None), ('wˈɛɹ', [(64, 4)], 24, None), ('ðə', [(62, 3)], 28, None), ('sˈɪɡnəl', [(67, 5), (67, 3)], 32, [.5]), ('dˈOnt', [(66, 6)], 40, None), ('ɡˈO', [(62, 16)], 47, None)]
LIFT = HOOK[:-3] + [('sˈɪɡnəl', [(67, 5), (69, 3)], 32, [.5]), ('dˈOnt', [(71, 6)], 40, None), ('ɡˈO', [(69, 17)], 47, None)]
VERSE = [('ˈOvəɹ', [(67, 4), (66, 3)], 0, [.45]), ('ðə', [(64, 2)], 7, None), ('ɹˈɪʤ', [(67, 6)], 9, None), ('lˈIn', [(69, 12)], 16, None), ('ˌɪntə', [(67, 3), (66, 3)], 32, [.5]), ('ðə', [(64, 2)], 38, None), ('snˈO', [(62, 18)], 41, None)]
RISE = [('tˈAk', [(59, 4)], 0, None), ('mˈi', [(62, 4)], 4, None), ('ˈʌp', [(64, 6)], 8, None), ('ˈʌp', [(67, 6)], 16, None), ('ˈʌp', [(69, 6)], 24, None), ('ˈʌp', [(71, 14)], 32, None)]
THIRD = {59: 55, 62: 59, 64: 67, 67: 71, 66: 69, 69: 74, 71: 74}
def sing(L, b, g=1.0, b2=None, double=True, harmony=0.0, octave=0.0):
    for ph, n, u, cut in L:
        q = [(m, d * U * .97) for m, d in n]; y, pre = V.word(ph, q, .9, cut=cut); t = at(b, u) - pre; add(b2 if b2 is not None else lead, y, t, .5 * g)
        if double:
            for s, p, dt in ((-.09, -.75, .011), (.08, .75, .017)): z, pz = V.word(ph, [(m + s, d) for m, d in q], .9, cut=cut, vib=.16, scoop=.4, formant=1 + s * .25); add(harm, z, at(b, u) - pz + dt, .16 * g, p)
        if harmony:
            for p in (-.5, .55): z, pz = V.word(ph, [(THIRD[m] + p * .1, d) for m, d in q], .9, cut=cut, scoop=.3); add(harm, z, at(b, u) - pz + .008, .22 * harmony, p)
        if octave: z, pz = V.word(ph, [(m + 12, d) for m, d in q], .9, cut=cut, scoop=.3, vib=.12); add(harm, filt(z, 900, 'high'), at(b, u) - pz, .12 * octave)
UP = lambda m, d: V.word('ˈʌp', [(m, d * U)], 1.0, vib=0, scoop=.2, formant=1.06)
RIFF = [(0, 76, 2.6), (3, 79, 2.6), (6, 78, 1.8), (8, 74, 2.6), (11, 76, 2.6), (14, 71, 1.8), (16, 71, 2.6), (19, 74, 2.6), (22, 76, 1.8), (24, 74, 4), (28, 71, 1.5), (30, 74, 1.5)]
def riff(b, g=1.0, lo=0):
    for i, (u, m, d) in enumerate(RIFF): y, p = UP(m + lo, d); add(chop, y, at(b, u) - p, .30 * g, (-.35, .35, 0)[i % 3])
# ---- Risers, falls, hits ----
sfx = bus()
def riser(t0, t1, g=1.0):
    n = int((t1 - t0) * SR); x = np.linspace(0, 1, n); w = np.vstack([rng.standard_normal(n), rng.standard_normal(n)]); o = np.zeros((2, n)); B = 2048
    for i in range(0, n - B, B // 2): f = 300 * 30 ** x[i]; o[:, i:i + B] += filt(w[:, i:i + B], [f, min(f * 2.4, 20000)], 'band') * np.hanning(B)
    p = np.cumsum(hz(52 + 24 * x ** 1.5)) / SR; o += .16 * np.sign(np.sin(2 * np.pi * p)) * x ** 2; add(sfx, o * x ** 2.2, t0, .55 * g)
def hit(t, g=1.0):
    n = int(2.6 * SR); s = np.arange(n) / SR; add(sfx, np.sin(2 * np.pi * np.cumsum(34 + 52 * np.exp(-s / .09)) / SR) * np.exp(-s / .7), t, .62 * g); add(sfx, crash(), t, .5 * g)
def swell(t, d=1.4, g=1.0): y = crash(d)[:, ::-1]; add(sfx, y, t - y.shape[1] / SR, .5 * g)
def bell(t, m, g=.1, d=.5): n = int(d * 3 * SR); s = np.arange(n) / SR; add(sfx, sum(a * np.sin(2 * np.pi * hz(m) * k * s) * np.exp(-s / (d / k ** .7)) for k, a in ((1, 1), (2, .5), (3.01, .22), (5.02, .1))) * env(n, .002, .05), t, g, rng.uniform(-.3, .3))
def tick(t, g=.12): n = int(.05 * SR); s = np.arange(n) / SR; add(sfx, (np.sin(2 * np.pi * 1900 * s) * .6 + filt(rng.standard_normal(n), 3000, 'high') * .5) * np.exp(-s / .006), t, g)
# ================= The arrangement =================
wind = np.vstack([filt(rng.standard_normal(N), [180, 900], 'band') for _ in (0, 1)]) * (1 + .5 * np.sin(2 * np.pi * .21 * T)) * curve([[0, .9], [3, .6], [5.6, 0]] + [[a + CMP, b] for a, b in ((29.84, 0), (31.24, .55), (37.24, .5), (38.54, 0), (46.64, 0), (47.24, .3), (49.24, 0))]); sfx += wind * .10
# 1-4: the hook, alone with the piano
sing(HOOK, 1, .9); [play(b, .95, tune=b > 2) for b in range(1, 5)]; [bow(b, .5, hi=b > 2) for b in (3, 4)]
# 5-8: the verse
sing(VERSE, 5, .95); [play(b, 1.0) for b in range(5, 9)]; [bow(b, .75) for b in range(5, 9)]
for b in range(5, 9):
    for u in (0, 10): k_(b, u, .55)
    for u in range(0, 16, 2): add(drums, hat(.02), at(b, u), .1 if u % 4 else .06, .2)
    if b > 6: s_(b, 4, .32); s_(b, 12, .32)
# 9-12: the climb to the col
sing(RISE, 9, 1.0, octave=.6)
for b in range(9, 13): play(b, 1.0, drive=1.25, tune=b < 11); bow(b, 1.0); pad(b, .3 + .18 * (b - 9))
for b, st in ((9, 4), (10, 4), (11, 2), (12, 1)):
    for u in np.arange(0, 16 if b < 12 else 12, st): x = ((b - 9) * 16 + u) / 60; s_(b, u, .10 + .42 * x ** 1.6)
    for u in ((0, 4, 8, 12) if b < 12 else (0, 4, 8)): k_(b, u, .5)
for i, u in enumerate((48, 50, 52, 53, 54, 55, 56, 57, 58, 59)): y, p = UP(71 + (12 if i > 5 else 0), 1.1); add(chop, y, at(9, u) - p, .2 + .02 * i)
riser(at(9), at(13) - U * 3); swell(at(13) - U * 2, .8, .8)
# 13-26: over the col, round Colin Todd Hut, and two huts compared (CMP: four bars)
def drop(b0, bars, g=1.0, ride=False):
    hit(at(b0), g)
    for b in range(b0, b0 + bars): beat(b, g, fill=(b - b0) % 8 == 7, ride=ride); bass(b, ROLL[(b - b0) % 2], g); pad(b, .95 * g); stab(b, .9 * g); bow(b, .8 * g)
drop(13, 14); sing(HOOK, 13, 1.05, harmony=.5); riff(17); swell(at(17), .9, .5); swell(at(19), 1.0, .6); hit(at(19), .55); sing(LIFT, 19, 1.05, harmony=.9, octave=.7); riff(19, .4, -12); riff(21, .4, -12); swell(at(23), .9, .55); hit(at(23), .5); riff(23, .95); riff(25, .8); riff(23, .35, -12); sing(HOOK[:3], 25, .95, harmony=.8, octave=.5)
# 27-32: out of signal: the band goes behind a door
for b in range(27, 33): play(b, .95, half=b < 29); bow(b, .7, hi=b > 28)
for b in range(29, 33):
    for u in (0, 10): k_(b, u, .5)
    for u in range(0, 16, 2): add(drums, hat(.018), at(b, u), .08)
def speak(ph, t, g=1.0): y = resample_poly(V.say(ph, .95), 2, 1); add(talk, y / np.abs(y).max(), t, .5 * g)
speak('nˈO bˈɑɹz.', at(29, 2)); speak('nˈO wˈɜɹiz.', at(30, 6))
riser(at(31), at(33) - U * 2, .9); [s_(b, u, .1 + .025 * ((b - 31) * 16 + u)) for b in (31, 32) for u in np.arange(0, 16 if b < 32 else 13, 2 if b < 32 else 1)]; swell(at(33) - U, .8, .8)
for i in range(4): bell(at(32, 0) + i * U * 1.5, (76, 79, 83, 88)[i], .10)       # downloaded
# 33-38: the whole country, then the name
drop(33, 5, 1.0, ride=True); sing(LIFT, 33, 1.1, harmony=1.0, octave=.9); riff(33, .35, -12); riff(35, .35, -12); pad(38, .9); beat(37, 1, fill=False); riff(37, .8)
beat(38, .9, fill=True); bass(38, ROLL[1]); stab(38, .9); bow(38, .8); swell(at(39), 1.0, .7)
hit(at(39), .8); [add(piano, grand.note(m, 2.3, .6), at(39) + i * .012, .3) for i, m in enumerate((28, 40, 52, 59, 64, 67, 71, 78, 83))]; [add(strings, violins.note(m, 1.7, .9) * .8, at(39), .3, p) for m, p in ((76, -.3), (83, .3))]; add(strings, cellos.note(52, 1.7, .9), at(39), .4)
# Under the pictures: taps, pins, the topo map arriving, cells painted
for t, m in ((5.52, 71), (6.55, 74), (7.59, 76), (8.97, 79), (9.66, 83), (10.34, 86)): tick(t); bell(t, m, .055, .3)
for t in (13.8, 17.9, 25.5): bell(t, 88, .05, .35)
[(tick(t), bell(t, m, .06, .35)) for t, m in ((28.93, 79), (30.16, 83))]; [tick(t, .06) for t in (27.55, 29.1, 30.34)]   # a section chosen on each hut's line; the page scrolled
[tick(CMP + a + (b - a) * (i + .5) / m, .045) for a, b, m in ((32.35, 33.45, 9), (33.68, 34.5, 6), (34.7, 35.36, 5)) for i in range(m)]; tick(CMP + 35.96, .16)   # each brush stroke
# ================= The mix =================
duck = np.ones(N)
for t, g in trig:
    i = int(t * SR); n = int(.2 * SR); j = min(N, i + n)
    if 0 <= i < N: duck[i:j] = np.minimum(duck[i:j], 1 - .62 * g * (1 - np.linspace(0, 1, n)[:j - i] ** .7))
band = curve([[0, 6500], [5.5, 9000], [11, 14000], [16, 20000], [at(27) - .05, 20000], [at(27) + .35, 620], [at(31), 1100], [at(33) - .25, 9000], [at(33), 20000], [SECS, 20000]])
piano = fx(piano, HighpassFilter(55), Compressor(-20, 3, 8, 120), HighShelfFilter(5000, 3), Gain(1)); wet = fx(piano, HighpassFilter(250), Reverb(.75, .45, 1.0, 0.0, 1.0)); intro = curve([[0, .72], [at(9), .72], [at(13) - .1, 1], [at(13), .55], [at(27), .55], [at(27) + .1, 1], [at(33), .55], [SECS, .7]]); piano = piano * (.45 + .55 * duck) * intro + wet * .20
pads = sweep(fx(pads, HighpassFilter(170), Chorus(.6, .25, 7, 0, .4)), curve([[0, 500], [at(9), 500], [at(13) - .1, 5200], [at(13), 6800], [at(17), 4200], [at(19), 9000], [at(27), 9000], [at(33), 9500], [SECS, 6000]])) * duck ** 1.6; strings = fx(strings, HighpassFilter(110), HighShelfFilter(6000, 2)); strings = (strings * (.5 + .5 * duck)) + fx(strings, Reverb(.85, .4, 1, 0, 1)) * .3
reese = fx(np.tanh(sweep(reese, 420 + 380 * (1 + np.sin(2 * np.pi * T / (BAR * 2) - 1.2)) * .9) * 3.2) * .5, HighpassFilter(95), Chorus(.35, .4, 9, 0, .35), LowpassFilter(3800)) * duck ** 1.3; sub = fx(sub, LowpassFilter(190)) * duck ** 1.5
drums = drums + fx(room, HighpassFilter(300), Reverb(.32, .5, 1, 0, 1)) * .5; drums = fx(drums, HighpassFilter(90), Compressor(-14, 3, 4, 70), HighShelfFilter(8000, 2.0)); kicks = fx(kicks, PeakFilter(62, 2.5, 1), PeakFilter(3200, 2, 1))
def deess(b, thr=.05):
    hb = np.vstack([filt(c, 5000, 'high') for c in b]); e = np.sqrt(np.convolve((hb ** 2).mean(0), np.ones(480) / 480, 'same')) + 1e-9; return b - hb * (1 - np.minimum(1, thr / e) ** .8)
def vox(b, send, dry=1.0, lo=150, air=4.5): b = fx(b, HighpassFilter(lo), PeakFilter(420, -2.5, 1), PeakFilter(3100, 2.5, .9), Compressor(-22, 4, 3, 90), HighShelfFilter(8500, air), Gain(3)); b = deess(b); d = fx(b, HighpassFilter(400), LowpassFilter(5200), Delay(BAR * 3 / 8, .36, 1.0)); r = fx(b, HighpassFilter(320), Reverb(.82, .35, 1, 0, 1)); return b * dry + d * send * .55 + r * send
space = curve([[0, .34], [at(12), .30], [at(13), .20], [at(27), .24], [at(33), .20], [SECS, .3]]); lead = vox(lead, .24); harm = vox(harm, .3, lo=240, air=5); chop = vox(chop, .26, lo=300) * (.5 + .5 * duck); talk = vox(talk, .16, lo=120, air=3)
back = piano * 1.0 + pads * .62 + strings * .62; back = sweep(back, band); low = kicks * .50 + sub * .33 + reese * .46; low = sweep(low, np.maximum(band, 900)); dr = sweep(drums * 1.12, np.maximum(band, 2200))
voice = np.sqrt(np.convolve((lead ** 2).mean(0), np.ones(4800) / 4800, 'same')); under = 1 - .42 * np.clip(voice / .06, 0, 1); body = fx(back, HighpassFilter(350), LowpassFilter(5200)); back = back - body * (1 - under)   # the band leans back while the voice sings
stems = dict(music=back, low=low, drums=dr, lead=lead * 1.95, harm=harm * 1.05, chop=chop * 1.0, talk=talk * 1.5, sfx=sfx * .72); mix = sum(stems.values())
mix *= curve([[0, 0], [.02, 1], [SECS - 1.8, 1], [SECS - .05, 0], [SECS, 0]]); mix = fx(mix, HighpassFilter(28), Compressor(-15, 1.8, 18, 160)); mix = np.tanh(mix * .92) / np.tanh(.92)
import pyloudnorm as pl; M = pl.Meter(SR); g = -11.5 - M.integrated_loudness(mix.T); mix = fx(mix * 10 ** (g / 20), Limiter(-1.4, 60)); G = lambda a, b: [[at(a, 16 - b) - .012, None], [at(a, 16 - b), -20], [at(a + 1) - .006, -20], [at(a + 1), 0]]
# Each drop follows a held breath, and is louder than what led to it.
lev = [[0, -3.2], [at(5), -2.8], [at(9), -2.8], [at(12), -1.6]] + G(12, 2.5) + [[at(27), 0], [at(27) + .2, -2.6], [at(31), -2.6]] + G(32, 2) + [[SECS, 0]]; lev = [[a, b if b is not None else -1.4] for a, b in lev]; mix *= 10 ** (curve(lev) / 20)
mix *= 10 ** ((-11.2 - M.integrated_loudness(mix.T)) / 20); mix *= min(1, 10 ** (-1.2 / 20) / np.abs(mix).max()); print('LUFS', round(M.integrated_loudness(mix.T), 1), 'peak', round(20 * np.log10(np.abs(mix).max()), 1))
sf.write(OUT, mix.T, SR, subtype='PCM_16')
if STEMS: os.makedirs(STEMS, exist_ok=True); [sf.write(f'{STEMS}/{k}.wav', v.T * .7, SR, subtype='PCM_16') for k, v in stems.items()]
for a, b in ((1, 5), (5, 9), (9, 13), (13, 27), (27, 33), (33, 39)): i, j = int(at(a) * SR), int(at(b) * SR); print(f'bars {a}-{b - 1}', f'{at(a):.2f}s', round(M.integrated_loudness(mix.T[i:j]), 1), {k: round(20 * np.log10(np.sqrt((v[:, i:j] ** 2).mean()) + 1e-9), 1) for k, v in stems.items()})
