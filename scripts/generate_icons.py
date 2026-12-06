#!/usr/bin/env python3
"""Regenerate OS icons with alpha preserved (macOS sips, Swift/AppKit)."""
from pathlib import Path
import struct
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
icons = root / 'assets/icons'
# Require an alpha-capable master; sips preserves alpha in resized PNGs and BMP.
metadata = subprocess.check_output(['sips', '-g', 'hasAlpha', str(icons / 'AppIcon.png')], text=True)
if 'hasAlpha: yes' not in metadata:
    raise SystemExit('AppIcon.png must preserve transparent exterior corners')
with tempfile.TemporaryDirectory() as temp:
    normalized = Path(temp) / 'normalized.png'
    subprocess.run(['swift', '-module-cache-path', str(root / '.goose/swift-module-cache'),
                    str(root / 'scripts/normalize_icon_alpha.swift'),
                    str(icons / 'AppIcon.png'), str(normalized)], check=True)
    # macOS icons follow the template: the body fills 824/1024 of the canvas.
    # Windows/Linux keep the full-bleed master.
    mac_master = icons / 'AppIcon-macOS.png'
    subprocess.run(['swift', '-module-cache-path', str(root / '.goose/swift-module-cache'),
                    str(root / 'scripts/pad_icon.swift'), str(normalized), str(mac_master)], check=True)
    def resized(source, sizes):
        result = {}
        for size in sizes:
            path = Path(temp) / f'{source.stem}-{size}.png'
            subprocess.run(['sips', '-z', str(size), str(size), str(source), '--out', str(path)], check=True, stdout=subprocess.DEVNULL)
            result[size] = path.read_bytes()
        return result
    images = resized(normalized, (16, 32, 48, 64, 128, 256, 512, 1024))
    mac_images = resized(mac_master, (16, 32, 64, 128, 256, 512, 1024))
    (icons / 'gooswan.png').write_bytes(images[256])
    subprocess.run(['sips', '-s', 'format', 'bmp', str(icons / 'gooswan.png'), '--out', str(icons / 'gooswan.bmp')], check=True, stdout=subprocess.DEVNULL)
    # SDL applies this image as the Dock icon, where the 824px body renders
    # noticeably smaller than other apps, so it uses a larger body.
    dock_master = Path(temp) / 'dock.png'
    subprocess.run(['swift', '-module-cache-path', str(root / '.goose/swift-module-cache'),
                    str(root / 'scripts/pad_icon.swift'), str(normalized), str(dock_master), '904'], check=True)
    (icons / 'gooswan-macos.png').write_bytes(resized(dock_master, (256,))[256])
    subprocess.run(['sips', '-s', 'format', 'bmp', str(icons / 'gooswan-macos.png'), '--out', str(icons / 'gooswan-macos.bmp')], check=True, stdout=subprocess.DEVNULL)
    (icons / 'gooswan-macos.png').unlink()
    # iconutil encodes the legacy small representations correctly and supplies
    # separate Retina slots. Raw PNGs in icp4/icp5 can decode as corrupt pixels.
    iconset = Path(temp) / 'Gooswan.iconset'
    iconset.mkdir()
    for size in (16, 32, 128, 256, 512):
        (iconset / f'icon_{size}x{size}.png').write_bytes(mac_images[size])
        (iconset / f'icon_{size}x{size}@2x.png').write_bytes(mac_images[size * 2])
    subprocess.run(['iconutil', '-c', 'icns', str(iconset), '-o', str(icons / 'Gooswan.icns')], check=True)
    sizes = (16, 32, 48, 64, 128, 256)
    offset = 6 + 16 * len(sizes)
    entries = []
    for size in sizes:
        data = images[size]
        # ICO entries use RGBA PNG data, so advertise 32-bit color.
        entries.append(struct.pack('<BBBBHHII', size % 256, size % 256, 0, 0, 1, 32, len(data), offset))
        offset += len(data)
    (icons / 'Gooswan.ico').write_bytes(struct.pack('<HHH', 0, 1, len(sizes)) + b''.join(entries) + b''.join(images[size] for size in sizes))
