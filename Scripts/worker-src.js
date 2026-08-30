import * as tf from "@tensorflow/tfjs";
import {
  BasicPitch,
  addPitchBendsToNoteEvents,
  noteFramesToTime,
  outputToNotesPoly,
} from "@spotify/basic-pitch";

let pitchModel = null;
let lastCapture = null;

async function ensureBackend() {
  // CPU is reliable inside a hidden WKWebView; WebGL often never initializes there.
  await tf.setBackend("cpu");
  await tf.ready();
  if (tf.getBackend() !== "cpu") {
    throw new Error("TensorFlow.js CPU backend failed to start.");
  }
}

async function loadModel() {
  if (pitchModel) return pitchModel;
  await ensureBackend();
  const bp = new BasicPitch("model/model.json");
  await bp.model;
  pitchModel = bp;
  return bp;
}

function mixToMono(buffer) {
  const n = buffer.length;
  const ch = buffer.numberOfChannels;
  if (ch === 1) return buffer.getChannelData(0).slice();
  const out = new Float32Array(n);
  for (let c = 0; c < ch; c++) {
    const data = buffer.getChannelData(c);
    for (let i = 0; i < n; i++) out[i] += data[i] / ch;
  }
  return out;
}

async function resampleTo22050(samples, sampleRate) {
  if (Math.abs(sampleRate - 22050) < 0.5) return samples;
  const duration = samples.length / sampleRate;
  const frames = Math.max(1, Math.ceil(22050 * duration));
  const offline = new OfflineAudioContext(1, frames, 22050);
  const buf = offline.createBuffer(1, samples.length, sampleRate);
  buf.copyToChannel(samples, 0);
  const src = offline.createBufferSource();
  src.buffer = buf;
  src.connect(offline.destination);
  src.start(0);
  const rendered = await offline.startRendering();
  return rendered.getChannelData(0).slice();
}

function post(name, payload) {
  try {
    const handlers = window.webkit && window.webkit.messageHandlers;
    if (handlers && handlers[name]) handlers[name].postMessage(payload);
  } catch (_) {
    // ignore
  }
}

function decodeNotes(options, frames, onsets, contours, duration) {
  const opts = options || {};
  const onsetThresh = opts.onsetThresh ?? 0.5;
  const frameThresh = opts.frameThresh ?? 0.3;
  const minNoteLen = opts.minNoteLen ?? 5;
  const minFreq = opts.minFreq ?? null;
  const maxFreq = opts.maxFreq ?? null;
  const inferOnsets = opts.inferOnsets ?? true;
  const melodiaTrick = opts.melodiaTrick ?? true;
  const includePitchBends = opts.includePitchBends ?? false;

  let notes = outputToNotesPoly(
    frames,
    onsets,
    onsetThresh,
    frameThresh,
    minNoteLen,
    inferOnsets,
    maxFreq,
    minFreq,
    melodiaTrick,
  );
  if (includePitchBends) {
    notes = addPitchBendsToNoteEvents(contours, notes);
  }
  const timed = noteFramesToTime(notes);
  return {
    backend: tf.getBackend(),
    duration,
    notes: timed.map((n) => ({
      start: n.startTimeSeconds,
      duration: n.durationSeconds,
      pitch: n.pitchMidi,
      amplitude: n.amplitude,
    })),
  };
}

function parseWavMono(ab) {
  const view = new DataView(ab);
  if (view.byteLength < 44) throw new Error("Audio file is too small.");
  const tag = (offset, n) =>
    String.fromCharCode(...new Uint8Array(ab, offset, n));
  if (tag(0, 4) !== "RIFF" || tag(8, 4) !== "WAVE") {
    throw new Error("Expected a WAV file from the app.");
  }
  let offset = 12;
  let channels = 1;
  let sampleRate = 22050;
  let bits = 16;
  let dataOffset = -1;
  let dataBytes = 0;
  while (offset + 8 <= view.byteLength) {
    const id = tag(offset, 4);
    const size = view.getUint32(offset + 4, true);
    if (id === "fmt ") {
      channels = view.getUint16(offset + 10, true);
      sampleRate = view.getUint32(offset + 12, true);
      bits = view.getUint16(offset + 22, true);
    } else if (id === "data") {
      dataOffset = offset + 8;
      dataBytes = size;
      break;
    }
    offset += 8 + size + (size % 2);
  }
  if (dataOffset < 0) throw new Error("WAV data chunk missing.");
  const count = Math.floor(dataBytes / Math.max(1, channels) / (bits / 8));
  const samples = new Float32Array(count);
  if (bits === 16) {
    const src = new Int16Array(ab, dataOffset, count * channels);
    for (let i = 0; i < count; i++) {
      let sum = 0;
      for (let c = 0; c < channels; c++) sum += src[i * channels + c] / 32768;
      samples[i] = sum / channels;
    }
  } else if (bits === 32) {
    const src = new Float32Array(ab, dataOffset, count * channels);
    for (let i = 0; i < count; i++) {
      let sum = 0;
      for (let c = 0; c < channels; c++) sum += src[i * channels + c];
      samples[i] = sum / channels;
    }
  } else {
    throw new Error("Unsupported WAV bit depth: " + bits);
  }
  return { samples, sampleRate };
}

async function transcribe(options) {
  post("log", { message: "transcribe start" });
  const bp = await loadModel();
  const res = await fetch("input.wav");
  if (!res.ok) throw new Error("Could not load audio for transcription.");
  const ab = await res.arrayBuffer();
  post("log", { message: "fetched wav " + ab.byteLength });
  const parsed = parseWavMono(ab);
  post("log", { message: "parsed wav sr=" + parsed.sampleRate + " n=" + parsed.samples.length });
  const resampled = await resampleTo22050(parsed.samples, parsed.sampleRate);
  post("log", { message: "resampled n=" + resampled.length });

  const frames = [];
  const onsets = [];
  const contours = [];

  await bp.evaluateModel(
    resampled,
    (f, o, c) => {
      frames.push(...f);
      onsets.push(...o);
      contours.push(...c);
    },
    (pct) => post("progress", { percent: pct }),
  );

  lastCapture = {
    frames,
    onsets,
    contours,
    duration: resampled.length / 22050,
  };
  post("log", { message: "model frames " + frames.length });
  return decodeNotes(options, frames, onsets, contours, lastCapture.duration);
}

function redecode(options) {
  if (!lastCapture) throw new Error("Nothing to re-decode yet.");
  return decodeNotes(
    options,
    lastCapture.frames,
    lastCapture.onsets,
    lastCapture.contours,
    lastCapture.duration,
  );
}

async function run(kind, options) {
  try {
    const result = kind === "redecode" ? redecode(options) : await transcribe(options);
    post("log", { message: "done notes=" + (result.notes ? result.notes.length : 0) });
    post("result", result);
  } catch (err) {
    post("fail", { error: String(err && err.message ? err.message : err) });
  }
}

window.__melograph = {
  ready: async () => {
    await loadModel();
    return { backend: tf.getBackend() };
  },
  run,
};
