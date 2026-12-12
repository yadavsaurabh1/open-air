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

# Writes latest.json for a release: every package's size and SHA-256 by kind, which the app and
# engine read to update themselves. CI signs the output; see the release job.
#   tools/make_manifest.py DIST_DIR VERSION > DIST_DIR/latest.json

import hashlib
import json
import os
import re
import sys

dist, version = sys.argv[1], sys.argv[2]
root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
with open(os.path.join(root, "engine/lib/src/engine.dart")) as f:
    engine = re.search(r"engineVersion = '([^']+)'", f.read()).group(1)

v = re.escape(version)
kinds = {
    rf"OpenAir-{v}-macos\.dmg": "macos",
    rf"openair-engine-{v}-macos\.tar\.gz": "macos-engine",
    r"OpenAir-Setup\.exe": "windows",
    rf"OpenAir-{v}-linux-x86_64\.AppImage": "linux-appimage",
    rf"OpenAir-{v}-linux-x64\.tar\.gz": "linux-tar",
    rf"openair-engine-{v}-linux-x64\.tar\.gz": "linux-engine",
    rf"OpenAir-{v}-android-([\w-]+)\.apk": "android-{}",
}

files = {}
for name in sorted(os.listdir(dist)):
    for pattern, kind in kinds.items():
        m = re.fullmatch(pattern, name)
        if not m:
            continue
        path = os.path.join(dist, name)
        h = hashlib.sha256()
        with open(path, "rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
        files[kind.format(*m.groups())] = {"name": name, "size": os.path.getsize(path), "sha256": h.hexdigest()}

if not files:
    sys.exit(f"no packages for {version} in {dist}")
json.dump({"version": version, "engine": engine, "files": files}, sys.stdout, indent=1, sort_keys=True)
sys.stdout.write("\n")
