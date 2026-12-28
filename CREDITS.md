# Credits

OpenAir runs these programs, uses these libraries, or learned from these projects.

## Programs OpenAir runs

| Project | Author | License | Used for |
| --- | --- | --- | --- |
| [ByeDPI](https://github.com/hufrea/byedpi) | hufrea | MIT | `ciadpi`, the split proxy behind Unblock |
| [WinDivert](https://github.com/basil00/WinDivert) | Basil (reqrypt.org) | LGPL-3.0 / GPL-3.0 | The signed driver `openair-divert` uses to disguise connections at the packet level on Windows |
| [Xray-core](https://github.com/XTLS/Xray-core) | Project X (XTLS) | MPL-2.0 | The WireGuard client, and the finalmask noise that disguises WARP |
| [usque](https://github.com/Diniboy1123/usque) | Diniboy1123 | MIT | The MASQUE client: WARP over HTTP/3 or HTTP/2 |
| [hev-socks5-tunnel](https://github.com/heiher/hev-socks5-tunnel) | heiher | MIT | Turns the Android VPN into SOCKS connections |
| [Wintun](https://www.wintun.net) | WireGuard LLC | Prebuilt binaries license | The network adapter Xray uses for system-wide WARP on Windows |

These programs are downloaded or built by `tools/fetch_helpers.sh` and `tools/fetch_helpers.ps1`, then shipped next to the app. usque carries a small fix of ours ([tools/usque.patch](tools/usque.patch)); the rest are unchanged. Their source and licenses are at the links above.

`openair-divert` is OpenAir's own program (source in `divert/`). On Windows it links the WinDivert library above; on Linux it uses the kernel's NFQUEUE, and on macOS it runs as a small proxy, with no other libraries.

## Services

- [Cloudflare WARP](https://one.one.one.one) (Cloudflare). This is the free WARP network. OpenAir registers device accounts through Cloudflare's public client API and is bound by [Cloudflare's terms](https://www.cloudflare.com/application/terms/). OpenAir is not made or endorsed by Cloudflare.
- [Cloudflare Speed Test](https://speed.cloudflare.com) (Cloudflare): the servers behind OpenAir's speed test.
- [LibreSpeed](https://librespeed.org): the public list of volunteer test servers you can pick from.

## Projects OpenAir learned from

- [Hiddify](https://github.com/hiddify/hiddify-app): hiddify-core, hiddify-sing-box and Hiddify's wireguard-go fork. GPL-3.0 with Hiddify's extra terms. Hiddify showed where WARP's address ranges and ports are, how to scan for servers with a real handshake, how to search through disguises, and how to chain WARP in WARP. OpenAir reimplements all of this in Dart. The disguise presets (xray-random, quic, dns-google, dns-cloudflare, dns-www-cloudflare, quic-mimic, sip, stun, knocker) follow Hiddify's presets. The packet bytes of the dns, quic-mimic, sip and stun presets are taken from them.
- [NetUnblock](https://github.com/violet-non-rendered-object/NetUnblock) (violet-non-rendered-object, MIT): the Windows app OpenAir grew out of. Its work on getting past this kind of filter is where OpenAir started.
- [warp-plus](https://github.com/bepass-org/warp-plus) (bepass-org, MIT): WARP address ranges and ports.
- [wgcf](https://github.com/ViRb3/wgcf) (ViRb3, MIT): how a WARP device account is registered.
- [AmneziaWG](https://github.com/amnezia-vpn/amneziawg-go) (Amnezia, MIT): the junk packet and I1–I5 signature packet formats behind the disguises.
- [WireGuard](https://www.wireguard.com) (Jason A. Donenfeld): the tunnel protocol. OpenAir's handshake probe follows the protocol paper. "WireGuard" is a registered trademark of Jason A. Donenfeld.
- [@cloudflare/speedtest](https://github.com/cloudflare/speedtest) (Cloudflare, MIT): how the speed test grows its transfers and how it scores a connection for streaming, games and calls.
- [Tranco](https://tranco-list.eu) (Le Pochat et al.): the ranked site list used to test what a filter blocks.

## Libraries

| Library | Author | License |
| --- | --- | --- |
| [Flutter](https://flutter.dev) and [Dart](https://dart.dev) | Google and contributors | BSD-3-Clause |
| [cryptography](https://pub.dev/packages/cryptography) | dint.dev | Apache-2.0 |
| [tray_manager](https://pub.dev/packages/tray_manager), [window_manager](https://pub.dev/packages/window_manager), [launch_at_startup](https://pub.dev/packages/launch_at_startup) | LeanFlutter | MIT |
| [path_provider](https://pub.dev/packages/path_provider), [file_selector](https://pub.dev/packages/file_selector), [url_launcher](https://pub.dev/packages/url_launcher) | Flutter team | BSD-3-Clause |

The app's About page lists the same credits, and it has a button that shows every bundled package license.
