import { test } from 'node:test';
import assert from 'node:assert/strict';
import { fromTrackpad } from '../src/js/map/trackpad.js';

const w = (o) => ({ deltaMode: 0, deltaX: 0, deltaY: 0, shiftKey: false, ...o });

test('trackpad two-finger scrolls are told from mouse wheels', () => {
  assert.equal(fromTrackpad(w({ deltaX: 1.5, deltaY: 7 })), true, 'sideways movement');
  assert.equal(fromTrackpad(w({ deltaY: 9, wheelDeltaY: -27 })), true, 'Chrome/Safari trackpad');
  assert.equal(fromTrackpad(w({ deltaY: 100, wheelDeltaY: -120 })), false, 'Chrome mouse notch');
  assert.equal(fromTrackpad(w({ deltaY: -200, wheelDeltaY: 240 })), false, 'two notches');
  assert.equal(fromTrackpad(w({ deltaY: 4.000244140625 * 3 })), false, 'Mac mouse wheel step');
  assert.equal(fromTrackpad(w({ deltaMode: 1, deltaY: 3 })), false, 'Firefox mouse (lines)');
  assert.equal(fromTrackpad(w({ deltaY: 6 })), true, 'Firefox trackpad');
  assert.equal(fromTrackpad(w({ deltaY: 0, deltaX: 100, shiftKey: true, wheelDeltaX: -120 })), false, 'Shift + mouse wheel');
});
