// Original offline study in D minor. No sensors, samples or system randomness.
(function (root) {
  'use strict';
  const TAU = Math.PI * 2;
  const BAR = 1.6; // 150 BPM, 4/4
  const PERIOD = BAR * 8;
  const pitch = midi => 440 * 2 ** ((midi - 69) / 12);
  const automatic = t => 0.5 - 0.5 * Math.cos(TAU * ((t % (PERIOD / 2)) / (PERIOD / 2)));
  // Studio mirrors the normalized Body Voice offset. Its translation to Hz
  // is illustrative, shared by this lesson's readout and actual audio filter.
  const offset = (x, depth) => 0.18 * depth * x * x;
  const frequency = (x, depth, mode) => mode === 'studio'
    ? 220 * 2 ** (10 * offset(x, depth))
    : 880 * 2 ** (4 * depth * (x - 0.5));

  function controls(depth, manual, mode) {
    if (mode !== 'studio' && mode !== 'wide') throw new RangeError('Unknown mode');
    for (const x of manual === null ? [depth] : [depth, manual]) {
      if (!Number.isFinite(x) || x < 0 || x > 1) throw new RangeError('Control outside [0, 1]');
    }
  }

  function sampleAt(time, depth = 1, manual = null, mode = 'studio') {
    if (!Number.isFinite(time)) throw new RangeError('Time must be finite');
    controls(depth, manual, mode);
    const breath = manual ?? automatic(time);
    return {
      breath,
      cutoff: frequency(breath, depth, mode),
      offset: mode === 'studio' ? offset(breath, depth) : null
    };
  }

  // Polynomial correction around the discontinuities of the saw and pulse.
  function blep(phase, step) {
    if (phase < step) return -((phase / step - 1) ** 2);
    if (phase > 1 - step) return ((phase - 1) / step + 1) ** 2;
    return 0;
  }

  // Keep only one rate in memory. All edits to the mapping reuse the original
  // performances and change only the lead filter.
  let cache;
  function stems(rate) {
    const n = Math.round(PERIOD * rate);
    const bed = new Float32Array(n);
    const lead = new Float32Array(n);
    const duck = new Float32Array(n).fill(1);
    let seed = 0x7d428bc;
    function noise() {
      seed ^= seed << 13;
      seed ^= seed >>> 17;
      seed ^= seed << 5;
      return seed / 2147483648;
    }

    // Write tails through the wrap point with short ramps at both ends.
    function note(track, start, duration, level, attack, wave) {
      const first = Math.round(start * rate);
      const length = Math.round(duration * rate);
      for (let j = 0; j < length; j++) {
        const t = j / rate;
        const i = (first + j) % n;
        const env = Math.min(1, t / attack, (length - j - 1) / (rate * 0.008));
        track[i] += level * env * wave(t, i);
      }
    }

    const roots = [38, 38, 34, 34, 31, 31, 33, 33];
    const chords = [
      [50, 57, 60, 65, 64, 69], [46, 53, 57, 62, 60, 65],
      [43, 50, 53, 58, 57, 62], [45, 52, 55, 61, 58, 64]
    ];
    for (let b = 0; b < 8; b++) {
      const at = step => b * BAR + step * 0.1 + (step % 2 ? 0.012 : 0);
      const chord = chords[b >> 1];
      for (const step of (b % 2 ? [0, 7, 10] : [0, 6, 11])) {
        note(bed, at(step), 0.31, 0.53, 0.0015, (t, i) => {
          duck[i] = Math.min(duck[i], 1 - 0.83 * Math.min(1, t / 0.003) * Math.exp(-13 * t));
          const phase = TAU * (51 * t + 2.8 * (1 - Math.exp(-67 * t)));
          return Math.exp(-11 * t) * Math.sin(phase) + 0.22 * noise() * Math.exp(-590 * t);
        });
      }
      for (const step of [4, 12]) {
        let low = 0;
        note(bed, at(step) + 0.004, 0.19, 0.24, 0.001, t => {
          const x = noise();
          low += 0.34 * (x - low);
          const body = Math.sin(TAU * (182 * t + 0.64 * (1 - Math.exp(-170 * t))));
          return 0.7 * body * Math.exp(-36 * t) + (x - low) * Math.exp(-22 * t);
        });
      }
      for (const step of [1, 2, 3, 5, 6, 8, 9, 10, 13, 14, 15]) {
        let last = 0;
        const open = step === 14 || (step === 6 && b % 2);
        note(bed, at(step), open ? 0.14 : 0.059, step % 2 ? 0.039 : 0.083, 0.0007, t => {
          const x = noise();
          const high = x - last;
          last = x;
          return high * Math.exp(-(open ? 24 : 72) * t);
        });
      }
      for (const step of [0, 5, 8, 12, 14]) {
        const f = pitch(roots[b] + (step === 14 && b % 2 ? 7 : 0));
        const len = step === 0 ? 0.46 : step === 8 ? 0.36 : 0.18;
        note(bed, at(step), len, 0.23, 0.013, t => {
          const p = TAU * f * t;
          return (Math.sin(p) + 0.31 * Math.sin(2 * p) + 0.12 * Math.sin(3 * p)) *
            Math.exp(-2.6 * t) * Math.min(1, (len - t) / 0.037);
        });
      }
      // A soft, slowly opening chord behind each pair of bars.
      if (!(b % 2)) {
        for (const key of chord.slice(1, 5)) {
          const f = pitch(key);
          note(bed, at(0), BAR * 2 + 0.4, 0.025, 0.5, t =>
            Math.sin(Math.PI * t / 3.6) * (Math.sin(TAU * f * t) + 0.5 * Math.sin(TAU * (f + 0.65) * t)));
        }
      }
      const pattern = b % 2 ? [0, 2, 1, 4, 3, 2, 5, 1, 2] : [0, 1, 3, 2, 4, 1, 3, 5, 2];
      const steps = [0, 2, 3, 5, 7, 9, 10, 12, 14];
      steps.forEach((s, j) => {
        const accent = j === 0 || j === 3 || j === 6;
        const delta = pitch(chord[pattern[j]]) / rate;
        let phase = 0;
        note(lead, at(s), accent ? 0.26 : 0.17, accent ? 0.25 : 0.154, 0.003, t => {
          phase = (phase + delta) % 1;
          const saw = 2 * phase - 1 - blep(phase, delta);
          const shifted = (phase + 0.62) % 1;
          const pulse = (phase < 0.38 ? 1.24 : -0.76) + blep(phase, delta) - blep(shifted, delta);
          return (0.78 * saw - 0.22 * pulse) * Math.exp(-(accent ? 12 : 20) * t);
        });
      });
    }
    const dry = lead.slice();
    const delay = Math.round(0.3 * rate);
    for (let i = 0; i < n; i++) {
      lead[i] += 0.26 * dry[(n + i - delay) % n] + 0.09 * dry[(n + i - 2 * delay) % n];
    }
    return {rate, bed, lead, duck};
  }

  function render(duration, sampleRate, depth = 1, manual = null, mode = 'studio', input = null) {
    if (!Number.isInteger(sampleRate) || sampleRate < 8000 || sampleRate > 96000)
      throw new RangeError('Sample rate must be an integer from 8000 to 96000');
    if (!Number.isFinite(duration) || duration < 1 / sampleRate || duration > 60)
      throw new RangeError('Duration must be between one sample and 60 seconds');
    controls(depth, manual, mode);
    const n = Math.round(PERIOD * sampleRate);
    if (input !== null) {
      if (!(input instanceof Float32Array) || input.length !== n)
        throw new TypeError('Expected exactly one 12.8 s mono Float32Array');
      for (let i = 0; i < n; i++) {
        if (!Number.isFinite(input[i])) throw new RangeError('Invalid audio sample');
      }
    } else if (cache?.rate !== sampleRate) {
      cache = stems(sampleRate);
    }
    const lead = input ?? cache.lead;
    const out = new Float32Array(Math.round(duration * sampleRate));
    const fixed = manual !== null || depth === 0;
    const g0 = Math.tan(Math.PI * frequency(manual ?? 0.5, depth, mode) / sampleRate);
    // Resonant, topology-preserving state-variable low-pass. Pre-roll the
    // tail at the same control values so the loop joins in steady state.
    let z1 = 0, z2 = 0;
    const damping = 0.58;
    for (let j = -Math.ceil(sampleRate * 0.1); j < Math.min(n, out.length); j++) {
      const i = j < 0 ? n + j : j;
      const g = fixed ? g0 : Math.tan(Math.PI * frequency(automatic(i / sampleRate), depth, mode) / sampleRate);
      const band = (z1 + g * (lead[i] - z2)) / (1 + g * (g + damping));
      const low = z2 + g * band;
      z1 = 2 * band - z1;
      z2 = 2 * low - z2;
      if (j >= 0) out[j] = input === null
        ? 0.86 * cache.bed[i] + 0.42 * cache.duck[i] * Math.tanh(2.2 * low)
        : 0.88 * Math.tanh(1.1 * low);
    }
    for (let i = n; i < out.length; i++) out[i] = out[i - n];
    return out;
  }

  const api = Object.freeze({render, sampleAt});
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else root.EchoelSound = api;
})(globalThis);
