#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
[[ -f ${1:-} ]] || { echo "Supply a 16 kHz mono PCM16 WAV"; exit 2; }
model=$(python3 "$root/tools/weights.py" check voice)
exec "$root/.local/whisper.cpp/build/bin/whisper-cli" -m "$model" -f "$1" -l "${2:-auto}" -nt
