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
    r"OpenAir-Setup\.exe": "windows",
    rf"OpenAir-{v}-linux-x86_64\.AppImage": "linux-appimage",
    rf"OpenAir-{v}-linux-x64\.tar\.gz": "linux-tar",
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
out = {"version": version, "engine": engine, "files": files}
# The Windows service takes its engine from the installed app's folder, which the user can write to,
# so it checks every file against these hashes (written by the Windows build) first.
windows_engine = os.path.join(dist, "windows-engine.json")
if os.path.exists(windows_engine):
    with open(windows_engine) as f:
        out["engineFiles"] = {"windows": json.load(f)}
json.dump(out, sys.stdout, indent=1, sort_keys=True)
sys.stdout.write("\n")
