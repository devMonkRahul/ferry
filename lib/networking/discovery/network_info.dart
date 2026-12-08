import 'dart:io';
import 'dart:typed_data';

/// A local IPv4 network this device is on.
///
/// Dart does not expose netmasks, so prefixes are inferred from well-known
/// hotspot layouts and otherwise assumed to be /24 for private ranges.
class LocalNetwork {
  LocalNetwork(this.interfaceName, this.address);
  final String interfaceName;
  final InternetAddress address;

  List<int> get _o => address.rawAddress;

  /// iPhone Personal Hotspot uses 172.20.10.0/28.
  bool get isIphoneHotspot => _o[0] == 172 && _o[1] == 20 && _o[2] == 10 && _o[3] < 16;

  bool get isPrivate =>
      _o[0] == 10 || (_o[0] == 172 && _o[1] >= 16 && _o[1] < 32) || (_o[0] == 192 && _o[1] == 168);

  InternetAddress _with(int last) => InternetAddress.fromRawAddress(Uint8List.fromList([_o[0], _o[1], _o[2], last]));

  List<InternetAddress> get broadcastGuesses => [
        _with(255),
        if (isIphoneHotspot) _with(15),
      ];

  /// The device sharing a hotspot is usually .1 (Windows Mobile Hotspot,
  /// iPhone, most Android phones).
  List<InternetAddress> get gatewayGuesses => [if (_o[3] != 1) _with(1)];

  /// Every host on the (assumed) /24 except ourselves.
  Iterable<InternetAddress> sweepTargets() sync* {
    if (!isPrivate) return;
    final last = isIphoneHotspot ? 14 : 254;
    for (var i = 1; i <= last; i++) {
      if (i != _o[3]) yield _with(i);
    }
  }
}

/// The /24 networks of [hosts] that are private and not one of [local], at
/// most [max], in the order of [hosts]. These are networks behind another
/// router (a phone on one router's Wi-Fi, a desktop on another's LAN) where a
/// paired device was reached before; broadcast never gets there, so they are
/// swept by unicast like a local network.
List<LocalNetwork> rememberedNetworks(Iterable<InternetAddress> hosts, List<LocalNetwork> local, {int max = 4}) {
  String prefix(InternetAddress a) => a.rawAddress.take(3).join('.');
  final seen = {for (final n in local) prefix(n.address)};
  final out = <LocalNetwork>[];
  for (final h in hosts) {
    if (out.length >= max) break;
    if (h.type != InternetAddressType.IPv4) continue;
    final net = LocalNetwork('remembered', h);
    if (!net.isPrivate || !seen.add(prefix(h))) continue;
    out.add(net);
  }
  return out;
}

Future<List<LocalNetwork>> localNetworks() async {
  try {
    final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
    final out = <LocalNetwork>[];
    for (final i in ifaces) {
      for (final a in i.addresses) {
        final o = a.rawAddress;
        if (o[0] == 169 && o[1] == 254) continue; // link-local
        if (o[0] == 127) continue;
        out.add(LocalNetwork(i.name, a));
      }
    }
    return out;
  } catch (_) {
    return const [];
  }
}

/// Virtual machine, container, VPN and mobile-data adapters. Their addresses
/// are no use to another device on the LAN.
final _virtualAdapter =
    RegExp(r'vethernet|virtualbox|vmware|docker|^br-|virbr|^veth|wsl|zerotier|rmnet|ccmni|^tun|utun|^ppp', caseSensitive: false);

/// The addresses worth telling another device about (in a pairing code, or
/// on screen), at most [max]: private IPv4 on real adapters, so a PC with
/// Hyper-V shows its Ethernet address, not the virtual switch's.
// ponytail: OS order among real adapters; rank by default gateway if
// multi-homed devices show the wrong one first.
Future<List<InternetAddress>> preferredAddresses({int max = 3}) async {
  final all = await localNetworks();
  final private = all.where((n) => n.isPrivate).toList();
  final real = private.where((n) => !_virtualAdapter.hasMatch(n.interfaceName)).toList();
  return (real.isNotEmpty ? real : [...private, ...all].take(1)).take(max).map((n) => n.address).toList();
}

DateTime _gwAt = DateTime.fromMillisecondsSinceEpoch(0);
List<InternetAddress> _gwCache = const [];

/// Default gateways from the OS routing table, on desktops where that is
/// readable. Mobile platforms rely on [LocalNetwork.gatewayGuesses].
Future<List<InternetAddress>> defaultGateways() async {
  if (DateTime.now().difference(_gwAt) < const Duration(seconds: 30)) return _gwCache;
  _gwAt = DateTime.now();
  final found = <InternetAddress>{};
  try {
    if (Platform.isLinux) {
      for (final line in (await File('/proc/net/route').readAsLines()).skip(1)) {
        final f = line.trim().split(RegExp(r'\s+'));
        if (f.length > 2 && f[1] == '00000000' && f[2] != '00000000') {
          final v = int.parse(f[2], radix: 16); // little-endian
          found.add(InternetAddress('${v & 255}.${(v >> 8) & 255}.${(v >> 16) & 255}.${(v >> 24) & 255}'));
        }
      }
    } else if (Platform.isMacOS) {
      final r = await Process.run('route', ['-n', 'get', 'default']).timeout(const Duration(seconds: 2));
      final m = RegExp(r'gateway:\s*([0-9.]+)').firstMatch('${r.stdout}');
      if (m != null) found.add(InternetAddress(m.group(1)!));
    } else if (Platform.isWindows) {
      final r = await Process.run('route', ['print', '-4', '0.0.0.0']).timeout(const Duration(seconds: 3));
      for (final m in RegExp(r'^\s*0\.0\.0\.0\s+0\.0\.0\.0\s+([0-9.]+)', multiLine: true).allMatches('${r.stdout}')) {
        found.add(InternetAddress(m.group(1)!));
      }
    }
  } catch (_) {
    // Not available here; guesses still apply.
  }
  return _gwCache = found.toList();
}
