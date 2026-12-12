import 'dart:io';

import 'package:ferry/core/constants.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the version in the app matches pubspec.yaml (what the release builds use)', () {
    final line = File('pubspec.yaml').readAsLinesSync().firstWhere((l) => l.startsWith('version:'));
    final version = line.substring('version:'.length).trim().split('+').first;
    expect(appVersion, version, reason: 'Update appVersion in lib/core/constants.dart along with pubspec.yaml');
  });
}
