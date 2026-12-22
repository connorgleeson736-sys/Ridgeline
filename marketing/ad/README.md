# Razorback Maps ad

Five storylines for a video ad, as code: four under 35 seconds, and One flight at 78. Every frame is drawn from its time alone, so any frame can be made again.

| Film | Storyline |
|---|---|
| `films/flight.js` | One flight: one camera move from the whole country into the lower Matukituki, low up 17 km of the valley, up the route and through Bevan Col, round Colin Todd Hut and Mt Aspiring as the land becomes NZ Topo50, over the area painted for offline use, back up the valley to two huts compared section by section, and out to the whole country again, with the app's own panels. No soundtrack |
| `films/line.js` | One line: a single orange line becomes the route, the climb, the phone and every DOC track |
| `films/bars.js` | No bars. No worries.: the signal bars are windows onto the walk, and go dark one by one |
| `films/unfold.js` | The map stands up: a paper Topo50 sheet rises into the real Aoraki |
| `films/kea.js` | Kea steal everything: the kea from the app icon takes the view, the route and the signal |

`engine.js` is the shared 3D ground, camera, light, lines, phones and end card. It is the ad's own renderer, not the app's. `ui.js` rebuilds the app's bottom sheets from its Android source, in the app's units. `strokes.js` is how a finger paints: six ways to brush along a route (`?film=flight&brush=loose`, the film's own, or `weave`, `scrub`, `loops`, `upback`, `short`), at a hand's uneven speed. `sound.py` makes the other films' soundtracks from scratch.

## Making a film

Map data and app screens are not in the repository. Put them in a data folder (`AD_DATA`) with `geo/`, `shots/` and `fonts/`, and three.js 0.170 in a `node_modules` (`AD_NM`).

1. Ground: `LINZ_API_KEY=… python3 tools/fetch.py <data>/geo '{"n":"aoraki","lon":170.11,"lat":-43.645,"km":26,"far":120,"az":15,"topo":1,"tz":15}'` (also `gillespie` 169.07, -44.205, 27 km, far 110).
2. Gaps: `python3 tools/gap.py <data>/geo aoraki` puts Esri World Imagery inside the app's own gap outlines (`public/assets/imagery-boundary-v5/`) and matches the seams.
3. Tracks: `python3 tools/tracks.py <data>/geo aoraki`, then `tools/country.py` and `tools/walks.py` inside `<data>/geo`.
4. For `flight` only:
   - Ground: step 1 with `{"n":"flight","lon":168.7,"lat":-44.42,"nlon":168.7,"nlat":-44.442454,"km":26,"far":110,"dz":14,"nd":2600,"az":16,"ez":16,"as":8192,"fz":13,"fs":8192,"fdz":12,"fd":2048,"topo":1,"tz":15,"ts":6144,"ftz":12}`, then `gap.py <data>/geo flight`. `nlon` and `nlat` set the near ground off the middle, to take in the valley.
   - Finer photographs, each `python3 tools/patch.py <data>/geo '<json>'` then `gap.py <data>/geo <n>`: `{"n":"flight-hd","of":"flight","lon":168.709,"lat":-44.381,"km":7,"az":17,"ez":17,"as":8192}`, `{"n":"flight-valley","of":"flight","lon":168.7,"lat":-44.464899,"km":13,"az":17,"ez":17,"as":8192}` and `{"n":"flight-lower","of":"flight","lon":168.8194,"lat":-44.4865,"km":9,"az":17,"ez":17,"as":8192}`.
   - The country and South Island photographs, and every DOC hut: `python3 tools/patch.py <data>/geo`.
   - The website's own tracks, peaks and route: `node tools/site.cjs <captures>`, then `python3 tools/site.py <captures> <data>/geo`.
   - The two huts compared: `node tools/compare.cjs <data>/geo` plans both on the live website, opens its Compare, chooses the climb on each, and keeps every reading.
   - Fonts: Roboto (from `native-wgpu/ios/Razorback/Fonts/`) and Open Sans 400 and 700, as `roboto-*.ttf` and `opensans-*.woff2`.
5. Sound: `python3 sound.py <out>`.
6. Film: `node render.mjs film bars bars.mp4 24 1 bars.wav`. Stills: `node render.mjs still bars out.jpg 1,5,9`.

## Imagery in One flight

The photographs and their colours are the website's, not raw LINZ:

- Zooms 5 to 12 are the website's own overview tiles; 13 and 14 are LINZ with its hill shading divided out, as `website/src/js/map/overview.js` does; from 15, LINZ as it is; Esri inside the gap outlines (`tools/fetch.py`, `tools/gap.py`).
- The aerial grade of `website/src/js/map/style.js` (saturation -0.25, contrast 0.26, darkest 0.058) is applied as MapLibre applies it (`GRADE` in `engine.js`), with the website's sky. There is no haze on the land; only the far horizon pales.

## Checks for One flight

- `tools/uicheck.cjs` lays the panels beside real captures of the app.
- `tools/smooth.cjs` measures how evenly the camera turns, travels and slides its aim, and says where each tap lands on the screen (the panel covers everything below 680).
- The ground is drawn in blocks, and those outside the picture are left out, so more ground costs little (`mesh` in `engine.js`).
- `SCALE=1.5` with 60 fps is the full HD file. Three pages at a time need about 15 GB; four run out.

## Rules the films keep

- Every screen inside a phone is a real capture of the app. The panels in `flight` are rebuilt from the app's source, with the figures the website gives for that route: 17.8 km, 3,120 m up. The Compare page's lines, heights and section figures are the website's own readings (French Ridge Hut 8.64 km, Liverpool Hut 7.13 km; the climbs alone 2.99 km and 1.48 km). The painted area covers the whole route, in Detailed as far as the marked track goes and Maximum above it; its area, size, files and shares are worked out from the painted squares by the app's own rules (`PaintedArea.tilesOf`, `TileLoader.estimateTiles`). The drawing tools sit along the bottom, as on the website; both apps lift them to the top while drawing.
- Figures are the app's own: Mt Aspiring 17.29 km, 2,841 m; Gillespie Pass Circuit 2,181 m, pass 1,609 m; Siberia Hut 7 km on from the pass.
- NZ Topo is 2D in the app, so the topo sheet gives way to photography as the land rises, and in `flight` the land lies flat before the map has fully arrived.
- Lines lie on the drawn ground itself (`R.mesh`), not above it.
- Captions are plain statements about the app, never in the first person.
- The last frame credits LINZ, DOC and Esri. In `flight` it names no price.
