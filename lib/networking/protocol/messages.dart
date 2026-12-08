import 'dart:convert';
import 'dart:typed_data';

import 'frame.dart';

/// Every control message type Ferry understands. Anything else is rejected.
abstract final class Msg {
  // Session setup
  static const hello = 'hello';
  static const helloAck = 'hello_ack';
  static const auth = 'auth';
  static const authOk = 'auth_ok';
  // Pairing (numeric comparison with commitment)
  static const pairingRequest = 'pairing_request';
  static const pairingCommit = 'pairing_commit';
  static const pairingNonce = 'pairing_nonce';
  static const pairingReveal = 'pairing_reveal';
  static const pairingResponse = 'pairing_response';
  // Pairing with a one-time code typed on the other device (see join_code.dart)
  static const pairingCodeRequest = 'pairing_code_request';
  static const pairingCodeProof = 'pairing_code_proof';
  static const unpair = 'unpair';
  // Transfers
  static const transferRequest = 'transfer_request';
  static const transferAccept = 'transfer_accept';
  static const transferReject = 'transfer_reject';
  static const fileStart = 'file_start';
  static const fileReady = 'file_ready';
  static const chunkAck = 'chunk_ack';
  static const fileComplete = 'file_complete';
  static const fileResult = 'file_result';
  static const pause = 'pause';
  static const resume = 'resume';
  static const cancel = 'cancel';
  // Data lanes (extra connections that carry a big file's bytes in parallel)
  static const laneOffer = 'lane_offer';
  static const laneAccept = 'lane_accept';
  static const laneDecline = 'lane_decline';
  static const laneAbort = 'lane_abort';
  // First and last message on a lane connection itself, never on a session.
  static const laneHello = 'lane_hello';
  static const laneEnd = 'lane_end';
  // Notes and profile
  static const note = 'note';
  static const noteAck = 'note_ack';
  static const profile = 'profile';
  // Housekeeping
  static const error = 'error';
  static const ping = 'ping';
  static const pong = 'pong';
  static const bye = 'bye';

  static const all = {
    hello, helloAck, auth, authOk,
    pairingRequest, pairingCommit, pairingNonce, pairingReveal, pairingResponse,
    pairingCodeRequest, pairingCodeProof, unpair,
    transferRequest, transferAccept, transferReject, fileStart, fileReady, chunkAck, fileComplete,
    fileResult, pause, resume, cancel,
    laneOffer, laneAccept, laneDecline, laneAbort, laneHello, laneEnd,
    note, noteAck, profile,
    error, ping, pong, bye,
  };

  /// Messages allowed before both sides trust each other.
  static const untrusted = {
    pairingRequest, pairingCommit, pairingNonce, pairingReveal, pairingResponse,
    pairingCodeRequest, pairingCodeProof,
    unpair, profile, error, ping, pong, bye,
  };
}

final _idPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

/// Typed, validating view of an untrusted control message. Every accessor
/// throws [ProtocolException] instead of returning a wrong-typed value.
class Message {
  Message(this.body) : type = body['type'] as String {
    if (!Msg.all.contains(type)) {
      throw ProtocolException('unknown_type', 'Unknown message type "$type"');
    }
  }

  final Map<String, Object?> body;
  final String type;

  Never _bad(String field, String why) =>
      throw ProtocolException('invalid', '$type.$field $why');

  bool has(String field) => body[field] != null;

  String str(String field, {int max = 255, int min = 1}) {
    final v = body[field];
    if (v is! String) _bad(field, 'must be a string');
    if (v.length < min || v.length > max) _bad(field, 'has a bad length');
    return v;
  }

  String? optStr(String field, {int max = 255}) =>
      has(field) ? str(field, max: max, min: 0) : null;

  String id(String field) {
    final v = str(field, max: 64);
    if (!_idPattern.hasMatch(v)) _bad(field, 'is not a valid id');
    return v;
  }

  int integer(String field, {int min = 0, int max = 1 << 53}) {
    final v = body[field];
    if (v is! int) _bad(field, 'must be an integer');
    if (v < min || v > max) _bad(field, 'is out of range');
    return v;
  }

  int? optInt(String field, {int min = 0, int max = 1 << 53}) =>
      has(field) ? integer(field, min: min, max: max) : null;

  bool boolean(String field) {
    final v = body[field];
    if (v is! bool) _bad(field, 'must be a boolean');
    return v;
  }

  bool optBool(String field, {bool fallback = false}) =>
      has(field) ? boolean(field) : fallback;

  Uint8List bytes(String field, {int? length, int max = 1024}) {
    final s = str(field, max: max * 2);
    final Uint8List out;
    try {
      out = base64.decode(s);
    } on FormatException {
      _bad(field, 'is not base64');
    }
    if (length != null && out.length != length) _bad(field, 'has the wrong size');
    if (out.length > max) _bad(field, 'is too large');
    return out;
  }

  List<Message> objects(String field, {required int max}) {
    final v = body[field];
    if (v is! List) _bad(field, 'must be a list');
    if (v.length > max) _bad(field, 'has too many entries');
    return [
      for (final e in v)
        if (e is Map<String, Object?>)
          Message._child({...e, 'type': type})
        else
          _bad(field, 'entries must be objects'),
    ];
  }

  List<int> ints(String field, {required int max, int minValue = 0, int maxValue = 1 << 53}) {
    final v = body[field];
    if (v is! List) _bad(field, 'must be a list');
    if (v.length > max) _bad(field, 'has too many entries');
    return [
      for (final e in v)
        if (e is int && e >= minValue && e <= maxValue) e else _bad(field, 'has a bad entry'),
    ];
  }

  List<String> strings(String field, {required int max, int maxLen = 255}) {
    final v = body[field];
    if (v is! List) _bad(field, 'must be a list');
    if (v.length > max) _bad(field, 'has too many entries');
    return [
      for (final e in v)
        if (e is String && e.isNotEmpty && e.length <= maxLen) e else _bad(field, 'has a bad entry'),
    ];
  }

  Message._child(this.body) : type = body['type'] as String;
}

String b64(List<int> bytes) => base64.encode(bytes);
