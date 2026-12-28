// Gives each drawn view its day ("o" in data/skyline.json), as many full days as they make,
// so adding views later never changes a day already set. Run after panoramas.py mark.
//   node tools/skyline/schedule.mjs
// A day: two known views (opening on the best), one more from the North Island and two from
// the south, all far apart, and none near the day before's.
import { readFileSync, writeFileSync } from 'node:fs';
import { meters } from '../../src/js/core/geo.js';
import { ROUNDS, isNorth, random, shuffled } from '../../src/js/play/skyline-rules.js';

const file = new URL('../../data/skyline.json', import.meta.url), views = JSON.parse(readFileSync(file));
const days = new Map();
for (const v of views) if (v.o) days.set(v.o, [...(days.get(v.o) || []), v]);
for (const [day, set] of days) if (set.length !== ROUNDS || set.some((v) => !v.d)) throw new Error(`Day ${day} is not five drawn views`);
const far = (v, list, m) => list.every((o) => meters(o.p, v.p) > m);
let day = Math.max(0, ...days.keys()) + 1;
for (; ; day++) {
  const free = views.filter((v) => v.d && !v.o), known = free.filter((v) => v.l < 3), north = free.filter((v) => v.l === 3 && isNorth(v.p)), south = free.filter((v) => v.l === 3 && !isNorth(v.p));
  let best = null;
  for (let go = 0; go < 400 && !best; go++) {
    const next = random(day * 7919 + go), out = [], before = go < 300 ? days.get(day - 1) || [] : [];
    // The famous ones spread out: at most one a day.
    for (const [pool, count] of [[known, 2], [north, 1], [south, 2]]) {
      let n = 0;
      for (const v of shuffled(pool, next)) { if (n < count && far(v, out, 90_000) && far(v, before, 25_000) && !(v.l === 1 && out.some((o) => o.l === 1) && go < 200)) { out.push(v); n++; } }
    }
    if (out.length === ROUNDS) best = out;
  }
  if (!best) break;
  for (const v of best) v.o = day;
  days.set(day, best);
}
writeFileSync(file, JSON.stringify(views));
console.log(`${days.size} days set, to day ${day - 1}; ${views.filter((v) => v.d && !v.o).length} drawn views left over`);
