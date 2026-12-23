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

# Xcode build phase: copies the engine, openair-divert, ciadpi, xray and usque into
# OpenAir.app/Contents/Resources/bin. ciadpi and xray are fetched the first time; the engine and
# openair-divert are compiled here whenever their sources changed.
set -e
root="$PROJECT_DIR/.."
src="$root/build/helpers/macos"
dst="$BUILT_PRODUCTS_DIR/$CONTENTS_FOLDER_PATH/Resources/bin"
dart="$FLUTTER_ROOT/bin/dart"
mkdir -p "$src" "$dst"

if [ ! -x "$src/ciadpi" ] || [ ! -x "$src/xray" ] || [ ! -x "$src/usque" ]; then
  sh "$root/tools/fetch_helpers.sh" macos || echo "warning: could not fetch ciadpi, xray and usque"
fi
if [ ! -f "$root/engine/.dart_tool/package_config.json" ]; then
  (cd "$root/engine" && "$dart" pub get)
fi
if [ ! -x "$src/openair-engine" ] || [ -n "$(find "$root/engine/lib" "$root/engine/bin" -name '*.dart' -newer "$src/openair-engine" | head -1)" ]; then
  "$dart" compile exe "$root/engine/bin/openair_engine.dart" -o "$src/openair-engine"
fi

divert="$root/divert"
if [ ! -x "$src/openair-divert" ] || [ -n "$(find "$divert" -newer "$src/openair-divert" | head -1)" ]; then
  clang -std=c11 -O2 -Wall -arch arm64 -arch x86_64 -mmacosx-version-min=12.0 -I "$divert" "$divert/proxy.c" -o "$src/openair-divert"
fi

for f in openair-engine openair-divert ciadpi xray usque; do
  if [ -f "$src/$f" ]; then
    cp -f "$src/$f" "$dst/$f"
    chmod 755 "$dst/$f"
    codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$dst/$f"
  else
    echo "warning: $f is missing; run tools/fetch_helpers.sh"
  fi
done
