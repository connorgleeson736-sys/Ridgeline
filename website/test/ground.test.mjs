// The flyover's fixed ground and sunset are added to MapLibre's own shaders by matching
// their text: a new MapLibre that words them differently would silently drop both.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';

const dir = new URL('../vendor/', import.meta.url), name = readdirSync(dir).find((d) => d.startsWith('maplibre-gl'));
const engine = readFileSync(new URL(`${name}/maplibre-gl.mjs`, dir), 'utf8');
test('MapLibre still has the shader lines the flyover adds to', () => {
  for (const line of ['float get_elevation(vec2 pos) {', 'return elevation*u_terrain_exaggeration;', 'u_projection_tile_mercator_coords;', 'v_texture_pos=a_pos3d.xy/8192.0;', 'out float v_fog_depth;', 'v_fog_depth=pos.z', 'u_sky_horizon_blend'])
    assert.ok(engine.includes(line), line);
});
test('MapLibre still sizes terrain tiles where the finer mesh sets them', () => {
  assert.match(engine, /this\.tileSize=e\._source\.tileSize\*2\*\*this\.deltaZoom/);
  assert.match(engine, /this\.rttSize=t\.tileManager\.tileSize\*t\.qualityFactor/);
});
