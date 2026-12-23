//    OpenAir
//    Copyright (C) 2026 Saurabh Kumar Yadav
//
//    This program is free software: you can redistribute it and/or modify
//    it under the terms of the GNU General Public License as published by
//    the Free Software Foundation, either version 3 of the License, or
//    (at your option) any later version.
//
//    This program is distributed in the hope that it will be useful,
//    but WITHOUT ANY WARRANTY; without even the implied warranty of
//    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//    GNU General Public License for more details.
//
//    You should have received a copy of the GNU General Public License
//    along with this program.  If not, see <https://www.gnu.org/licenses/>.
//
//    Works based on this file, AI rewrites included, stay under this license and must keep
//    this notice and credit the author. See NOTICE and AGENTS.md in the OpenAir repository.

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_state.dart';
import '../../core/updates.dart';
import '../logo.dart';
import '../theme.dart';
import '../widgets.dart';

class Credit {
  final String name, by, license, what, url;
  const Credit(this.name, this.by, this.license, this.what, this.url);
}

const credits = [
  Credit('ByeDPI', 'hufrea', 'MIT', 'The split proxy (ciadpi) behind Unblock.', 'https://github.com/hufrea/byedpi'),
  Credit('usque', 'Diniboy1123', 'MIT', 'WARP over MASQUE.', 'https://github.com/Diniboy1123/usque'),
  Credit(
    'Xray-core',
    'Project X (XTLS)',
    'MPL-2.0',
    'The WireGuard client and finalmask noise that carry WARP.',
    'https://github.com/XTLS/Xray-core',
  ),
  Credit(
    'Cloudflare WARP',
    'Cloudflare',
    'Service',
    'The free WARP network. Used under Cloudflare\'s terms of service.',
    'https://one.one.one.one',
  ),
  Credit(
    'Hiddify',
    'Hiddify',
    'GPL-3.0 with Hiddify terms',
    'Where WARP\'s addresses and ports are, the handshake scanner and WARP in WARP. '
        'OpenAir reimplements these in Dart; the disguise preset packets are taken from Hiddify\'s presets.',
    'https://github.com/hiddify/hiddify-app',
  ),
  Credit(
    'NetUnblock',
    'violet-non-rendered-object',
    'MIT',
    'The Windows app OpenAir grew out of.',
    'https://github.com/violet-non-rendered-object/NetUnblock',
  ),
  Credit(
    'warp-plus',
    'bepass-org',
    'MIT',
    'The list of WARP address ranges and ports.',
    'https://github.com/bepass-org/warp-plus',
  ),
  Credit('wgcf', 'ViRb3', 'MIT', 'How a WARP device account is registered.', 'https://github.com/ViRb3/wgcf'),
  Credit(
    'AmneziaWG',
    'Amnezia',
    'MIT',
    'The junk packet and I1–I5 signature packet formats used by the disguises.',
    'https://github.com/amnezia-vpn/amneziawg-go',
  ),
  Credit(
    'Cloudflare Speed Test',
    'Cloudflare',
    'MIT',
    'The speed test\'s servers, and how it scores a connection.',
    'https://github.com/cloudflare/speedtest',
  ),
  Credit(
    'LibreSpeed',
    'Federico Dossena',
    'LGPL-3.0',
    'The list of other speed test servers.',
    'https://github.com/librespeed/speedtest',
  ),
  Credit(
    'hev-socks5-tunnel',
    'hev (heiher)',
    'MIT',
    'Turns the Android VPN into SOCKS connections.',
    'https://github.com/heiher/hev-socks5-tunnel',
  ),
  Credit(
    'Wintun',
    'WireGuard LLC',
    'Prebuilt binaries license',
    'The network adapter behind system-wide WARP on Windows.',
    'https://www.wintun.net',
  ),
  Credit(
    'WinDivert',
    'Basil (reqrypt.org)',
    'LGPL-3.0 / GPL-3.0',
    'The signed driver OpenAir\'s own openair-divert uses to disguise connections on Windows.',
    'https://github.com/basil00/WinDivert',
  ),
  Credit(
    'WireGuard',
    'Jason A. Donenfeld',
    'Protocol',
    'The tunnel protocol. "WireGuard" is a registered trademark of Jason A. Donenfeld.',
    'https://www.wireguard.com',
  ),
  Credit(
    'Flutter and Dart',
    'Google and contributors',
    'BSD-3-Clause',
    'The app and the engine.',
    'https://flutter.dev',
  ),
  Credit(
    'cryptography',
    'dint.dev',
    'Apache-2.0',
    'X25519, ChaCha20-Poly1305, BLAKE2s and AES for the handshake scanner and QUIC packets.',
    'https://pub.dev/packages/cryptography',
  ),
  Credit(
    'tray_manager, window_manager, launch_at_startup',
    'LeanFlutter',
    'MIT',
    'Menu bar and tray icon, the window, opening at login.',
    'https://github.com/leanflutter',
  ),
  Credit(
    'Tranco',
    'Le Pochat et al.',
    'Research list',
    'The ranked site list used to test what the filter blocks.',
    'https://tranco-list.eu',
  ),
];

