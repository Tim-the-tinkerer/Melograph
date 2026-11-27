#!/bin/bash
# Rebuild the in-app Basic Pitch worker from Scripts/worker-src.js
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
WORK="$(mktemp -d /tmp/melograph-web.XXXXXX)"
cleanup() { rm -rf "${WORK}"; }
trap cleanup EXIT

cd "${WORK}"
npm init -y >/dev/null
npm install --no-fund --no-audit \
  @spotify/basic-pitch@1.0.1 \
  @tensorflow/tfjs@3.21.0 \
  @tensorflow/tfjs-backend-wasm@3.21.0 \
  esbuild

echo "Checking note decode matches Basic Pitch…"
cp "${ROOT}/Scripts/pitch-frames.mjs" "${ROOT}/Scripts/infer-batch.mjs" \
   "${ROOT}/Scripts/decode-notes.mjs" "${ROOT}/Scripts/check-decode-notes.mjs" \
   "${ROOT}/Scripts/check-parallel-frames.mjs" "${ROOT}/Scripts/worker-src.js" \
   "${ROOT}/Scripts/infer-worker-src.js" "${WORK}/"
node "${WORK}/check-decode-notes.mjs"
echo "Checking parallel windows match Basic Pitch…"
MELOGRAPH_NODE_MODULES="${WORK}/node_modules" node "${WORK}/check-parallel-frames.mjs"

# Bundle from the temp tree so esbuild resolves the packages installed there.
npx esbuild worker-src.js --bundle --format=iife --platform=browser \
    --outfile="${ROOT}/Sources/Melograph/Web/worker.js" --minify
npx esbuild infer-worker-src.js --bundle --format=iife --platform=browser \
    --outfile="${ROOT}/Sources/Melograph/Web/infer-worker.js" --minify

mkdir -p "${ROOT}/Sources/Melograph/Web/model" "${ROOT}/Sources/Melograph/Web/wasm"
cp node_modules/@spotify/basic-pitch/model/model.json "${ROOT}/Sources/Melograph/Web/model/"
cp node_modules/@spotify/basic-pitch/model/group1-shard1of1.bin "${ROOT}/Sources/Melograph/Web/model/"
cp node_modules/@tensorflow/tfjs-backend-wasm/dist/tfjs-backend-wasm.wasm \
   node_modules/@tensorflow/tfjs-backend-wasm/dist/tfjs-backend-wasm-simd.wasm \
   node_modules/@tensorflow/tfjs-backend-wasm/dist/tfjs-backend-wasm-threaded-simd.wasm \
   "${ROOT}/Sources/Melograph/Web/wasm/"
echo "Wrote worker.js, infer-worker.js, model/, and wasm/"
