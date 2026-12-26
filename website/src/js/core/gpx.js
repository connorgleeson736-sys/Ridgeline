// GPX files: a route written as the apps write it, saved waypoints, and what an import reads.
const escape = (s) => String(s).replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f]/g, '').replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]);
const file = (inside) => `<?xml version="1.0" encoding="UTF-8"?>\n<gpx version="1.1" creator="Razorback Maps" xmlns="http://www.topografix.com/GPX/1/1">${inside}</gpx>\n`;
const at = (p) => `lat="${+p[1].toFixed(7)}" lon="${+p[0].toFixed(7)}"`;

export function route(name, points) {
  const title = escape((name || '').trim() || 'Mountain route');
  return file(`<metadata><name>${title}</name><desc>Planned route.</desc></metadata><trk><name>${title}</name><trkseg>${points.map((p) => `<trkpt ${at(p)}/>`).join('')}</trkseg></trk>`);
}
/** [{point, name, note, type}] */
export function waypoints(list) {
  return file(`\n${list.map((w) => `  <wpt ${at(w.point)}><name>${escape(w.name)}</name>${w.note ? `<desc>${escape(w.note)}</desc>` : ''}<type>${escape(w.type)}</type></wpt>`).join('\n')}\n`);
}
/** A file name from a route's: "Mueller Hut (return)" → "Mueller-Hut-return.gpx". */
export const fileName = (name) => `${(name || '').trim().replace(/[^\p{L}\p{N}_-]+/gu, '-').replace(/^-+|-+$/g, '').slice(0, 60) || 'route'}.gpx`;

/** The place of a trkpt, rtept or wpt, or null when it is not on New Zealand's map. */
export function place(lat, lon) {
  const y = parseFloat(lat), x = parseFloat(lon);
  return x >= 165 && x <= 180 && y >= -48.5 && y <= -33 ? [+x.toFixed(6), +y.toFixed(6)] : null;
}
/** At most [max] points, the ends kept. */
export function thin(points, max) {
  if (points.length <= max) return points;
  const k = (points.length - 1) / (max - 1);
  return Array.from({ length: max }, (_, i) => points[Math.round(i * k)]);
}
