// Note-for-note parity with Basic Pitch's outputToNotesPoly, plus a long-file timing check.
import { outputToNotesPoly } from "@spotify/basic-pitch";
import { outputToNotesPolyFlat } from "./decode-notes.mjs";

const BINS = 88;

function mulberry32(seed) {
  let state = seed >>> 0;
  return () => {
    state = (state + 0x6d2b79f5) >>> 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function nested(flat, rows) {
  const out = new Array(rows);
  for (let r = 0; r < rows; r++) {
    const row = new Array(BINS);
    const base = r * BINS;
    for (let c = 0; c < BINS; c++) row[c] = flat[base + c];
    out[r] = row;
  }
  return out;
}

function randomPair(rows, rng, density) {
  const frames = new Float32Array(rows * BINS);
  const onsets = new Float32Array(rows * BINS);
  for (let i = 0; i < frames.length; i++) {
    const gate = rng();
    frames[i] = gate < density ? rng() : rng() * 0.2;
    onsets[i] = gate < density * 0.7 ? rng() : rng() * 0.25;
  }
  return { frames, onsets };
}

function sparsePair(rows, rng) {
  const frames = new Float32Array(rows * BINS);
  const onsets = new Float32Array(rows * BINS);
  for (let r = 0; r < rows; r++) {
    if (rng() > 0.03) continue;
    const c = (rng() * BINS) | 0;
    const amp = 0.45 + rng() * 0.55;
    onsets[r * BINS + c] = amp;
    const tail = 8 + ((rng() * 30) | 0);
    for (let k = 0; k < tail && r + k < rows; k++) {
      frames[(r + k) * BINS + c] = amp * (1 - k / (tail + 2));
    }
  }
  return { frames, onsets };
}

function libraryNotes(frames, onsets, rows, opts) {
  return outputToNotesPoly(
    nested(frames, rows),
    nested(onsets, rows),
    opts.onsetThresh,
    opts.frameThresh,
    opts.minNoteLen,
    opts.inferOnsets,
    opts.maxFreq,
    opts.minFreq,
    opts.melodiaTrick,
    opts.energyTolerance,
  );
}

function sameNote(a, b) {
  return (
    a.startFrame === b.startFrame &&
    a.durationFrames === b.durationFrames &&
    a.pitchMidi === b.pitchMidi &&
    a.amplitude === b.amplitude
  );
}

function check(name, frames, onsets, rows, opts) {
  const snapshot = frames.slice(0);
  const expected = libraryNotes(frames, onsets, rows, opts);
  const got = outputToNotesPolyFlat(frames, onsets, rows, BINS, opts);
  for (let i = 0; i < snapshot.length; i++) {
    if (frames[i] !== snapshot[i]) {
      console.error(`${name}: decoder mutated the cached frames`);
      process.exit(1);
    }
  }
  if (expected.length !== got.length) {
    console.error(`${name}: ${got.length} notes, library has ${expected.length}`);
    process.exit(1);
  }
  for (let i = 0; i < expected.length; i++) {
    if (!sameNote(expected[i], got[i])) {
      console.error(`${name}: note ${i} differs`);
      console.error("library", expected[i]);
      console.error("flat   ", got[i]);
      process.exit(1);
    }
  }
  console.log(`${name} notes=${expected.length}`);
}

const presets = {
  strict: { onsetThresh: 0.6, frameThresh: 0.4, minNoteLen: 7, inferOnsets: true, maxFreq: 4186, minFreq: 27.5, melodiaTrick: true },
  balanced: { onsetThresh: 0.5, frameThresh: 0.3, minNoteLen: 5, inferOnsets: true, maxFreq: 4186, minFreq: 27.5, melodiaTrick: true },
  sensitive: { onsetThresh: 0.32, frameThresh: 0.2, minNoteLen: 3, inferOnsets: true, maxFreq: 4186, minFreq: 27.5, melodiaTrick: true },
};

const dense = randomPair(240, mulberry32(3), 0.35);
for (const [name, opts] of Object.entries(presets)) {
  check(`dense-${name}`, dense.frames, dense.onsets, 240, opts);
}
check("dense-no-melodia", dense.frames, dense.onsets, 240, { ...presets.balanced, melodiaTrick: false });
check("dense-no-infer", dense.frames, dense.onsets, 240, { ...presets.sensitive, inferOnsets: false });
check("dense-band", dense.frames, dense.onsets, 240, { ...presets.balanced, minFreq: 220, maxFreq: 880 });

const ties = new Float32Array(6 * BINS);
const tieOnsets = new Float32Array(6 * BINS);
ties[0] = 0.95;
ties[2] = 0.95;
ties[BINS + 4] = 0.95;
ties[3 * BINS + 1] = 0.8;
for (let r = 0; r < 6; r++) {
  ties[r * BINS + 10] = 0.7;
  tieOnsets[r * BINS + 10] = r === 2 ? 0.9 : 0.2;
}
tieOnsets[0] = 0.9;
tieOnsets[2] = 0.9;
check("ties", ties, tieOnsets, 6, presets.sensitive);

const silence = new Float32Array(32 * BINS);
check("silence", silence, silence, 32, presets.sensitive);

const sparse = sparsePair(1800, mulberry32(9));
const sparseStart = performance.now();
check("sparse-balanced", sparse.frames, sparse.onsets, 1800, presets.balanced);
check("sparse-sensitive", sparse.frames, sparse.onsets, 1800, presets.sensitive);
console.log(`sparse library compare ${(performance.now() - sparseStart).toFixed(0)}ms`);

const longRows = 86 * 60 * 10;
const longPair = sparsePair(longRows, mulberry32(11));
const longStart = performance.now();
const longNotes = outputToNotesPolyFlat(longPair.frames, longPair.onsets, longRows, BINS, presets.sensitive);
const longMs = performance.now() - longStart;
console.log(`sensitive 10min frames=${longRows} notes=${longNotes.length} ms=${longMs.toFixed(1)}`);
if (longMs > 1000) {
  console.error(`10 minute sensitive decode took ${longMs.toFixed(0)}ms`);
  process.exit(1);
}

console.log("decode parity ok");
