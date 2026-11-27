import * as tf from "@tensorflow/tfjs";

// Several windows per execute. The graph's batch axis is independent, so this
// matches one-window inference and spends less time entering and leaving the runtime.
export const INFER_BATCH = 4;

const OUTPUTS = ["Identity_1", "Identity_2", "Identity"];

function concatFloats(chunks) {
  let length = 0;
  for (const chunk of chunks) length += chunk.length;
  const out = new Float32Array(length);
  let offset = 0;
  for (const chunk of chunks) {
    out.set(chunk, offset);
    offset += chunk.length;
  }
  return out;
}

function disposeAll(tensors) {
  for (const tensor of tensors) {
    if (tensor && typeof tensor.dispose === "function") tensor.dispose();
  }
}

// packed is count windows of AUDIO_N_SAMPLES, back to back.
// onBatch(n) fires after each execute.
// Contours feed pitch bends, which this app leaves off, so the default path
// does not copy that 264-bin output off the model.
export async function inferPacked(bp, packed, count, onBatch, keepContours = false) {
  if (count < 1) throw new Error("Audio is too short to transcribe.");
  const model = await bp.model;
  const frameChunks = [];
  const onsetChunks = [];
  const contourChunks = [];
  let rowsPerWindow = 0;
  let noteBins = 0;
  let contourBins = 0;

  for (let start = 0; start < count; start += INFER_BATCH) {
    const n = Math.min(INFER_BATCH, count - start);
    const width = packed.length / count;
    const view = packed.subarray(start * width, (start + n) * width);
    const input = tf.tensor(view, [n, width, 1], "float32");
    const created = [input];
    try {
      const raw = model.execute(input, OUTPUTS);
      const list = Array.isArray(raw) ? raw : [raw];
      created.push(...list);
      if (list.length < 3) {
        throw new Error("Basic Pitch returned " + list.length + " outputs.");
      }
      const unwrapped = [bp.unwrapOutput(list[0]), bp.unwrapOutput(list[1])];
      if (keepContours) unwrapped.push(bp.unwrapOutput(list[2]));
      created.push(...unwrapped);
      const frames = await unwrapped[0].data();
      const onsets = await unwrapped[1].data();
      const contours = keepContours ? await unwrapped[2].data() : null;
      const rows = unwrapped[0].shape[0] / n;
      if (!Number.isInteger(rows) || rows < 1) {
        throw new Error("Model window did not divide evenly.");
      }
      if (rowsPerWindow === 0) {
        rowsPerWindow = rows;
        noteBins = unwrapped[0].shape[1];
        if (keepContours) contourBins = unwrapped[2].shape[1];
      }
      frameChunks.push(Float32Array.from(frames));
      onsetChunks.push(Float32Array.from(onsets));
      if (contours) contourChunks.push(Float32Array.from(contours));
    } finally {
      disposeAll(created);
    }
    if (onBatch) onBatch(n);
  }

  const result = {
    frames: concatFloats(frameChunks),
    onsets: concatFloats(onsetChunks),
    rows: rowsPerWindow * count,
    noteBins,
  };
  if (keepContours) {
    result.contours = concatFloats(contourChunks);
    result.contourBins = contourBins;
  }
  return result;
}
