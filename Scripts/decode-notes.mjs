// Flat note decode that matches @spotify/basic-pitch outputToNotesPoly.
// The app does not use pitch bends, so contours never enter this path.
// Melodia keeps the earliest row and the last tied column in that row.
// A tie with cell (0, 0) stays on that cell, because the library starts there
// and only replaces it when a later candidate is strictly greater.
// The forward end is `i - 1 - k`: the walk stops before the last frame, then drops one more.

const MIDI_OFFSET = 21;
const MAX_FREQ_IDX = 87;
const BLOCK = 128;

function hzToMidi(hz) {
  return 12 * (Math.log2(hz) - Math.log2(440)) + 69;
}

function clampIndex(index, length) {
  if (!Number.isFinite(index)) return index < 0 ? 0 : length;
  let k = index < 0 ? Math.ceil(index) : Math.floor(index);
  if (k < 0) k = Math.max(length + k, 0);
  else if (k > length) k = length;
  return k;
}

function zeroColumns(data, nFrames, bins, start, end) {
  const from = clampIndex(start, bins);
  const to = clampIndex(end, bins);
  if (to <= from) return;
  for (let r = 0; r < nFrames; r++) {
    const base = r * bins;
    for (let c = from; c < to; c++) data[base + c] = 0;
  }
}

function constrain(data, nFrames, bins, maxFreq, minFreq) {
  if (maxFreq) zeroColumns(data, nFrames, bins, hzToMidi(maxFreq) - MIDI_OFFSET, bins);
  if (minFreq) zeroColumns(data, nFrames, bins, 0, hzToMidi(minFreq) - MIDI_OFFSET);
}

function meanPlusStd(data) {
  let sum = 0;
  let sumSq = 0;
  const count = data.length;
  for (let i = 0; i < count; i++) {
    const v = data[i];
    sum += v;
    sumSq += v * v;
  }
  const mean = sum / count;
  const std = Math.sqrt((1 / (count - 1)) * (sumSq - (sum * sum) / count));
  return mean + std;
}

function inferOnsetMatrix(onsets, frames, nFrames, bins) {
  const nDiff = 2;
  const diff = new Float64Array(nFrames * bins);
  diff.fill(Number.POSITIVE_INFINITY);
  for (let n = 1; n <= nDiff; n++) {
    for (let r = 0; r < nFrames; r++) {
      const base = r * bins;
      const prev = r >= n ? (r - n) * bins : -1;
      for (let c = 0; c < bins; c++) {
        const v = frames[base + c] - (prev < 0 ? 0 : frames[prev + c]);
        if (v < diff[base + c]) diff[base + c] = v;
      }
    }
  }

  let onsetMax = 0;
  for (let i = 0; i < onsets.length; i++) {
    if (onsets[i] > onsetMax) onsetMax = onsets[i];
  }

  let frameDiffMax = 0;
  for (let r = 0; r < nFrames; r++) {
    const base = r * bins;
    if (r < nDiff) {
      for (let c = 0; c < bins; c++) diff[base + c] = 0;
      continue;
    }
    for (let c = 0; c < bins; c++) {
      let v = diff[base + c];
      if (v < 0) v = 0;
      diff[base + c] = v;
      if (v > frameDiffMax) frameDiffMax = v;
    }
  }

  const out = new Float64Array(onsets.length);
  for (let i = 0; i < onsets.length; i++) {
    out[i] = Math.max((onsetMax * diff[i]) / frameDiffMax, onsets[i]);
  }
  return out;
}

function collectPeaks(matrix, nFrames, bins, thresh) {
  const rows = [];
  const cols = [];
  for (let r = 0; r < nFrames; r++) {
    for (let c = 0; c < bins; c++) {
      const v = matrix[r * bins + c];
      if (!(v > thresh)) continue;
      if (r > 0 && !(v > matrix[(r - 1) * bins + c])) continue;
      if (r + 1 < nFrames && !(v > matrix[(r + 1) * bins + c])) continue;
      rows.push(r);
      cols.push(c);
    }
  }
  return { rows, cols };
}

