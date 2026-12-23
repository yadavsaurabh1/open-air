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

import 'dart:math';

import '../settings.dart';
import 'quic.dart';

final _rnd = Random.secure();

class Span {
  final int from, to;
  const Span(this.from, this.to);

  /// "40", "40-120" or "40 – 120 ms".
  factory Span.parse(String s) {
    final t = s.replaceAll(RegExp('[\u2010-\u2015~]'), '-').replaceAll(RegExp(r'[^0-9-]'), '');
    if (s.trim().isEmpty) return const Span(0, 0);
    final p = t.split('-');
    final a = int.tryParse(p[0]);
    final b = p.length > 1 ? int.tryParse(p[1]) : a;
    if (a == null || b == null || p.length > 2 || b < a) {
      throw FormatException('"$s" is not a number or a range like 40-120');
    }
    return Span(a, b);
  }

  int pick() => from == to ? from : from + _rnd.nextInt(to - from + 1);
  bool get isZero => to == 0;
  @override
  String toString() => from == to ? '$from' : '$from-$to';
}

/// What gets sent before the WireGuard handshake: [packets] (AmneziaWG I1-I5 tag syntax) in
/// order, then [count] junk packets. mode: raw (random bytes), knocker (GFW-knocker style
/// header + random), quic (QUIC Initials for [sni]).
class Noise {
  final String name;
  final List<String> packets;
  final String mode;
  final Span count, size, delay;
  final String sni;

  const Noise(
    this.name, {
    this.packets = const [],
    this.mode = 'raw',
    this.count = const Span(0, 0),
    this.size = const Span(0, 0),
    this.delay = const Span(0, 0),
    this.sni = 'www.google.com',
  });

  bool get isEmpty => packets.isEmpty && count.isZero;

  Future<List<(List<int>, int)>> build() async {
    final out = <(List<int>, int)>[];
    for (final t in packets) {
      out.add((await expandPacket(t), delay.pick()));
    }
    final n = count.pick();
    if (n > 0 && (mode == 'quic' || !size.isZero)) {
      final quic = mode == 'quic' ? await quicInitials(sni, n) : const <List<int>>[];
      for (var i = 0; i < n; i++) {
        final data = switch (mode) {
          'quic' => quic[i],
          'knocker' => [0, 0, 0, 1, 8, ..._bytes(8), 0, 0, 0x44, 0xd0, ..._bytes(size.pick())],
          _ => _bytes(size.pick()),
        };
        out.add((data, delay.pick()));
      }
    }
    if (out.isNotEmpty) out[out.length - 1] = (out.last.$1, 0);
    return out;
  }
}

List<int> _bytes(int n) => List.generate(n, (_) => _rnd.nextInt(256));

/// `<b 0xHEX>` `<r N>` `<rc N>` `<rd N>` `<t>` `<c>` `<qi SNI>`
Future<List<int>> expandPacket(String template) async {
  final out = <int>[];
  final rest = template.replaceAll(RegExp(r'<[^>]*>'), '').trim();
  if (rest.isNotEmpty) throw FormatException('text outside a tag: "$rest"');
  for (final m in RegExp(r'<([^>]*)>').allMatches(template)) {
    final parts = m.group(1)!.trim().split(RegExp(r'\s+'));
    final arg = parts.length > 1 ? parts[1] : '';
    int len() {
      final n = int.tryParse(arg);
      if (n == null || n < 0 || n > 65535) throw FormatException('<${parts[0]}> needs a length');
      return n;
    }

    switch (parts[0]) {
      case 'b':
        final hex = arg.toLowerCase().startsWith('0x') ? arg.substring(2) : arg;
        if (hex.length.isOdd) throw const FormatException('<b> needs whole bytes');
        for (var i = 0; i < hex.length; i += 2) {
          out.add(int.parse(hex.substring(i, i + 2), radix: 16));
        }
      case 'r':
        out.addAll(_bytes(len()));
      case 'rc':
        const s = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
        out.addAll(List.generate(len(), (_) => s.codeUnitAt(_rnd.nextInt(s.length))));
      case 'rd':
        out.addAll(List.generate(len(), (_) => 48 + _rnd.nextInt(10)));
      case 't':
        final t = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        out.addAll([t >> 24 & 255, t >> 16 & 255, t >> 8 & 255, t & 255]);
      case 'c':
        out.addAll([0, 0, 0, 0]);
      case 'qi':
        out.addAll((await quicInitials(arg.isEmpty ? 'www.google.com' : arg, 1)).first);
      default:
        throw FormatException('unknown tag <${parts[0]}>');
    }
  }
  if (out.isEmpty) throw const FormatException('empty packet');
  return out;
}

