import 'dart:io';

import 'package:ferry/core/constants.dart';
import 'package:ferry/domain/models.dart';
import 'package:ferry/security/join_code.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

final _loop = [InternetAddress.loopbackIPv4];

Matcher _fails(String reason) => throwsA(isA<JoinCodeException>().having((e) => e.reason, 'reason', reason));

void main() {
  group('code format', () {
    test('round-trips every kind of address and port', () {
      for (final (addrs, port) in [
        (['192.168.1.51'], preferredTcpPort),
        (['10.20.30.40'], preferredTcpPort),
        (['172.31.255.1'], 50123),
        (['100.64.1.2', '192.168.0.9', '172.16.0.1'], 1),
        (['8.8.8.8', '10.0.0.1', '192.168.255.255', '172.20.10.2'], 65535),
      ]) {
        final code = JoinCode.create([for (final a in addrs) InternetAddress(a)], port);
        final back = JoinCode.decode(code.encode())!;
        expect(back.addresses.map((a) => a.address), addrs);
        expect(back.port, port);
        expect(back.sameSecret(code), isTrue);
      }
    });

    test('a home network code is 16 characters in groups of 4', () {
      final text = JoinCode.create([InternetAddress('192.168.1.51')], preferredTcpPort).encode();
      expect(text, matches(RegExp(r'^[0-9A-HJKMNP-TV-Z]{4}(-[0-9A-HJKMNP-TV-Z]{4}){3}$')));
    });

    test('case, spaces and look-alike letters don’t matter', () {
      final code = JoinCode.create([InternetAddress('192.168.1.51')], preferredTcpPort);
      final sloppy = code.encode().toLowerCase().replaceAll('-', ' ').replaceAll('0', 'o').replaceAll('1', 'l');
      expect(JoinCode.decode(sloppy)!.sameSecret(code), isTrue);
    });

    test('catches most typos before anything is dialed', () {
      const alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
      var tried = 0, rejected = 0;
      for (var n = 0; n < 20; n++) {
        final text = JoinCode.create([InternetAddress('192.168.1.51')], preferredTcpPort).encode().replaceAll('-', '');
        for (var i = 0; i < text.length; i++) {
          final typo = alphabet[(alphabet.indexOf(text[i]) + 1 + n) % 32];
          tried++;
          if (JoinCode.decode(text.replaceRange(i, i + 1, typo)) == null) rejected++;
        }
      }
      expect(rejected / tried, greaterThan(0.85));
    });

    test('rejects junk', () {
      for (final junk in ['', 'not a code', 'UUUU-UUUU-UUUU-UUUU', '192.168.1.51']) {
        expect(JoinCode.decode(junk), isNull, reason: junk);
      }
    });

    test('proofs depend on the secret, the role and the session', () {
      final code = JoinCode.create(_loop, 1);
      List<int> p(JoinCode c, String role, {int cert = 1}) => c.proof(role,
          channelBinding: List.filled(32, cert),
          joinerKey: List.filled(32, 2),
          hostKey: List.filled(32, 3),
          joinerNonce: List.filled(32, 4),
          hostNonce: List.filled(32, 5));
      expect(p(code, 'host'), p(JoinCode.decode(code.encode())!, 'host'));
      expect(p(code, 'host'), isNot(p(code, 'joiner')));
      expect(p(code, 'host'), isNot(p(code, 'host', cert: 9)));
      expect(p(code, 'host'), isNot(p(JoinCode.create(_loop, 1), 'host')));
    });
  });

  group('pairing with a code', () {
    late TestNode a, b;
    setUp(() async {
      // No auto-confirm: code pairing must not need the numbers compared.
      a = await TestNode.create('a', autoAcceptPairing: false);
      b = await TestNode.create('b', autoAcceptPairing: false);
    });
    tearDown(() async {
      await a.dispose();
      await b.dispose();
    });

    test('typing the code pairs both devices, with no numbers to compare', () async {
      final code = await a.node.startJoinCode(addresses: _loop);
      await b.node.joinWithCode(code.encode());
      await waitFor(() => a.node.sessionFor(b.id)?.trusted == true && b.node.sessionFor(a.id)?.trusted == true,
          what: 'pairing');
      for (final n in [a, b]) {
        expect(n.events.whereType<PairingPromptEvent>(), isEmpty);
        expect(n.events.whereType<PairingProgressEvent>().where((e) => e.stage == PairingStage.showCode), isEmpty);
        expect(n.events.whereType<PairingProgressEvent>().where((e) => e.stage == PairingStage.accepted), isNotEmpty);
      }
      expect((await a.db.device(b.id))!.isTrusted, isTrue);
      expect((await b.db.device(a.id))!.isTrusted, isTrue);

      await b.node.sendNote(a.id, 'over the code');
      await waitFor(() async => (await a.db.select(a.db.notes).get()).any((n) => n.body == 'over the code'),
          what: 'note');
    });

    test('a wrong code pairs nothing, and the code is used up after $maxJoinCodeAttempts tries', () async {
      final code = await a.node.startJoinCode(addresses: _loop);
      final wrong = JoinCode.create(_loop, a.node.port).encode(); // right place, wrong secret
      for (var i = 0; i < maxJoinCodeAttempts; i++) {
        await expectLater(b.node.joinWithCode(wrong), _fails('wrong_code'));
      }
      expect(a.node.sessionFor(b.id)?.trusted ?? false, isFalse);
      expect(b.node.sessionFor(a.id)?.trusted ?? false, isFalse);
      await expectLater(b.node.joinWithCode(code.encode()), _fails('no_code'));
    });

    test('a code works once', () async {
      final c = await TestNode.create('c', autoAcceptPairing: false);
      addTearDown(c.dispose);
      final code = (await a.node.startJoinCode(addresses: _loop)).encode();
      await b.node.joinWithCode(code);
      await expectLater(c.node.joinWithCode(code), _fails('no_code'));
      expect(a.node.sessionFor(c.id)?.trusted ?? false, isFalse);
    });

    test('a withdrawn code no longer works', () async {
      final code = await a.node.startJoinCode(addresses: _loop);
      a.node.stopJoinCode(code);
      await expectLater(b.node.joinWithCode(code.encode()), _fails('no_code'));
    });

    test('typos and this device’s own code fail without dialing', () async {
      final own = (await b.node.startJoinCode(addresses: _loop)).encode();
      await expectLater(b.node.joinWithCode(own), _fails('self'));
      await expectLater(b.node.joinWithCode('not a code'), _fails('invalid'));
    });

    test('an address nobody answers fails fast and says to try the other way round', () async {
      final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = s.port;
      await s.close();
      final sw = Stopwatch()..start();
      await expectLater(
        b.node.joinWithCode(JoinCode.create(_loop, port).encode()),
        throwsA(isA<JoinCodeException>()
            .having((e) => e.reason, 'reason', 'unreachable')
            .having((e) => e.message, 'message', contains('other way round'))),
      );
      expect(sw.elapsed, lessThan(const Duration(seconds: 6)));
    });

    test('after pairing with a code, they reconnect by themselves', () async {
      final code = await a.node.startJoinCode(addresses: _loop);
      await b.node.joinWithCode(code.encode());
      await waitFor(() => a.node.sessionFor(b.id)?.trusted == true, what: 'pairing');
      await b.restart();
      await waitFor(() => b.node.sessionFor(a.id)?.trusted == true && a.node.sessionFor(b.id)?.trusted == true,
          what: 'reconnect');
    });
  });
}
