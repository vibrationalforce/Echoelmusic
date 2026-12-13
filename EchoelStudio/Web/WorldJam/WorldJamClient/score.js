"use strict";

// Bounded state-based multi-value registers. A dot is [writer, sequence, notes].
// The clock summarises *observed* dots, including the ones a later edit replaced.
// Keep a dot if both sides have it, or if the other side has never seen it.
const JamScore = (() => {
  const size = 128; // Lead / Bass × four bars × sixteen steps
  const writer = /^[0-9a-f]{24}$/;
  const empty = () => ({v: 1, clock: {}, cells: {}});
  const valid = n => Number.isSafeInteger(n) && n > 0 && n <= 0x7fffffff;
  const check = ok => { if (!ok) throw Error("Incompatible or oversized sketch. Your notes are unchanged."); };
  const record = v => v && typeof v === "object" && !Array.isArray(v);
  const same = (a,b) => JSON.stringify(a) === JSON.stringify(b);
  function checked(s) {
    check(record(s) && s.v === 1 && record(s.clock) && record(s.cells) && Object.keys(s).length === 3);
    const out = empty(), seen = new Set();
    const ids = Object.keys(s.clock).sort();
    check(ids.length <= 64);
    for (const id of ids) {
      check(writer.test(id) && valid(s.clock[id]));
      out.clock[id] = s.clock[id];
    }
    for (const [index, dots] of Object.entries(s.cells)) {
      check(/^(0|[1-9][0-9]{0,2})$/.test(index) && +index < size);
      check(Array.isArray(dots) && dots.length && dots.length <= 8);
      const writers = new Set();
      out.cells[index] = dots.map(dot => {
        check(Array.isArray(dot) && dot.length === 3);
        const [id,n,notes] = dot;
        check(typeof id === "string" && writer.test(id) && valid(n) && out.clock[id] >= n);
        check(!writers.has(id) && !seen.has(id+n));
        writers.add(id);
        seen.add(id+n);
        check(Array.isArray(notes) && notes.length <= 4 && notes.every((p,i) =>
          Number.isInteger(p) && p >= 24 && p <= 96 && (!i || p > notes[i-1])));
        return [id,n,notes.slice()];
      }).sort(([a],[b]) => a < b ? -1 : 1);
    }
    // A nonempty causal past must contain each writer's latest event or a
    // successor. Never accept a context with no live values as a clear command.
    check(!ids.length || seen.size);
    check(JSON.stringify(out).length <= 14800);
    return out;
  }

  function edit(state, id, index, notes) {
    check(typeof id === "string" && writer.test(id) && Number.isInteger(index));
    const n = (state.clock[id] || 0) + 1;
    return checked({v:1, clock:{...state.clock,[id]:n}, cells:{...state.cells,[index]:[[id,n,notes]]}});
  }

  function merge(left, right) {
    const a = checked(left), b = checked(right), out = empty(), dots = new Map();
    for (const s of [a,b]) {
      for (const [id,n] of Object.entries(s.clock)) out.clock[id] = Math.max(out.clock[id] || 0,n);
      for (const [i,entries] of Object.entries(s.cells)) for (const dot of entries) {
        const [id,n] = dot, key = id+n;
        if (dots.has(key)) {
          const earlier = dots.get(key);
          check(earlier.i === i && same(earlier.dot,dot));
          earlier.shared = true;
        } else dots.set(key,{i,dot,other:s === a ? b : a});
      }
    }
    for (const {i,dot,other,shared} of dots.values()) {
      if (shared || (other.clock[dot[0]] || 0) < dot[1]) (out.cells[i] ??= []).push(dot);
    }
    // Rest is itself a value. Even two divergent histories cannot erase a cell.
    for (const s of [a,b]) for (const i of Object.keys(s.cells)) check(out.cells[i]);
    return checked(out);
  }

  function choices(state, i) {
    const unique = new Map();
    for (const [, , notes] of state.cells[i] || []) unique.set(notes.join(","), notes);
    return unique.size ? [...unique.values()] : [[]];
  }
  const conflicts = s => Object.keys(s.cells).map(Number).filter(i => choices(s,i).length > 1);
  function lane(state, track) {
    return Array.from({length:64}, (_,i) => choices(state,track*64+i)[0]);
  }
  return {empty, checked, edit, merge, choices, conflicts, lane, same};
})();
