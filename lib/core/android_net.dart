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

import 'package:flutter/services.dart';
import 'package:openair_engine/openair_engine.dart';

/// "Whole device" on Android is a VPN that hands every app's traffic to the engine's SOCKS port.
class AndroidNet implements SystemNet, WifiKeeper, NetworkTeller {
  final MethodChannel channel;
  AndroidNet(this.channel);

  @override
  int get dnsPort => 5353;

  @override
  Future<void> setProxy(int? port, List<String> bypass, {List<String> exclude = const []}) async {
    if (port == null) {
      await channel.invokeMethod('vpnStop');
    } else {
      final ok = await channel.invokeMethod<bool>('vpnStart', {'socksPort': port, 'exclude': exclude});
      if (ok != true) throw StateError('Android did not allow the VPN');
    }
  }

  @override
  Future<void> keepWifiAwake(bool on) => channel.invokeMethod('wifiAwake', on);

  @override
  Future<Map?> network() => channel.invokeMethod<Map>('network');

  @override
  Future<void> setDns(bool on) async {}

  @override
  Future<String?> tunBlocker(String xray) async => 'Android uses its VPN service instead';

  @override
  Future<void> restore() async {
    try {
      await channel.invokeMethod('vpnStop');
    } catch (_) {}
  }
}
