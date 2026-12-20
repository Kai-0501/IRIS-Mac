#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
case ${1:-balanced} in
  balanced) profile=balanced; quant=Q5_K_M;;
  quality) profile=quality; quant=Q6_K;;
  *) exit 2;;
esac
src=$(python3 tools/weights.py check bf16)
bin=.local/llama.cpp/build/bin
out=".local/models/$profile.gguf"
[[ ! -e "$out" && ! -e "$out.sha256" ]] || { echo "Existing build, keep it or move it first"; exit 1; }
work=$(mktemp -d ".local/build-$profile.XXXXXXXX")
python3 -m iris.calibration > "$work/calibration.txt"
"$bin/llama-imatrix" -m "$src" -f "$work/calibration.txt" -c 512 --chunks 80 -ngl 99 -o "$work/imatrix.gguf"
"$bin/llama-quantize" --imatrix "$work/imatrix.gguf" --token-embedding-type q8_0 \
  --output-tensor-type q8_0 "$src" "$work/result.gguf" "$quant" 4
mv "$work/result.gguf" "$out"
shasum -a 256 "$out" > "$out.sha256"
{
  git -C .local/llama.cpp rev-parse HEAD
  shasum -a 256 "$src" "$work/calibration.txt" "$work/imatrix.gguf" tools/quantize.sh
  cat "$out.sha256"
  wc -c "$out"
  echo "$profile $quant q8_0"
} > "$out.build"
cat "$out.build"
