import 'dart:async';
import 'dart:io';

import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'app/app.dart';
import 'app/providers.dart';
import 'data/database/database.dart';
import 'networking/discovery/beacon_discovery.dart';
import 'networking/discovery/discovery_service.dart';
import 'networking/discovery/mdns_discovery.dart';
import 'node/ferry_node.dart';
import 'platform/android_network.dart';
import 'platform/background.dart';
import 'platform/device_profile.dart';
import 'platform/secure_key_store.dart';
import 'platform/storage.dart';
import 'web_share/web_share_server.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  _configureLogging();

  final dataDir = await appDataDir();
  final db = FerryDatabase(driftDatabase(
    name: 'ferry',
    native: DriftNativeOptions(databaseDirectory: () async => Directory(dataDir)),
  ));
  final keys = await PlatformKeyStore.open(dataDir);
  final profile = await DeviceProfile.detect();

  final settings = NodeSettings(
    deviceName: await db.setting('device_name') ?? profile.defaultName,
    askBeforeReceiving: await db.setting('ask_before_receiving') == 'true',
    visible: await db.setting('visible') != 'false',
  );
  var receiveDir = await db.setting('receive_dir') ?? await defaultReceiveDir();

  final discoveries = <DiscoveryService>[
    MdnsDiscovery(),
    // iOS needs Apple's multicast entitlement for broadcast; unicast replies
    // and Bonjour still work without it.
    BeaconDiscovery(enableBroadcast: !Platform.isIOS),
  ];

  late final FerryNode node;
  if (Platform.isAndroid) {
    await AndroidNetwork.prepare(onNetworkChanged: () => node.networkChanged());
  }

  node = FerryNode(
    db: db,
    keyStore: keys,
    settings: settings,
    receiveDir: () => receiveDir,
    kind: profile.kind,
    platform: profile.platform,
    discoveries: discoveries,
    freeSpace: freeSpace,
  );
  await node.start();
  unawaited(cleanupOutgoingCopies(db));

  // Off at every start: browsers get in with a code that changes each time.
  final web = WebShareServer(
    receiveDir: () => receiveDir,
    deviceName: () => node.settings.deviceName,
    freeSpace: freeSpace,
  );
  final keeper = BackgroundKeeper(node: node, web: web, enabled: await db.setting('background') != 'false')..start();

  late final AppConfig config;
  config = AppConfig(
    receiveDir: receiveDir,
    keysInFile: keys.usingFileFallback,
    saveReceiveDir: (dir) async {
      receiveDir = p.normalize(dir);
      config.receiveDir = receiveDir;
      await db.setSetting('receive_dir', receiveDir);
    },
  );

  runApp(ProviderScope(
    overrides: [
      nodeProvider.overrideWithValue(node),
      appConfigProvider.overrideWithValue(config),
      webShareProvider.overrideWithValue(web),
      backgroundProvider.overrideWithValue(keeper),
    ],
    child: _Lifecycle(node: node, keeper: keeper, child: const FerryApp()),
  ));
}

/// Re-checks the network when the app returns to the foreground (phones pause
/// apps in the background and networks often change meanwhile), and lets the
/// background service start again if Android refused it in the background.
class _Lifecycle extends StatefulWidget {
  const _Lifecycle({required this.node, required this.keeper, required this.child});
  final FerryNode node;
  final BackgroundKeeper keeper;
  final Widget child;
  @override
  State<_Lifecycle> createState() => _LifecycleState();
}

class _LifecycleState extends State<_Lifecycle> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      widget.node.networkChanged();
      widget.keeper.resumed();
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

void _configureLogging() {
  Logger.root.level = Level.INFO;
  Logger.root.onRecord.listen((r) {
    // Never logs keys, pairing secrets or file contents: the engine only
    // logs ids, names and error descriptions.
    // ignore: avoid_print
    print('${r.time.toIso8601String()} ${r.level.name} [${r.loggerName}] ${r.message}${r.error != null ? ' — ${r.error}' : ''}');
  });
}
