// How much a device can draw while the map moves, found from the time between its frames: one of
// `levels`, lighter when frames come late, fuller again when there is time to spare.
export function pacer({ levels, start }) {
  let level = start, last = 0, times = [], quick = 0, trial = null, wait = 0, held = false;
  const failed = new Set();
  return {
    get level() { return level; },
    /** A frame of a moving map, at `now` ms → the level for the next. */
    frame(now) {
      const dt = now - last; last = now;
      if (held || dt > 250 || dt <= 0) return level; // a pause, not a slow frame
      times.push(dt);
      if (times.length < 30) return level;
      const middle = times.sort((a, b) => a - b)[15]; times = [];
      if (trial) {
        // Was it the trees? If lighter ones changed nothing (a phone saving power draws 30 a
        // second whatever is on it), back as they were, and no more of this for a while.
        if (middle > trial.was * 0.93) { level = trial.level; failed.delete(level); wait = now + 30_000; }
        trial = null; return level;
      }
      if (now < wait) return level;
      if (middle > 23 && level > 0) { failed.add(level); trial = { was: middle, level }; level--; quick = 0; }
      else if (middle < 18 && level < levels - 1 && !failed.has(level + 1)) { if (++quick >= 4) { level++; quick = 0; } } else quick = 0;
      return level;
    },
    /** The map came to rest: the time until it moves again says nothing. */
    rest() { last = 0; times = []; },
    hold(at) { held = true; level = at; trial = null; },
    release() { held = false; failed.clear(); trial = null; times = []; quick = 0; wait = 0; },
  };
}
