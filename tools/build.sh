#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(uname -sm) == 'Darwin arm64' ]] || { echo 'Run natively on an Apple silicon Mac.'; exit 1; }
case ${1:-planner} in
  planner) repo=llama.cpp; tag=b13144; pin=279ba5e94eafd82b0ef120dcfae8ba09af4ddc12
    targets=(llama-server llama-imatrix llama-quantize);;
  voice) repo=whisper.cpp; tag=v1.9.4; pin=927cfce34f31707e17f2bff35c349632fb9e2c3a
    targets=(whisper-cli);;
  *) exit 2;;
esac
dir=".local/$repo"
mkdir -p .local
if [[ ! -d $dir ]]; then
  git clone --depth 1 --branch "$tag" "https://github.com/ggml-org/$repo.git" "$dir"
fi
actual=$(git -C "$dir" rev-parse HEAD)
[[ "$actual" == "$pin" && -z $(git -C "$dir" status --porcelain) ]] || { echo "Unexpected or modified checkout: $actual"; exit 1; }
echo "$repo $actual"
cmake -S "$dir" -B "$dir/build" -DCMAKE_BUILD_TYPE=Release -DGGML_METAL=ON
cmake --build "$dir/build" --config Release -j 4 --target "${targets[@]}"
