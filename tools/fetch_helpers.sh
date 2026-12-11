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

# Downloads Xray and builds ByeDPI (and hev-socks5-tunnel for Android) for OpenAir.
# Builds run this on their own when the files are missing; the engine itself is compiled by the build.
#   tools/fetch_helpers.sh macos | linux | android
# Desktop output goes to build/helpers/<platform>; Android output to android/app/src/main/jniLibs.
# Needs git, curl, unzip, make and a C compiler; Android also needs ANDROID_NDK_HOME.
set -e
XRAY_VERSION=v26.11.9
BYEDPI_VERSION=v0.17.3
HEV_VERSION=2.21.0

target="${1:-$(uname -s | tr '[:upper:]' '[:lower:]' | sed 's/darwin/macos/')}"
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$root/build/helpers/src"
mkdir -p "$work"

xray() { # <release asset> <destination>
  rm -rf "$work/xray" && mkdir -p "$work/xray"
  curl -fL --retry 3 -o "$work/xray.zip" "https://github.com/XTLS/Xray-core/releases/download/$XRAY_VERSION/$1"
  unzip -oq "$work/xray.zip" xray -d "$work/xray"
  install -m 755 "$work/xray/xray" "$2"
}

byedpi() { # [make args...]
  [ -d "$work/byedpi" ] || git clone --depth 1 --branch "$BYEDPI_VERSION" https://github.com/hufrea/byedpi "$work/byedpi"
  (cd "$work/byedpi" && make clean >/dev/null 2>&1 || true; make "$@")
}

case "$target" in
  macos | linux)
    out="$root/build/helpers/$target"
    mkdir -p "$out"
    arch="$(uname -m)"
    if [ "$target" = macos ]; then
      [ "$arch" = arm64 ] && asset=Xray-macos-arm64-v8a.zip || asset=Xray-macos-64.zip
    else
      [ "$arch" = aarch64 ] && asset=Xray-linux-arm64-v8a.zip || asset=Xray-linux-64.zip
    fi
    xray "$asset" "$out/xray"
    byedpi
    install -m 755 "$work/byedpi/ciadpi" "$out/ciadpi"
    echo "Done: $out"
    ;;

  android)
    [ -n "$ANDROID_NDK_HOME" ] || { echo "Set ANDROID_NDK_HOME to your NDK folder"; exit 1; }
    host="$(uname -s | tr '[:upper:]' '[:lower:]')-x86_64"
    cc="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/$host/bin"
    libs="$root/android/app/src/main/jniLibs"

    for abi in arm64-v8a x86_64; do
      case $abi in
        arm64-v8a) triple=aarch64-linux-android26; asset=Xray-android-arm64-v8a.zip ;;
        x86_64) triple=x86_64-linux-android26; asset=Xray-android-amd64.zip ;;
      esac
      mkdir -p "$libs/$abi"
      xray "$asset" "$libs/$abi/libxray.so"
      byedpi CC="$cc/$triple-clang"
      install -m 755 "$work/byedpi/ciadpi" "$libs/$abi/libciadpi.so"
    done

    # hev-socks5-tunnel expects to be checked out as jni/ of an ndk-build project.
    hev="$work/hev"
    [ -d "$hev/jni" ] || git clone --depth 1 --branch "$HEV_VERSION" --recursive https://github.com/heiher/hev-socks5-tunnel "$hev/jni"
    (cd "$hev" && "$ANDROID_NDK_HOME/ndk-build" APP_ABI="arm64-v8a x86_64" APP_PLATFORM=android-26)
    for abi in arm64-v8a x86_64; do
      install -m 644 "$hev/libs/$abi/libhev-socks5-tunnel.so" "$libs/$abi/"
    done
    echo "Done: $libs"
    ;;

  *)
    echo "usage: $0 macos | linux | android"
    exit 1
    ;;
esac
