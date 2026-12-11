#!/bin/sh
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
