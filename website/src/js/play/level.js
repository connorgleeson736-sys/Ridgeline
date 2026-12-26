// Kea Heist's one prototype level. Places and points are from the app's places.tsv (LINZ
// Gazetteer and DOC); test/play.test.mjs checks the rules on made-up ground, and the
// numbers here were tuned on LINZ's heights.
export const LEVEL = {
  name: 'Brewster Hut',
  region: 'Mount Aspiring National Park',
  hut: { name: 'Brewster Hut', p: [169.41226, -44.08783] },
  start: { name: 'Makarora Hut', p: [169.44043, -44.12929] },
  prize: 'a tramper’s left boot',
  shiny: { name: 'Lost ice axe', p: [169.43217, -44.09936], where: 'David Glacier' },
  lookouts: [
    { name: 'Mount Armstrong', p: [169.42884, -44.09414] },
    { name: 'Mount Kaye', p: [169.40768, -44.10472] },
    { name: 'Mount Brewster', p: [169.45017, -44.06553] },
  ],
  /** How far around the hut the game reaches, metres. */
  reach: 6200,
  /** The energy in one kea, in flat metres (sight.js: a climb costs extra). */
  energy: 15800,
};
