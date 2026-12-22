# A sung line from a spoken one: Kokoro-82M (Apache 2.0) says each word, WORLD puts it on the note and holds its vowel.
import json, numpy as np, onnxruntime as ort, pyworld as pw
from scipy.signal import resample_poly
SR = 48000; FP = 5.0
class Singer:
    def __init__(s, D, voice='af_heart', blend=None):
        s.V = json.load(open(f'{D}/tok.json'))['model']['vocab']; o = ort.SessionOptions(); o.intra_op_num_threads = 4; s.m = ort.InferenceSession(f'{D}/kokoro.onnx', o, providers=['CPUExecutionProvider']); f = lambda v: np.fromfile(f'{D}/{v}.bin', np.float32).reshape(-1, 1, 256)
        s.st = f(voice) if not blend else (1 - blend[1]) * f(voice) + blend[1] * f(blend[0]); s.cache = {}
    def say(s, ph, speed=1.0):
        """Kokoro's own phonemes to 24 kHz speech."""
        ids = [s.V[c] for c in ph if c in s.V]; n = [i.name for i in s.m.get_inputs()]
        return s.m.run(None, {n[0]: np.array([[0, *ids, 0]], np.int64), n[1]: s.st[len(ids)], n[2]: np.array([speed], np.float32)})[0].reshape(-1).astype(np.float64)
    def frames(s, ph, speed):
        if (ph, speed) in s.cache: return s.cache[ph, speed]
        x = s.say(ph, speed); e = np.sqrt(np.convolve(x * x, np.ones(240) / 240, 'same')); on = np.where(e > 0.03 * e.max())[0]; x = x[max(0, on[0] - 240):on[-1] + 480]
        x = np.pad(x, 480); f0, t = pw.harvest(x, 24000, f0_floor=90, f0_ceil=520, frame_period=FP); sp = pw.cheaptrick(x, f0, t, 24000); ap = pw.d4c(x, f0, t, 24000)
        k = [np.sqrt((x[max(0, int(i * 120) - 120):int(i * 120) + 120] ** 2).mean()) for i in range(len(f0))]; s.cache[ph, speed] = (f0, sp, ap, np.array(k)); return s.cache[ph, speed]
    def word(s, ph, notes, speed=0.8, vib=0.22, scoop=0.6, cut=None, formant=1.0):
        """notes: [(midi, seconds)], one per syllable (cut: where the syllables part, 0 to 1). Returns 48 kHz audio and how long before the beat it starts."""
        f0, sp, ap, k = s.frames(ph, speed); v = f0 > 0; loud = np.where(v & (k > 0.45 * k.max()))[0]; a, b = loud[0], loud[-1]
        pre = a + 5; post = min(len(f0), b - 6); post = max(post, pre + 4); tail = len(f0) - post; D = sum(d for _, d in notes) * 1000 / FP; core = max(6, int(D - (pre - a) - min(tail, 26)))
        src = [np.arange(pre)]; bounds = [0.0]
        flux = np.r_[0, np.abs(np.diff(np.log(sp[:, 4:340] + 1e-16), axis=0)).mean(1)]; ease = v * (k / k.max()) ** 1.5 * np.exp(-flux / .35) + 1e-3
        def span(p, q, m):   # consonants keep their pace; the steady part of the vowel takes the extra time
            i = np.arange(int(round(p)), max(int(round(q)), int(round(p)) + 2)); d = np.ones(len(i)) if m > len(i) else np.full(len(i), m / len(i)); d += max(0, m - len(i)) * ease[i] / ease[i].sum(); c = np.r_[0, np.cumsum(d)]; return np.interp(np.arange(m) + .5, c, np.r_[i, i[-1] + 1]).clip(0, len(f0) - 1)
        if len(notes) == 1: src.append(span(pre, post - 1, core))
        else:
            q = [pre] + [pre + (post - pre) * c for c in cut] + [post - 1]; L = [d for _, d in notes]; tot = sum(L); src += [span(q[i], q[i + 1], max(2, int(core * L[i] / tot))) for i in range(len(L))]
        src.append(np.arange(post, len(f0))); m = np.concatenate(src); i0 = np.floor(m).astype(int).clip(0, len(f0) - 1); i1 = (i0 + 1).clip(0, len(f0) - 1); w = (m - i0)[:, None]
        S = np.exp(np.log(sp[i0] + 1e-16) * (1 - w) + np.log(sp[i1] + 1e-16) * w); A = ap[i0] * (1 - w) + ap[i1] * w; V = v[i0]
        if formant != 1: n = S.shape[1]; g = np.arange(n) / formant; S = np.stack([np.interp(g, np.arange(n), r) for r in S])
        t = np.arange(len(m)) * FP / 1000; beat = a * FP / 1000; tgt = np.zeros(len(m)); at = beat; edges = []
        for mi, d in notes: edges.append((at, mi)); at += d
        cur = np.array([edges[max(0, sum(1 for e in edges if e[0] <= x) - 1)][1] for x in t], float); cur[t < beat + 0.05] -= scoop * np.clip(1 - (t[t < beat + 0.05] - beat + 0.03) / 0.08, 0, 1)
        g = np.exp(-0.5 * (np.arange(-12, 13) / 5.0) ** 2); g /= g.sum(); cur = np.convolve(np.pad(cur, 12, 'edge'), g, 'valid')
        since = np.clip((t - beat - 0.28) / 0.35, 0, 1); cur += vib * since * np.sin(2 * np.pi * 5.6 * t) + 0.03 * np.sin(2 * np.pi * 2.3 * t + 1)
        F = np.where(V, 440 * 2 ** ((cur - 69) / 12), 0.0); y = pw.synthesize(F, np.ascontiguousarray(S), np.ascontiguousarray(np.clip(A, 1e-6, 1)), 24000, FP); y = resample_poly(y, 2, 1); f = int(0.012 * SR); y[-f:] *= np.linspace(1, 0, f)
        return y / (np.abs(y).max() + 1e-9), beat
