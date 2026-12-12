import 'dart:async';
import 'dart:io';

import 'package:wakelock_plus/wakelock_plus.dart';

import '../domain/models.dart';
import '../networking/discovery/network_info.dart';
import '../node/ferry_node.dart';
import '../web_share/web_share_server.dart';
import 'android_network.dart';
import 'device_profile.dart';

/// What Ferry is doing, as far as staying awake is concerned.
class BackgroundStatus {
  const BackgroundStatus({required this.keepAlive, required this.busy, required this.title, required this.text});

  /// Something breaks if Android freezes Ferry now: a paired device is
  /// connected, files are moving, or Web share is on.
  final bool keepAlive;

  /// Bytes are moving: keep the CPU and Wi-Fi at full speed.
  final bool busy;

  /// The background notification.
  final String title;
  final String text;
}

/// Decides [BackgroundStatus] from what the node and Web share report.
BackgroundStatus describeBackground({
  required List<String> connected,
  required Iterable<FileProgress> files,
  required bool webOn,
  String? webAddress,
  int webTransfers = 0,
}) {
  final live = files.toList();
  final busy = live.any((f) => f.rate > 0) || webTransfers > 0;
  final keepAlive = connected.isNotEmpty || webOn || busy;
  String devices() => connected.length == 1 ? connected.first : '${connected.length} devices';
  String plural(int n, String word) => '$n $word${n == 1 ? '' : 's'}';

  final String title;
  if (live.isNotEmpty && busy) {
    final total = live.fold<int>(0, (s, f) => s + f.size);
    final done = live.fold<int>(0, (s, f) => s + f.bytes);
    title = 'Moving ${plural(live.length, 'file')}${total > 0 ? ' · ${(done * 100 / total).floor()}%' : ''}';
  } else if (webTransfers > 0) {
    title = 'Web share: ${plural(webTransfers, 'transfer')}';
  } else if (connected.isNotEmpty) {
    title = 'Connected to ${devices()}';
  } else if (webOn) {
    title = 'Web share is on';
  } else {
    title = 'Ferry';
  }

  final parts = [
    if (connected.isNotEmpty && !title.startsWith('Connected')) 'Connected to ${devices()}',
    if (webOn && webAddress != null) 'Web share at $webAddress',
  ];
  final text = parts.isNotEmpty
      ? parts.join(' · ')
      : keepAlive
          ? 'Keeps working while you use other apps.'
          : 'Waiting for your devices to come back.';
  return BackgroundStatus(keepAlive: keepAlive, busy: busy, title: title, text: text);
}

/// Keeps Ferry working when it is not on screen.
///
/// * While bytes move (Ferry transfers or Web share): keeps the screen on
///   while Ferry is in front (phones), and on Android holds Wi-Fi locks and a
///   CPU wake lock, so transfers keep their speed with the screen off.
/// * On Android, runs a foreground service with a notification while
///   something needs Ferry ([BackgroundStatus.keepAlive]). Without it Android
///   freezes Ferry soon after it leaves the screen, and paired devices drop
///   the silent connection. After the last reason goes away it lingers a
///   while, so a connection that drops (say, Wi-Fi roaming) can come back.
///
/// iOS gives apps no equivalent; there Ferry resumes when it is opened again.
class BackgroundKeeper {
  BackgroundKeeper({required this.node, required this.web, required this._enabled, this.linger = const Duration(minutes: 2)});

  final FerryNode node;
  final WebShareServer web;
  final Duration linger;

  bool _enabled;

  /// The user's choice (Settings): keep connections when Ferry is closed.
  bool get enabled => _enabled;

  final _subs = <StreamSubscription<Object?>>[];
  List<PeerView> _peers = const [];
  Map<String, FileProgress> _progress = const {};
  String? _webAddress;
  int _webPort = 0;

  bool _busy = false;
  Timer? _renewLocks;

  bool _serviceOn = false;
  int _generation = 0;
  DateTime? _refusedAt;
  Timer? _lingerTimer;
  Timer? _throttle;
  BackgroundStatus? _pending;
  (String, String)? _shown;

