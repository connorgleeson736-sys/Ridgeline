# Razorback Maps ad

Five storylines for a video ad, as code: four under 35 seconds, and One flight at 55. Every frame is drawn from its time alone, so any frame can be made again.

| Film | Storyline |
|---|---|
| `films/flight.js` | One flight: one camera move from the whole country down to Mt Aspiring, up the route and through Bevan Col, round Colin Todd Hut, over two huts compared section by section, and out to the whole country again, with the app's own panels, the offline page, and its own song |
| `films/line.js` | One line: a single orange line becomes the route, the climb, the phone and every DOC track |
| `films/bars.js` | No bars. No worries.: the signal bars are windows onto the walk, and go dark one by one |
| `films/unfold.js` | The map stands up: a paper Topo50 sheet rises into the real Aoraki |
| `films/kea.js` | Kea steal everything: the kea from the app icon takes the view, the route and the signal |

`engine.js` is the shared 3D ground, camera, light, lines, phones and end card. It is the ad's own renderer, not the app's. `ui.js` rebuilds the app's bottom sheets from its Android source, in the app's units. `sound.py` makes the soundtracks from scratch; `song.py` and `voice.py` make the song for One flight.

## Making a film

Map data and app screens are not in the repository. Put them in a data folder (`AD_DATA`) with `geo/`, `shots/` and `fonts/`, and three.js 0.170 in a `node_modules` (`AD_NM`).

1. Ground: `LINZ_API_KEY=… python3 tools/fetch.py <data>/geo '{"n":"aoraki","lon":170.11,"lat":-43.645,"km":26,"far":120,"az":15,"topo":1,"tz":15}'` (also `gillespie` 169.07, -44.205, 27 km, far 110).
2. Gaps: `python3 tools/gap.py <data>/geo aoraki` puts Esri World Imagery inside the app's own gap outlines (`public/assets/imagery-boundary-v5/`) and matches the seams.
3. Tracks: `python3 tools/tracks.py <data>/geo aoraki`, then `tools/country.py` and `tools/walks.py` inside `<data>/geo`.
4. For `flight` only:
   - Ground: step 1 with `{"n":"flight","lon":168.7,"lat":-44.42,"km":20,"far":110,"dz":14,"nd":2048,"az":16,"ez":16,"as":8192,"fz":13,"fs":8192,"fdz":12,"fd":2048,"topo":1,"tz":15,"ftz":12}`, then `gap.py <data>/geo flight`. A finer patch, `flight-hd` (168.709, -44.381, 7 km, zoom 17, 8192 px), is made the same way as `aspiring-hd` in `tools/patch.py`, which also fetches the huts and the pull-back photographs.
   - The website's own tracks, peaks and route: `node tools/site.cjs <captures>`, then `python3 tools/site.py <captures> <data>/geo`.
   - The two huts compared: `node tools/compare.cjs <data>/geo` plans both on the live website, opens its Compare, chooses the climb on each, and keeps every reading.
   - Fonts: Roboto (from `native-wgpu/ios/Razorback/Fonts/`) and Open Sans 400 and 700, as `roboto-*.ttf` and `opensans-*.woff2`.
   - Song: `python song.py <samples> flight.wav`. See below.
5. Sound: `python3 sound.py <out>`.
6. Film: `node render.mjs film bars bars.mp4 24 1 bars.wav`. Stills: `node render.mjs still bars out.jpg 1,5,9`.

## Song

"Where the Signal Don't Go" is written for the ad: 174 bpm, E minor, with the drop as the camera passes through Bevan Col. Its samples folder holds:

- `piano/`: Salamander Grand Piano, one loudness layer (A0 to C8, `*v10.ogg`), Alexander Holm.
- `violins/`, `cellos/`: VSCO 2 Community Edition, `susVib` and `susvib` (CC0).
- `kokoro.onnx`, `af_heart.bin`, `tok.json`: Kokoro-82M (Apache 2.0). It speaks each word; WORLD (`voice.py`) puts the word on its note.

Drums, bass and synths are made in the script. Python needs numpy, scipy, soundfile, pyworld, onnxruntime, pedalboard and pyloudnorm.

## Checks for One flight

- `tools/uicheck.cjs` lays the panels beside real captures of the app.
- `tools/smooth.cjs` measures how evenly the camera moves, and says where each tap lands on the screen (the panel covers everything below 680).
- `QUERY=light=plain` renders it in one even daylight, with the photographs unshaded. `SCALE=1.5` with 60 fps is the full HD file.

## Rules the films keep

- Every screen inside a phone is a real capture of the app. The panels in `flight` are rebuilt from the app's source, with the figures the website gives for that route: 18.0 km, 3,084 m up. The Compare page's lines, heights and section figures are the website's own readings (French Ridge Hut 8.64 km, Liverpool Hut 7.13 km; the climbs alone 2.99 km and 1.48 km). The painted area is 20 km², to match the real download its size comes from. The drawing tools sit along the bottom, as on the website; both apps lift them to the top while drawing.
- Figures are the app's own: Mt Aspiring 17.29 km, 2,841 m; Gillespie Pass Circuit 2,181 m, pass 1,609 m; Siberia Hut 7 km on from the pass.
- NZ Topo is 2D in the app, so the topo sheet gives way to photography as the land rises, and in `flight` the land lies flat before the map has fully arrived.
- Lines lie on the drawn ground itself (`R.mesh`), not above it.
- Captions are plain statements about the app, never in the first person.
- The last frame credits LINZ, DOC and Esri. In `flight` it names no price.
