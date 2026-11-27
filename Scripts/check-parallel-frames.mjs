// Confirms the multicore windowing matches Basic Pitch's own evaluateModel.
import * as tf from "@tensorflow/tfjs";
import { BasicPitch } from "@spotify/basic-pitch";
import fs from "node:fs";
import http from "node:http";
import path from "node:path";
import { outputToNotesPoly } from "@spotify/basic-pitch";
import { frameAudio, outputFrameCount, packRange, AUDIO_N_SAMPLES } from "./pitch-frames.mjs";
import { inferPacked } from "./infer-batch.mjs";
import { outputToNotesPolyFlat } from "./decode-notes.mjs";

const root = process.env.MELOGRAPH_NODE_MODULES;
if (!root) {
  console.error("MELOGRAPH_NODE_MODULES is not set");
  process.exit(1);
}

function maxDiff(a, b) {
  if (a.length !== b.length) {
    return { max: Infinity, rowsA: a.length, rowsB: b.length };
  }
  let max = 0;
  for (let r = 0; r < a.length; r++) {
    if (a[r].length !== b[r].length) return { max: Infinity, rowsA: a.length, rowsB: b.length };
    for (let c = 0; c < a[r].length; c++) {
      const d = Math.abs(a[r][c] - b[r][c]);
      if (d > max) max = d;
    }
  }
  return { max, rowsA: a.length, rowsB: b.length };
}

function rowsFromFlat(flat, rowCount, cols) {
  const rows = new Array(rowCount);
  for (let r = 0; r < rowCount; r++) {
    const row = new Array(cols);
    const offset = r * cols;
    for (let c = 0; c < cols; c++) row[c] = flat[offset + c];
    rows[r] = row;
  }
  return rows;
}

function tone(seconds) {
  const n = Math.floor(22050 * seconds);
  const out = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    const t = i / 22050;
    out[i] = 0.2 * Math.sin(2 * Math.PI * 440 * t) + 0.05 * Math.sin(2 * Math.PI * 554.37 * t);
  }
  return out;
}

function serveDirectory(dir) {
  return new Promise((resolve) => {
    const server = http.createServer((req, res) => {
      const name = decodeURIComponent(new URL(req.url, "http://127.0.0.1").pathname);
      const file = path.join(dir, name);
      if (!file.startsWith(dir)) {
        res.writeHead(403);
        res.end();
        return;
      }
      fs.readFile(file, (err, data) => {
        if (err) {
          res.writeHead(404);
          res.end();
          return;
        }
        res.writeHead(200);
        res.end(data);
      });
    });
    server.listen(0, "127.0.0.1", () => {
      const address = server.address();
      resolve({
        url: `http://127.0.0.1:${address.port}/model.json`,
        close: () => server.close(),
      });
    });
  });
}

await tf.setBackend("cpu");
await tf.ready();

const hosted = await serveDirectory(path.join(root, "@spotify/basic-pitch/model"));
const bp = new BasicPitch(hosted.url);
const audio = tone(6.5);
const [reshaped, length] = await bp.prepareData(audio);
const windows = frameAudio(audio);
if (windows.length !== reshaped.shape[0]) {
  console.error(`window count ${windows.length} != model frames ${reshaped.shape[0]}`);
  process.exit(1);
}
const first = reshaped.slice([0, 0, 0], [1, AUDIO_N_SAMPLES, 1]);
const firstData = await first.data();
let frameDiff = 0;
for (let i = 0; i < AUDIO_N_SAMPLES; i++) {
  frameDiff = Math.max(frameDiff, Math.abs(firstData[i] - windows[0][i]));
}
first.dispose();
reshaped.dispose();
if (frameDiff > 0) {
  console.error(`framed audio diverged from tf.signal.frame by ${frameDiff}`);
  process.exit(1);
}

const serial = { frames: [], onsets: [], contours: [] };
await bp.evaluateModel(
  audio,
  (frames, onsets, contours) => {
    serial.frames.push(...frames);
    serial.onsets.push(...onsets);
    serial.contours.push(...contours);
  },
  () => {},
);

const packed = packRange(windows, 0, windows.length);
const parallel = await inferPacked(bp, packed, windows.length, undefined, true);
const keep = outputFrameCount(length);
const got = {
  frames: rowsFromFlat(parallel.frames, parallel.rows, parallel.noteBins).slice(0, keep),
  onsets: rowsFromFlat(parallel.onsets, parallel.rows, parallel.noteBins).slice(0, keep),
  contours: rowsFromFlat(parallel.contours, parallel.rows, parallel.contourBins).slice(0, keep),
};

for (const key of ["frames", "onsets", "contours"]) {
  const diff = maxDiff(serial[key], got[key]);
  if (diff.max > 1e-4) {
    console.error(`${key} diverged: max=${diff.max} rows ${diff.rowsA} vs ${diff.rowsB}`);
    process.exit(1);
  }
  console.log(`${key} rows=${diff.rowsA} maxDiff=${diff.max}`);
}

function flatten(rows) {
  const bins = rows[0].length;
  const flat = new Float32Array(rows.length * bins);
  for (let r = 0; r < rows.length; r++) {
    for (let c = 0; c < bins; c++) flat[r * bins + c] = rows[r][c];
  }
  return flat;
}

const presets = [
  ["balanced", 0.5, 0.3, 5],
  ["strict", 0.6, 0.4, 7],
  ["sensitive", 0.32, 0.2, 3],
];
const flatFrames = flatten(got.frames);
const flatOnsets = flatten(got.onsets);
for (const [name, onsetThresh, frameThresh, minNoteLen] of presets) {
  const expected = outputToNotesPoly(
    got.frames.map((row) => row.slice()),
    got.onsets.map((row) => row.slice()),
    onsetThresh,
    frameThresh,
    minNoteLen,
    true,
    4186,
    27.5,
    true,
  );
  const notes = outputToNotesPolyFlat(flatFrames, flatOnsets, got.frames.length, got.frames[0].length, {
    onsetThresh,
    frameThresh,
    minNoteLen,
    inferOnsets: true,
    maxFreq: 4186,
    minFreq: 27.5,
    melodiaTrick: true,
  });
  if (expected.length !== notes.length) {
    console.error(`${name} notes ${notes.length} != library ${expected.length}`);
    process.exit(1);
  }
  for (let i = 0; i < expected.length; i++) {
    const a = expected[i];
    const b = notes[i];
    if (
      a.startFrame !== b.startFrame ||
      a.durationFrames !== b.durationFrames ||
      a.pitchMidi !== b.pitchMidi ||
      a.amplitude !== b.amplitude
    ) {
      console.error(`${name} note ${i} differs`, a, b);
      process.exit(1);
    }
  }
  console.log(`${name} notes=${notes.length}`);
}
console.log(`windows=${windows.length} ok`);
hosted.close();
process.exit(0);