const privacyPolicy = 'https://github.com/yadavsaurabh1/open-air/blob/main/PRIVACY.md';

class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final a = AppScope.of(context);
    final v = a.newVersion, note = '${a.update['note'] ?? ''}';
    return PageBody(
      title: 'About',
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 22),
          child: Row(
            children: [
              const Logo(size: 56, tile: true),
              const SizedBox(width: 14),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('OpenAir', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                  Text('Gets you past network filters.', style: TextStyle(color: p.muted)),
                ],
              ),
            ],
          ),
        ),
        Section(
          title: 'Updates',
          footer: fromPlay
              ? null
              : 'Bigger updates (1.1, 2.0) always ask first. Every update must carry OpenAir\'s signature '
                    'before it is used.',
          children: [
            Row2(
              title: appVersion.isEmpty ? 'Development build' : 'OpenAir $appVersion',
              subtitle: fromPlay
                  ? 'Updated through Google Play'
                  : a.installing
                  ? a.installLine
                  : v != null
                  ? 'OpenAir $v is available'
                  : note.isNotEmpty
                  ? note
                  : 'Up to date',
              trailing: fromPlay
                  ? null
                  : v != null
                  ? FilledButton(
                      onPressed: a.installing || !a.online ? null : a.installUpdate,
                      child: Text(Platform.isAndroid ? 'Download' : 'Update'),
                    )
                  : OutlinedButton(
                      onPressed: appVersion.isEmpty || !a.online || a.checking ? null : a.checkForUpdate,
                      child: Text(a.checking ? 'Checking…' : 'Check now'),
                    ),
            ),
            if (!Platform.isAndroid)
              SwitchRow(
                title: 'Install small updates automatically',
                subtitle:
                    'Fixes where only the last number changes, like 1.0.1 to 1.0.2. Each one downloads the whole '
                    'app${a.updateSize == null ? '' : ', about ${a.updateSize} MB'}, once the window is closed. '
                    'Off, OpenAir asks first.',
                value: a.prefs.autoUpdate,
                onChanged: (v) => a.savePrefs((p) => p.autoUpdate = v),
              ),
          ],
        ),
        Section(
          title: 'Built with',
          footer: 'Thank you to everyone above. Their licenses come with the app; tap Licenses for the full texts.',
          children: [
            for (final c in credits)
              Row2(
                title: c.name,
                subtitle: '${c.what}\n${c.by} · ${c.license}',
                trailing: Icon(Icons.open_in_new, size: 15, color: p.muted),
                onTap: () => launchUrl(Uri.parse(c.url)),
              ),
          ],
        ),
        Section(
          title: 'Privacy',
          children: [
            Row2(
              title: 'Privacy policy',
              subtitle: 'No accounts, ads or tracking. Nothing about you is sent to the developer.',
              trailing: Icon(Icons.open_in_new, size: 15, color: p.muted),
              onTap: () => launchUrl(Uri.parse(privacyPolicy)),
            ),
          ],
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
            onPressed: () => showLicensePage(
              context: context,
              applicationName: 'OpenAir',
              applicationLegalese: 'Free software under the GNU GPL v3.',
            ),
            child: const Text('Licenses'),
          ),
        ),
      ],
    );
  }
}
