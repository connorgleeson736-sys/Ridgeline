const { launch, openMap } = require('./lib.cjs');
(async () => {
  const b = await launch();
  const { page } = await openMap(b, { vp: [540, 960], view: '13/-43.62/170.12/30/70' });
  const r = await page.evaluate(() => {
    const m = window.bushlineMap, P = Object.getPrototypeOf(m);
    const has = (n) => typeof m[n] === 'function';
    return {
      version: (window.maplibregl && maplibregl.getVersion && maplibregl.getVersion()) || null,
      fromTo: has('calculateCameraOptionsFromTo'), fromRot: has('calculateCameraOptionsFromCameraLngLatAltRotation'),
      clamp: has('setCenterClampedToGround'), clamped: has('getCenterClampedToGround') ? m.getCenterClampedToGround() : null,
      sky: has('setSky'), skyNow: has('getSky') ? m.getSky() : null, terrain: m.getTerrain && m.getTerrain(),
      fov: has('setVerticalFieldOfView'), fovNow: has('getVerticalFieldOfView') ? m.getVerticalFieldOfView() : null,
      elev: m.queryTerrainElevation ? m.queryTerrainElevation([170.1418, -43.5950]) : null,
      cam: m.getCenterElevation ? m.getCenterElevation() : null,
      maxPitch: m.getMaxPitch(), proj: m.getProjection && m.getProjection(),
    };
  });
  console.log(JSON.stringify(r, null, 1));
  await b.close();
})();
