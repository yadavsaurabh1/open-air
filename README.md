# OpenAir

OpenAir gets you past network filters that block sites by name or by address. It runs on macOS, Windows, Linux and Android, sits in the menu bar or tray, and keeps running in the background after you close the window.

It has two features. You can turn each one, and each part of Unblock, on or off on its own:

- **Unblock**
  - **Split proxy.** A local SOCKS proxy ([ByeDPI](https://github.com/hufrea/byedpi)) splits and disguises the first packets of each connection, so the filter can't read the site name.
  - **DNS fix.** Looks up names over encrypted DNS, so the network's resolver can't lie about addresses. If a site's usual address is blocked, it can swap in another one that works.
- **WARP.** A WireGuard tunnel to Cloudflare's free WARP network, carried by [Xray](https://github.com/XTLS/Xray-core). Use it for sites the filter blocks by address. It includes:
  - a scanner that finds WARP servers the network still lets through
  - disguise packets that hide the WireGuard handshake
  - WARP in WARP, which chains two accounts so you get a second exit address

You can apply either feature to the whole device or only to apps you point at its proxy port.

## How it runs

| Platform | Engine | Whole device means |
| --- | --- | --- |
| macOS | A root LaunchDaemon (`app.openair.engine`), installed once with your admin password | System proxy and DNS on every network service |
| Windows | A child process of the app | WinINet system proxy (per user) |
| Linux | A child process of the app | GNOME proxy settings and systemd-resolved |
| Android | A background isolate in the app | A VPN that hands all traffic to the engine (hev-socks5-tunnel) |

The UI talks to the engine over a token-protected HTTP API on `127.0.0.1:47853`.

## Building

You need Flutter 3.50 or newer, plus git, curl, make and a C compiler. Android also needs the NDK that Flutter asks for.

```sh
flutter build macos      # or windows, linux, apk
```

OpenAir runs three helper programs, which are not checked in: `ciadpi` (ByeDPI), `xray`, and on Android `hev-socks5-tunnel`. The first build of each platform fetches them through `tools/fetch_helpers.sh` (or `tools/fetch_helpers.ps1` on Windows) and keeps them in `build/helpers/<platform>/` or `android/app/src/main/jniLibs/`. Later builds reuse them. Delete that folder to fetch new versions.

Every build compiles the engine when its code has changed. It then packs everything into the app:

- macOS: `OpenAir.app/Contents/Resources/bin`
- Windows and Linux: `bin/` next to the app
- Android: the APK's native libraries

A DMG, installer or APK made from that build already contains everything, so the people who install OpenAir never fetch anything.

`tools/make_icons.py` redraws every icon (app icons, tray icons, Android launcher and status icons) from the logo geometry. It needs only Python 3.

### Working on the engine

The engine is a plain Dart package in `engine/`. To run it on its own:

```sh
cd engine
dart run bin/openair_engine.dart serve --port 47900 --token dev \
  --data /tmp/oa --bin ../build/helpers/macos --no-system
```

`--no-system` leaves the system proxy and DNS alone.

To point the app at an engine that is already running, set `OPENAIR_ENGINE=http://127.0.0.1:47900` and `OPENAIR_TOKEN=dev`.

## WARP accounts on a filtered network

OpenAir registers a WARP account for you. It tries the WARP tunnel first, then a direct connection, then the split proxy. Some networks block registration on every route. If yours does, connect to an unfiltered network once (a phone hotspot works), register, then switch back. The account keeps working on the filtered network. You can also import a WireGuard profile from another WARP app.

## Privacy

OpenAir collects nothing and sends nothing about you. Apart from the traffic you send through it, it only connects to:

- Cloudflare, when WARP registers an account, scans for servers, connects, or checks where it landed
- the encrypted DNS resolvers you pick
- the sites you test on the Check page

## Credits and license

OpenAir is licensed under the [GNU General Public License v3.0](LICENSE). It is built on other people's work, which keeps its own licenses. See [CREDITS.md](CREDITS.md), or the About page in the app.
