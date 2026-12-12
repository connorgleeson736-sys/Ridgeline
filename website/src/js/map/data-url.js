// The site's data files by content (build.mjs): /data/<hash>/<name>…, cached for
// good. Each file (or folder of per-walk files) has its own hash, so a changed
// file has a new URL while the others stay cached.
import config from './config.js';

export const dataUrl = (path) => path.replace(/^\/data\/([^/]+)/, (whole, name) => (config.dataFiles?.[name] ? `/data/${config.dataFiles[name]}/${name}` : whole));
