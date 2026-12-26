// DOC's ArcGIS queries (CC BY 4.0) as URLs: shared by the map (js/map/doc.js) and the
// build, which has a walk's page fetch its walk at once (lib/seo-pages.mjs), the same
// URL so the map's own request takes the early one.
export const ORG = 'https://services1.arcgis.com/3JjYDyG3oajxU6HO/ArcGIS/rest/services/';
const f6 = (v) => v.toFixed(6);
export const quote = (s) => `'${String(s).replace(/'/g, "''")}'`;
export const box = (b) => `&geometry=${b.map(f6).join(',')}&geometryType=esriGeometryEnvelope&inSR=4326&spatialRel=esriSpatialRelIntersects`;
export function query(service, where, fields, geometry, extra = '', format = 'json') {
  return `${ORG}${service}/FeatureServer/0/query?where=${encodeURIComponent(where)}&outFields=${encodeURIComponent(fields)}&returnGeometry=${geometry}&outSR=4326${extra}&f=${format}`;
}
export const WALK_FIELDS = 'name,introduction,difficulty,completionTime,introductionThumbnail,walkingAndTrampingWebPage,hasAlerts';
/** A walk's DOC entry, by its page's guid. */
export const walkQuery = (guid) => query('DOC_Walking_Experiences', `walkingAndTrampingWebPage LIKE ${quote('%' + guid.replace(/-/g, '').toLowerCase() + '%')}`, WALK_FIELDS, true);
/** A walk's line, generalised to about 2 m. */
export const walkLineQuery = (guid) => query('DOC_WebsiteWalkingandTrampingLns_DTO', `EPISERVERGUID=${quote(guid)}`, 'EPISERVERGUID', true, '&maxAllowableOffset=0.00002');