const _quicCapture =
    '<b 0xc30000000108f9a15db6b62f2eca00004102a86db502291b19dedd8bae27fc40532582410069940fe6d06c77e2312ea305087f47592f26b626d87812ce68e2ae6fdeac49f3137eb88bbaa540b7de515deb24733a58af75f03acc9dd676ac9a7ee96ea837006e8ed1a0d110adc21be31caf11d83a4ec7fbe330b944ee4b278783551a1090c8d38f142e9ee102442cd8e1210a5fcf727222887cf1d7b47c536083ed4644569bdeefa8388efbc80a7a86a7b526273f43d3063df805db3a5aa8d4a35e9a097f32bd1eb4770ce59a589694016d0d14baeb2c415b50b04d06f06e0ea0626678accbfda916a61d3f623cfd5286d8723a8c946ab1ab2541ef0a1c959e96bc9accbb5a598bc2722ffdc391c5c35ef91c06fb><r 934>';

const _sipInvite =
    '<b 0x494e56495445207369703a6672616e6b407369702e6578616d706c652e6f7267205349502f322e300d0a5669613a205349502f322e302f55445020706331372e736f667470686f6e652e6578616d706c652e6e65743b6272616e63683d7a39684734624b446b366f536e54327839377a384279620d0a4d61782d466f7277617264733a2036390d0a546f3a204672616e6b203c7369703a6672616e6b407369702e6578616d706c652e6f72673e0d0a46726f6d3a204572696e203c7369703a6572696e40736f667470686f6e652e6578616d706c652e6e65743e3b7461673d35353531323230380d0a43616c6c2d49443a203238643533656365616438613430306240706331372e736f667470686f6e652e6578616d706c652e6e65740d0a435365713a2036363038333720494e564954450d0a436f6e746163743a203c7369703a6572696e40706331372e736f667470686f6e652e6578616d706c652e6e65743e0d0a436f6e74656e742d547970653a206170706c69636174696f6e2f7364700d0a436f6e74656e742d4c656e6774683a20300d0a0d0a>';

const _sipTrying =
    '<b 0x5349502f322e302031303020547279696e670d0a5669613a205349502f322e302f55445020706331372e736f667470686f6e652e6578616d706c652e6e65743b6272616e63683d7a39684734624b446b366f536e54327839377a384279620d0a546f3a204672616e6b203c7369703a6672616e6b407369702e6578616d706c652e6f72673e0d0a46726f6d3a204572696e203c7369703a6572696e40736f667470686f6e652e6578616d706c652e6e65743e3b7461673d35353531323230380d0a43616c6c2d49443a203238643533656365616438613430306240706331372e736f667470686f6e652e6578616d706c652e6e65740d0a435365713a2036363038333720494e564954450d0a436f6e74656e742d4c656e6774683a20300d0a0d0a>';

