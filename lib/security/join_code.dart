import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;

import '../core/constants.dart';
import 'device_identity.dart' show sha256Bytes;

/// Crockford base32: no I, L, O or U, so the code survives being read aloud
/// or retyped.
const _alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

/// Bits of secret in a code. A stolen proof would take weeks of GPU time to
/// crack, and a code works once, for minutes (PROTOCOL.md section 4.1).
const joinSecretBits = 55;
const _checkBits = 4;

/// Address classes a code can carry: (network, host bits). The 2-bit tag is
/// the index. Private ranges cost fewer characters.
const _nets = [(0xC0A80000, 16), (0x0A000000, 24), (0xAC100000, 20), (0, 32)];

/// Why joining with a code failed, in words for the user.
class JoinCodeException implements Exception {
  const JoinCodeException(this.message, {this.reason = 'failed'});
  final String message;

  /// invalid, self, unreachable, no_code, wrong_code, old_version or failed.
  final String reason;
  @override
  String toString() => message;
}

/// A one-time code that lets another device connect and pair by typing it,
/// where discovery can't reach: another router's network, Wi-Fi that drops
/// broadcast, a subnet bigger than /24. It says where to dial (1 to 4 IPv4
/// addresses and the port) and holds a secret both devices prove they know.
///
/// Bits, most significant first, written in Crockford base32 in groups of 4:
///   count-1 (2) | per address: tag (2) + host bits (16/24/20/32) |
///   custom port (1) [+ port (16)] | secret (55) | check (4) | zero padding
/// That is 16 characters for one 192.168.x.y address on the default port.
class JoinCode {
  JoinCode._(this.addresses, this.port, this.secret);

  factory JoinCode.create(List<InternetAddress> addresses, int port) {
    final v4 = addresses.where((a) => a.type == InternetAddressType.IPv4).take(4).toList();
    if (v4.isEmpty) throw ArgumentError('A code needs an IPv4 address');
    final r = Random.secure();
    final secret = BigInt.from(r.nextInt(1 << 28)) << 27 | BigInt.from(r.nextInt(1 << 27));
    return JoinCode._(List.unmodifiable(v4), port, secret);
  }

  final List<InternetAddress> addresses;
  final int port;
  final BigInt secret;

  String encode() {
    var v = BigInt.zero;
    var bits = 0;
    void add(int value, int n) {
      v = v << n | BigInt.from(value);
      bits += n;
    }

    add(addresses.length - 1, 2);
    for (final a in addresses) {
      final ip = ByteData.sublistView(a.rawAddress).getUint32(0);
      for (var t = 0; t < _nets.length; t++) {
        final (net, n) = _nets[t];
        if (n == 32 || ip >> n == net >> n) {
          add(t, 2);
          add(ip & ((1 << n) - 1), n);
          break;
        }
      }
    }
    add(port == preferredTcpPort ? 0 : 1, 1);
    if (port != preferredTcpPort) add(port, 16);
    v = v << joinSecretBits | secret;
    bits += joinSecretBits;
    add(_check(v, bits), _checkBits);
    add(0, (5 - bits % 5) % 5);

    // Mask before toInt(): a BigInt too big for an int clamps instead of wrapping.
    final chars = [for (var i = bits ~/ 5 - 1; i >= 0; i--) _alphabet[(v >> 5 * i & BigInt.from(31)).toInt()]];
    return [for (var i = 0; i < chars.length; i += 4) chars.skip(i).take(4).join()].join('-');
  }

  /// Null for anything that isn't a well-formed code, including most typos:
  /// the check bits catch 15 in 16 of them before anything is dialed. Case,
  /// spaces and dashes don't matter; O reads as 0, I and L as 1.
  static JoinCode? decode(String text) {
    final clean = text
        .toUpperCase()
        .replaceAll(RegExp(r'[\s-]'), '')
        .replaceAll('O', '0')
        .replaceAll(RegExp('[IL]'), '1');
    if (clean.length < 12 || clean.length > 48) return null;
    var v = BigInt.zero;
    for (final ch in clean.split('')) {
      final i = _alphabet.indexOf(ch);
      if (i < 0) return null;
      v = v << 5 | BigInt.from(i);
    }
    var left = clean.length * 5;
    BigInt big(int n) {
      if (n > left) throw const FormatException('code too short');
      left -= n;
      return v >> left & (BigInt.one << n) - BigInt.one;
    }

    int take(int n) => big(n).toInt();
    try {
      final count = take(2) + 1;
      final addresses = <InternetAddress>[];
      for (var i = 0; i < count; i++) {
        final (net, n) = _nets[take(2)];
        final raw = ByteData(4)..setUint32(0, net | take(n));
        addresses.add(InternetAddress.fromRawAddress(raw.buffer.asUint8List()));
      }
      final port = take(1) == 0 ? preferredTcpPort : take(16);
      final secret = big(joinSecretBits);
      final payloadBits = clean.length * 5 - left;
      final check = _check(v >> left, payloadBits);
      if (take(_checkBits) != check || left >= 5 || take(left) != 0 || port == 0) return null;
      return JoinCode._(List.unmodifiable(addresses), port, secret);
    } on FormatException {
      return null;
    }
  }

  static int _check(BigInt payload, int bits) => sha256Bytes([bits, ..._bytes(payload, (bits + 7) ~/ 8)])[0] >> 4;

  static Uint8List _bytes(BigInt v, int length) {
    final out = Uint8List(length);
    for (var i = length - 1; i >= 0; i--) {
      out[i] = (v & BigInt.from(255)).toInt();
      v >>= 8;
    }
    return out;
  }

  bool sameSecret(JoinCode other) => secret == other.secret;

  /// What each side sends to prove it knows the secret ([role] is `host` or
  /// `joiner`). It covers the session's TLS certificate hash and both
  /// identity keys, so a machine-in-the-middle, which has its own keys and
  /// certificate on each side, cannot relay it.
  Uint8List proof(
    String role, {
    required List<int> channelBinding,
    required List<int> joinerKey,
    required List<int> hostKey,
    required List<int> joinerNonce,
    required List<int> hostNonce,
  }) {
    final mac = hash.Hmac(hash.sha256, _bytes(secret, 7));
    return Uint8List.fromList(mac.convert([
      ...utf8.encode('ferry/1 code $role'),
      ...channelBinding,
      ...joinerKey,
      ...hostKey,
      ...joinerNonce,
      ...hostNonce,
    ]).bytes);
  }
}
