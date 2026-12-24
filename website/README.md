# Razorback Maps website

The site for razorbackmaps.co.nz: the web map at `/` (a browser version of the
Android app's map without the offline features), and the about, support,
privacy and credits pages. Old `/map/` links redirect to `/`. It is a static site, built for Cloudflare Pages.

## Build and test

```bash
node build.mjs          # writes dist/
node --test test/*.test.mjs
```

`build.mjs` needs no packages. It reads the app's map style, place names,
overview index and compiled walks from `native-wgpu/`, `capacitor/` and
`public/`, so it must run from a full checkout of this repository.

## Cloudflare Pages

- Root directory: `website`
- Build command: `node build.mjs`
- Output directory: `dist`
- Environment variables:
  - `LINZ_API_KEY`: the LINZ Basemaps key the site uses. Restrict it to
    `razorbackmaps.co.nz` in the LINZ Basemaps key settings. Required: the
    build stops without it.
  - `ESRI_API_KEY`: an ArcGIS Location Platform key with the basemap tiles
    privilege, restricted to the site's addresses. World Imagery (the Satellite
    base and LINZ's gaps) then comes from Esri's keyed tile service; without it,
    from the public services.arcgisonline.com.
  - `SITE_LEGAL_NAME`: the business's legal name, for the footer and
    privacy policy.
  - `SITE_EMAIL`: the support address (defaults to support@razorbackmaps.co.nz).
  - `BETA_URL` and `PLAY_URL`: the Play closed-test opt-in link and the
    store listing, once they exist. Until then the buttons read "coming soon".
- Custom domain: add `razorbackmaps.co.nz` and `www.razorbackmaps.co.nz`.
- `functions/api/doc-alerts/[guid].js` (a Pages Function) relays DOC's current
  alerts for a walk or hut (`worker/doc-alerts.js`): browsers cannot read DOC's
  alert service from another site. Cached at the edge for 10 minutes. The test
  copy's Worker serves the same at `/api/doc-alerts/`.

## Data

- `data/walk-pages.json.gz` and `data/walk-facts.json`: every DOC walk's page
  (summary, introduction, sections and photos) and its stated distance, time,
  difficulty and dog rules. Browsers cannot read DOC's pages, so they are
  compiled here; refresh now and then with `node tools/walk-pages.mjs`
  (`FRESH=1` refetches all). DOC content is CC BY 4.0, credited on the site.
- `data/te-araroa.json` and `data/te-araroa-sections.json.gz`: Te Araroa from the
  Te Araroa Trust (CC BY 4.0, credited on the site): the trail from its Tracks
  GPX, its 93 sections and each section's notes from teararoa.org.nz, and huts,
  campsites and holiday parks from its Google Earth file. The Trust refreshes its
  files in November, February, May and August: `node tools/te-araroa.mjs`
  (set `TA_SEASON`, e.g. `2027_28`, for a new season). Section status and alerts
  are live, relayed by `functions/api/te-araroa/` (`worker/te-araroa.js`).
- `data/te-araroa-resupply.json`: Te Araroa's usual food stops (supermarket, small
  store, or send-a-box), hand-kept from walkers' published resupply guides; the
  tool places them on the trail and adds the shops the Trust's notes name. Check
  it each season. `TA_CACHE=<folder>` keeps the tool's downloads between runs.
- The shops and cafés at each food stop come from OpenStreetMap (ODbL, credited
  on the site) through its Nominatim search, one request a second; the tool takes a
  few minutes for them.
- `data/gaps.json` (built from the app's gap atlas) marks where LINZ has no
  photography; Esri World Imagery is drawn there, as in the app. Esri's terms
  for commercial use need checking before launch.
- Overview imagery (zooms 5 to 12) is the app's, from its bucket, served
  edge-cached by the test copy's Worker (`/tiles/<pack>/<offset>.webp`, immutable;
  `/packs/<zip>`, resumable): about 0.05 s a tile against 0.3 s from the bucket's
  uncached, rate-limited `r2.dev` address. The app's `map-defaults.json`
  `overviewUrl` points there and the build takes it from there (`OVERVIEW_URL`
  overrides it; the build warns on an `r2.dev` address). When the site has its own
  Cloudflare zone, a custom domain on the bucket is the alternative.

### Aerial shading corrections

LINZ darkens its aerial tiles up to zoom 14 with an 8 m hillshade and texture
shade, then stops, so the photos would brighten suddenly at zoom 15. The site
takes the shading back out (`src/js/workers/imagery.js`) using corrections made
once ahead: both layers combined into greyscale blocks of 4×4 tiles (zooms 0–14,
about 7,800 blocks, about 600 MB), kept in the overview bucket and served
edge-cached at `/shade/v1/`. The shading never changes, so this only needs
redoing if LINZ changes those layers.

    python3 -I tools/shade-corrections.py OUT_DIR 14     # ~1.5 h, resumable
    CLOUDFLARE_ACCOUNT_ID=… CLOUDFLARE_API_TOKEN=… node tools/upload-shade.mjs OUT_DIR

