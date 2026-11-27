// Windowing for Spotify Basic Pitch. The sizes match basic-pitch-ts
// inference.ts and tf.signal.frame(..., padEnd = true, padValue = 0).

export const AUDIO_SAMPLE_RATE = 22050;
export const FFT_HOP = 256;
export const AUDIO_N_SAMPLES = AUDIO_SAMPLE_RATE * 2 - FFT_HOP;
export const OVERLAP_FRAMES = 30;
export const OVERLAP_SAMPLES = OVERLAP_FRAMES * FFT_HOP;
export const HOP_SIZE = AUDIO_N_SAMPLES - OVERLAP_SAMPLES;
export const LEADING_PAD = OVERLAP_SAMPLES / 2;
export const ANNOTATIONS_FPS = Math.floor(AUDIO_SAMPLE_RATE / FFT_HOP);

export function outputFrameCount(sampleCount) {
  return Math.floor(sampleCount * (ANNOTATIONS_FPS / AUDIO_SAMPLE_RATE));
}

function sampleAt(samples, index) {
  if (index < LEADING_PAD) return 0;
  const i = index - LEADING_PAD;
  if (i >= samples.length) return 0;
  return samples[i];
}

// One Float32Array per model window, including the padded final window.
export function frameAudio(samples) {
  const total = LEADING_PAD + samples.length;
  const windows = [];
  let start = 0;
  const push = () => {
    const frame = new Float32Array(AUDIO_N_SAMPLES);
    for (let i = 0; i < AUDIO_N_SAMPLES; i++) frame[i] = sampleAt(samples, start + i);
    windows.push(frame);
  };
  while (start + AUDIO_N_SAMPLES <= total) {
    push();
    start += HOP_SIZE;
  }
  while (start < total) {
    push();
    start += HOP_SIZE;
  }
  return windows;
}

export function packRange(windows, start, end) {
  const count = end - start;
  const packed = new Float32Array(count * AUDIO_N_SAMPLES);
  for (let i = 0; i < count; i++) {
    packed.set(windows[start + i], i * AUDIO_N_SAMPLES);
  }
  return packed;
}

// Contiguous ranges so each core's windows stay in time order.
export function splitRanges(count, workers) {
  const n = Math.max(1, Math.min(workers, count));
  const base = Math.floor(count / n);
  const extra = count % n;
  const ranges = [];
  let cursor = 0;
  for (let i = 0; i < n; i++) {
    const len = base + (i < extra ? 1 : 0);
    ranges.push([cursor, cursor + len]);
    cursor += len;
  }
  return ranges;
}
