import 'package:flutter/services.dart';
import 'package:openair_engine/openair_engine.dart';

/// "Whole device" on Android is a VPN that hands every app's traffic to the engine's SOCKS port.
class AndroidNet implements SystemNet {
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
