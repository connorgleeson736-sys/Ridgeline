# Razorback Maps ad

Five storylines for a video ad under 35 seconds, as code. Every frame is drawn from its time alone, so any frame can be made again.

| Film | Storyline |
|---|---|
| `films/flight.js` | One flight: one camera move up Mt Aspiring, the app's panel answering at each stop, then out to the whole country |
| `films/line.js` | One line: a single orange line becomes the route, the climb, the phone and every DOC track |
| `films/bars.js` | No bars. No worries.: the signal bars are windows onto the walk, and go dark one by one |
| `films/unfold.js` | The map stands up: a paper Topo50 sheet rises into the real Aoraki |
| `films/kea.js` | Kea steal everything: the kea from the app icon takes the view, the route and the signal |

`engine.js` is the shared 3D ground, camera, light, lines, phones and end card. It is the ad's own renderer, not the app's. `sound.py` makes the soundtracks from scratch.

## Making a film

Map data and app screens are not in the repository. Put them in a data folder (`AD_DATA`) with `geo/`, `shots/` and `fonts/`, and three.js 0.170 in a `node_modules` (`AD_NM`).

1. Ground: `LINZ_API_KEY=… python3 tools/fetch.py <data>/geo '{"n":"aoraki","lon":170.11,"lat":-43.645,"km":26,"far":120,"az":15,"topo":1,"tz":15}'` (also `aspiring` 168.70, -44.42, 20 km, far 110; `gillespie` 169.07, -44.205, 27 km, far 110).
2. Gaps: `python3 tools/gap.py <data>/geo aoraki` puts Esri World Imagery inside the app's own gap outlines (`public/assets/imagery-boundary-v5/`) and matches the seams.
3. Tracks: `python3 tools/tracks.py <data>/geo aoraki`, then `tools/country.py` and `tools/walks.py` inside `<data>/geo`.
4. For `flight` only: `python3 tools/patch.py <data>/geo`, then `python3 tools/gap.py <data>/geo aspiring-hd`. It needs `aspiring_top.jpg` (add `"topo":1,"tz":15` in step 1).
5. Sound: `python3 sound.py <out>`.
6. Film: `node render.mjs film bars bars.mp4 24 1 bars.wav`. Stills: `node render.mjs still bars out.jpg 1,5,9`.

## Rules the films keep

- Every screen inside a phone is a real capture of the app. The panels in `flight` are redrawn from the app's own, with its figures.
- Figures are the app's own: Mt Aspiring 17.29 km, 2,841 m; Gillespie Pass Circuit 2,181 m, pass 1,609 m; Siberia Hut 7 km on from the pass.
- NZ Topo is 2D in the app, so the topo sheet gives way to photography as the land rises.
- The last frame credits LINZ, DOC and Esri, and says a subscription follows the free trial.