  void start() {
    _peers = node.peersNow;
    _progress = node.transfers.progressSnapshot;
    _subs
      ..add(node.peers.listen((p) {
        _peers = p;
        _update();
      }))
      ..add(node.transfers.progress.listen((p) {
        _progress = p;
        _update();
      }))
      ..add(web.changes.listen((_) {
        _webChanged();
        _update();
      }));
    _update();
  }

  Future<void> dispose() async {
    for (final s in _subs) {
      await s.cancel();
    }
    _lingerTimer?.cancel();
    _throttle?.cancel();
    _renewLocks?.cancel();
    _setBusy(false);
    _stopService();
  }

  void setEnabled(bool on) {
    _enabled = on;
    _update();
  }

  /// Ferry is back on screen, where Android allows starting the service.
  void resumed() {
    _refusedAt = null;
    _update();
  }

  void _webChanged() {
    if (!web.running) {
      _webAddress = null;
      _webPort = 0;
      return;
    }
    if (web.port == _webPort) return;
    _webPort = web.port;
    localNetworks().then((nets) {
      if (!web.running || web.port != _webPort) return;
      _webAddress = nets.isEmpty ? null : 'http://${nets.first.address.address}:${web.port}';
      _update();
    });
  }

  void _update() {
    final s = describeBackground(
      connected: [for (final p in _peers) if (p.ready) p.name],
      files: _progress.values,
      webOn: web.running,
      webAddress: _webAddress,
      webTransfers: web.activeTransfers,
    );
    _setBusy(s.busy);
    if (!Platform.isAndroid) return;
    if (!_enabled) {
      _lingerTimer?.cancel();
      _lingerTimer = null;
      _stopService();
    } else if (s.keepAlive) {
      _lingerTimer?.cancel();
      _lingerTimer = null;
      _show(s);
    } else if (_serviceOn) {
      _lingerTimer ??= Timer(linger, () {
        _lingerTimer = null;
        _stopService();
      });
      _show(s);
    }
  }

  void _setBusy(bool busy) {
    if (busy == _busy) return;
    _busy = busy;
    // Keeps the screen on while Ferry is in front. Off screen, the locks
    // below (Android) keep the transfer going.
    if (DeviceProfile.isMobile) WakelockPlus.toggle(enable: busy).ignore();
    AndroidNetwork.setHighPerformance(busy).ignore();
    _renewLocks?.cancel();
    _renewLocks = !busy
        ? null
        : Timer.periodic(const Duration(minutes: 20), (_) => AndroidNetwork.setHighPerformance(true).ignore());
  }

  /// Notification updates at most once a second (progress changes 5 times
  /// a second).
  void _show(BackgroundStatus s) {
    _pending = s;
    if (_throttle == null) _flush();
  }

  void _flush() {
    final s = _pending;
    _pending = null;
    if (s == null) return;
    _throttle = Timer(const Duration(seconds: 1), () {
      _throttle = null;
      _flush();
    });
    if (_serviceOn && _shown == (s.title, s.text)) return;
    final refused = _refusedAt;
    if (!_serviceOn && refused != null && DateTime.now().difference(refused) < const Duration(seconds: 30)) return;
    _shown = (s.title, s.text);
    _call(true, s);
  }

  void _stopService() {
    _pending = null;
    if (!_serviceOn) return;
    _shown = null;
    _call(false, null);
  }

  /// Platform calls are handled in order; only the latest result counts.
  void _call(bool on, BackgroundStatus? s) {
    final generation = ++_generation;
    _serviceOn = on;
    AndroidNetwork.setKeepAlive(on: on, title: s?.title ?? 'Ferry', text: s?.text ?? '').then((running) {
      if (generation != _generation) return;
      _serviceOn = running;
      if (on && !running) {
        // Usually: Ferry is already in the background (Android 12+). Try
        // again when it is back on screen, or in a while.
        _refusedAt = DateTime.now();
        _shown = null;
      }
    });
  }
}
