// Stores a response in Cloudflare's edge cache without holding up the reply:
// with a request context (a Worker's ctx, a Pages function's context) the write
// finishes after the response is sent; without one (tests) it is awaited.
export async function store(cache, key, response, ctx) {
  const put = cache.put(key, response.clone());
  if (ctx?.waitUntil) ctx.waitUntil(put.catch(() => {}));
  else await put;
}
