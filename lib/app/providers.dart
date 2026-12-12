import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/database/database.dart';
import '../domain/models.dart';
import '../node/ferry_node.dart';
import '../platform/background.dart';
import '../web_share/web_share_server.dart';

/// Things the app shell knows that the engine does not.
class AppConfig {
  AppConfig({
    required this.receiveDir,
    required this.keysInFile,
    required this.saveReceiveDir,
  });

  String receiveDir;
  final bool keysInFile; // secure storage unavailable (shown in Settings)
  final Future<void> Function(String dir) saveReceiveDir;
}

final nodeProvider = Provider<FerryNode>((ref) => throw UnimplementedError('overridden in main'));
final appConfigProvider = Provider<AppConfig>((ref) => throw UnimplementedError('overridden in main'));
final webShareProvider = Provider<WebShareServer>((ref) => throw UnimplementedError('overridden in main'));
final backgroundProvider = Provider<BackgroundKeeper>((ref) => throw UnimplementedError('overridden in main'));

Stream<T> _seeded<T>(T first, Stream<T> rest) async* {
  yield first;
  yield* rest;
}

final peersProvider = StreamProvider<List<PeerView>>((ref) {
  final node = ref.watch(nodeProvider);
  return _seeded(node.peersNow, node.peers);
});

final peerProvider = Provider.family<PeerView?, String>((ref, id) {
  final peers = ref.watch(peersProvider).value ?? const [];
  for (final p in peers) {
    if (p.deviceId == id) return p;
  }
  return null;
});

final progressProvider = StreamProvider<Map<String, FileProgress>>((ref) {
  final node = ref.watch(nodeProvider);
  return _seeded(node.transfers.progressSnapshot, node.transfers.progress);
});

/// A new value whenever Web share changes (on/off, shared files, progress).
/// Widgets watch it and read the details from [webShareProvider].
final webShareStateProvider = StreamProvider<int>((ref) {
  final web = ref.watch(webShareProvider);
  var version = 0;
  return _seeded(version, web.changes.map((_) => ++version));
});

/// One entry in a conversation with a device: a file or a note.
sealed class FeedItem {
  const FeedItem();
  int get createdAt;
  String get id;
  bool get mine;
}

class FileItem extends FeedItem {
  const FileItem(this.row);
  final FileWithTransfer row;
  TransferFileRow get file => row.file;
  @override
  int get createdAt => row.file.createdAt;
  @override
  String get id => row.file.id;
  @override
  bool get mine => row.transfer.direction == Direction.send;
}

class NoteItem extends FeedItem {
  const NoteItem(this.note);
  final NoteRow note;
  @override
  int get createdAt => note.createdAt;
  @override
  String get id => note.id;
  @override
  bool get mine => note.direction == Direction.send;
}

final feedProvider = StreamProvider.family<List<FeedItem>, String>((ref, deviceId) {
  final db = ref.watch(nodeProvider).db;
  final controller = StreamController<List<FeedItem>>();
  List<FileWithTransfer>? files;
  List<NoteRow>? notes;
  void emit() {
    if (files == null || notes == null) return;
    final items = <FeedItem>[...files!.map(FileItem.new), ...notes!.map(NoteItem.new)]
      ..sort((a, b) {
        final c = a.createdAt.compareTo(b.createdAt);
        return c != 0 ? c : a.id.compareTo(b.id);
      });
    controller.add(items);
  }

  final s1 = db.watchFiles(deviceId: deviceId).listen((v) {
    files = v;
    emit();
  });
  final s2 = db.watchNotes(deviceId: deviceId).listen((v) {
    notes = v;
    emit();
  });
  ref.onDispose(() {
    s1.cancel();
    s2.cancel();
    controller.close();
  });
  return controller.stream;
});

final historyProvider = StreamProvider<List<FileWithTransfer>>((ref) {
  return ref.watch(nodeProvider).db.watchFiles();
});

final devicesByIdProvider = StreamProvider<Map<String, DeviceRow>>((ref) {
  return ref.watch(nodeProvider).db.watchDevices().map((rows) => {for (final r in rows) r.id: r});
});
