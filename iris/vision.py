"""Generate a synthetic PNG in RAM to check multimodal wiring. No desktop capture."""
import base64
import struct
import zlib
from .model import request


def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind+data))


def fixture(left):
    red, blue = bytes([230, 30, 30]), bytes([30, 30, 230])
    a, b = (red, blue) if left else (blue, red)
    row = b"\x00" + a * 224 + b * 224
    header = struct.pack(">IIBBBBB", 448, 224, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
            + chunk(b"IDAT", zlib.compress(row*224)) + chunk(b"IEND", b""))


if __name__ == "__main__":
    for left in (True, False):
        url = "data:image/png;base64," + base64.b64encode(fixture(left)).decode()
        content = [{"type": "image_url", "image_url": {"url": url}},
                   {"type": "text", "text": "Which half is red? Return left or right only."}]
        answer = request({"model": "iris", "messages": [{"role": "user", "content": content}],
                          "max_tokens": 16, "temperature": 0}).strip().lower().strip(".")
        if answer != ("left" if left else "right"):
            raise SystemExit("Synthetic visual check failed")
    print("Both synthetic frames identified. GUI grounding remains untested.")
