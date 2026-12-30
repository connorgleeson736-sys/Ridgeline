// node render.mjs still <film> <out.jpg> t1,t2,…      a contact strip's frames
// QUERY=light=plain adds to the page's address (flight in even daylight); SCALE=1.5 makes 1080 x 1920; CRF sets quality; FROM and TO, in seconds, render part of a film.
// node render.mjs film <film> <out.mp4> [fps] [workers] [sound.wav]
import { createRequire } from 'node:module'; import { spawn, execFileSync } from 'node:child_process'; import { mkdirSync, rmSync } from 'node:fs'; import { serve } from './serve.mjs';
const { chromium } = createRequire('/')('playwright'); const DATA = process.env.AD_DATA, NM = process.env.AD_NM;
const [mode, film, out, a3, a4, a5] = process.argv.slice(2), s = await serve(DATA, NM);
async function open() {
  const b = await chromium.launch({ args: ['--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist'] }), p = await b.newPage({ viewport: { width: 720, height: 1280 }, deviceScaleFactor: +(process.env.SCALE || 1) });
  p.on('console', (m) => { if (m.type() === 'error' || m.type() === 'warning') console.error('page:', m.text().slice(0, 900)); });
  await p.goto(`http://127.0.0.1:${s.port}/?film=${film}${process.env.QUERY ? '&' + process.env.QUERY : ''}`); await p.waitForFunction('window.film||window.filmError', null, { timeout: 120000 });
  const e = await p.evaluate('window.filmError'); if (e) { console.error(e); process.exit(1); } return { b, p };
}
const shot = async (p, t) => { await p.evaluate((x) => window.film.seek(x), t); return p.screenshot({ type: 'jpeg', quality: 94 }); };
if (mode === 'still') {
  const { b, p } = await open(), ts = a3.split(',').map(Number), { writeFileSync } = await import('node:fs'); let k = 0; const t0 = Date.now();
  for (const t of ts) writeFileSync(out.replace('.jpg', `-${String(k++).padStart(2, '0')}.jpg`), await shot(p, t)); console.log(film, ts.length, 'stills', ((Date.now() - t0) / ts.length | 0), 'ms each'); await b.close();
} else {
  const fps = +(a3 || 30), n = +(a4 || 4), first = await open(), secs = await first.p.evaluate('window.film.seconds'), N0 = Math.round(+(process.env.FROM || 0) * fps), N = Math.round(+(process.env.TO || secs) * fps), dir = `${out}.parts`; rmSync(dir, { recursive: true, force: true }); mkdirSync(dir, { recursive: true });
  await Promise.all(Array.from({ length: n }, async (_, w) => {
    const { b, p } = w ? await open() : first, i0 = N0 + Math.round(((N - N0) * w) / n), i1 = N0 + Math.round(((N - N0) * (w + 1)) / n);
    const f = spawn('ffmpeg', ['-y', '-loglevel', 'error', '-f', 'image2pipe', '-framerate', String(fps), '-c:v', 'mjpeg', '-i', '-', '-c:v', 'libx264', '-preset', 'medium', '-crf', process.env.CRF || '17', '-pix_fmt', 'yuv420p', '-g', String(fps), '-movflags', '+frag_keyframe+empty_moov', `${dir}/${w}.mp4`], { stdio: ['pipe', 'inherit', 'inherit'] });
    for (let i = i0; i < i1; i++) { const j = await shot(p, i / fps); if (!f.stdin.write(j)) await new Promise((r) => f.stdin.once('drain', r)); if ((i - i0) % 60 === 0) console.log(film, 'worker', w, i - i0, '/', i1 - i0); }
    f.stdin.end(); await new Promise((r) => f.on('close', r)); await b.close();
  }));
  const { writeFileSync } = await import('node:fs'); writeFileSync(`${dir}/list.txt`, Array.from({ length: n }, (_, w) => `file '${w}.mp4'`).join('\n'));
  execFileSync('ffmpeg', ['-y', '-loglevel', 'error', '-f', 'concat', '-safe', '0', '-i', `${dir}/list.txt`, ...(a5 ? ['-i', a5, '-c:a', 'aac', '-b:a', '160k', '-shortest'] : []), '-c:v', 'copy', '-movflags', '+faststart', out]); rmSync(dir, { recursive: true }); console.log('wrote', out, N, 'frames');
}
s.close();
