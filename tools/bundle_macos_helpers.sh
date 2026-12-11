#!/bin/sh
# Xcode build phase: copies the engine, ciadpi and xray into OpenAir.app/Contents/Resources/bin.
# ciadpi and xray are fetched the first time; the engine is compiled here whenever it changed.
set -e
root="$PROJECT_DIR/.."
src="$root/build/helpers/macos"
dst="$BUILT_PRODUCTS_DIR/$CONTENTS_FOLDER_PATH/Resources/bin"
dart="$FLUTTER_ROOT/bin/dart"
mkdir -p "$src" "$dst"

if [ ! -x "$src/ciadpi" ] || [ ! -x "$src/xray" ]; then
  sh "$root/tools/fetch_helpers.sh" macos || echo "warning: could not fetch ciadpi and xray"
fi
if [ ! -f "$root/engine/.dart_tool/package_config.json" ]; then
  (cd "$root/engine" && "$dart" pub get)
fi
if [ ! -x "$src/openair-engine" ] || [ -n "$(find "$root/engine/lib" "$root/engine/bin" -name '*.dart' -newer "$src/openair-engine" | head -1)" ]; then
  "$dart" compile exe "$root/engine/bin/openair_engine.dart" -o "$src/openair-engine"
fi

for f in openair-engine ciadpi xray; do
  if [ -f "$src/$f" ]; then
    cp -f "$src/$f" "$dst/$f"
    chmod 755 "$dst/$f"
    codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$dst/$f"
  else
    echo "warning: $f is missing; run tools/fetch_helpers.sh"
  fi
done
