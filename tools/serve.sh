#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
mkdir -p .local
case ${1:-q4} in
  q4|q8) model=$(python3 tools/weights.py check "${1:-q4}");;
  balanced|quality) model=".local/models/$1.gguf"; shasum -a 256 -c "$model.sha256";;
  *) echo "Expected q4, q8, balanced or quality"; exit 2;;
esac
vision=(--no-mmproj)
if [[ ${2:-} == vision ]]; then vision=(--mmproj "$(python3 tools/weights.py check vision)"); fi
# One server per working copy. Refuse to rotate the key of a running instance.
if lsof -nP -iTCP:18374 -sTCP:LISTEN >/dev/null; then echo "Port 18374 in use"; exit 1; fi
python3 - <<'PY'
import secrets, pathlib, tempfile, os
with tempfile.NamedTemporaryFile(dir=".local", delete=False) as f:
    f.write((secrets.token_hex(32)+"\n").encode())
os.replace(f.name, ".local/session.key")
PY
# Avoid inheriting unrelated llama.cpp service, logging and tool options.
exec env -i HOME="$HOME" PATH="$PATH" TMPDIR="${TMPDIR:-/tmp}" .local/llama.cpp/build/bin/llama-server -m "$model" --alias iris \
  --host 127.0.0.1 --port 18374 --api-key-file .local/session.key --offline --no-webui \
  -ngl 99 -c 4096 -np 1 --jinja --reasoning off \
  "${vision[@]}"