export function outputToNotesPolyFlat(frameSrc, onsetSrc, nFrames, bins, options = {}) {
  if (nFrames < 1 || bins < 1) return [];
  const n = nFrames * bins;
  if (frameSrc.length < n || onsetSrc.length < n) {
    throw new Error("Activation size does not match the frame count.");
  }

  const onsetThresh = options.onsetThresh ?? 0.5;
  const minNoteLen = options.minNoteLen ?? 5;
  const inferOnsets = options.inferOnsets ?? true;
  const maxFreq = options.maxFreq ?? null;
  const minFreq = options.minFreq ?? null;
  const melodiaTrick = options.melodiaTrick ?? true;
  const energyTolerance = options.energyTolerance ?? 11;
  let frameThresh = options.frameThresh === undefined ? 0.3 : options.frameThresh;
  if (frameThresh === null) frameThresh = meanPlusStd(frameSrc);

  const frames = new Float64Array(n);
  const onsets = new Float64Array(n);
  for (let i = 0; i < n; i++) {
    frames[i] = frameSrc[i];
    onsets[i] = onsetSrc[i];
  }
  constrain(frames, nFrames, bins, maxFreq, minFreq);
  constrain(onsets, nFrames, bins, maxFreq, minFreq);

  const peakSource = inferOnsets ? inferOnsetMatrix(onsets, frames, nFrames, bins) : onsets;
  const peaks = collectPeaks(peakSource, nFrames, bins, onsetThresh);
  const energy = frames.slice();
  const notes = [];

  const zeroRaw = (r, c) => {
    energy[r * bins + c] = 0;
  };

  for (let p = peaks.rows.length - 1; p >= 0; p--) {
    const noteStart = peaks.rows[p];
    const freqIdx = peaks.cols[p];
    if (noteStart >= nFrames - 1) continue;

    let i = noteStart + 1;
    let k = 0;
    while (i < nFrames - 1 && k < energyTolerance) {
      if (energy[i * bins + freqIdx] < frameThresh) k += 1;
      else k = 0;
      i += 1;
    }
    i -= k;
    if (i - noteStart <= minNoteLen) continue;

    for (let j = noteStart; j < i; j++) {
      zeroRaw(j, freqIdx);
      if (freqIdx < MAX_FREQ_IDX) zeroRaw(j, freqIdx + 1);
      if (freqIdx > 0) zeroRaw(j, freqIdx - 1);
    }

    let sum = 0;
    for (let j = noteStart; j < i; j++) sum += frames[j * bins + freqIdx];
    notes.push({
      startFrame: noteStart,
      durationFrames: i - noteStart,
      pitchMidi: freqIdx + MIDI_OFFSET,
      amplitude: sum / (i - noteStart),
    });
  }

  if (melodiaTrick) {
    const nBlocks = Math.ceil(nFrames / BLOCK);
    const rowMax = new Float64Array(nFrames);
    const rowArg = new Int32Array(nFrames);
    const rowDirty = new Uint8Array(nFrames);
    const blockMax = new Float64Array(nBlocks);
    const blockRow = new Int32Array(nBlocks);
    const blockDirty = new Uint8Array(nBlocks);
    const dirtyRows = [];
    const dirtyBlocks = [];

    const recomputeRow = (r) => {
      const base = r * bins;
      let max = energy[base];
      let arg = 0;
      for (let c = 1; c < bins; c++) {
        const v = energy[base + c];
        if (!(max > v)) {
          max = v;
          arg = c;
        }
      }
      rowMax[r] = max;
      rowArg[r] = arg;
    };

    const recomputeBlock = (b) => {
      const r0 = b * BLOCK;
      const r1 = Math.min(nFrames, r0 + BLOCK);
      let max = rowMax[r0];
      let row = r0;
      for (let r = r0 + 1; r < r1; r++) {
        if (rowMax[r] > max) {
          max = rowMax[r];
          row = r;
        }
      }
      blockMax[b] = max;
      blockRow[b] = row;
    };

    for (let r = 0; r < nFrames; r++) recomputeRow(r);
    for (let b = 0; b < nBlocks; b++) recomputeBlock(b);

    const zeroAt = (r, c) => {
      const index = r * bins + c;
      const old = energy[index];
      if (old === 0) return;
      energy[index] = 0;
      if ((c === rowArg[r] || old >= rowMax[r]) && !rowDirty[r]) {
        rowDirty[r] = 1;
        dirtyRows.push(r);
      }
    };

    const refreshDirty = () => {
      for (let i = 0; i < dirtyRows.length; i++) {
        const r = dirtyRows[i];
        recomputeRow(r);
        const b = (r / BLOCK) | 0;
        if (!blockDirty[b]) {
          blockDirty[b] = 1;
          dirtyBlocks.push(b);
        }
        rowDirty[r] = 0;
      }
      dirtyRows.length = 0;
      for (let i = 0; i < dirtyBlocks.length; i++) {
        const b = dirtyBlocks[i];
        recomputeBlock(b);
        blockDirty[b] = 0;
      }
      dirtyBlocks.length = 0;
    };

    const findMax = () => {
      let bestVal = energy[0];
      let bestRow = 0;
      let bestCol = 0;
      for (let b = 0; b < nBlocks; b++) {
        if (blockMax[b] > bestVal) {
          bestVal = blockMax[b];
          bestRow = blockRow[b];
          bestCol = rowArg[bestRow];
        }
      }
      return {
        reported: bestVal > 0 ? bestVal : 0,
        row: bestRow,
        col: bestCol,
      };
    };

    while (true) {
      const found = findMax();
      if (!(found.reported > frameThresh)) break;
      const iMid = found.row;
      const freqIdx = found.col;
      zeroAt(iMid, freqIdx);

      let i = iMid + 1;
      let k = 0;
      while (i < nFrames - 1 && k < energyTolerance) {
        if (energy[i * bins + freqIdx] < frameThresh) k += 1;
        else k = 0;
        zeroAt(i, freqIdx);
        if (freqIdx < MAX_FREQ_IDX) zeroAt(i, freqIdx + 1);
        if (freqIdx > 0) zeroAt(i, freqIdx - 1);
        i += 1;
      }
      const iEnd = i - 1 - k;

      i = iMid - 1;
      k = 0;
      while (i > 0 && k < energyTolerance) {
        if (energy[i * bins + freqIdx] < frameThresh) k += 1;
        else k = 0;
        zeroAt(i, freqIdx);
        if (freqIdx < MAX_FREQ_IDX) zeroAt(i, freqIdx + 1);
        if (freqIdx > 0) zeroAt(i, freqIdx - 1);
        i -= 1;
      }
      const iStart = i + 1 + k;
      refreshDirty();

      const length = iEnd - iStart;
      if (length <= minNoteLen) continue;
      let sum = 0;
      for (let j = iStart; j < iEnd; j++) sum += frames[j * bins + freqIdx];
      notes.push({
        startFrame: iStart,
        durationFrames: length,
        pitchMidi: freqIdx + MIDI_OFFSET,
        amplitude: sum / length,
      });
    }
  }

  return notes;
}
