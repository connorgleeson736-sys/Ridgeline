// Tiles kept on the device between visits (the browser's Cache storage), where the sender
// lets nothing be kept, or where they took work to draw. Without storage, nothing is kept.
const at = (key) => `https://kept.invalid/${key}`;

/** At most about `most` tiles, the oldest dropped first, none used after `days`. */
export function keeper(name, most, days) {
  let opening = null, puts = 0;
  const box = () => (opening ||= typeof caches === 'undefined' ? Promise.reject(new Error('No storage')) : caches.open(name));
  return {
    /** The Response kept under `key`, or null. */
    async get(key) {
      try {
        const r = await (await box()).match(at(key));
        return r && Date.now() - r.headers.get('x-kept') < days * 86_400_000 ? r : null;
      } catch { return null; }
    },
    async put(key, body) {
      try {
        const c = await box();
        await c.put(at(key), new Response(body, { headers: { 'x-kept': String(Date.now()) } }));
        if (++puts % 40 !== 1) return;
        const keys = await c.keys();
        for (const k of keys.slice(0, Math.max(0, keys.length - most))) await c.delete(k);
      } catch { /* storage full or turned off: drawn or fetched again next time */ }
    },
  };
}
