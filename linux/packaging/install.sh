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

# Installs OpenAir for this user, no root needed: the app goes to ~/.local/opt/openair, with a
# launcher in the app menu and `openair` on the PATH. ./install.sh --uninstall takes it out again.

set -e
id=app.openair.openair
here=$(cd "$(dirname "$0")" && pwd)
data=${XDG_DATA_HOME:-$HOME/.local/share}
dest=$HOME/.local/opt/openair
desktop=$data/applications/$id.desktop
icon=$data/icons/hicolor/512x512/apps/$id.png
link=$HOME/.local/bin/openair

if pgrep -x openair >/dev/null; then
  echo "OpenAir is running. Quit it from its tray menu first, then run this again."
  exit 1
fi

refresh() {
  if command -v update-desktop-database >/dev/null; then update-desktop-database -q "$data/applications" || true; fi
  if command -v gtk-update-icon-cache >/dev/null; then gtk-update-icon-cache -q -t "$data/icons/hicolor" 2>/dev/null || true; fi
}

if [ "$1" = --uninstall ]; then
  if [ -x /opt/openair/bin/openair-engine ]; then
    echo "Removing the background service (asks for your password)..."
    pkexec /opt/openair/bin/openair-engine uninstall || echo "The service is still installed; run: sudo /opt/openair/bin/openair-engine uninstall"
  fi
  rm -rf "$dest"
  rm -f "$desktop" "$icon" "${XDG_CONFIG_HOME:-$HOME/.config}/autostart/app.openair.desktop"
  [ -L "$link" ] && rm -f "$link"
  refresh
  echo "OpenAir is removed. Its settings are still in $data/$id; delete that folder too for a clean slate."
  exit 0
fi

for f in openair bin/openair-engine "$id.desktop" openair.png; do
  [ -e "$here/$f" ] || { echo "$here/$f is missing; run this from the unpacked OpenAir folder."; exit 1; }
done

if [ "$here" != "$dest" ]; then
  rm -rf "$dest"
  mkdir -p "$dest"
  cp -a "$here/." "$dest/"
fi
mkdir -p "$(dirname "$desktop")" "$(dirname "$icon")" "$(dirname "$link")"
cp "$here/openair.png" "$icon"
sed "s|@EXEC@|$dest/openair|" "$here/$id.desktop" > "$desktop"
chmod 644 "$desktop"
ln -sf "$dest/openair" "$link"
refresh

echo "OpenAir is installed in $dest."
echo "Open it from your app menu, or run: openair"
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo "(~/.local/bin is not on your PATH, so use the app menu or $dest/openair)" ;; esac
if ! pgrep -f 'polkit.*(agent|authentication)|lxpolkit|hyprpolkitagent|gnome-shell|plasmashell' >/dev/null; then
  echo
  echo "No polkit agent seems to be running. OpenAir asks for your password through one to change"
  echo "DNS and catch packets; without it those fail. Start your desktop's agent, for example"
  echo "/usr/lib/polkit-kde-authentication-agent-1 or /usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1."
fi