The upload writes `data/shade-index.json`; rebuild and deploy after it. A zoom
missing from the index falls back to LINZ's own shading layers (slower).

## NZ Topo close in

NZ Topo from zoom 14 is drawn, not LINZ's enlarged picture (`src/js/map/topo-fine.js`): LINZ's
topographic tiles in Topo50's colours (`data/topo-map.json`, made by `tools/topo-map.py`), with
contours traced in a worker from LINZ's 1 m LiDAR heights (`src/js/workers/topo-fine.js`,
`src/js/core/contours.js`): Topo50's 20 m lines, then 10, 5, 2 and 1 m closer in, one step for all
of the ground so that none stops short. `data/lidar-cover.bin.gz` (`tools/lidar-cover.py`) says
where there is LiDAR; elsewhere none are closer than 10 m. Contours are blue on ice. Lettering: Arimo and Archivo Narrow (OFL,
`src/fonts`). Marks LINZ's symbols lack (scree, pylons) are drawn in `topo-marks.js`.

Its marks (`src/js/map/topo-marks.js`) are copies of the ones printed on Topo50, at their printed size, and its contours keep Topo50's corners (`corners` in `core/contours.js`). LINZ's data has no single trees, so the print's green dots are missing.

Names stand where the print has them. LINZ does not publish those places, so `tools/topo-print/`
reads them off its printed map: it sets each name (gazetteer, tiles, heights) in the print's
lettering, line breaks and slopes, and looks for that near the feature. `tools/topo-names.py` makes
`data/topo-names.json` of it; `build.mjs` cuts that into squares, and the map fetches those in view.
A name that could not be read goes wherever there is room.

What Topo50 draws by hand is copied off the print too, to `data/topo-drawn/`, by the same folder's
`drawn.py`: every stroke of its reefs (`reefs_find.py`, `reefs.py`), and which of nine shapes each
rock outcrop is (`outcrops_find.py`, `outcrops.py`). The worker draws them, with the sand, and the
buildings: squares turned as the building stands, big ones their own shape, sheds left out.
Gates (`gates.py`) stand as printed, in `topo-names.json`.

For speed: contour tiles past the screen's edges and the middle of the next zoom are drawn while the
map rests (not on mobile data or a data saver), and finished tiles are kept on the device
(`src/js/core/kept.js`). Change `LOOK` in `workers/topo-fine.js` when their look changes.

## Games (`/play/`, prototypes)

Games on the real map. Not linked from the site and `noindex`, but a deploy publishes the
pages with the rest. `/play/` lists them:

- **Kea Heist** (`kea-heist`): draw a kea's flight to a hut, out of the lookouts' sight.
  `sight.js` has the rules (line of sight, energy, score, best route), `level.js` the one
  level, `kea.js` the bird.
- **Beat the Track** (`beat-the-track`): draw a way between two huts and race the marked
  track. `walk.js` reads the ground's cover from LINZ's topographic tiles and times a walk.
- **Lost Tramper** (`lost-tramper`): find someone from what they can see. `callout.js` makes
  a new spot and true clues for it each time.
- **Wop Wops** (`wopwops`; first called Name that Skyline, so its files are `skyline*`): five views a day from New Zealand's hills, the same for
  everyone and new at midnight here, and a pin on the map for each; or random ones. No server:
  the day's views follow from the date (`skyline-rules.js`), and scores stay in the browser.
  `skyline-pano.js` is the view: a picture all the way round, drawn ahead, so that turning
  loads nothing (a view is about 9 MB for the whole circle, nearest squares first, and shows
  after its first 300 KB or so); `skyline-map.js` is the guess map. `data/skyline.json` has the viewpoints,
  found from the terrain by `tools/skyline/views.py`. `tools/skyline/panoramas.py` draws them
  from LINZ's elevation and photographs at full detail, in the map's own colours, about a
  minute each, and marks the ones that are drawn; the game uses only those. The pictures are
  not in the repository or in `dist/`: upload them to the site's bucket, where `worker/site.js`
  serves them (before a deploy that marks new ones):
  `OVERVIEW_BUCKET=bushline-site node tools/upload-r2.mjs OUT_DIR sky/v2`.
  (The first ones, `d: 1` in `sky/v1`, were half the size; all are redrawn.) `mark DAY` sets a day's round by hand.
  Drawing or marking more changes which views each day gets. Only LINZ's photographs are used:
  Esri's may be shown live but not kept.

In `src/js/play/`, each page is the script of its name; `basics.js` and `stage.js` are what they share (the
map, the ground, the panel, drawing). Tests: `test/play*.test.mjs`.

