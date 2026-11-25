# Local patches to MapLibre GL JS 6.16.0

The folder name carries a patch number: vendor files are served immutable for a
year, so any change here needs a new folder name (and `build.mjs` and
`src/js/map/main.js` updated to match).

## p1: image request priority

`maplibre-gl.mjs`, the image request queue (`getImage`): when
`config.IMAGE_REQUEST_PRIORITY(requestParameters)` returns true, the request is
queued after the other priority requests but ahead of every ordinary one, in
place of at the end. The map uses it so 3D terrain tiles load before the imagery
draped over them. Without the option set, behaviour is unchanged.