/// Named disguises. The awg ones are what worked first on our test network; the rest are the
/// presets Hiddify tries, in its order.
const noisePresets = <String, Noise>{
  'awg': Noise('awg', count: Span(4, 4), size: Span(40, 70), delay: Span(5, 15)),
  'awg-quic': Noise(
    'awg-quic',
    packets: ['<b 0xc30000000108><r 8><b 0x000044d0><r 1180>'],
    count: Span(4, 4),
    size: Span(40, 70),
    delay: Span(5, 15),
  ),
  'awg-dns': Noise(
    'awg-dns',
    packets: ['<r 2><b 0x010000010000000000000377777706676f6f676c6503636f6d0000010001>'],
    count: Span(4, 4),
    size: Span(40, 70),
    delay: Span(5, 15),
  ),
  'xray-random': Noise('xray-random', count: Span(5, 5), size: Span(5, 10), delay: Span(2, 5)),
  'quic': Noise('quic', mode: 'quic', count: Span(2, 4), delay: Span(10, 30)),
  'dns-google': Noise(
    'dns-google',
    packets: [
      '<r 2><b 0x0100000100000000000106676f6f676c6503636f6d00000100010000291000000000000000>',
      '<r 2><b 0x0100000100000000000106676f6f676c6503636f6d00001c00010000291000000000000000>',
      '<r 2><b 0x0100000100000000000106676f6f676c6503636f6d000041000100002904d0000000000000>',
    ],
    count: Span(6, 6),
    size: Span(56, 160),
  ),
  'dns-cloudflare': Noise(
    'dns-cloudflare',
    packets: [
      '<r 2><b 0x010000010000000000010a636c6f7564666c61726503636f6d000001000100002904d0000000000000>',
      '<r 2><b 0x010000010000000000010a636c6f7564666c61726503636f6d00001c000100002904d0000000000000>',
    ],
    count: Span(9, 9),
    size: Span(81, 224),
  ),
  'dns-www-cloudflare': Noise(
    'dns-www-cloudflare',
    packets: [
      '<r 2><b 0x01000001000000000001037777770a636c6f7564666c61726503636f6d000001000100002904d0000000000000>',
      '<r 2><b 0x01000001000000000001037777770a636c6f7564666c61726503636f6d00001c00010000291000000000000000>',
    ],
    count: Span(6, 6),
    size: Span(43, 109),
  ),
  'quic-mimic': Noise(
    'quic-mimic',
    packets: [_quicCapture, '<b 0x47e4a9a16a11ea385d><r 29>'],
    count: Span(4, 4),
    size: Span(60, 199),
  ),
  'sip': Noise('sip', packets: [_sipInvite, _sipTrying], count: Span(10, 10), size: Span(42, 224)),
  'stun': Noise(
    'stun',
    packets: ['<b 0x000100002112a442><r 12>', '<b 0x000100082112a442><r 12><b 0x0024000400000000>'],
    count: Span(4, 4),
    size: Span(40, 120),
  ),
  'knocker': Noise('knocker', mode: 'knocker', count: Span(1, 3), size: Span(10, 30), delay: Span(10, 30)),
  'none': Noise('none'),
};

const noiseLabels = {
  'awg': 'AmneziaWG junk',
  'awg-quic': 'AmneziaWG + QUIC look',
  'awg-dns': 'AmneziaWG + DNS look',
  'xray-random': 'Random (Xray)',
  'quic': 'QUIC start',
  'dns-google': 'DNS: google.com',
  'dns-cloudflare': 'DNS: cloudflare.com',
  'dns-www-cloudflare': 'DNS: www.cloudflare.com',
  'quic-mimic': 'QUIC capture',
  'sip': 'SIP call',
  'stun': 'STUN (video call)',
  'knocker': 'Knocker',
  'none': 'None',
};

Noise noiseFor(WarpSettings w) {
  if (w.protocol == 'wireguard') return noisePresets['none']!;
  if (w.disguise != 'custom') return noisePresets[w.disguise] ?? noisePresets['awg']!;
  return Noise(
    'custom',
    packets: w.customPackets.where((p) => p.trim().isNotEmpty).toList(),
    mode: w.customMode,
    count: Span.parse(w.customCount),
    size: Span.parse(w.customSize),
    delay: Span.parse(w.customDelay),
    sni: w.customSni,
  );
}

/// Configured disguise first, then SIP, then the rest in Hiddify's order.
/// SIP goes early because some filters answer the DNS-looking handshakes and then
/// kill the tunnel a minute or two later, while SIP keeps running.
List<Noise> noiseOrder(WarpSettings w) {
  final first = noiseFor(w);
  if (w.protocol == 'wireguard') return [first];
  return [
    first,
    if (first.name != 'sip') noisePresets['sip']!,
    for (final n in noisePresets.values)
      if (n.name != first.name && n.name != 'sip' && n.name != 'none') n,
  ];
}
