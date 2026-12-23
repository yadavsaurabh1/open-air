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

# Turns the Linux bundle (flutter build linux) into one AppImage.
#   tools/make_appimage.sh build/linux/x64/release/bundle OpenAir-x86_64.AppImage

set -e
bundle=${1:?usage: make_appimage.sh <bundle dir> <output .AppImage>}
out=${2:?usage: make_appimage.sh <bundle dir> <output .AppImage>}
id=app.openair.openair
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app=$work/OpenAir.AppDir

cp -a "$bundle" "$app"
rm -f "$app/install.sh" "$app/openair.png"
sed 's|"@EXEC@"|openair|' "$bundle/$id.desktop" > "$app/$id.desktop"
cp "$bundle/openair.png" "$app/$id.png"
ln -s "$id.png" "$app/.DirIcon"
cat > "$app/AppRun" <<'RUN'
#!/bin/sh
here=$(dirname "$(readlink -f "$0")")
exec "$here/openair" "$@"
RUN
chmod 755 "$app/AppRun"

tool=${APPIMAGETOOL:-$work/appimagetool}
if [ ! -x "$tool" ]; then
  curl -fsSL -o "$tool" https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage
  chmod 755 "$tool"
fi
# extract-and-run: CI machines usually have no FUSE
ARCH=x86_64 "$tool" --appimage-extract-and-run --no-appstream "$app" "$out"
