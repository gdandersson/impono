"""Pack the existing Mac PNGs verbatim into a multi-resolution Windows ICO."""
from pathlib import Path
import struct

root = Path(__file__).resolve().parents[1]
art = root / "Resources/Assets.xcassets/AppIcon.appiconset"
sizes = [16, 32, 64, 128, 256]
header = bytearray(struct.pack("<HHH", 0, 1, len(sizes)))
images = bytearray()
for size in sizes:
    png = (art / f"icon-{size}.png").read_bytes()
    assert struct.unpack_from(">II", png, 16) == (size, size)
    offset = 6 + 16 * len(sizes) + len(images)
    header.extend(struct.pack("<BBBBHHII", size % 256, size % 256, 0, 0, 1, 32, len(png), offset))
    images.extend(png)

(root / "Windows/Client/Impono.ico").write_bytes(header + images)
