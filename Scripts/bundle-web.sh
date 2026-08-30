#!/bin/bash
# Rebuild the in-app Basic Pitch worker from Scripts/worker-src.js
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
WORK="$(mktemp -d /tmp/melograph-web.XXXXXX)"
cleanup() { rm -rf "${WORK}"; }
trap cleanup EXIT

cp Scripts/worker-src.js "${WORK}/worker-src.js"
cd "${WORK}"
npm init -y >/dev/null
npm install --no-fund --no-audit @spotify/basic-pitch@1.0.1 @tensorflow/tfjs@3.21.0 esbuild
npx esbuild worker-src.js --bundle --format=iife --platform=browser \
    --outfile="${ROOT}/Sources/Melograph/Web/worker.js" --minify
mkdir -p "${ROOT}/Sources/Melograph/Web/model"
cp node_modules/@spotify/basic-pitch/model/model.json "${ROOT}/Sources/Melograph/Web/model/"
cp node_modules/@spotify/basic-pitch/model/group1-shard1of1.bin "${ROOT}/Sources/Melograph/Web/model/"
echo "Wrote Sources/Melograph/Web/worker.js and model/"
