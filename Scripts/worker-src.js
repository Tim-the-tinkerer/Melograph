import * as tf from "@tensorflow/tfjs";
import { setThreadsCount, setWasmPaths } from "@tensorflow/tfjs-backend-wasm";
import { BasicPitch, noteFramesToTime } from "@spotify/basic-pitch";
import { frameAudio, outputFrameCount, packRange } from "./pitch-frames.mjs";
import { inferPacked } from "./infer-batch.mjs";
import { outputToNotesPolyFlat } from "./decode-notes.mjs";

let inlineModel = null;
let lastCapture = null;
let pool = null;
let poolPromise = null;
let poolGeneration = 0;
let backendLabel = "wasm";
let tail = Promise.resolve();

const MAX_WORKERS = 4;
// A worker's WASM heap stays at its high-water mark, and WebKit kills the web
// process near 8 GB. Eight workers on a long file crossed that and the progress
// bar never came back. Four workers, replaced after every batch, kept a 6-minute
// clip under 2 GB here. Eight workers were slower and peaked above 4 GB.
// The pause gives the web process a moment to reclaim a discarded heap.
const WINDOWS_PER_SHIFT = 4;
const SHIFT_PAUSE_MS = 100;

function post(name, payload) {
  try {
    const handlers = window.webkit && window.webkit.messageHandlers;
    if (handlers && handlers[name]) handlers[name].postMessage(payload);
  } catch (_) {
    // ignore
  }
}

function desiredWorkers() {
  const cores = navigator.hardwareConcurrency || 2;
  return Math.max(1, Math.min(MAX_WORKERS, cores));
}

function takeFlat(parts, key, keepRows) {
  const bins = parts.length ? parts[0].noteBins : 0;
  let available = 0;
  for (const part of parts) available += part.rows;
  const rows = Math.min(keepRows, available);
  const out = new Float32Array(rows * bins);
  let row = 0;
  for (const part of parts) {
    const take = Math.min(part.rows, rows - row);
    if (take <= 0) break;
    out.set(part[key].subarray(0, take * bins), row * bins);
    row += take;
  }
  return { data: out, rows, bins };
}

function callWorker(worker, message, transfer) {
  const id = message.id;
  const onProgress = message.onProgress;
  const payload = {
    id,
    type: message.type,
    modelUrl: message.modelUrl,
    wasmPrefix: message.wasmPrefix,
    windows: message.windows,
    count: message.count,
  };
  return new Promise((resolve, reject) => {
    const onMessage = (event) => {
      const data = event.data;
      if (!data || data.id !== id) return;
      if (data.type === "progress") {
        if (onProgress) onProgress(data.done || 0);
        return;
      }
      cleanup();
      if (data.type === "error") reject(new Error(data.message || "Inference worker failed."));
      else resolve(data);
    };
    const onError = (event) => {
      cleanup();
      reject(new Error(event.message || "Inference worker failed."));
    };
    const cleanup = () => {
      worker.removeEventListener("message", onMessage);
      worker.removeEventListener("error", onError);
    };
    worker.addEventListener("message", onMessage);
    worker.addEventListener("error", onError);
    worker.postMessage(payload, transfer || []);
  });
}

function spawnWorker(modelUrl, wasmPrefix) {
  const worker = new Worker(new URL("infer-worker.js", location.href));
  const id = "init-" + Math.random().toString(36).slice(2);
  let timer = 0;
  const ready = callWorker(worker, { id, type: "init", modelUrl, wasmPrefix });
  const timeout = new Promise((_, reject) => {
    timer = setTimeout(() => reject(new Error("Inference worker timed out while loading.")), 60000);
  });
  return Promise.race([ready, timeout]).then(
    (data) => {
      clearTimeout(timer);
      return {
      worker,
      backend: data.backend || "cpu",
      threadsDetected: !!data.threadsDetected,
      heap: data.heap || 0,
    };
    },
    (err) => {
      clearTimeout(timer);
      worker.terminate();
      throw err;
    },
  );
}

