"""Explicit setup downloads. A changed upstream file must fail closed."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
STORE = ROOT / ".local/models"
FILES = json.loads((ROOT / "models/weights.json").read_text())


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(2**20), b""):
            h.update(block)
    return h.hexdigest()


def load(key, download=False):
    repo, rev, name, expected = FILES[key]
    dst = STORE / name
    if not dst.exists() and download:
        STORE.mkdir(parents=True, exist_ok=True)
        url = f"https://huggingface.co/{repo}/resolve/{rev}/{name}"
        with tempfile.TemporaryDirectory(dir=STORE) as temp:
            tmp = Path(temp) / name
            subprocess.run(["curl", "--fail", "--location", "--proto", "=https",
                            "--retry", "3", "--output", str(tmp), url], check=True)
            if digest(tmp) != expected:
                raise SystemExit(f"{name}: SHA-256 mismatch, discarded. Review upstream.")
            dst.hardlink_to(tmp)
    elif not dst.is_file() or dst.is_symlink() or digest(dst) != expected:
        raise SystemExit(f"{name}: absent or checksum mismatch. Check models/weights.json.")
    print(dst)
    return dst


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("mode", choices=["get", "check"])
    p.add_argument("keys", choices=list(FILES), nargs="+")
    args = p.parse_args()
    for key in args.keys:
        load(key, args.mode == "get")
