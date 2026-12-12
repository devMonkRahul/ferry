import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:ferry/app/app.dart';
import 'package:ferry/app/providers.dart';
import 'package:ferry/app/theme.dart';
import 'package:ferry/data/database/database.dart';
import 'package:ferry/domain/models.dart';
import 'package:ferry/features/common/format.dart';
import 'package:ferry/features/pairing/node_events.dart';
import 'package:ferry/node/ferry_node.dart';
import 'package:ferry/platform/background.dart';
import 'package:ferry/security/device_identity.dart';
import 'package:ferry/web_share/web_share_server.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FerryNode node;
  late WebShareServer web;
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('ferry-ui');
  });

  Future<void> startNode(WidgetTester tester) => tester.runAsync(() async {
        node = FerryNode(
          db: FerryDatabase(NativeDatabase.memory()),
          keyStore: MemoryKeyStore(),
          settings: NodeSettings(deviceName: 'Rahul’s laptop'),
          receiveDir: () => dir.path,
          kind: 'computer',
          platform: 'linux',
          bindAddress: InternetAddress.loopbackIPv4,
          preferredPort: 0,
        );
        await node.start();
        web = WebShareServer(
          receiveDir: () => dir.path,
          deviceName: () => node.settings.deviceName,
          bindAddress: InternetAddress.loopbackIPv4,
          ports: const [],
        );
      });

  Future<void> stopNode(WidgetTester tester) async {
    // Let the unmounted widgets cancel their database streams, and let
    // Drift's short-lived query cache timers run out.
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.runAsync(() async {
      await web.dispose();
      await node.stop();
      // Drift waits for stream queries owned by the fake-async test zone; the
      // app never awaits this at exit, so bound it here.
      await node.db.close().timeout(const Duration(seconds: 2), onTimeout: () {});
      await dir.delete(recursive: true);
    });
  }

  Widget app() => ProviderScope(
        overrides: [
          nodeProvider.overrideWithValue(node),
          appConfigProvider.overrideWithValue(
            AppConfig(receiveDir: dir.path, keysInFile: false, saveReceiveDir: (_) async {}),
          ),
          webShareProvider.overrideWithValue(web),
          backgroundProvider.overrideWithValue(BackgroundKeeper(node: node, web: web, enabled: true)),
        ],
        child: const FerryApp(),
      );

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('desktop layout: sidebar with this device and the search state', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await startNode(tester);
    await tester.pumpWidget(app());
    await settle(tester);
    expect(find.text('Ferry'), findsWidgets);
    expect(find.text('Rahul’s laptop'), findsOneWidget);
    expect(find.text('Looking for devices running Ferry on this network…'), findsOneWidget);
    expect(find.text('Open Ferry on your other device'), findsOneWidget);
    expect(find.text('Can’t see your device?'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await stopNode(tester);
  });

  testWidgets('phone layout: device list with settings, conversation shows slips', (tester) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await startNode(tester);

    // A paired phone that sent a photo and a note.
    await tester.runAsync(() async {
      final db = node.db;
      await db.upsertDevice(DevicesCompanion.insert(
        id: 'aaaaaaaaaaaaaaaaaaaaaaaa',
        name: 'Pixel 7',
        kind: 'phone',
        platform: 'android',
        publicKey: 'AAAA',
        fingerprint: 'ab' * 32,
        firstSeen: 1,
        isTrusted: const Value(true),
        lastSeen: Value(DateTime.now().millisecondsSinceEpoch),
      ));
      final now = DateTime.now().millisecondsSinceEpoch;
      await db.into(db.transfers).insert(TransfersCompanion.insert(
          id: 't1', deviceId: const Value('aaaaaaaaaaaaaaaaaaaaaaaa'), direction: Direction.receive,
          status: TransferStatus.done, totalBytes: 9000000, createdAt: now));
      await db.into(db.transferFiles).insert(TransferFilesCompanion.insert(
          id: 'f1', transferId: 't1', position: 0, filename: 'Lecture-recording.mp4', fileSize: 9000000,
          status: FileStatus.done, createdAt: now, mimeType: const Value('video/mp4'),
          destinationPath: Value('${dir.path}/Lecture-recording.mp4')));
      await db.into(db.notes).insert(NotesCompanion.insert(
          id: 'n1', deviceId: const Value('aaaaaaaaaaaaaaaaaaaaaaaa'), direction: Direction.receive,
          body: 'Leaving the drone logs here too', status: 'received', createdAt: now + 1));
    });

    await tester.pumpWidget(app());
    await settle(tester);
    expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
    expect(find.text('Your devices'), findsOneWidget);
    expect(find.text('Pixel 7'), findsOneWidget);

    // Paired but not connected: a Connect button. Pixel 7 was never reached
    // at any address here, so it offers to type one.
    expect(find.widgetWithText(OutlinedButton, 'Connect'), findsOneWidget);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Connect'));
    await settle(tester);
    expect(find.textContaining('Couldn’t reach Pixel 7'), findsOneWidget);
    await tester.tap(find.text('Enter address'));
    await settle(tester);
    expect(find.text('Connect by address'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await settle(tester);

    await tester.tap(find.text('Pixel 7'));
    await settle(tester);
    expect(find.text('Lecture-recording.mp4'), findsOneWidget);
    expect(find.text('From Pixel 7'), findsWidgets);
    expect(find.text('Saved here'), findsOneWidget);
    expect(find.text('Leaving the drone logs here too'), findsOneWidget);
    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Send files'), findsOneWidget);
    expect(find.text('Write a note'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await stopNode(tester);
  });

  testWidgets('Web share: a switch on the home screen, and a screen with the address and code', (tester) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await startNode(tester);
    await tester.pumpWidget(app());
    await settle(tester);
    expect(find.text('Web share'), findsOneWidget);
    expect(find.text('Send and receive with any browser'), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);

    await tester.runAsync(web.start);
    await settle(tester);
    final code = web.accessCode;
    expect(code, matches(RegExp(r'^\d{6}$')));
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    expect(find.text('Code ${code.substring(0, 3)} ${code.substring(3)}'), findsOneWidget);

    await tester.tap(find.text('Web share'));
    await settle(tester);
    expect(find.text('${code.substring(0, 3)} ${code.substring(3)}'), findsOneWidget);
    expect(find.text('Shared with browsers'), findsOneWidget);
    expect(find.text('Add files'), findsOneWidget);
    expect(find.text('Activity'), findsOneWidget);

    await tester.runAsync(web.stop);
    await settle(tester);
    expect(find.text('Shared with browsers'), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(find.text('and enter this code:'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await stopNode(tester);
  });

  testWidgets('pairing dialog shows the code and asks both people to confirm', (tester) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await startNode(tester);
    await tester.pumpWidget(ProviderScope(
      overrides: [nodeProvider.overrideWithValue(node)],
      child: MaterialApp(
        theme: ferryTheme(Brightness.light),
        home: const Scaffold(
          body: PairingDialog(deviceId: 'x', deviceName: 'Pixel 7', initiator: false, initialCode: '482913'),
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('482 913'), findsOneWidget);
    expect(find.text('The codes match'), findsOneWidget);
    expect(find.text('Decline'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await stopNode(tester);
  });

  test('formatting matches v1', () {
    expect(fmtSize(0), '0 B');
    expect(fmtSize(1536), '1.5 KB');
    expect(fmtSize(9000000), '8.6 MB');
    expect(fmtSize(5 * 1024 * 1024 * 1024), '5.0 GB');
    expect(fmtEta(const Duration(seconds: 42)), 'about 42 s left');
    expect(fmtEta(const Duration(minutes: 7)), 'about 7 min left');
    expect(const FileProgress(bytes: 50, rate: 10, size: 100).eta, const Duration(seconds: 5));
  });
}
