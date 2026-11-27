import * as tf from "@tensorflow/tfjs";
import { setThreadsCount, setWasmPaths } from "@tensorflow/tfjs-backend-wasm";
import { BasicPitch } from "@spotify/basic-pitch";
import { AUDIO_N_SAMPLES } from "./pitch-frames.mjs";
import { inferPacked } from "./infer-batch.mjs";

let model = null;

function reply(id, payload, transfer) {
  self.postMessage(Object.assign({ id }, payload), transfer || []);
}

function heapBytes() {
  const backend = tf.getBackend() === "wasm" ? tf.backend() : null;
  const heap = backend && backend.wasm && backend.wasm.HEAPU8;
  return heap ? heap.length : 0;
}

async function useBackend(wasmPrefix) {
  // The threaded WASM build keeps a shared memory that can grow to 2 GB.
  // Eight of those in one WKWebView are enough for WebKit to kill the page.
  // Ask first, then force the single-threaded SIMD build. The page runs one
  // worker per core, so this worker does not need its own thread pool.
  const threadsDetected = await tf.env().getAsync("WASM_HAS_MULTITHREAD_SUPPORT");
  tf.env().set("WASM_HAS_MULTITHREAD_SUPPORT", false);
  setThreadsCount(1);
  setWasmPaths(wasmPrefix);
  try {
    await tf.setBackend("wasm");
    await tf.ready();
  } catch (err) {
    await tf.setBackend("cpu");
    await tf.ready();
  }
  if (tf.getBackend() !== "wasm") {
    await tf.setBackend("cpu");
    await tf.ready();
  }
  return {
    backend: tf.getBackend(),
    threadsDetected: !!threadsDetected,
    heap: heapBytes(),
  };
}

async function init(message) {
  const info = await useBackend(message.wasmPrefix);
  const bp = new BasicPitch(message.modelUrl);
  await bp.model;
  const silent = new Float32Array(AUDIO_N_SAMPLES);
  await inferPacked(bp, silent, 1);
  model = bp;
  info.heap = heapBytes();
  return info;
}

self.onmessage = (event) => {
  const message = event.data || {};
  const finish = (payload, transfer) => reply(message.id, payload, transfer);
  const run = async () => {
    if (message.type === "init") {
      const info = await init(message);
      finish({
        type: "ready",
        backend: info.backend,
        threadsDetected: info.threadsDetected,
        heap: info.heap,
      });
      return;
    }
    if (message.type === "infer") {
      if (!model) throw new Error("Inference worker is not ready.");
      const count = message.count | 0;
      if (count < 1 || message.windows.length !== count * AUDIO_N_SAMPLES) {
        throw new Error("Inference worker received a bad audio window.");
      }
      const result = await inferPacked(model, message.windows, count, (n) => {
        reply(message.id, { type: "progress", done: n });
      });
      finish(
        {
          type: "result",
          frames: result.frames,
          onsets: result.onsets,
          rows: result.rows,
          noteBins: result.noteBins,
          heap: heapBytes(),
        },
        [result.frames.buffer, result.onsets.buffer],
      );
    }
  };
  run().catch((err) => {
    finish({ type: "error", message: String(err && err.message ? err.message : err) });
  });
};
