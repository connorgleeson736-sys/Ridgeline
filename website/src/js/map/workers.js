// Calls into the map's worker threads, as promises.
import config from './config.js';

function client(url, { key = false } = {}) {
  let worker = null, next = 1;
  const waiting = new Map(), handlers = new Map();
  const start = () => {
    if (worker) return worker;
    worker = new Worker(new URL(url, import.meta.url), { type: 'module' });
    worker.onmessage = ({ data }) => {
      if (data.request) { answer(data); return; }
      const w = waiting.get(data.id);
      if (!w) { data.result?.close?.(); return; } // a cancelled call's image: freed now
      waiting.delete(data.id);
      if (data.superseded) w.resolve(undefined); else if (data.error) w.reject(new Error(data.error)); else w.resolve(data.result);
    };
    worker.onerror = () => { for (const w of waiting.values()) w.reject(new Error('Worker failed')); waiting.clear(); worker = null; };
    if (key && config.linzKey) worker.postMessage({ type: 'key', key: config.linzKey });
    if (handlers.size) worker.postMessage({ type: 'serves', types: [...handlers.keys()] });
    return worker;
  };
  // A request from the worker to this thread (`serve`): answered with { reply }.
  const answer = async ({ request, rid, ...args }) => {
    const w = worker;
    try {
      const handler = handlers.get(request);
      if (!handler) throw new Error(`Nothing serves ${request}`);
      const result = await handler(args);
      w?.postMessage({ reply: rid, result }, result instanceof ArrayBuffer ? [result] : []);
    } catch (error) {
      w?.postMessage({ reply: rid, error: String(error?.message || error) });
    }
  };
  return {
    /** Answer the worker's `request` messages of this type with `fn(args)`. */
    serve(type, fn) {
      handlers.set(type, fn);
      worker?.postMessage({ type: 'serves', types: [...handlers.keys()] });
    },
    /** With a signal, aborting it tells the worker to drop the call (`cancel`). */
    call(message, signal) {
      const id = next++;
      return new Promise((resolve, reject) => {
        if (signal?.aborted) return reject(new DOMException('Aborted', 'AbortError'));
        waiting.set(id, { resolve, reject });
        start().postMessage({ ...message, id });
        signal?.addEventListener('abort', () => {
          if (!waiting.delete(id)) return;
          worker?.postMessage({ type: 'cancel', target: id });
          reject(new DOMException('Aborted', 'AbortError'));
        }, { once: true });
      });
    },
    post(message) { start().postMessage(message); },
    /** Calls waiting for an answer. */
    get load() { return waiting.size; },
  };
}
/**
 * Several threads of one worker. `affinity(message)` names a key whose calls
 * always go to the same thread (state it caches, such as a decoded image shared
 * by neighbouring tiles); other calls go to the least busy thread. Threads start
 * as they are first needed.
 */
function pool(url, size, affinity, options) {
  const threads = Array.from({ length: size }, () => client(url, options));
  const pick = (message) => {
    const key = affinity?.(message);
    if (key) {
      let h = 0;
      for (let i = 0; i < key.length; i++) h = (h * 31 + key.charCodeAt(i)) | 0;
      return threads[(h >>> 0) % size];
    }
    return threads.reduce((a, b) => (b.load < a.load ? b : a));
  };
  return {
    call(message, signal) { return pick(message).call(message, signal); },
    post(message) { for (const t of threads) t.post(message); },
  };
}
export const data = client('../workers/data.js', { key: true });
export const search = client('../workers/search.js');
export const trees = client('../workers/trees.js', { key: true });
// Compositing and de-shading are CPU work per tile: spread over a few threads.
// A tile's shade-correction block is decoded and kept by one thread, so tiles
// in the same block go to the same one.
const threads = Math.max(1, Math.min(4, (navigator.hardwareConcurrency || 2) - 1));
const shadeBlock = (m) => {
  for (const l of m.layers || []) {
    const block = l.shade?.block || l.fallbackShade?.block;
    if (block) return block;
  }
  return null;
};
// The 3D map's trees, a tile at a time: two threads, four tiles in a block (they share an aerial tile) to one.
export const forest = pool('../workers/trees.js', Math.min(2, threads), (m) => `${m.x >> 1}/${m.y >> 1}`, { key: true });
export const imagery = pool('../workers/imagery.js', threads, shadeBlock);