## Speed

The map uses the old website's measured MapLibre settings (tile LOD, a pixel
budget for the drawing buffer, no antialiasing), cancels tiles that leave the
view, loads DOC data nearest the centre first, and does routing, elevation
and search on worker threads. Scripts, styles and imagery are cached for a
year under content-hashed paths. Pages carry no web fonts or third-party scripts, except Cloudflare Web Analytics'
beacon, which Cloudflare adds to each page (allowed in the CSP; mentioned in the
privacy policy).

## Test copy (no domain)

`tools/deploy-test.mjs` uploads `dist/` to an R2 bucket (`bushline-site`) and
serves it with `worker/site.js` on the account's workers.dev address, applying
the same `_headers` and `_redirects` rules as Pages. Build it with `NOINDEX=1`
so search engines skip it:

```bash
NOINDEX=1 SITE_URL=https://bushline-maps.<subdomain>.workers.dev node build.mjs
CLOUDFLARE_ACCOUNT_ID=... CLOUDFLARE_API_TOKEN=... node tools/deploy-test.mjs
```

## Launch (production)

razorbackmaps.co.nz (on Cloudflare since 19 November 2026) is the Worker
`razorback-maps` with the site as **Workers static assets**: pages, scripts, data and
pictures are served by Cloudflare without running the Worker (free, unlimited and
not counted against the 100,000 Worker requests a day), with `_headers` and
`_redirects` applied. The Worker (`worker/prod.js`) runs only for `/api/*` and the
overview paths (`RUN_WORKER_FIRST` in `tools/deploy-prod.mjs`). The overview imagery
and shading corrections come straight from R2 on `tiles.razorbackmaps.co.nz` (no
Worker; files carry a year's Cache-Control). `www.` redirects to the domain by a zone
redirect rule. Sign-ups go to the private bucket `razorback-signups`.

**Deploying** runs on GitHub Actions (`.github/workflows/website.yml`), because the
assets upload needs Cloudflare's one-time upload key, which this project's cloud
sessions' proxy replaces with the account token. Push a commit whose message
contains `[deploy-site]` (or run the workflow by hand). It builds the site, deploys
it to the preview Worker `razorback-preview` on workers.dev and checks it
(`tools/verify-site.mjs`), then deploys the live site and checks it again, putting
the previous Worker version back if that fails (`tools/worker-version.mjs`).
It needs the repository secret `CLOUDFLARE_API_TOKEN`: a Cloudflare API token with
Account · Workers Scripts edit, Account · Workers R2 Storage edit, Zone · Workers
Routes edit, Zone · Zone read and Zone · Single Redirect edit on razorbackmaps.co.nz.

By hand, from a computer without that proxy:

```bash
NODE_ENV=production SITE_URL=https://razorbackmaps.co.nz OVERVIEW_URL=https://tiles.razorbackmaps.co.nz node build.mjs
CLOUDFLARE_ACCOUNT_ID=... CLOUDFLARE_API_TOKEN=... node tools/deploy-prod.mjs
node tools/verify-site.mjs https://razorbackmaps.co.nz/ --www
```

Before the move to static assets the site was served through the Worker from the R2
bucket `razorback-site` (`tools/deploy-test.mjs` with `SITE_BUCKET=razorback-site
SITE_WORKER=razorback-maps SIGNUP_BUCKET=razorback-signups`); the bucket is kept, so
that older Worker version still works if it is put back.

Still to do:

1. **Email.** Cloudflare → Email → Email Routing: forward `support@razorbackmaps.co.nz`
   to a real inbox (the site lists that address).
2. **LINZ key.** Ask LINZ for a production Basemaps key for the website (not the
   app's), restricted to the domain if they offer it.
3. **Esri.** The Satellite base, LINZ's few gaps and 22 West Coast overview tiles use
   Esri World Imagery: have the Esri licence in place, or build with
   `ESRI_IMAGERY=0` (no Satellite base or gap filling; the overview tiles stay).
4. **Data permissions.** Confirm with the Te Araroa Trust that their section data,
   notes and alerts may be shown (credited, CC BY 4.0).
5. **Search.** Submit `https://razorbackmaps.co.nz/sitemap.xml` in Google Search Console.

Sign-ups ("Get notified", `worker/notify.js`): one JSON object per address in the
sign-ups bucket, `signups/<sha256 of the address>.json` with the address, the phone
chosen and the date. Download them from the R2 bucket in the Cloudflare dashboard.

### Pictures

The app page's pictures are rendered from the map itself (`?promo`: no controls,
full screen density, imagery tiles to match), three times their size on screen and
saved at twice it:

```bash
SITE=https://bushline-maps.<subdomain>.workers.dev NODE_PATH=$(npm root -g) node tools/promo-shots.mjs promo
python3 -I tools/promo-images.py promo src/img/promo
```
