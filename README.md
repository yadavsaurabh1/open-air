# OpenAir

Some networks decide which parts of the internet you're allowed to see. Campus Wi-Fi is the usual offender. Reddit won't load, Discord hangs, and half your search results end in a reset page. OpenAir is the thing I built so I could stop thinking about that.

It runs on macOS, Windows, Linux and Android. Turn it on, close the window, and get on with your day. It keeps working from the menu bar or the tray.

## Two switches

Most of the time you only need the first one.

**Unblock** is the quick fix, and it's fast because your traffic still goes straight to the site. It does two things, and you can turn each one off on its own.

- A local proxy built on [ByeDPI](https://github.com/hufrea/byedpi) chops up and disguises the first packets of every connection. The filter looks for site names in those packets and never gets a clean read.
- A DNS fix looks names up over encrypted DNS, so the network's resolver can't hand you fake addresses. Some filters block a site's address outright. When that happens, OpenAir quietly swaps in another address for the same site that still gets through.

Steam, Epic, Riot, Roblox and most of the web come back with just this.

**WARP** is for whatever Unblock can't reach. It's a WireGuard tunnel to Cloudflare's free WARP network, carried by [Xray](https://github.com/XTLS/Xray-core). The network sees a single encrypted stream and nothing else. It's a little slower, because everything takes a detour through Cloudflare. For when the network fights back, it also has:

- a scanner that hunts for WARP servers the network hasn't blocked yet
- three protocols: AmneziaWG (WireGuard behind disguise packets, the default), plain WireGuard, and MASQUE through [usque](https://github.com/Diniboy1123/usque), which hides the tunnel inside HTTP/3 or HTTP/2 on port 443
- WARP in WARP, which chains two accounts for a second exit address
- reconnecting by itself when the Wi-Fi drops and comes back

Both switches can cover the whole device, or only the apps you point at OpenAir's proxy port.

## Tools

**Speed test** works like speed.cloudflare.com and uses the same servers: download, upload, latency (idle and while the line is busy), jitter, packet loss, and what that is good enough for. You can test through Unblock, WARP or the plain network, or compare them in one go. If you want a server in a certain place, pick one from [LibreSpeed](https://librespeed.org)'s list or type the address of your own.

**Gaming mode** notices a game starting and gets everything else out of its way: background programs step back, the computer stops saving power and the Wi-Fi stops napping. With Unblock on, it also looks for the shortest way out of the network for the game's connections. What it can do depends on the system, and the page shows only what yours allows.

**Site check** tells you whether a site is blocked, and what opens it.

**Advanced** holds what most people never need:

- Rules send a site or an app through WARP, Unblock or neither, in every mode. (On Android an app can only be left out, because Android doesn't say which app a connection belongs to.)
- Connect by network turns OpenAir on where the network blocks things and off at home. It knows networks by their router, so it never asks for your location.
- Share with other devices gives a console, a TV or another phone a proxy to use. Only devices you allow get through.
- Find what works tries each Unblock method on a list of sites and keeps the best one.
- Outages says when the network itself is down, and keeps a history.
- Report a problem puts the log and settings in one text with keys, names, addresses and sites taken out, and shows it to you first.
- A settings file, to move to another device or go back later.

You can also pause OpenAir for a while, and check your ping to the usual game servers from Gaming mode.

## Under the hood

The app is the face. The real work happens in a small engine that the app talks to over a token-protected HTTP API on `127.0.0.1:47853`. Where that engine lives depends on the platform.

| Platform | Engine | "Whole device" means |
| --- | --- | --- |
| macOS | A root LaunchDaemon (`app.openair.engine`). It asks for your admin password once. | System proxy and DNS on every network service |
| Windows | A scheduled task that runs as administrator at logon. It asks for permission once. | Unblock works on every program's packets through `openair-divert` (WinDivert); WARP uses a system-wide tunnel |
| Linux | A root service (`openair-engine`), installed in `/opt/openair`, under systemd, OpenRC, runit, dinit, s6 or SysV init. It asks for your password once. | Unblock works on every program's packets through `openair-divert` (NFQUEUE), falling back to GNOME proxy settings; DNS through systemd-resolved, or `/etc/resolv.conf` without systemd; WARP uses a system-wide tunnel |
| Android | A background isolate in the app | A VPN that hands all traffic to the engine through hev-socks5-tunnel |

On Android there are Quick Settings tiles for both switches, so you don't even have to open the app.

On Linux, unpack the release and run `./install.sh` from the `OpenAir` folder. It puts the app in `~/.local/opt/openair`, adds it to your app menu and puts `openair` on your PATH, all without root. On first start OpenAir offers to install its background service, which asks for your password once. `./install.sh --uninstall` takes both out again. The password prompt comes from polkit, so your desktop needs a polkit agent running. GNOME and KDE have one built in. On Hyprland, Sway and other bare window managers, start one yourself, for example `/usr/lib/polkit-kde-authentication-agent-1`.

`openair-divert` (source in `divert/`) is OpenAir's own packet-level core. For each new secure connection it sends a decoy that dies a few hops out, past the filter but short of the site, then the real first message in two pieces. On Windows and Linux it catches packets in the network stack, so it covers games and every other program. macOS gives no way to hold a packet back, so there it runs as the split proxy itself and sends the decoy before it writes the real message.

## Building it yourself

You need Flutter 3.50 or newer, plus git, curl, make, Go and a C compiler. Android also wants whichever NDK Flutter asks for.

```sh
flutter build macos      # or windows, linux, apk
```

`openair-divert` is plain C and builds with the app. OpenAir also leans on helper programs that aren't checked in: `ciadpi` (ByeDPI), `xray`, `usque`, WinDivert and Wintun on Windows, and `hev-socks5-tunnel` on Android. The first build on each platform fetches or builds them with `tools/fetch_helpers.sh`, or `tools/fetch_helpers.ps1` on Windows. It keeps them in `build/helpers/<platform>/` or `android/app/src/main/jniLibs/` and reuses them after that. Delete the folder if you want fresh versions.

Each build recompiles the engine when its code changes and packs everything into the app:

- macOS puts it in `OpenAir.app/Contents/Resources/bin`
- Windows and Linux put it in `bin/` next to the app
- Android puts it in the APK's native libraries

So the DMG, installer or APK you hand someone is complete. They never download anything extra.

All the icons, from the app icon to the tray and Android status icons, are drawn by `tools/make_icons.py` from the logo's geometry. It only needs Python 3.

### Releases and updates

Push a tag like `v1.0.1` and the Release workflow builds every platform and publishes them. It also publishes `latest.json`, which lists each package's size and SHA-256, signed with the Ed25519 key in the `OPENAIR_UPDATE_KEY` secret. The public half is built into the engine (`engine/lib/src/update.dart`), so OpenAir won't use an update that doesn't carry that signature.

OpenAir checks for updates when it opens (it waits 5 seconds at most) and every 6 hours after that. The version number decides what happens next:

- A release that changes only the last number (1.0.1 to 1.0.2) installs by itself. It downloads in the background, then goes in once the window is closed or at the next start. Each one is the whole app, so About has a switch to turn this off; then these ask first too.
- Anything bigger (1.1.0, 2.0.0) asks first: Update, Remind me later, or Skip this version.
- Android always asks, and Update opens the APK download.

On macOS and Linux, the background service updates its engine from the same signed release, so an update needs no password. Version numbers must go up with every release; a re-pushed tag is never offered as an update.

### Poking at the engine

The engine is a plain Dart package in `engine/`, and you can run it on its own:

```sh
cd engine
dart run bin/openair_engine.dart serve --port 47900 --token dev \
  --data /tmp/oa --bin ../build/helpers/macos --no-system
```

`--no-system` keeps your real proxy and DNS settings untouched while you experiment. To point the app at it, set `OPENAIR_ENGINE=http://127.0.0.1:47900` and `OPENAIR_TOKEN=dev`.

### Problem reports

The app sends reports to a small Cloudflare Worker that lives in its own repo. Build with `--dart-define=OPENAIR_REPORT_URL=https://your-worker.workers.dev` to point it at yours. Without that the Send button isn't there, and reports can only be saved or copied.

## When WARP won't register

OpenAir makes a WARP account for you. It tries through the WARP tunnel first, then directly, then through the split proxy. Some networks block registration on every one of those routes. If yours does, hop on an unfiltered connection once (a phone hotspot is fine), register, and switch back. The account keeps working on the filtered network. You can also import a WireGuard profile from another WARP app.

## Privacy

OpenAir doesn't collect anything about you or send it anywhere. There are no analytics and no accounts of ours. Apart from the traffic you send through it, it only talks to:

- Cloudflare, when WARP registers an account, scans for servers, connects, or checks where you landed
- the encrypted DNS resolvers you pick
- the sites you test on the Site check page
- Cloudflare's speed test servers, or the LibreSpeed server you picked, while a speed test runs, and librespeed.org for the list when you open it
- Google, Microsoft and Mozilla's connectivity test pages, to tell whether the network is up
- Amazon's ping servers, while the Server ping page is open
- a handful of often blocked sites (Reddit, Steam and the like), only if you use Connect by network or Find what works
- the report server, only when you press Send on a problem report

## Credits and license

OpenAir is free software under the [GNU General Public License v3.0](LICENSE). You can reuse the code if your project is also GPL-3.0 or later, keeps the notices and credits OpenAir. That holds for a refactor or an AI rewrite too. [NOTICE](NOTICE) has the terms, and [AGENTS.md](AGENTS.md) tells AI tools about them.

It stands on a lot of other people's work, and each of those projects keeps its own license. [CREDITS.md](CREDITS.md) and the About page in the app list them all.
