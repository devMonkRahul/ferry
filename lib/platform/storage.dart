import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../data/database/database.dart';
import '../domain/models.dart';
import '../transfer_engine/file_names.dart';
import '../transfer_engine/transfer_manager.dart' show newId;
import 'device_profile.dart';

final _log = Logger('storage');

/// Where Ferry keeps its own data (database, partial-transfer bookkeeping).
Future<String> appDataDir() async => (await getApplicationSupportDirectory()).path;

/// Where received files go unless the user picks another folder.
///
/// * Desktop: ~/Downloads/Ferry (as in v1).
/// * Android: the shared Download/Ferry folder, which apps may create files
///   in without storage permission on Android 11+. Falls back to the app's
///   external files folder.
/// * iOS: the app's Documents folder, which the Files app shows under
///   "On My iPhone › Ferry" (UIFileSharingEnabled).
Future<String> defaultReceiveDir() async {
  if (DeviceProfile.isDesktop) {
    final downloads = await getDownloadsDirectory();
    final base = downloads ?? Directory(p.join(Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.', 'Downloads'));
    return p.join(base.path, 'Ferry');
  }
  if (Platform.isAndroid) {
    final shared = Directory('/storage/emulated/0/Download/Ferry');
    try {
      await shared.create(recursive: true);
      final probe = File(p.join(shared.path, '.ferry-write-test'));
      await probe.writeAsString('ok');
      await probe.delete();
      return shared.path;
    } catch (e) {
      _log.warning('Shared Download folder not writable ($e); using app storage');
      final ext = await getExternalStorageDirectory();
      return p.join((ext ?? await getApplicationDocumentsDirectory()).path, 'Ferry');
    }
  }
  return (await getApplicationDocumentsDirectory()).path;
}

/// Free bytes at [dir], or null when the platform cannot say (the transfer
/// engine then relies on catching "disk full" while writing).
Future<int?> freeSpace(String dir) async {
  try {
    await Directory(dir).create(recursive: true);
    if (Platform.isLinux || Platform.isMacOS || Platform.isAndroid) {
      final r = await Process.run('df', ['-Pk', dir]).timeout(const Duration(seconds: 3));
      final lines = '${r.stdout}'.trim().split('\n');
      if (lines.length < 2) return null;
      final cols = lines.last.trim().split(RegExp(r'\s+'));
      return int.parse(cols[3]) * 1024;
    }
    if (Platform.isWindows) {
      final drive = p.rootPrefix(p.absolute(dir)).replaceAll(r'\', '');
      final r = await Process.run('powershell', [
        '-NoProfile',
        '-Command',
        "(Get-CimInstance Win32_LogicalDisk -Filter \"DeviceID='$drive'\").FreeSpace",
      ]).timeout(const Duration(seconds: 6));
      return int.tryParse('${r.stdout}'.trim());
    }
  } catch (e) {
    _log.fine('Free space unknown for $dir: $e');
  }
  return null;
}

/// Folder for streamed copies of picked files that have no file path
/// (Android content:// URIs). Copies are removed once nothing needs them.
Future<Directory> outgoingCopiesDir() async =>
    Directory(p.join((await getTemporaryDirectory()).path, 'ferry-outgoing'));

/// Turns picker results into [SendSource]s. Files with a real path are used
/// in place; others are copied with bounded memory so that sending can seek
/// and resume.
Future<List<SendSource>> sourcesFromPicked(List<PlatformFile> picked) async {
  final out = <SendSource>[];
  for (final f in picked) {
    final path = f.path;
    if (path != null && await File(path).exists()) {
      out.add(await sourceFromPath(path));
      continue;
    }
    final dir = Directory(p.join((await outgoingCopiesDir()).path, newId()));
    await dir.create(recursive: true);
    final copy = File(p.join(dir.path, safeFileName(f.name)));
    final sink = copy.openWrite();
    await sink.addStream(f.readAsByteStream()); // streamed, never whole-file
    await sink.close();
    out.add(await sourceFromPath(copy.path, name: f.name));
  }
  return out;
}

Future<SendSource> sourceFromPath(String path, {String? name, List<String> relativeDir = const []}) async {
  final st = await File(path).stat();
  return SendSource(
    path: path,
    name: name ?? p.basename(path),
    size: st.size,
    modifiedMs: st.modified.millisecondsSinceEpoch,
    relativeDir: relativeDir,
  );
}

/// Files and folders dropped on the window. Folders keep their structure.
Future<List<SendSource>> sourcesFromDrop(List<DropItem> items) => sourcesFromPaths([for (final i in items) i.path]);

/// Local files and folders (recursively, keeping folder structure).
Future<List<SendSource>> sourcesFromPaths(List<String> paths) async {
  final out = <SendSource>[];
  Future<void> walkDir(Directory dir, List<String> prefix) async {
    await for (final e in dir.list(followLinks: false)) {
      final name = p.basename(e.path);
      if (e is File) {
        out.add(await sourceFromPath(e.path, relativeDir: prefix));
      } else if (e is Directory && prefix.length < 30) {
        await walkDir(e, [...prefix, name]);
      }
    }
  }

  for (final path in paths) {
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type == FileSystemEntityType.directory) {
      await walkDir(Directory(path), [p.basename(path)]);
    } else if (type == FileSystemEntityType.file) {
      out.add(await sourceFromPath(path));
    }
  }
  return out;
}

/// Deletes one streamed copy made by [sourcesFromPicked] once nothing needs
/// it (say, a file no longer shared with browsers). Leaves other paths alone.
Future<void> deleteOutgoingCopy(String path) async {
  try {
    final root = (await outgoingCopiesDir()).path;
    if (!p.isWithin(root, path)) return;
    await Directory(p.dirname(path)).delete(recursive: true);
  } catch (e) {
    _log.fine('Could not delete the copy of $path: $e');
  }
}

/// Deletes streamed copies no unfinished transfer refers to.
Future<void> cleanupOutgoingCopies(FerryDatabase db) async {
  try {
    final root = await outgoingCopiesDir();
    if (!await root.exists()) return;
    final rows = await db.customSelect(
      "SELECT f.source_path FROM transfer_files f JOIN transfers t ON t.id = f.transfer_id "
      "WHERE t.direction = 'send' AND f.status NOT IN ('done', 'failed', 'cancelled', 'rejected')",
    ).get();
    final keep = {for (final r in rows) p.dirname(r.read<String?>('source_path') ?? '')};
    await for (final d in root.list()) {
      if (d is Directory && !keep.contains(d.path)) await d.delete(recursive: true);
    }
  } catch (e) {
    _log.fine('Cleanup of outgoing copies failed: $e');
  }
}
