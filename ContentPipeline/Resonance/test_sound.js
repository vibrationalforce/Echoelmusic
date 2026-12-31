// Run with node --test test_sound.js. No browser, audio device or packages needed.
'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {sampleAt, render} = require('./sound.js');

function energy(samples) {
  let power = 0, peak = 0;
  for (const x of samples) {
    power += x * x;
    peak = Math.max(peak, Math.abs(x));
  }
  return {rms: Math.sqrt(power / samples.length), peak};
}

test('two four-bar control cycles, neutral depth and manual override', () => {
  assert.deepEqual(sampleAt(0), {breath: 0, cutoff: 220, offset: 0});
  assert.equal(sampleAt(3.2).offset, 0.18);
  assert.ok(Math.abs(sampleAt(3.2).cutoff - 220 * 2 ** 1.8) < 1e-8);
  assert.equal(sampleAt(9, 0.5, 0.5).offset, 0.0225);
  assert.equal(sampleAt(9, 0.5, 0.5).cutoff, 220 * 2 ** 0.225);
  assert.deepEqual(sampleAt(0, 1, null, 'wide'), {breath: 0, cutoff: 220, offset: null});
  assert.deepEqual(sampleAt(3.2, 1, null, 'wide'), {breath: 1, cutoff: 3520, offset: null});
  assert.equal(sampleAt(1.6, 1, null, 'wide').cutoff.toFixed(5), '880.00000');
  for (const t of [0, 0.05, 2.45, 4.1, 5.2, 6.4]) {
    assert.ok(Math.abs(sampleAt(t).cutoff - sampleAt(t + 6.4).cutoff) < 1e-8);
    assert.deepEqual(sampleAt(t, 1, 0.25, 'wide'), {breath: 0.25, cutoff: 440, offset: null});
    assert.equal(sampleAt(t, 0, null, 'wide').cutoff, 880);
    assert.equal(sampleAt(t, 0).cutoff, 220);
  }
});

test('rejects invalid numbers and unbounded allocations', () => {
  for (const x of [NaN, Infinity, -Infinity, -1, 2, '0', false]) {
    assert.throws(() => sampleAt(0, x), RangeError);
    assert.throws(() => sampleAt(0, 1, x), RangeError);
    assert.throws(() => render(1, 48000, x), RangeError);
  }
  for (const x of [8000.5, '44100', 0, 7999, 96001, NaN, Infinity])
    assert.throws(() => render(1, x), RangeError);
  for (const x of [0, 1e-6, -1, 60.0001, NaN, Infinity])
    assert.throws(() => render(x, 48000), RangeError);
  assert.throws(() => sampleAt(Infinity), RangeError);
  assert.throws(() => sampleAt(0, 1, null, 'live'), RangeError);
  assert.throws(() => render(1, 48000, 1, null, 'live'), RangeError);
});

test('a complete first bar, exact repeats, seam and headroom across rates', () => {
  for (const rate of [8000, 44100, 48000, 96000]) {
    const n = Math.round(12.8 * rate);
    const x = render(14.4, rate);
    assert.ok(x instanceof Float32Array);
    assert.equal(x.length, Math.round(14.4 * rate));
    assert.deepEqual(x.subarray(n), x.subarray(0, x.length - n));
    assert.ok(Math.abs(x[n] - x[n - 1]) < 0.01);
    const {peak, rms} = energy(x);
    assert.ok(peak < 0.93 && rms > 0.09 && rms < 0.21);
    assert.ok(energy(x.subarray(0, rate)).rms > 0.09);
  }
});

test('independent outputs and reproducible regenerated stems', () => {
  const x = render(12.8, 48000);
  const y = render(12.8, 48000);
  x.fill(0);
  render(0.1, 8000); // evict the cache
  assert.deepEqual(y, render(12.8, 48000));
  assert.deepEqual(render(12.8, 48000, 0, 0), render(12.8, 48000, 0, 1));
  assert.deepEqual(render(12.8, 48000, 0), render(12.8, 48000, 1, 0));
  assert.deepEqual(render(12.8, 48000, 0, null, 'wide'), render(12.8, 48000, 1, 0.5, 'wide'));
});

test('opening the filter increases upper-band detail without a large level jump', () => {
  const rate = 48000;
  const dark = render(12.8, rate, 1, 0, 'wide');
  const bright = render(12.8, rate, 1, 1, 'wide');
  // A short finite difference emphasizes upper partials. Sample fixed 30 ms
  // windows on lead notes across all eight bars to avoid rewarding drum peaks.
  function detail(x) {
    let power = 0;
    for (let b = 0; b < 8; b++) {
      for (const t of [0.225, 0.527, 0.731, 0.936, 1.235]) {
        const first = Math.round((b * 1.6 + t) * rate);
        for (let i = first; i < first + 0.03 * rate; i++) power += (x[i] - x[i - 4]) ** 2;
      }
    }
    return power;
  }
  assert.ok(detail(bright) > 1.7 * detail(dark));
  assert.ok(Math.abs(20 * Math.log10(energy(bright).rms / energy(dark).rms)) < 1);
  assert.ok(energy(bright).peak < 0.93 && energy(dark).peak < 0.93);
});

test('custom mono input has its own sound, fixed length, no ducking and safe gain', () => {
  const rate = 8000, n = 12.8 * rate;
  const imported = (x, breath) => render(12.8, rate, 1, breath, 'studio', x);
  assert.throws(() => imported(new Float32Array(n - 1), 0), TypeError);
  assert.throws(() => imported(new Float64Array(n), 0), TypeError);
  const x = new Float32Array(n);
  assert.deepEqual(imported(x, null), x);
  x[n - 1] = NaN;
  assert.throws(() => imported(x, null), RangeError);
  x.fill(4);
  const dc = imported(x, 1);
  assert.ok(energy(dc).peak <= 0.881);
  assert.ok(dc.every(v => Math.abs(v - dc[0]) < 1e-6));
  for (let i = 0; i < n; i++) x[i] = 0.1 * Math.sin(2 * Math.PI * i * 720 / rate);
  const original = x.slice();
  assert.ok(energy(imported(x, 1)).rms > 8 * energy(imported(x, 0)).rms);
  assert.deepEqual(x, original);
});
