"""Regenerate the committed desktop app icons on macOS."""

import json
from pathlib import Path
import struct
import subprocess
from tempfile import TemporaryDirectory


BRANDING = Path(__file__).resolve().parent
ROOT = BRANDING.parent
CATALOG = ROOT / "macos/MarkiNotes/Assets.xcassets"
APP_ICON = CATALOG / "AppIcon.appiconset"
WINDOWS_ICON = ROOT / "windows/MarkiNotes/Assets/MarkiNotes.ico"
INFO = {"author": "xcode", "version": 1}


def render_png(pixels, destination):
    artwork = BRANDING / "logo.svg"
    subprocess.run(
        ["sips", "-s", "format", "png", "-z", str(pixels), str(pixels),
         str(artwork), "--out", str(destination)],
        check=True,
        stdout=subprocess.DEVNULL,
    )


def write_catalog():
    APP_ICON.mkdir(parents=True, exist_ok=True)
    images = []
    for size in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            pixels = size * scale
            filename = f"icon-{pixels}.png"
            images.append({
                "filename": filename,
                "idiom": "mac",
                "scale": f"{scale}x",
                "size": f"{size}x{size}",
            })
    for pixels in (16, 32, 64, 128, 256, 512, 1024):
        render_png(pixels, APP_ICON / f"icon-{pixels}.png")
    (CATALOG / "Contents.json").write_text(json.dumps({"info": INFO}, indent=2) + "\n")
    (APP_ICON / "Contents.json").write_text(
        json.dumps({"images": images, "info": INFO}, indent=2) + "\n"
    )


def write_windows_icon():
    sizes = (16, 20, 24, 32, 40, 48, 64, 256)
    header = struct.pack("<HHH", 0, 1, len(sizes))
    offset = len(header) + 16 * len(sizes)
    entries = []
    images = []
    with TemporaryDirectory() as directory:
        for size in sizes:
            png = Path(directory) / f"icon-{size}.png"
            render_png(size, png)
            image = png.read_bytes()
            # ICO dimensions are single bytes; zero represents 256 pixels.
            dimension = size % 256
            entries.append(struct.pack("<BBBBHHII", dimension, dimension, 0, 0,
                                       1, 32, len(image), offset))
            images.append(image)
            offset += len(image)
    WINDOWS_ICON.parent.mkdir(parents=True, exist_ok=True)
    WINDOWS_ICON.write_bytes(header + b"".join(entries) + b"".join(images))


if __name__ == "__main__":
    write_catalog()
    write_windows_icon()