async function startPool() {
  const wanted = desiredWorkers();
  const modelUrl = new URL("model/model.json", location.href).href;
  const wasmPrefix = new URL("wasm/", location.href).href;
  post("log", { message: "starting " + wanted + " inference workers" });
  const settled = await Promise.allSettled(
    Array.from({ length: wanted }, () => spawnWorker(modelUrl, wasmPrefix)),
  );
  const workers = [];
  let backend = "cpu";
  let threadsDetected = false;
  let heap = 0;
  settled.forEach((result, index) => {
    if (result.status === "fulfilled") {
      workers.push(result.value.worker);
      backend = result.value.backend || backend;
      threadsDetected = !!result.value.threadsDetected;
      heap = Math.max(heap, result.value.heap || 0);
    } else {
      const reason = result.reason;
      post("log", {
        message: "worker " + index + " failed: " + (reason && reason.message ? reason.message : reason),
      });
    }
  });
  post("log", {
    message:
      "workers ready " + workers.length +
      " backend " + backend +
      " threadsDetected=" + threadsDetected +
      " heap=" + heap,
  });
  return { workers, backend, threadsDetected, heap };
}

function retirePool() {
  poolGeneration += 1;
  const retiring = pool;
  pool = null;
  poolPromise = null;
  return retiring;
}

function ensurePool() {
  if (!poolPromise) {
    const generation = poolGeneration;
    poolPromise = startPool().then((started) => {
      if (generation !== poolGeneration) {
        for (const worker of started.workers) worker.terminate();
        return { workers: [], backend: started.backend, threadsDetected: false, heap: 0 };
      }
      pool = started;
      if (started.workers.length > 0) {
        backendLabel = started.backend + " · " + started.workers.length + " cores";
      }
      return started;
    });
  }
  return poolPromise;
}

async function loadInline() {
  if (inlineModel) return inlineModel;
  const wasmPrefix = new URL("wasm/", location.href).href;
  await tf.env().getAsync("WASM_HAS_MULTITHREAD_SUPPORT");
  tf.env().set("WASM_HAS_MULTITHREAD_SUPPORT", false);
  setThreadsCount(1);
  setWasmPaths(wasmPrefix);
  try {
    await tf.setBackend("wasm");
    await tf.ready();
  } catch (err) {
    post("log", { message: "wasm fallback failed " + (err && err.message ? err.message : err) });
    await tf.setBackend("cpu");
    await tf.ready();
  }
  if (tf.getBackend() !== "wasm") {
    await tf.setBackend("cpu");
    await tf.ready();
  }
  const bp = new BasicPitch("model/model.json");
  await bp.model;
  inlineModel = bp;
  post("log", { message: "inline backend " + tf.getBackend() });
  return bp;
}

