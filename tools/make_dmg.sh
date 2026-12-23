#!/bin/sh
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

# Packs a release build of OpenAir.app into build/dist/OpenAir-<version>-macos.dmg.
#   flutter build macos --release && tools/make_dmg.sh [version]
set -e
root="$(cd "$(dirname "$0")/.." && pwd)"
version="${1:-$(sed -n 's/^version: *\([^+]*\).*/\1/p' "$root/pubspec.yaml")}"
app="$root/build/macos/Build/Products/Release/OpenAir.app"
[ -d "$app" ] || { echo "Build first: flutter build macos --release"; exit 1; }

stage="$root/build/dmg"
out="$root/build/dist/OpenAir-$version-macos.dmg"
rm -rf "$stage" && mkdir -p "$stage" "$(dirname "$out")"
cp -R "$app" "$stage/"
ln -s /Applications "$stage/Applications"
rm -f "$out"
hdiutil create -volname OpenAir -srcfolder "$stage" -ov -format UDZO "$out" >/dev/null
rm -rf "$stage"
echo "$out"
