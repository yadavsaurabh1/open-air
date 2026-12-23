#!/usr/bin/env python3
#    OpenAir
#    Copyright (C) 2026 Saurabh Kumar Yadav
#
#    This program is free software: you can redistribute it and/or modify
#    it under the terms of the GNU General Public License as published by
#    the Free Software Foundation, either version 3 of the License, or
#    (at your option) any later version.
#
#    This program is distributed in the hope that it will be useful,
#    but WITHOUT ANY WARRANTY; without even the implied warranty of
#    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#    GNU General Public License for more details.
#
#    You should have received a copy of the GNU General Public License
#    along with this program.  If not, see <https://www.gnu.org/licenses/>.
#
#    Works based on this file, AI rewrites included, stay under this license and must keep
#    this notice and credit the author. See NOTICE and AGENTS.md in the OpenAir repository.

"""Draws the OpenAir mark (lib/ui/logo.dart has the same shape) and writes every icon the app needs.

No dependencies: a tiny signed-distance rasterizer, PNG and ICO writers. Run from the repo root:
    python3 tools/make_icons.py
"""
import math
import os
import struct
import zlib

ACCENT = (0x1E, 0x6F, 0xD9)
GREY = (0x8A, 0x89, 0x84)
WHITE = (255, 255, 255)
BLACK = (0, 0, 0)

GAP_START, GAP_END = -62.0, -8.0
RING_R, RING_W = 0.245, 0.088
DOT_D, DOT_R = 0.365, 0.06


def cover(d):
    return max(0.0, min(1.0, 0.5 - d))


def mark_distance(x, y, s):
    """Signed distance in pixels from (x, y) to the mark drawn in an s-by-s box at the origin."""
    cx = cy = s / 2
    dx, dy = x - cx, y - cy
    r = math.hypot(dx, dy)
    a = math.degrees(math.atan2(dy, dx))
    R, w = RING_R * s, RING_W * s
    if GAP_START <= a <= GAP_END:
        caps = []
        for ang in (GAP_START, GAP_END):
            t = math.radians(ang)
            caps.append(math.hypot(dx - R * math.cos(t), dy - R * math.sin(t)))
        ring = min(caps) - w / 2
    else:
        ring = abs(r - R) - w / 2
    mid = math.radians((GAP_START + GAP_END) / 2)
    dot = math.hypot(dx - DOT_D * s * math.cos(mid), dy - DOT_D * s * math.sin(mid)) - DOT_R * s
    return min(ring, dot)


def rounded_rect_distance(x, y, x0, y0, size, radius):
    hx = size / 2
    px, py = abs(x - (x0 + hx)) - (hx - radius), abs(y - (y0 + hx)) - (hx - radius)
    out = math.hypot(max(px, 0), max(py, 0))
    return out + min(max(px, py), 0) - radius


def render(size, tile=None, margin=0.0, mark=WHITE, mark_alpha=1.0, mark_scale=1.0, radius=0.23):
    """RGBA rows. tile: background colour of a rounded square (None for a bare mark)."""
    body = size * (1 - 2 * margin)
    off = size * margin
    msize = body * mark_scale
    moff = off + (body - msize) / 2
    rows = []
    for j in range(size):
        row = bytearray()
        y = j + 0.5
        for i in range(size):
            x = i + 0.5
            m = cover(mark_distance(x - moff, y - moff, msize)) * mark_alpha
            if tile is None:
                row += bytes((*mark, round(255 * m)))
                continue
            t = cover(rounded_rect_distance(x, y, off, off, body, body * radius))
            if t == 0:
                row += b'\0\0\0\0'
                continue
            m = min(m, t)
            c = [tile[k] * (1 - m) + mark[k] * m for k in range(3)]
            row += bytes((*[round(v) for v in c], round(255 * t)))
        rows.append(bytes(row))
    return rows


def png(rows):
    h, w = len(rows), len(rows[0]) // 4
    raw = b''.join(b'\0' + r for r in rows)

    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data) & 0xFFFFFFFF)

    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 6, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b''))


def ico(images):
    head = struct.pack('<HHH', 0, 1, len(images))
    entries, blobs = b'', b''
    offset = 6 + 16 * len(images)
    for size, data in images:
        b = size if size < 256 else 0
        entries += struct.pack('<BBBBHHII', b, b, 0, 0, 1, 32, len(data), offset)
        blobs += data
        offset += len(data)
    return head + entries + blobs


def write(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'wb') as f:
        f.write(data)
    print(path)


def main():
    # macOS: the standard icon grid keeps the body at 824 of 1024
    mac = 'macos/Runner/Assets.xcassets/AppIcon.appiconset'
    for s in (16, 32, 64, 128, 256, 512, 1024):
        write(f'{mac}/app_icon_{s}.png', png(render(s, ACCENT, margin=100 / 1024, radius=0.225)))

    write('assets/icon/openair.png', png(render(512, ACCENT)))
    write('windows/runner/resources/app_icon.ico',
          ico([(s, png(render(s, ACCENT, margin=0.04))) for s in (16, 24, 32, 48, 64, 128, 256)]))

    dens = {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3, 'xxxhdpi': 4}
    res = 'android/app/src/main/res'
    for name, k in dens.items():
        write(f'{res}/mipmap-{name}/ic_launcher.png', png(render(round(48 * k), ACCENT, margin=0.08)))
        write(f'{res}/mipmap-{name}/ic_launcher_foreground.png',
              png(render(round(108 * k), None, mark=WHITE, mark_scale=0.62)))
        write(f'{res}/drawable-{name}/ic_stat_openair.png', png(render(round(24 * k), None, mark=WHITE)))

    for state, alpha, colour in (('on', 1.0, ACCENT), ('off', 0.45, GREY)):
        write(f'assets/tray/mac_{state}.png', png(render(44, None, mark=BLACK, mark_alpha=alpha, mark_scale=1.15)))
        write(f'assets/tray/{state}.png', png(render(64, colour, margin=0.04)))
        write(f'assets/tray/{state}.ico', ico([(s, png(render(s, colour, margin=0.04))) for s in (16, 20, 24, 32, 40, 48)]))


if __name__ == '__main__':
    main()