function decodeNotes(options, frames, onsets, rows, bins, duration) {
  const opts = options || {};
  const notes = outputToNotesPolyFlat(frames, onsets, rows, bins, {
    onsetThresh: opts.onsetThresh ?? 0.5,
    frameThresh: opts.frameThresh ?? 0.3,
    minNoteLen: opts.minNoteLen ?? 5,
    minFreq: opts.minFreq ?? null,
    maxFreq: opts.maxFreq ?? null,
    inferOnsets: opts.inferOnsets ?? true,
    melodiaTrick: opts.melodiaTrick ?? true,
  });
  const timed = noteFramesToTime(notes);
  return {
    backend: backendLabel,
    duration,
    notes: timed.map((n) => ({
      start: n.startTimeSeconds,
      duration: n.durationSeconds,
      pitch: n.pitchMidi,
      amplitude: n.amplitude,
    })),
  };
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

async function capture(samples) {
  const windows = frameAudio(samples);
  const keep = outputFrameCount(samples.length);
  let completed = 0;
  const report = (n) => {
    completed += n;
    post("progress", { percent: windows.length ? completed / windows.length : 1 });
  };
  if (windows.length < 1) throw new Error("Audio is too short to transcribe.");

  const retiring = retirePool();
  const warm = retiring && retiring.workers ? retiring.workers.slice() : [];
  const backendName = retiring && retiring.backend ? retiring.backend : "wasm";
  const shifts = [];
  for (let start = 0; start < windows.length; start += WINDOWS_PER_SHIFT) {
    shifts.push([start, Math.min(windows.length, start + WINDOWS_PER_SHIFT)]);
  }
  const workerCount = Math.max(1, Math.min(desiredWorkers(), shifts.length));
  const modelUrl = new URL("model/model.json", location.href).href;
  const wasmPrefix = new URL("wasm/", location.href).href;
  const parts = new Array(shifts.length);
  let nextShift = 0;
  let failure = null;
  let peakHeap = 0;
  let backendNameUsed = backendName;
  post("log", {
    message: "windows " + windows.length + " shift " + WINDOWS_PER_SHIFT + " workers " + workerCount,
  });

  const runShift = async () => {
    while (failure == null && nextShift < shifts.length) {
      const index = nextShift;
      nextShift += 1;
      const [start, end] = shifts[index];
      let worker = warm.pop();
      if (!worker) {
        const spawned = await spawnWorker(modelUrl, wasmPrefix);
        worker = spawned.worker;
        if (spawned.backend) backendNameUsed = spawned.backend;
      }
      try {
        const packed = packRange(windows, start, end);
        const id = "job-" + Math.random().toString(36).slice(2);
        const result = await callWorker(
          worker,
          { id, type: "infer", windows: packed, count: end - start, onProgress: report },
          [packed.buffer],
        );
        parts[index] = result;
        if ((result.heap || 0) > peakHeap) peakHeap = result.heap;
      } catch (err) {
        failure = err;
        throw err;
      } finally {
        if (worker) worker.terminate();
      }
      await new Promise((resolve) => setTimeout(resolve, SHIFT_PAUSE_MS));
    }
  };

  try {
    await Promise.all(Array.from({ length: workerCount }, () => runShift()));
    if (parts.some((part) => !part)) throw new Error("Inference worker returned no activations.");
    backendLabel = backendNameUsed + " · " + desiredWorkers() + " cores";
    post("log", { message: "peak worker heap " + peakHeap });
  } catch (err) {
    for (const worker of warm) worker.terminate();
    warm.length = 0;
    if (parts.some((part) => part)) throw failure || err;
    post("log", {
      message: "workers failed, using inline model: " + (err && err.message ? err.message : err),
    });
    const bp = await loadInline();
    const packed = packRange(windows, 0, windows.length);
    parts[0] = await inferPacked(bp, packed, windows.length, report);
    // Drop unused slots so takeFlat does not read holes.
    parts.length = 1;
    backendLabel = tf.getBackend();
  } finally {
    for (const worker of warm) worker.terminate();
  }

  const frames = takeFlat(parts, "frames", keep);
  const onsets = takeFlat(parts, "onsets", keep);
  return {
    frames: frames.data,
    onsets: onsets.data,
    rows: frames.rows,
    bins: frames.bins,
    duration: samples.length / 22050,
  };
}

async function transcribe(options) {
  post("log", { message: "transcribe start" });
  const res = await fetch("input.wav");
  if (!res.ok) throw new Error("Could not load audio for transcription.");
  const ab = await res.arrayBuffer();
  post("log", { message: "fetched wav " + ab.byteLength });
  const parsed = parseWavMono(ab);
  post("log", { message: "parsed wav sr=" + parsed.sampleRate + " n=" + parsed.samples.length });
  const resampled = await resampleTo22050(parsed.samples, parsed.sampleRate);
  post("log", { message: "resampled n=" + resampled.length });
  lastCapture = await capture(resampled);
  post("log", { message: "model frames " + lastCapture.rows });
  return decodeNotes(
    options,
    lastCapture.frames,
    lastCapture.onsets,
    lastCapture.rows,
    lastCapture.bins,
    lastCapture.duration,
  );
}

function redecode(options) {
  if (!lastCapture) throw new Error("Nothing to re-decode yet.");
  return decodeNotes(
    options,
    lastCapture.frames,
    lastCapture.onsets,
    lastCapture.rows,
    lastCapture.bins,
    lastCapture.duration,
  );
}

async function execute(kind, options) {
  try {
    const result = kind === "redecode" ? redecode(options) : await transcribe(options);
    post("log", { message: "done notes=" + (result.notes ? result.notes.length : 0) + " backend=" + result.backend });
    post("result", result);
  } catch (err) {
    post("fail", { error: String(err && err.message ? err.message : err) });
  }
}

function run(kind, options) {
  const task = tail.then(() => execute(kind, options));
  tail = task.then(() => {}, () => {});
}

window.__melograph = {
  ready: async () => {
    const started = await ensurePool();
    if (started.workers.length > 0) {
      backendLabel = started.backend + " · " + started.workers.length + " cores";
      return { backend: backendLabel };
    }
    await loadInline();
    backendLabel = tf.getBackend();
    return { backend: backendLabel };
  },
  run,
};
