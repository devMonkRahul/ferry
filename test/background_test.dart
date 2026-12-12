import 'package:ferry/domain/models.dart';
import 'package:ferry/platform/background.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('what keeps Ferry running in the background', () {
    test('nothing to do: Android may freeze Ferry', () {
      final s = describeBackground(connected: const [], files: const [], webOn: false);
      expect(s.keepAlive, isFalse);
      expect(s.busy, isFalse);
      expect(s.text, 'Waiting for your devices to come back.');
    });

    test('a connected paired device keeps the connection alive', () {
      final s = describeBackground(connected: const ['Pixel 8'], files: const [], webOn: false);
      expect(s.keepAlive, isTrue);
      expect(s.busy, isFalse);
      expect(s.title, 'Connected to Pixel 8');
      expect(s.text, 'Keeps working while you use other apps.');
      expect(describeBackground(connected: const ['A', 'B'], files: const [], webOn: false).title, 'Connected to 2 devices');
    });

    test('moving files: busy, with overall progress', () {
      final s = describeBackground(
        connected: const ['Laptop'],
        files: const [
          FileProgress(bytes: 30, rate: 1000, size: 100),
          FileProgress(bytes: 15, rate: 0, size: 100),
        ],
        webOn: false,
      );
      expect(s.keepAlive, isTrue);
      expect(s.busy, isTrue);
      expect(s.title, 'Moving 2 files · 22%');
      expect(s.text, 'Connected to Laptop');
    });

    test('stalled files alone are not busy', () {
      final s = describeBackground(
        connected: const [],
        files: const [FileProgress(bytes: 30, rate: 0, size: 100)],
        webOn: false,
      );
      expect(s.busy, isFalse);
      expect(s.keepAlive, isFalse);
    });

    test('Web share keeps Ferry running and shows where it is', () {
      final idle = describeBackground(
        connected: const [],
        files: const [],
        webOn: true,
        webAddress: 'http://192.168.1.5:8080',
      );
      expect(idle.keepAlive, isTrue);
      expect(idle.busy, isFalse);
      expect(idle.title, 'Web share is on');
      expect(idle.text, 'Web share at http://192.168.1.5:8080');

      final moving = describeBackground(
        connected: const ['Pixel 8'],
        files: const [],
        webOn: true,
        webAddress: 'http://192.168.1.5:8080',
        webTransfers: 1,
      );
      expect(moving.busy, isTrue);
      expect(moving.title, 'Web share: 1 transfer');
      expect(moving.text, 'Connected to Pixel 8 · Web share at http://192.168.1.5:8080');
    });
  });
}
