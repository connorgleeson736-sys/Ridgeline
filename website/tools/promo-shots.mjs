// The website's pictures, rendered from the map itself (?promo: no controls, drawn at
// the screen's full density with imagery tiles to match). Each is rendered at twice
// its pixel size on screen: a little sharper than the app, no more.
//   node build.mjs && node tools/serve-dist.mjs &   (any static server for dist/ on :8137)
//   NODE_PATH=$(npm root -g) node tools/promo-shots.mjs <out-dir> [scene ...]
// Needs Playwright with Chromium. Writes <scene>.png (full render) to <out-dir>.
import { createRequire } from 'node:module';
import { mkdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';

const require = createRequire(import.meta.url);
const { chromium } = require('playwright');
const out = process.argv[2] || 'promo';
const only = process.argv.slice(3);
const SITE = process.env.SITE || 'http://localhost:8137';
// DSF=1 for quick framing previews. HEIGHT=860: the phone scenes at another height (Google
// Play's 1080 x 2160 is 430 x 860 at DSF 2.51163). Phone scenes show the panels as the apps'
// (Roboto, the apps' route buttons and chart shade).
const DSF = +(process.env.DSF || 2), HEIGHT = +(process.env.HEIGHT || 0);
const DEFAULTS = { base: 'aerial', natural: true, threeD: true, relief: 1, names: true, peaks: true, roads: true, tracks: true, huts: true, contours: false, hunting: false, teAraroa: true };

// view: zoom/lat/lng/bearing/pitch. phone: 430x932 (a large phone), desktop: 1600x900.
// open: a panel ([kind, arg]); route: a GPX file (tools/promo-routes) opened as a route;
// after: the view set once the panel has framed its line; sheet: the panel's size.
export const SCENES = {
  'hero-tongariro': { size: [1600, 900], view: '11.85/-39.136/175.634/232/60', settings: { relief: 1.6 } },
  // The Routeburn Track lit, looking north-east past Lake Mackenzie (a feature graphic's background).
  'rb-feature2': { size: [1024, 500], view: '12/-44.77/168.17/56/64', open: ['walk', '69bc21c3-4b8b-4fb2-ac98-2ac21d38cc25'], camera: [12.5, -44.770, 168.172, 56, 64], hideSheet: true },
  // The website's hero (about page): the same, without the map's labels (the words go over it).
  'rb-hero': { size: [1024, 500], view: '12/-44.77/168.17/56/64', open: ['walk', '69bc21c3-4b8b-4fb2-ac98-2ac21d38cc25'], camera: [12.5, -44.770, 168.172, 56, 64], noLabels: true, hideSheet: true, settings: { names: false, peaks: false, huts: false, roads: false } },
  // App Store (iOS 27): the product page header (21:9, 3840 × 1646 at 3×) and the search
  // results asset (3:2, 3840 × 2560 at 3×): the Routeburn view without labels.
  'as-header': { size: [1280, 549], view: '12/-44.77/168.17/56/64', open: ['walk', '69bc21c3-4b8b-4fb2-ac98-2ac21d38cc25'], camera: [12.85, -44.764, 168.177, 56, 64], hideSheet: true, settings: { names: false, peaks: false, huts: false, roads: false, tracks: false } },
  'as-search': { size: [1280, 853], view: '12/-44.77/168.17/56/64', open: ['walk', '69bc21c3-4b8b-4fb2-ac98-2ac21d38cc25'], camera: [12.85, -44.764, 168.177, 56, 64], hideSheet: true, settings: { names: false, peaks: false, huts: false, roads: false, tracks: false } },
  // Wider (the hero is fitted by its height on most screens): the same view and camera, cropped on the left.
  'rb-hero-wide': { size: [1776, 500], view: '12/-44.77/168.17/56/64', open: ['walk', '69bc21c3-4b8b-4fb2-ac98-2ac21d38cc25'], camera: [12.5, -44.770, 168.172, 56, 64], hideSheet: true, settings: { names: false, peaks: false, huts: false, roads: false } },
  'rb-feature': { size: [1024, 500], view: '12/-44.77/168.17/48/68', open: ['walk', '69bc21c3-4b8b-4fb2-ac98-2ac21d38cc25'], camera: [12.45, -44.772, 168.175, 48, 70], hideSheet: true },
  // The phone in front of it: the Routeburn's panel (distance, climb, elevation graph).
  'rb-phone': { size: [430, 932], view: '12/-44.77/168.17/48/68', open: ['walk', '69bc21c3-4b8b-4fb2-ac98-2ac21d38cc25'] },
  'rb-match': { size: [1222, 826], view: '12/-44.77/168.17/35/68', open: ['walk', '69bc21c3-4b8b-4fb2-ac98-2ac21d38cc25'], camera: [12.35, -44.772, 168.168, 38, 68], hideSheet: true },
  // Google Play feature graphic (1024x500): Aoraki/Mt Cook, the map's own labels off.
  'feature-hooker': { size: [1024, 500], view: '12.3/-43.655/170.112/18/72', settings: { relief: 1.6, names: false, peaks: false, roads: false, tracks: false, huts: false, teAraroa: false } },
  'feature-mueller': { size: [1024, 500], view: '12.4/-43.700/170.118/58/70', settings: { relief: 1.6, names: false, peaks: false, roads: false, tracks: false, huts: false, teAraroa: false } },
  'feature-tasman': { size: [1024, 500], view: '11.6/-43.580/170.225/222/70', settings: { relief: 1.6, names: false, peaks: false, roads: false, tracks: false, huts: false, teAraroa: false } },
  'feature-west': { size: [1024, 500], view: '11.4/-43.530/170.095/122/72', settings: { relief: 1.6, names: false, peaks: false, roads: false, tracks: false, huts: false, teAraroa: false } },
  'feature-divide': { size: [1024, 500], view: '9.7/-43.720/170.200/312/68', settings: { relief: 1.6, names: false, peaks: false, roads: false, tracks: false, huts: false, teAraroa: false } },
  'walk-gillespie': { size: [430, 932], view: '10.6/-44.2/169.1/0/55', open: ['walk', '515e0210-ba1a-4750-8297-a892aba9a23e'], after: '10.3/-44.205/169.1/-8/56' },
  'route-aspiring': { size: [430, 932], view: '11.6/-44.4/168.7/10/60', route: 'mt-aspiring-via-bevan-col.gpx', after: '11.65/-44.395/168.70/14/63' },
  // The app's offline maps (Paint tab): painted cells over the 3D map and the paint panel.
  'offline': { size: [430, 932], view: '10.6/-41.955/172.745/12/56', after: '10.6/-41.955/172.745/12/56', offline: {
    name: 'Travers-Sabine',
    // DOC's line for the walk, painted as in the app: [detail (0 Overview … 3 Maximum),
    // brush radius km, which part ([south, north] latitudes; null: all)] in order.
    walk: '86358329-fa21-453e-a111-62abc4a83b77',
    strokes: [
      [1, 0.8, null],
      // High detail where it matters: the alpine crossing, John Tait Hut to West Sabine Hut.
      [3, 1.15, [-42.04, -41.972]],
    ] } },
  // The app's offline maps (Region tab): the page frame over the flat map and the region panel.
  // The Hooker Valley Track and Mueller Hut on NZ Topo, as a page-shaped region.
  'region': { size: [430, 932], view: '11.45/-43.750/170.088/0/0', settings: { threeD: false, base: 'topo' }, region: { name: 'Hooker Valley & Mueller Hut', paper: [210, 297], zoom: 15, grid: true, topo: true } },
  // The region's PDF (PdfLayout.write): the framed map fills an A4 page with a north arrow
  // (and magnetic north, with the grid), a scale bar and the credit; shown in a phone's viewer.
  'pdf': { size: [430, 932], view: '11.45/-43.750/170.088/0/0', settings: { threeD: false, base: 'topo', names: false, peaks: false, roads: false, tracks: false, huts: false, teAraroa: false },
    // bounds: the region scene's frame (it logs them).
    pdf: { title: 'Hooker Valley & Mueller Hut.pdf', bounds: [170.05135, -43.74741, 170.12465, -43.67248], declination: 24, credit: 'LINZ · CC BY 4.0' } },
  // Hunting areas shaded over 3D terrain, one opened (its permit details).
  'hunting': { size: [430, 932], view: '10.9/-39.21/176.0/30/58', settings: { hunting: true }, hunting: [176.0, -39.2], after: '10.9/-39.2/176.0/30/58' },
  // A long Te Araroa section, its profile and notes open.
  'te-araroa': { size: [430, 932], view: '8.45/-35.2/173.5/-0.8/31', open: ['teAraroa', 'the-northland-forests'], after: '8.45/-35.2/173.5/-0.8/31' },
  'topo': { size: [430, 932], view: '12.68/-44.729/168.186/0/0', settings: { base: 'topo', threeD: false } },

  // ---- Waypoints, huts and the ruler (saved waypoints are put in the browser first) ----
  // Tongariro Alpine Crossing with waypoints along it, one's card open.
  'waypoints-tongariro': { size: [430, 932], view: '12.4/-39.142/175.635/250/62', open: ['walk', '5ce26066-426b-4060-9b2e-077a8aeafc8c'], waypoints: 'tongariro', card: 'emerald', after: '12.6/-39.140/175.640/250/62' },
  // Mt Aspiring via Bevan Col as a route, with camp, water and hazard waypoints.
  'waypoints-aspiring': { size: [430, 932], view: '11.6/-44.4/168.7/10/60', route: 'mt-aspiring-via-bevan-col.gpx', waypoints: 'aspiring', after: '11.9/-44.395/168.70/20/63' },
  // Gillespie Pass: waypoints near the walk show on its profile.
  'profile-gillespie': { size: [430, 932], view: '10.6/-44.2/169.1/0/55', open: ['walk', '515e0210-ba1a-4750-8297-a892aba9a23e'], waypoints: 'gillespie', after: '10.5/-44.19/169.05/20/58' },
  // A hut's page (Mueller Hut) over the 3D map.
  'hut-mueller': { size: [430, 932], view: '13.2/-43.715/170.08/300/64', hut: ['Mueller Hut', 170.0646, -43.72111], waypoints: 'mueller', after: '12.9/-43.712/170.072/25/64' },
  // The ruler: Mueller Hut to the Hooker Hut and on to Aoraki's summit.
  'measure-aoraki': { size: [430, 932], view: '11.6/-43.66/170.11/330/55', ruler: [[170.0646, -43.72111], [170.09269, -43.69915], [170.14193, -43.59535]], after: '11.3/-43.668/170.103/19/52' },
  // New places: a DOC walk's own line opened as a route, with waypoints along it (snapped to the line).
  'route-routeburn': { size: [430, 932], view: '11.4/-44.75/168.17/0/58', routeWalk: ['69bc21c3-4b8b-4fb2-ac98-2ac21d38cc25', 'Routeburn Track'], waypoints: 'routeburn', after: '11.9/-44.745/168.175/340/64' },
  'route-kepler': { size: [430, 932], view: '11.2/-45.40/167.58/0/58', routeWalk: ['440b190a-9035-48d2-b11d-5ba2a90b5b2a', 'Kepler Track'], waypoints: 'kepler', after: '11.6/-45.395/167.57/300/62' },
  'route-roys': { size: [430, 932], view: '12.6/-44.685/169.065/0/60', routeWalk: ['c073dc44-e9aa-4c36-9b8a-75cb8365f047', 'Roys Peak Track'], waypoints: 'roys', after: '12.9/-44.685/169.062/220/64' },
  'route-mueller': { size: [430, 932], view: '13.2/-43.72/170.08/0/60', routeWalk: ['7d8f8b98-f8a9-468e-bf9b-871859ce8828', 'Mueller Hut Route'], waypoints: 'muellerRoute', after: '13.5/-43.719/170.078/300/64' },
  // Earnslaw Burn (a drawn route), seen as on the phone: looking up the valley to the glacier, the sheet small.
  'route-earnslaw': { size: [430, 932], view: '12.8/-44.68/168.41/-8/62', route: 'earnslaw-burn.gpx', waypoints: 'earnslaw', sheet: 'compact', camera: [12.1, -44.715, 168.4117, -8.9, 58.9] },
  // A walk being recorded (FieldUi's recording page, pulled up to its graph): the red line so
  // far, where the walker is, and what the page shows of it.
  // Ben Lomond from the Skyline: DOC's line ends at the saddle, the map's own track goes on to the summit.
  'recording': { size: [430, 932], view: '12.6/-45.009/168.622/140/60', recording: { name: 'Ben Lomond Track', walk: '7a9c364e-36aa-4b4b-af32-dcdfeda9ebd1', on: [168.61552, -45.00668], km: 2.4, seconds: 4138, speed: '2.3 km/h', graph: true, turn: 14 }, camera: [12.78, -45.0125, 168.6300, 310, 57] },
  'recording-robroy': { size: [430, 932], view: '12.4/-44.49/168.73/345/60', recording: { name: 'Rob Roy Track', walk: '93ed7d16-981f-4cf4-b015-2c3532b2a42e', snap: true, km: 3.7, seconds: 4506, speed: '2.9 km/h', graph: true, turn: 15 }, camera: [12.45, -44.4875, 168.728, 350, 60] },
  // Angelus Hut's page, Nelson Lakes.
  'hut-angelus': { size: [430, 932], view: '13.0/-41.885/172.75/200/62', hut: ['Angelus Hut', 172.74869, -41.88825], after: '13.0/-41.89/172.75/200/62' },
};

// Saved waypoints for the pictures (as the app's: id, name, kind 0 Camp 1 Water 2 Hazard 3 Photo 4 Flag, note, [lng, lat]).
const W = (id, name, kind, lat, lng, note = '') => ({ id, name, kind, note, point: [lng, lat], created: Date.now() - 86400000 * 3 });
// [snap]: moved onto the route's line (a waypoint placed on the track).
const S = (...a) => ({ ...W(...a), snap: true });
export const WAYPOINTS = {
  tongariro: [S('emerald', 'Emerald Lakes', 3, -39.13393, 175.65541, 'Best light early. Steep loose scree on the way down from Red Crater.'), S('blue', 'Blue Lake', 1, -39.12436, 175.66042, 'Sacred lake: look, don\'t touch. Fill up at the stream below.'),
    W('ngau', 'Ngauruhoe side trip', 2, -39.1520, 175.6290, 'Loose rock, 2 to 3 h return. Turn back by noon.'), S('mhut', 'Mangatepopo Hut', 4, -39.14458, 175.59673)],
  aspiring: [S('bevan', 'Bevan Col', 2, -44.39231, 168.69183, 'Steep slabs; ice axe and crampons.'), W('todd', 'Colin Todd Hut', 0, -44.37208, 168.69454, 'Bunks for 12. Camp on the moraine if full.'),
    S('frenchw', 'Snowmelt', 1, -44.4100, 168.6830), W('summit', 'Summit view', 3, -44.38417, 168.72796)],
  gillespie: [S('gp', 'Gillespie Pass', 3, -44.15645, 169.07060, 'Huge views of Mt Awful.'), W('crucible', 'Crucible Lake', 1, -44.17346, 169.00421, 'Side trip, 2 h return.'),
    S('siberia', 'Siberia Hut camp', 0, -44.20482, 169.06166), S('young', 'Young River crossing', 2, -44.1780, 169.1000, 'Impassable after heavy rain.')],
  routeburn: [S('harris', 'Harris Saddle', 3, -44.72665, 168.17235, 'Side trip up Conical Hill if it\'s clear.'), W('conical', 'Conical Hill', 3, -44.72150, 168.16909),
    S('mack', 'Lake Mackenzie campsite', 0, -44.76763, 168.17355, 'Book with DOC.'), S('earland', 'Earland Falls', 1, -44.80336, 168.15841),
    S('slip', 'Avalanche path', 2, -44.7380, 168.1690, 'Winter: avalanche risk across the Hollyford Face.'), S('falls', 'Routeburn Falls Hut', 4, -44.72585, 168.19934)],
  kepler: [S('lux', 'Luxmore Hut', 0, -45.38523, 167.61916, 'Caves behind the hut: bring a torch.'), W('mtlux', 'Mt Luxmore', 3, -45.38619, 167.59053),
    S('ridge', 'Exposed ridge', 2, -45.3930, 167.5600, 'No shelter from wind for 3 h.'), S('iris', 'Iris Burn Hut', 0, -45.39904, 167.50950), S('irisw', 'Waterfall', 1, -45.4060, 167.5200)],
  roys: [W('roy', 'Roys Peak', 3, -44.69406, 169.04874, 'The view down Lake Wānaka.'), S('ridge', 'Ridge lookout', 3, -44.6880, 169.0540),
    S('carry', 'No water above here', 1, -44.6780, 169.0700, 'Carry 2 L in summer.'), S('ice', 'Icy in winter', 2, -44.6920, 169.0500)],
  muellerRoute: [S('sealyR', 'Sealy Tarns', 3, -43.71353, 170.07433, 'Last water before the hut.'), S('scree', 'Steep scree', 2, -43.7170, 170.0680, 'Avalanche terrain in winter.'),
    S('mhutR', 'Mueller Hut', 0, -43.72111, 170.06460), S('keaR', 'Kea Point turn', 4, -43.70331, 170.07411)],
  earnslaw: [S('ebivvy', 'Earnslaw Burn bivvy', 0, -44.6791, 168.4102, 'Rock bivvy: room for four.'), S('glacier', 'Earnslaw glacier', 3, -44.658026, 168.409768, 'Icefalls off Mt Earnslaw.')],
  mueller: [W('sealy', 'Sealy Tarns', 3, -43.71353, 170.07433), W('kea', 'Kea Point', 4, -43.70331, 170.07411), W('ollivier', 'Mt Ollivier', 3, -43.72553, 170.06453)],
};

// Other angles of each scene ("<scene>~b", "~c"): the same scene from another view.
const OPTIONS = {
  'hero-tongariro': { b: { view: '12.1/-39.16/175.62/300/62' }, c: { view: '11.6/-39.10/175.66/200/58' } },
  'walk-gillespie': { b: { after: '10.8/-44.22/169.05/40/60' }, c: { after: '10.1/-44.20/169.10/-60/50' } },
  'route-aspiring': { b: { after: '12.0/-44.40/168.72/-30/66' }, c: { after: '11.2/-44.40/168.70/60/55' } },
  'offline': { b: { after: '10.9/-41.97/172.75/-20/60' }, c: { after: '10.2/-41.955/172.745/40/45' } },
  'region': { b: { view: '10.6/-43.62/170.15/0/0' }, c: { view: '11.2/-43.60/170.15/0/0', region: { name: 'Aoraki/Mount Cook', paper: [297, 210], zoom: 15 } } },
  'hunting': { b: { after: '11.3/-39.25/176.05/-30/60' }, c: { after: '10.4/-39.20/176.00/80/50' } },
  'te-araroa': { b: { after: '9.0/-35.30/173.60/20/45' }, c: { after: '8.2/-35.10/173.40/0/0' } },
  'topo': { b: { view: '13.2/-44.730/168.180/0/0' }, c: { view: '12.6/-44.735/168.190/330/58', settings: { base: 'topo', threeD: true } } },
  'waypoints-tongariro': { b: { after: '12.2/-39.138/175.640/60/60' }, c: { card: null, after: '12.0/-39.140/175.630/250/66' } },
  'waypoints-aspiring': { b: { after: '12.3/-44.390/168.705/-40/65' }, c: { after: '11.4/-44.400/168.700/80/58' } },
  'profile-gillespie': { b: { after: '10.9/-44.17/169.06/-30/60' } },
  'hut-mueller': { b: { after: '12.7/-43.722/170.080/290/62' }, c: { after: '13.3/-43.716/170.066/340/66' } },
  'measure-aoraki': { b: { after: '11.3/-43.655/170.105/199/55' }, c: { after: '11.2/-43.662/170.103/0/0' } },
  'route-earnslaw': { b: { sheet: null }, c: { camera: [12.0, -44.700, 168.4117, -8.9, 58.9] } },
  'hut-angelus': { b: { after: '12.6/-41.900/172.760/30/60' } },
  'route-routeburn': { b: { after: '11.6/-44.765/168.170/20/60' } , c: { after: '12.3/-44.728/168.180/250/66' } },
  'route-kepler': { b: { after: '11.3/-45.390/167.580/40/58' }, c: { after: '12.1/-45.388/167.600/260/66' } },
  'recording': { b: { camera: [12.9, -45.0135, 168.630, 330, 48] }, c: { camera: [12.75, -45.0140, 168.6315, 295, 62] } },
  'recording-robroy': { b: { camera: [12.75, -44.480, 168.7265, 352, 58] } },
  'route-roys': { b: { after: '12.5/-44.685/169.060/300/60' }, c: { after: '13.3/-44.690/169.052/180/66' } },
  'route-mueller': { b: { after: '13.1/-43.715/170.080/20/62' }, c: { after: '13.8/-43.720/170.068/250/66' } },
};
for (const [name, opts] of Object.entries(OPTIONS)) for (const [k, o] of Object.entries(opts)) SCENES[`${name}~${k}`] = { ...SCENES[name], ...o };

// ---- The website's own panels, dressed as the apps' (NativeUi, NativeSheet, PlannerUi) ----
const font = (w, f) => `@font-face{font-family:Roboto;font-weight:${w};src:url(data:font/ttf;base64,${readFileSync(new URL(`../../native-wgpu/ios/Razorback/Fonts/Roboto-${f}.ttf`, import.meta.url)).toString('base64')})}`;
const APP_CSS = `${font(400, 'Regular')}${font(500, 'Medium')}${font(700, 'Bold')}
  body,button,input,.sheet,.sheet *{font-family:Roboto,system-ui,sans-serif!important}
  .route-tools .btn{font-weight:500!important}.app-cta{display:none!important}`;
/** The route sheet's buttons as the apps': Edit, Compare, + Waypoint, Export GPX. */
const appPanel = (page, compact) => page.evaluate(async (compact) => {
  await Promise.all([400, 500, 700].map((w) => document.fonts.load(`${w} 14px Roboto`)));
  const tools = document.querySelector('.route-tools');
  if (tools) tools.replaceChildren(...['Edit', 'Compare', '+ Waypoint', 'Export GPX'].map((t) => { const b = document.createElement('button'); b.className = 'btn'; b.textContent = t; return b; }));
  // The apps' compact stop shows the stats and the buttons whole.
  if (compact) document.head.insertAdjacentHTML('beforeend', '<style>.sheet[data-size="compact"]{height:160px!important;transition:none!important}</style>');
  dispatchEvent(new Event('resize'));
}, compact);

// ---- The app's offline Paint tab, drawn over the map (as OfflineUi.kt and PaintedArea.kt) ----
const PANEL_CSS = `
      .op{position:fixed;left:0;right:0;bottom:0;z-index:50;background:#fbfaf5;border-radius:20px 20px 0 0;box-shadow:0 -4px 18px rgba(0,0,0,.25);padding:8px 12px 14px 16px;font:14px/1.3 Inter,system-ui,sans-serif;color:#1d2a24}
      .op .top{display:flex;align-items:center;margin-bottom:8px}.op .tabs{display:flex;background:#ecebe4;border-radius:10px;padding:3px}
      .op .tabs b,.op .tabs span{padding:7px 16px;border-radius:7px;font-size:13px}.op .tabs b{background:#1d2a24;color:#fbfaf5}.op .tabs span{color:#1d2a24}
      .op .x{margin-left:auto;color:#6b746f;font-size:20px;padding:0 6px}
      .op .chips{display:flex;gap:4px}.op .chip{flex:1;height:52px;border-radius:10px;background:#f0efe8;display:flex;flex-direction:column;align-items:center;justify-content:center;font-size:11.5px;gap:5px}
      .op .chip i{width:16px;height:16px;border-radius:50%}.op .chip.on{background:#fff;outline:2px solid #1d2a24}.op .chip.q{flex:0 0 36px;font-weight:700;font-size:15px}
      .op .row{display:flex;gap:8px;margin-top:6px}.op .btn{flex:1;height:36px;border-radius:10px;border:1px solid #d6d4cb;background:#fff;display:flex;align-items:center;justify-content:center;font-size:13.5px}
      .op .info{font-size:12.5px;color:#4b5550;margin:8px 0}
      .op .name{flex:1;border-bottom:1.5px solid #9aa39e;padding:10px 2px;font-size:14px}.op .dl{flex:0 0 116px;height:44px;border-radius:12px;background:#e8742c;color:#fff;font-weight:600;display:flex;align-items:center;justify-content:center}
      `;
// The Paint page's look (NativeUi's light colours: paper, ink, muted, line, chip).
const PAINT_CSS = `
      .pp{position:fixed;left:0;right:0;bottom:0;z-index:50;background:#fafafa;border-radius:20px 20px 0 0;box-shadow:0 -4px 18px rgba(0,0,0,.22);padding:0 0 12px;font:14px/1.25 Roboto,system-ui,sans-serif;color:#22252a}
      .pp .grip{position:relative;height:28px}.pp .grip i{position:absolute;left:50%;top:12px;width:32px;height:4px;margin-left:-16px;border-radius:3px;background:#8d9198}
      .pp .grip b{position:absolute;right:0;top:0;width:46px;height:28px;display:flex;align-items:center;justify-content:center;font-size:21px;font-weight:400}
      .pp .seg{display:flex;background:#eceef1;border-radius:11px;padding:3px}.pp .seg span{flex:1;height:34px;display:flex;align-items:center;justify-content:center;font-size:13px;border-radius:8px}
      .pp .seg span.on{background:#22252a;color:#fff;font-weight:700}.pp .tabs{margin:0 16px 14px}
      .pp .body{margin:0 16px}.pp .head{display:flex;align-items:center;padding:5px 0 5px 2px}.pp .head small{flex:1;font-size:11.5px;font-weight:700;color:#62676f;letter-spacing:.03em}
      .pp .mini{width:118px;border-radius:9px}.pp .mini span{height:24px;font-size:12px}
      .pp .cards{display:flex;gap:6px}.pp .card{flex:1;display:flex;flex-direction:column;align-items:center;padding:9px 2px 8px;background:#fff;border:1.5px solid #d8dbe0;border-radius:11px;font-size:11.5px}
      .pp .card i{width:16px;height:16px;border-radius:50%;margin-bottom:4px}.pp .card.on{border:2.5px solid #22252a;padding:8px 1px 7px;font-weight:700}
      .pp .tools{display:flex;gap:6px;margin-top:10px}.pp .btn{flex:1;height:40px;display:flex;align-items:center;justify-content:center;gap:5px;background:#fff;border:1px solid #d8dbe0;border-radius:7px;font-size:13px;font-weight:500}
      .pp .name{margin-top:2px;padding:13px 2px 9px;border-bottom:1px solid #d8dbe0;font-size:14px}
      .pp .card svg{height:20px;margin:-2px 0 2px}.pp .nm{display:flex;align-items:flex-end;margin-top:8px}.pp .nm .name{flex:1;margin:0 20px 0 3px;border-color:#62676f;padding:11px 0 6px}
      .pp .nm span,.pp .nm em{padding-bottom:7px;font-size:14.5px;font-style:normal}.pp .nm em{margin-left:11px;color:#62676f}.pp .nm em i{font-style:normal;font-size:12px;margin-left:3px}
      .pp .foot{display:flex;align-items:center;margin-top:14px}.pp .info{flex:1;font-size:12.5px;color:#22252a;line-height:1.35}.pp .info b{font-size:14.75px}
      .pp .info em{display:inline-flex;width:13px;height:13px;margin-left:7px;border:1.3px solid #62676f;border-radius:50%;color:#62676f;font:italic 700 9px/13px Georgia,serif;justify-content:center;vertical-align:1px}
      .pp .sd{flex:0 0 96px;height:46px;margin-left:8px;border-radius:7px;background:#fff;border:1px solid #d8dbe0;box-sizing:border-box;font-size:13px;font-weight:500;display:flex;align-items:center;justify-content:center}
      .pp .dl{flex:0 0 104px;height:46px;margin-left:8px;border-radius:7px;background:#22252a;color:#fff;font-weight:700;font-size:14px;display:flex;align-items:center;justify-content:center}`;
const REGION_CSS = `
      .pp .set{display:flex;align-items:center;min-height:43px;border-bottom:1px solid #e3e5e8;font-size:15px}.pp .set>div{flex:1}.pp .set small{display:block;font-size:11.5px;color:#62676f;margin-top:1px}
      .pp .set em{font-style:normal;color:#62676f}.pp .set em i{font-style:normal;font-size:12px;margin-left:2px}.pp .set strong{font-weight:400;flex:2}
      .pp .sw{width:38px;height:18px;border-radius:9px;background:#d6d8dc;position:relative;margin-right:4px}.pp .sw i{position:absolute;top:-3px;left:-2px;width:24px;height:24px;border-radius:50%;background:#fff;box-shadow:0 1px 3px rgba(0,0,0,.3)}
      .pp .sw.on{background:#f3b6b0}.pp .sw.on i{left:auto;right:-2px;background:#e03e2d}
      .pp .foot .pdf{flex:0 0 104px}
      .rgf i{position:fixed;z-index:40;background:rgba(16,40,35,.27)}.rgf b{position:fixed;z-index:41;box-sizing:border-box;border:2.5px solid #fff;box-shadow:0 0 0 1.5px rgba(18,32,35,.6),inset 0 0 0 1.5px rgba(18,32,35,.6)}
      .rgf u{position:fixed;z-index:42;width:18px;height:18px;border-radius:50%;background:#fff;box-sizing:border-box;border:2px solid #1d2a24}`;
const DETAILS = [13, 14, 15, 17], NAMES = ['Overview', 'Standard', 'Detailed', 'Maximum'];
const COLORS = ['#e0503a', '#ef8a2b', '#e8c22e', '#3fae5a'];
const merc = ([lng, lat]) => [(lng + 180) / 360, (1 - Math.log(Math.tan(Math.PI / 4 + (lat * Math.PI) / 360)) / Math.PI) / 2];
const unmerc = ([x, y]) => [x * 360 - 180, (Math.atan(Math.sinh(Math.PI * (1 - 2 * y))) * 180) / Math.PI];
/** Painted zoom-16 cells (key "x/y" to detail) along each stroke, later strokes over earlier ones. */
function paintCells(strokes) {
  const cells = new Map(), n = 2 ** 16;
  for (const [detail, km, path] of strokes) {
    for (let i = 1; i < path.length; i++) {
      const [a, b] = [merc(path[i - 1]), merc(path[i])];
      const kmPerUnit = 40075 * Math.cos((path[i][1] * Math.PI) / 180), r = km / kmPerUnit;
      const steps = Math.max(1, Math.ceil(Math.hypot(b[0] - a[0], b[1] - a[1]) / (r / 4)));
      for (let s = 0; s <= steps; s++) {
        const x = a[0] + ((b[0] - a[0]) * s) / steps, y = a[1] + ((b[1] - a[1]) * s) / steps;
        for (let cx = Math.floor((x - r) * n); cx <= Math.floor((x + r) * n); cx++)
          for (let cy = Math.floor((y - r) * n); cy <= Math.floor((y + r) * n); cy++)
            if (Math.hypot((cx + 0.5) / n - x, (cy + 0.5) / n - y) <= r) cells.set(`${cx}/${cy}`, detail);
      }
    }
  }
  return cells;
}
/** The download as the app estimates it: each cell's tiles at every zoom to its detail
 * (imagery and elevation), about 30 KB a tile. */
function estimate(cells) {
  const tiles = new Set();
  for (const [key, d] of cells) {
    const [x, y] = key.split('/').map(Number);
    for (let z = 0; z <= DETAILS[d]; z++) {
      if (z <= 16) tiles.add(`${z}/${x >> (16 - z)}/${y >> (16 - z)}`);
      else for (let dx = 0; dx < 2 ** (z - 16); dx++) for (let dy = 0; dy < 2 ** (z - 16); dy++) tiles.add(`${z}/${(x << (z - 16)) + dx}/${(y << (z - 16)) + dy}`);
    }
  }
  const files = tiles.size * 2;
  return { files, mb: (files * 30) / 1024 };
}
async function paintOffline(page, spec) {
  // The walk's own line from DOC, through the site's module.
  const paths = await page.evaluate(async (guid) => {
    const main = document.querySelector('script[src*="/map/main.js"]').getAttribute('src');
    return (await import(main.replace('main.js', 'doc.js'))).walkLine(guid);
  }, spec.walk);
  const strokes = [];
  for (const [detail, km, part] of spec.strokes)
    for (const path of paths) {
      // Runs of the line within the part's latitudes.
      let run = [];
      for (const p of path) {
        if (!part || (p[1] >= part[0] && p[1] <= part[1])) run.push(p);
        else { if (run.length > 1) strokes.push([detail, km, run]); run = []; }
      }
      if (run.length > 1) strokes.push([detail, km, run]);
    }
  const cells = paintCells(strokes), n = 2 ** 16;
  const features = [...cells].map(([key, d]) => {
    const [x, y] = key.split('/').map(Number);
    const ring = [[x, y], [x + 1, y], [x + 1, y + 1], [x, y + 1], [x, y]].map(([a, b]) => unmerc([a / n, b / n]));
    return { type: 'Feature', properties: { color: COLORS[d] }, geometry: { type: 'Polygon', coordinates: [ring] } };
  });
  const { files, mb } = estimate(cells);
  await page.evaluate(({ features, css, name, info, names, colors }) => {
    const map = window.bushlineMap;
    map.addSource('promo-paint', { type: 'geojson', data: { type: 'FeatureCollection', features } });
    // As the app: painted cells at 150/255, no outline.
    map.addLayer({ id: 'promo-paint', type: 'fill', source: 'promo-paint', paint: { 'fill-color': ['get', 'color'], 'fill-opacity': 0.59, 'fill-antialias': false } });
    const panel = document.createElement('div');
    // The app's Paint page as it is now (OfflineUi.paintPane, bottomPanel): the tabs, the
    // detail cards (a brush on the chosen one), the tools, the name and the maps saved, the
    // size, Save draft and Download.
    const brush = (c) => `<svg width="24" height="20" viewBox="0 0 24 20"><path d="M14.6 6.6 21 .6h2.6l-5.6 8.6z" fill="#22252a"/><path d="m11.4 8.6 3.2-2 3.4 2.6-2 3z" fill="#8d9198"/><path d="M11.4 8.6 16 12.2c.3 4-3.300 7.200-14 7.400C4.200 17.600 3.300 9.800 11.400 8.600z" fill="${c}"/></svg>`;
    const undo = '<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="#22252a" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M9 14 4 9l5-5"/><path d="M4 9h10.5a5.5 5.5 0 0 1 0 11H11"/></svg>';
    panel.innerHTML = `<style>${css}</style><div class="pp" data-promo-panel>
      <div class="grip"><i></i><b>×</b></div>
      <div class="seg tabs"><span class="on">Paint</span><span>Region</span><span>Te Araroa</span></div>
      <div class="body">
        <div class="cards">${names.map((n, i) => `<div class="card${i === 3 ? ' on' : ''}">${i === 3 ? brush(colors[i]) : `<i style="background:${colors[i]}"></i>`}<span>${n}</span></div>`).join('')}</div>
        <div class="tools"><div class="btn">${undo}Undo</div><div class="btn">Erase</div><div class="btn">Clear</div><div class="btn">Route…</div></div>
        <div class="nm"><div class="name">${name}</div><span>Maps</span><em>Aerial <i>›</i></em></div>
        <div class="foot"><div class="info"><b>${info[0]}</b><em>i</em><br>${info[1]}</div><div class="sd">Save draft</div><div class="dl">Download</div></div>
      </div></div>`;
    document.body.append(panel);
  }, { features, css: PAINT_CSS, name: spec.name, info: [`About ${Math.round(mb)} MB`, `${files.toLocaleString('en-NZ')} files`], names: NAMES, colors: COLORS });
  return { cells: cells.size, files, mb };
}

/** The app's Region tab over the map (OfflineUi.openTopo, RegionFrame): a page-shaped
 * frame (84% of the map above the panel) with its corner handles, and the panel. */
async function regionOffline(page, spec) {
  // As the app's Region tab now (OfflineUi.openTopo): a settings list, each choice's value on
  // the right; the size, Export PDF and Download at the foot.
  const row = (label, value, sub) => `<div class="set"><div><span>${label}</span>${sub ? `<small>${sub}</small>` : ''}</div>${value}</div>`;
  const pick = (v) => `<em>${v} <i>›</i></em>`, sw = (on) => `<u class="sw${on ? ' on' : ''}"><i></i></u>`;
  const panelHtml = `<style>${PAINT_CSS}${REGION_CSS}</style><div class="pp" data-promo-panel>
    <div class="grip"><i></i><b>×</b></div>
    <div class="seg tabs"><span>Paint</span><span class="on">Region</span><span>Te Araroa</span></div>
    <div class="body">
      ${row('Maps', pick(spec.topo ? 'NZ Topo' : 'LINZ aerial'))}${row('Page', pick('A4 · portrait'))}
      ${spec.topo ? row('Detail', '<em>Full detail (NZ Topo)</em>') : row('Detail', pick(spec.detail || 'Detailed')) + row('Labels, tracks &amp; huts', sw(true), 'Names, tracks and huts over the aerial')}${row('Magnetic grid on PDF', sw(spec.grid))}
      ${row('PDF quality', pick('High'))}${row('Name', `<strong>${spec.name}</strong>`)}${row('Exact coordinates', pick('Optional'))}
      <div class="foot"><div class="info" id="rg-info"></div><div class="sd pdf">Export PDF</div><div class="dl">Download</div></div>
    </div></div>`;
  const box = await page.evaluate(({ html, paper }) => {
    document.body.insertAdjacentHTML('beforeend', html);
    const top = document.querySelector('[data-promo-panel]').getBoundingClientRect().top;
    const W = innerWidth, aspect = paper[0] / paper[1];
    const fw = Math.min(W * 0.84, top * 0.84 * aspect), fh = fw / aspect, l = (W - fw) / 2, t = (top - fh) / 2;
    const f = document.createElement('div'); f.className = 'rgf';
    f.innerHTML = `<i style="left:0;top:0;width:100%;height:${t}px"></i><i style="left:0;top:${t + fh}px;width:100%;height:${top - t - fh}px"></i><i style="left:0;top:${t}px;width:${l}px;height:${fh}px"></i><i style="left:${l + fw}px;top:${t}px;width:${W - l - fw}px;height:${fh}px"></i>
      <b style="left:${l}px;top:${t}px;width:${fw}px;height:${fh}px"></b>${[[l, t], [l + fw, t], [l, t + fh], [l + fw, t + fh]].map(([x, y]) => `<u style="left:${x - 9}px;top:${y - 9}px"></u>`).join('')}`;
    document.body.append(f);
    const m = window.bushlineMap, a = m.unproject([l, t]), z = m.unproject([l + fw, t + fh]);
    return [a.lng, z.lat, z.lng, a.lat];
  }, { html: panelHtml, paper: spec.paper });
  // Size and download as the app words them (regionEstimate: imagery and elevation to the detail zoom, overlays to 14).
  console.log('region frame [west, south, east, north]:', box.map((v) => +v.toFixed(5)).join(', '));
  const [w, s, e, n] = box, km = (dx, lat) => dx * 111.32 * Math.cos((lat * Math.PI) / 180);
  const tx = (lng, z) => Math.floor(((lng + 180) / 360) * 2 ** z), ty = (lat, z) => Math.floor(((1 - Math.log(Math.tan(Math.PI / 4 + (lat * Math.PI) / 360)) / Math.PI) / 2) * 2 ** z);
  let tiles = 0;
  for (let z = 0; z <= spec.zoom; z++) tiles += (tx(e, z) - tx(w, z) + 1) * (ty(s, z) - ty(n, z) + 1) * (z <= 14 ? 3 : 2);
  const info = `${km(e - w, (s + n) / 2).toFixed(1)} × ${((n - s) * 110.57).toFixed(1)} km · ${tiles.toLocaleString('en-NZ')} files`;
  await page.evaluate(([mb, t]) => { document.getElementById('rg-info').innerHTML = `<b>About ${mb} MB</b><em>i</em><br>${t}`; }, [Math.round((tiles * 30) / 1024), info]);
  return info;
}

/** The exported page as PdfLayout draws it, in points on A4 (595 × 842), over the map
 * resized to the page: the magnetic grid (one scale bar apart), the north arrows, the
 * scale bar and the credit. Around it, a phone's PDF viewer. */
async function pdfPage(page, spec) {
  await page.evaluate((spec) => {
    const W = innerWidth, H = innerHeight, pw = W - 24, ph = pw * 842 / 595, top = Math.round(56 + (H - 56 - ph) / 2), left = 12;
    document.body.style.background = '#dfe2e6';
    const bar = document.createElement('div');
    bar.style.cssText = 'position:fixed;left:0;right:0;top:0;height:56px;background:#fafafa;box-shadow:0 1px 4px rgba(0,0,0,.15);display:flex;align-items:center;padding:0 16px;font:600 16px Inter,Roboto,system-ui,sans-serif;color:#22252a;z-index:60';
    bar.innerHTML = `<span style="font-size:22px;margin-right:14px">‹</span><span style="flex:1">${spec.title}</span><span style="font:400 13px Inter,Roboto,system-ui,sans-serif;color:#62676f">1 / 1</span>`;
    document.body.append(bar);
    const m = document.getElementById('map');
    m.style.cssText = `position:fixed;left:${left}px;top:${top}px;width:${pw}px;height:${ph}px;box-shadow:0 3px 14px rgba(0,0,0,.28)`;
    const map = window.bushlineMap; map.resize();
    const [w, s, e, n] = spec.bounds, widthKm = (e - w) * 111.32 * Math.cos((((s + n) / 2) * Math.PI) / 180);
    map.fitBounds([[w, s], [e, n]], { padding: 0, duration: 0, bearing: 0, pitch: 0 });
    // PdfLayout.write, in points.
    const wd = 595, hd = 842, metresPerPt = (widthKm * 1000) / wd;
    const p = 10 ** Math.floor(Math.log10(widthKm / 4)), d = widthKm / 4 / p, km = p * (d >= 5 ? 5 : d >= 2 ? 2 : 1);
    const step = (km * 1000) / metresPerPt, reach = Math.hypot(wd, hd), ink = '#233d34', blue = '#185cc4';
    let grid = '';
    for (let o = 0; o <= reach; o += step) for (const s of o ? [1, -1] : [1])
      grid += `<line x1="${wd / 2 + s * o}" y1="${hd / 2 - reach}" x2="${wd / 2 + s * o}" y2="${hd / 2 + reach}"/><line x1="${wd / 2 - reach}" y1="${hd / 2 + s * o}" x2="${wd / 2 + reach}" y2="${hd / 2 + s * o}"/>`;
    const nx = wd - 34, ny = 40;
    const arrow = (angle, len, colour, solid) => `<path transform="rotate(${angle} ${nx} ${ny})" d="M${nx} ${ny - len}L${nx + len * 0.32} ${ny + len * 0.55}L${nx} ${ny + len * 0.28}L${nx - len * 0.32} ${ny + len * 0.55}Z" ${solid ? `fill="${colour}"` : `fill="none" stroke="${colour}" stroke-width="1.2"`}/>`;
    const len = (km * 1000) / metresPerPt, x = 18, y = hd - 22, label = km >= 1 ? `${Math.round(km)} km` : `${Math.round(km * 1000)} m`;
    const font = 'font-family="Helvetica,Arial,sans-serif"';
    const cw = spec.credit.length * 3.3;
    const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${wd} ${hd}" style="position:fixed;left:${left}px;top:${top}px;width:${pw}px;height:${ph}px;z-index:20;pointer-events:none;overflow:hidden">
      ${spec.declination != null ? `<g transform="rotate(${spec.declination} ${wd / 2} ${hd / 2})" stroke="${blue}" stroke-width="0.6" stroke-opacity="${170 / 255}">${grid}</g>` : ''}
      <circle cx="${nx}" cy="${ny}" r="24" fill="#fff" fill-opacity=".88"/>
      ${spec.declination != null ? arrow(spec.declination, 15, blue, false) : ''}${arrow(0, 18, ink, true)}
      <text x="${nx}" y="${ny - 19.5 + 3.5}" font-size="10" font-weight="700" fill="${ink}" text-anchor="middle" ${font}>N</text>
      ${spec.declination != null ? `<text x="${nx}" y="${ny + 33 + 2.5}" font-size="7" font-weight="700" fill="${blue}" text-anchor="middle" ${font}>MN ${Math.abs(spec.declination)}° ${spec.declination >= 0 ? 'E' : 'W'}</text>` : ''}
      <rect x="${x - 7}" y="${y - 17}" width="${len + 53}" height="25" rx="5" fill="#fff" fill-opacity=".88"/>
      <path d="M${x} ${y}H${x + len}M${x} ${y - 5}V${y}M${x + len} ${y - 5}V${y}M${x + len / 2} ${y - 3}V${y}" stroke="${ink}" stroke-width="1.6" fill="none"/>
      <text x="${x + len + 6}" y="${y + 1 + 3}" font-size="9" font-weight="700" fill="${ink}" ${font}>${label}</text>
      <rect x="${wd - 14 - cw}" y="${hd - 17}" width="${cw + 8}" height="11" rx="3" fill="#fff" fill-opacity=".88"/>
      <text x="${wd - 10}" y="${hd - 9 + 2}" font-size="6.5" fill="#464f4a" text-anchor="end" ${font}>${spec.credit}</text></svg>`;
    document.body.insertAdjacentHTML('beforeend', svg);
  }, spec);
}

/** The app's recording page over the map (FieldUi.renderRecord, both apps alike): time, the
 * four figures, Follow a route, the elevation so far, and its buttons. */
async function recordingPage(page, line, spec) {
  const said = await page.evaluate(async ({ line, spec, css }) => {
    const main = document.querySelector('script[src*="/map/main.js"]').getAttribute('src');
    const { length } = await import(main.replace('map/main.js', 'core/geo.js'));
    const { data: worker } = await import(main.replace('main.js', 'workers.js')), { stats } = await import(main.replace('main.js', 'chart.js'));
    if (spec.reverse) line = line.slice().reverse();
    // [on]: from the line's end along the map's own tracks, as a drawn route follows them.
    if (spec.on) { const more = await worker.call({ type: 'follow', from: line.at(-1), to: spec.on, reach: 400 }); if (more?.length > 1) line = [...line, ...more, spec.on]; else console.log('no track on'); }
    // [snap]: the map's own track between DOC's ends (DOC's line can lie a little off it).
    if (spec.snap) { const own = await worker.call({ type: 'follow', from: line[0], to: line.at(-1), reach: 400 }); if (own?.length > 2) line = own; else console.log('not snapped'); }
    // The part walked so far.
    const part = [line[0]];
    for (let i = 1; i < line.length && length(part) < spec.km * 1000; i++) part.push(line[i]);
    const samples = (await worker.call({ type: 'profile', points: part, max: 700 })).filter((s) => Number.isFinite(s.h));
    const up = stats(samples).ascent;
    const map = window.bushlineMap, geo = { type: 'Feature', properties: {}, geometry: { type: 'LineString', coordinates: part } };
    map.addSource('promo-rec', { type: 'geojson', data: geo });
    for (const [id, color, width] of [['a', '#ffffff', 6.5], ['b', '#e03e2d', 4]]) map.addLayer({ id: 'promo-rec-' + id, type: 'line', source: 'promo-rec', layout: { 'line-cap': 'round', 'line-join': 'round' }, paint: { 'line-color': color, 'line-width': width } });
    // The route followed, as an open route: orange with its ends marked, beneath the red.
    map.addSource('promo-way', { type: 'geojson', data: { type: 'Feature', properties: {}, geometry: { type: 'LineString', coordinates: line } } });
    map.addSource('promo-ends', { type: 'geojson', data: { type: 'Feature', properties: {}, geometry: { type: 'MultiPoint', coordinates: [line[0], line.at(-1)] } } });
    for (const [id, color, width] of [['a', '#ffffff', 6], ['b', 'rgb(232,121,68)', 3.4]]) map.addLayer({ id: 'promo-way-' + id, type: 'line', source: 'promo-way', layout: { 'line-cap': 'round', 'line-join': 'round' }, paint: { 'line-color': color, 'line-width': width } }, 'promo-rec-a');
    map.addLayer({ id: 'promo-ends', type: 'circle', source: 'promo-ends', paint: { 'circle-radius': 4.5, 'circle-color': '#fff', 'circle-stroke-width': 2, 'circle-stroke-color': 'rgb(232,121,68)' } });
    const rest = line.slice(part.length - 1), togo = length(rest), climb = Math.round(stats((await worker.call({ type: 'profile', points: rest, max: 700 })).filter((s) => Number.isFinite(s.h))).ascent / 10) * 10;
    const way = `Following ${spec.name} · ${togo < 995 ? `${Math.round(togo / 10) * 10} m` : `${(togo / 1000).toFixed(1)} km`} · ${climb.toLocaleString('en-NZ')} m up to go`;
    const n = (v) => Math.round(v).toLocaleString('en-NZ'), t = spec.seconds, two = (v) => String(v).padStart(2, '0');
    const time = `${Math.floor(t / 3600)}:${two(Math.floor(t / 60) % 60)}:${two(t % 60)}`, dist = length(part), last = samples.at(-1).h;
    // The graph, drawn as the apps' while following: the whole route in rust, the part walked in
    // red, a blue dot where the walk is.
    const all = (await worker.call({ type: 'profile', points: line, max: 700 })).filter((s) => Number.isFinite(s.h)), here = dist / length(line) * all.at(-1).d;
    const near = all.reduce((a, s) => (Math.abs(s.d - here) < Math.abs(a.d - here) ? s : a));
    const W = 398, H = 196, L = 40, T = 20, B = 30, lo0 = Math.min(...all.map((s) => s.h)), hi0 = Math.max(...all.map((s) => s.h));
    const step = [50, 100, 200, 250, 500, 1000].find((v) => (hi0 - lo0) / v <= 3.6), lo = Math.floor(lo0 / step) * step, hi = Math.ceil(hi0 / step) * step;
    const x = (d) => L + ((W - 8 - L) * d) / all.at(-1).d, y = (h) => T + (H - T - B) * (1 - (h - lo) / (hi - lo));
    const E = W - 8, path = all.map((s, i) => `${i ? 'L' : 'M'}${x(s.d).toFixed(1)} ${y(s.h).toFixed(1)}`).join('');
    let axis = '';
    for (let h = lo; h <= hi; h += step) axis += `<path d="M${L} ${y(h)}H${W}" stroke="${h === lo ? '#b9bdc4' : '#d3d6db'}" ${h === lo ? '' : 'stroke-dasharray="4 4"'}/><text x="${L - 6}" y="${y(h) + 4}" text-anchor="end">${n(h)}</text>`;
    const km = dist / 1000, whole = length(line) / 1000, ks = whole > 12 ? 5 : whole > 6 ? 2 : 1;
    for (let k = 0; k <= whole; k += ks) axis += `<text x="${x(k * 1000)}" y="${H - B + 14}" text-anchor="middle">${k}</text>`;
    const paint = (color, fill, w) => `<path d="${path}L${E} ${H - B}L${L} ${H - B}Z" fill="${color}" fill-opacity="${fill}" stroke="none"/><path d="${path}" fill="none" stroke="${color}" stroke-width="${w}" stroke-linejoin="round"/>`;
    const graph = `<svg class="gr" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}"><defs><clipPath id="walked"><rect x="${L}" y="0" width="${x(near.d) - L}" height="${H - B}"/></clipPath></defs><text x="${L}" y="10">Elevation (m)</text>${axis}${paint('rgb(186,99,53)', '.13', 2)}<g clip-path="url(#walked)">${paint('#e03e2d', '.19', 2.4)}</g><path d="M${L} ${T}V${H - B}" stroke="#b9bdc4"/><circle cx="${x(near.d)}" cy="${y(near.h)}" r="7" fill="#fff" stroke="none"/><circle cx="${x(near.d)}" cy="${y(near.h)}" r="5" fill="#277ad4" stroke="none"/><text x="${(L + E) / 2}" y="${H - 3}" text-anchor="middle">Distance (km)</text></svg>`;
    const stat = (a, b) => `<div><small>${a}</small><b>${b}</b></div>`;
    document.body.insertAdjacentHTML('beforeend', `<style>${css}
      .rc .hd{display:flex;align-items:center;font:500 14px Roboto;color:#e03e2d}.rc .hd i{width:9px;height:9px;border-radius:50%;background:#e03e2d;margin-right:7px}.rc .hd span{flex:1}.rc .hd em{font:400 12px Roboto;color:#62676f}
      .rc .st{display:flex;margin:7px 0 12px}.rc .st div{flex:1;text-align:center}.rc .st small{display:block;font-size:12px;color:#62676f;margin-bottom:2px}.rc .st b{font:500 16.5px Roboto}
      .rc .way{display:flex;align-items:center;min-height:34px;font-size:13.5px}.rc .way span{flex:1;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}.rc .way b{margin-left:10px;font-weight:500;color:#c02e1f}.rc .gr{display:block;font:11px Roboto}.rc .gr text{fill:#62676f}.rc .dc{color:#e03e2d}.rc .ss{background:#22252a;color:#fff;border-color:#22252a}
      .rc .gr text{stroke:none}.me circle,.me path{stroke:none}
      .me{position:fixed;z-index:30;width:0;height:0}</style>
      <div class="pp rc" data-promo-panel><div class="grip"><i></i><b>×</b></div><div class="body">
        <div class="hd"><i></i><span>Recording · ${time}</span><em>GPS ±4 m</em></div>
        <div class="way"><span>${way}</span><b>Change</b></div>
        <div class="st">${stat('Distance', `${km.toFixed(2)} km`)}${stat('Ascent', `${n(up)} m`)}${stat('Speed', spec.speed)}${stat('Elevation', `${n(last)} m`)}</div>
        ${spec.graph ? graph : ''}
        <div class="tools"><div class="btn dc">Discard</div><div class="btn">Pause</div><div class="btn">Waypoint</div><div class="btn ss">Stop &amp; save</div></div>
      </div></div>`);
    window.promoMe = part.at(-1);
    return { way, points: line.length, km: km.toFixed(2), up: Math.round(up), last: Math.round(last), top: Math.round(document.querySelector('.rc').getBoundingClientRect().top), at: part.at(-1) };
  }, { line, spec, css: PAINT_CSS });
  return said;
}
/** The blue dot and its beam, where the walker is on the finished view. */
const putMe = (page, turn) => page.evaluate((turn) => {
  const p = window.bushlineMap.project(window.promoMe), box = document.createElement('div'); box.className = 'me'; box.style.cssText = `left:${p.x}px;top:${p.y}px`;
  box.innerHTML = `<svg width="90" height="90" viewBox="-45 -45 90 90" style="position:absolute;left:-45px;top:-45px"><defs><radialGradient id="beam" gradientUnits="userSpaceOnUse" cx="0" cy="0" r="40"><stop offset=".15" stop-color="#2277dd" stop-opacity=".75"/><stop offset="1" stop-color="#2277dd" stop-opacity="0"/></radialGradient></defs><path transform="rotate(${turn})" d="M0 0L-17 -36A40 40 0 0 1 17 -36Z" fill="url(#beam)"/><circle r="10.5" fill="#fff"/><circle r="7.6" fill="#2277dd"/></svg>`;
  document.body.append(box); return [Math.round(p.x), Math.round(p.y)];
}, turn);

async function ready(page, quiet = 2500, limit = 240_000) {
  const start = Date.now(); let since = 0;
  while (Date.now() - start < limit) {
    const done = await page.evaluate(() => { const m = window.bushlineMap; return !!m && m.loaded() && m.areTilesLoaded() && !m.isMoving(); }).catch(() => false);
    if (done) { since ||= Date.now(); if (Date.now() - since >= quiet) return true; } else since = 0;
    await page.waitForTimeout(500);
  }
  return false;
}

mkdirSync(out, { recursive: true });
const browser = await chromium.launch({ args: ['--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist'] });
for (const [name, scene] of Object.entries(SCENES)) {
  if (only.length && !only.includes(name)) continue;
  const w = scene.size[0], h = w < 800 && HEIGHT ? HEIGHT : scene.size[1];
  const ctx = await browser.newContext({ viewport: { width: w, height: h }, deviceScaleFactor: DSF, isMobile: w < 800, hasTouch: w < 800 });
  await ctx.addInitScript((s) => { localStorage.setItem('bushline.settings', JSON.stringify(s)); localStorage.removeItem('bushline.view'); }, { ...DEFAULTS, ...scene.settings });
  const page = await ctx.newPage();
  if (w < 800) {
    // The apps' charts: a paler fill under the line.
    await page.addInitScript(() => {
      const d = Object.getOwnPropertyDescriptor(CanvasRenderingContext2D.prototype, 'fillStyle');
      Object.defineProperty(CanvasRenderingContext2D.prototype, 'fillStyle', { ...d, set(v) { d.set.call(this, v === 'rgba(224,62,45,0.133)' ? 'rgb(248,233,226)' : v); } });
    });
  }
  // A local copy has no alert relay: no alerts (not "couldn't load") in the pictures.
  if (/localhost/.test(SITE)) await page.route(/\/api\/(doc-alerts|te-araroa\/alerts)\//, (r) => r.fulfill({ contentType: 'application/json', body: '{"alerts":[]}' }));
  page.on('pageerror', (e) => console.error(name, 'page error', String(e)));
  const t0 = Date.now();
  await page.goto(`${SITE}/?promo#${scene.view}`, { waitUntil: 'load' });
  if (w < 800) await page.addStyleTag({ content: APP_CSS });
  await ready(page);
  let gpx = null, line = null;
  const walkGuid = scene.recording?.walk || scene.routeWalk?.[0] || (scene.open?.[0] === 'walk' && scene.waypoints ? scene.open[1] : null);
  if (walkGuid) {
    const guid = walkGuid;
    line = await page.evaluate(async (guid) => {
      const main = document.querySelector('script[src*="/map/main.js"]').getAttribute('src');
      const paths = (await import(main.replace('main.js', 'doc.js'))).walkLine(guid);
      // The pieces chained end to end (each next the nearest to the line's end, turned to suit).
      const left = (await paths).slice().sort((a, b) => b.length - a.length), out = left.shift().slice();
      const d = (a, b) => Math.hypot(a[0] - b[0], a[1] - b[1]);
      while (left.length) {
        let best = 0, flip = false, at = 'end', min = Infinity;
        left.forEach((p, i) => { for (const [q, f, w] of [[p[0], false, 'end'], [p.at(-1), true, 'end'], [p.at(-1), false, 'start'], [p[0], true, 'start']]) { const e = d(q, w === 'end' ? out.at(-1) : out[0]); if (e < min) { min = e; best = i; flip = f; at = w; } } });
        const p = left.splice(best, 1)[0]; const q = flip ? p.slice().reverse() : p;
        if (at === 'end') out.push(...q); else out.unshift(...q);
      }
      return out;
    }, guid);
    if (scene.routeWalk) gpx = `<?xml version="1.0" encoding="UTF-8"?><gpx version="1.1" creator="Razorback Maps" xmlns="http://www.topografix.com/GPX/1/1"><metadata><name>${scene.routeWalk[1]}</name></metadata><trk><name>${scene.routeWalk[1]}</name><trkseg>${line.map(([x, y]) => `<trkpt lat="${y.toFixed(6)}" lon="${x.toFixed(6)}"/>`).join('')}</trkseg></trk></gpx>`;
  }
  if (scene.route && !line) line = [...readFileSync(new URL(`./promo-routes/${scene.route}`, import.meta.url), 'utf8').matchAll(/lat="([-\d.]+)" lon="([-\d.]+)"/g)].map((m) => [+m[2], +m[1]]);
  if (scene.waypoints) {
    const near = (p) => line.reduce((b, q) => (Math.hypot(q[0] - p[0], (q[1] - p[1]) * 1.4) < Math.hypot(b[0] - p[0], (b[1] - p[1]) * 1.4) ? q : b), line[0]);
    const list = WAYPOINTS[scene.waypoints].map(({ snap, ...w }) => (snap && line ? { ...w, point: near(w.point) } : w));
    await page.evaluate((list) => { localStorage.setItem('bushline.waypoints', JSON.stringify(list)); window.bushlinePromo.waypoints(); }, list);
  }
  if (scene.hut) { const [n, lng, lat] = scene.hut; await page.evaluate(([n, p]) => window.bushlinePromo.hut(n, p), [n, [lng, lat]]); await page.waitForTimeout(5000); }
  if (scene.ruler) { await page.evaluate((pts) => window.bushlinePromo.ruler(pts), scene.ruler); await page.waitForTimeout(1500); }
  if (scene.hunting) {
    // Hunting areas load with the view: tap (as a person would) once they are in.
    let opened = false;
    for (let i = 0; i < 30 && !opened; i++) { opened = await page.evaluate(([x, y]) => window.bushlinePromo.hunting(x, y), scene.hunting); if (!opened) await page.waitForTimeout(1000); }
    if (!opened) console.log(name, 'no hunting area at', scene.hunting);
    await page.waitForTimeout(3000);
    if (scene.after) await page.evaluate((v) => window.bushlinePromo.view(v), scene.after);
    await ready(page);
  }
  if (scene.open || scene.route || gpx) {
    if (scene.open) await page.evaluate(([kind, arg]) => window.bushlinePromo[kind](arg), scene.open);
    else await page.evaluate((gpx) => window.bushlinePromo.route(gpx), gpx || readFileSync(new URL(`./promo-routes/${scene.route}`, import.meta.url), 'utf8'));
    // The panel opens and the map flies to its line: let both settle.
    await page.waitForTimeout(6000);
    if (scene.sheet) await page.evaluate((s) => window.bushlinePromo.sheet.size(s), scene.sheet);
    if (scene.after) { await page.waitForTimeout(1000); await page.evaluate((v) => window.bushlinePromo.view(v), scene.after); }
    // [camera]: the exact camera (no room left for the sheet), as on a phone's screenshot.
    if (scene.noLabels) await page.evaluate(() => { const m = window.bushlineMap; for (const l of m.getStyle().layers) if (l.type === 'symbol') m.setLayoutProperty(l.id, 'visibility', 'none'); });
    if (scene.camera) await page.evaluate(([zoom, lat, lng, bearing, pitch]) => window.bushlineMap.jumpTo({ zoom, center: [lng, lat], bearing, pitch, padding: { top: 0, bottom: 0, left: 0, right: 0 } }), scene.camera);
    await ready(page);
  }
  if (scene.card) { await page.evaluate((id) => window.bushlinePromo.waypoint(id), scene.card); await page.waitForTimeout(1500); }
  if ((scene.hut || scene.ruler) && scene.after) { await page.evaluate((v) => window.bushlinePromo.view(v), scene.after); await ready(page); }
  if (scene.region) {
    const info = await regionOffline(page, scene.region);
    console.log(name, 'region:', info);
    await ready(page);
  }
  if (scene.recording) {
    console.log(name, 'recording:', JSON.stringify(await recordingPage(page, line, scene.recording)));
    await page.evaluate(([zoom, lat, lng, bearing, pitch]) => window.bushlinePromo.view([zoom, lat, lng, bearing, pitch].join('/')), scene.camera);
    // The finest photos arrive a while after the view has come to rest.
    await page.waitForTimeout(12_000); await ready(page, 6000);
    console.log(name, 'walker at', await putMe(page, scene.recording.turn || 0));
  }
  if (scene.pdf) { await pdfPage(page, scene.pdf); await ready(page); }
  if (scene.offline) {
    // The map framed above the panel (as the app leaves the map usable above it).
    const info = await paintOffline(page, scene.offline);
    console.log(name, 'offline:', info.cells, 'cells,', info.files, 'files, about', Math.round(info.mb), 'MB');
    await page.evaluate((v) => window.bushlinePromo.view(v), scene.after);
    await ready(page);
  }
  if (w < 800) await appPanel(page, scene.sheet === 'compact');
  // [hideSheet]: the map alone (the panel's line stays lit).
  if (scene.hideSheet) await page.evaluate(() => { document.getElementById('sheet').style.visibility = 'hidden'; });
  const ok = await ready(page, 4000);
  // A large software-rendered frame takes a while to capture.
  await page.screenshot({ path: join(out, `${name}.png`), timeout: 300_000, animations: 'disabled' });
  console.log(`${name}: ${w * DSF}x${h * DSF}${ok ? '' : ' (not all tiles loaded)'} in ${((Date.now() - t0) / 1000).toFixed(0)} s`);
  await ctx.close();
}
await browser.close();
