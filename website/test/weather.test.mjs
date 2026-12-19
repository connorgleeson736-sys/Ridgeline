import test from 'node:test';
import assert from 'node:assert/strict';
import { parseCap, alertsOn, days, heights } from '../src/js/map/weather.js';
import { trim } from '../worker/weather.js';
import { links } from '../worker/metservice.js';

// A CAP-NZ alert as MetService publishes them: lat,lon polygon pairs, a colour code.
const cap = (extra = '') => `<?xml version="1.0"?><alert xmlns="urn:oasis:names:tc:emergency:cap:1.2">
<identifier>x</identifier><status>Actual</status><msgType>Alert</msgType>${extra}
<info><language>en-NZ</language><event>Heavy Rain Watch</event><severity>Moderate</severity>
<onset>2026-12-14T06:00:00+13:00</onset><expires>2026-12-15T12:00:00+13:00</expires>
<headline>Heavy Rain Watch for Fiordland</headline><description>Periods of heavy rain &amp; strong winds.</description>
<web>https://www.metservice.com/warnings/home</web><parameter><valueName>ColourCode</valueName><value>Orange</value></parameter>
<area><areaDesc>Fiordland</areaDesc><polygon>-44.5,167.8 -44.5,168.6 -45.2,168.6 -45.2,167.8 -44.5,167.8</polygon></area></info></alert>`;

test('a CAP alert is read: its event, times, colour and area', () => {
  const a = parseCap(cap());
  assert.equal(a.event, 'Heavy Rain Watch');
  assert.equal(a.colour, 'Orange');
  assert.equal(a.description, 'Periods of heavy rain & strong winds.');
  assert.equal(a.onset, Date.parse('2026-12-13T17:00:00Z'));
  assert.deepEqual(a.polygons[0][0], [167.8, -44.5]);
});
test('cancelled and test alerts are left out', () => {
  assert.equal(parseCap(cap().replace('<msgType>Alert', '<msgType>Cancel')), null);
  assert.equal(parseCap(cap().replace('<status>Actual', '<status>Test')), null);
});
test('only alerts whose area a line enters, and not expired ones', () => {
  const a = parseCap(cap());
  const routeburn = [[168.17, -44.76], [168.2, -44.72]], auckland = [[174.76, -36.85], [174.77, -36.84]];
  assert.equal(alertsOn([a], routeburn, Date.parse('2026-12-13T00:00:00Z')).length, 1);
  assert.equal(alertsOn([a], auckland, Date.parse('2026-12-13T00:00:00Z')).length, 0);
  assert.equal(alertsOn([a], routeburn, Date.parse('2026-12-16T00:00:00Z')).length, 0);
});
test('the feed gives the CAP documents its entries link to, MetService\'s only', () => {
  const atom = `<feed><entry><id>https://alerts.metservice.com/cap/alert?id=1</id><link href="https://alerts.metservice.com/cap/alert?id=1&amp;x=2" type="application/cap+xml"/></entry>
    <entry><link href="https://evil.example/cap"/></entry></feed>`;
  assert.deepEqual(links(atom), ['https://alerts.metservice.com/cap/alert?id=1&x=2']);
});
test('the forecast in days, in New Zealand time, rain not counted twice', () => {
  const hourly = (iso, temp, rain, sym) => ({ time: iso, data: { instant: { details: { air_temperature: temp, wind_speed: 10, wind_from_direction: 315 } }, next_1_hours: { summary: { symbol_code: sym }, details: { precipitation_amount: rain } }, next_6_hours: { summary: { symbol_code: sym }, details: { precipitation_amount: rain * 6 } } } });
  const series = [];
  // 13 December, 8 am to 1 pm in New Zealand (UTC+13).
  for (let h = 19; h < 24; h++) series.push(hourly(`2026-12-12T${h}:00:00Z`, 10 - (h - 19), 1, 'rain'));
  const rows = trim({ properties: { timeseries: series } });
  assert.equal(rows[0][5], 1);
  const [d] = days(rows, Date.parse('2026-12-12T18:00:00Z'));
  assert.equal(d.hi, 10); assert.equal(d.lo, 6); assert.equal(d.rain, 5);
  assert.equal(d.wind, 35); assert.equal(d.from, 'NW'); assert.equal(d.look, 'rain');
});
test('heights: the highest point, and low and middle where a walk climbs far', () => {
  const at = (h) => ({ h, p: [168, -44] });
  assert.deepEqual(heights([at(500), at(700)]).map((x) => x.name), ['Highest']);
  assert.deepEqual(heights([at(450), at(1000)]).map((x) => x.name), ['Low', 'High']);
  assert.deepEqual(heights([at(450), at(870), at(1400)]).map((x) => [x.name, x.h]), [['Low', 450], ['Middle', 870], ['High', 1400]]);
});
