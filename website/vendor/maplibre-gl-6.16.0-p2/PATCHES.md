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

## p2: terrain tiles for ground coarser than its source

`maplibre-gl.mjs`, `_addTerrainIdealTiles`: besides each wanted terrain tile's parent
(z-1), its grandparent (z-2) is kept too. The ground mesh picks its tiles with the
default level-of-detail rule, while `setSourceTileLodParams` gives the terrain source
its own. Where the source came out one level finer than the mesh expected, the tile the
mesh needed was never asked for and it fell back to z5: distant ground lay flat, with a
wall of stretched pixels at its edge, until the map moved far enough. Costs at most one
small extra request per sixteen tiles.
