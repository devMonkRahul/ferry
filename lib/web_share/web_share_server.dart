/// Web share: an HTTP server that lets any browser on the network send files
/// to this device and download files the user chose to share, without
/// installing Ferry.
///
/// Browsers can't speak Ferry's protocol (TLS with pinned device keys), so
/// this is plain HTTP on the local network, as in Ferry 1. To make up for it:
///  * it is off until the user turns it on, and is off again after a restart;
///  * a browser must first enter the 6-digit code this device shows. Wrong
///    codes are rate limited per address and overall. The code changes every
///    time the server starts;
///  * the session cookie is HttpOnly and SameSite=Strict, and every POST
///    needs a custom header and a same-origin Origin, so other websites can't
///    act for a logged-in browser;
///  * uploads get the same file-name sanitizing, folder confinement,
///    collision-safe naming and free-space check as Ferry transfers;
///  * downloads are always attachments (never rendered), and only files the
///    user shared can be downloaded.
///
/// Pure Dart (no Flutter), so it runs in tests.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import '../core/constants.dart';
import '../transfer_engine/file_names.dart';
import '../transfer_engine/transfer_manager.dart' show FreeSpaceProbe, newId;
import 'web_page.dart';

final _log = Logger('web');

int _now() => DateTime.now().millisecondsSinceEpoch;

/// A file the user offered to browsers.
class SharedFile {
  SharedFile({required this.path, required this.name, required this.size, this.relativeDir = const []})
      : id = newId(),
        addedAt = _now();

  final String id;
  final String path;
  final String name;
  final int size;
  final List<String> relativeDir; // from a shared folder
  final int addedAt;

  String get displayName => relativeDir.isEmpty ? name : '${relativeDir.join('/')}/$name';
}

enum WebDirection {
  /// A browser sent a file to this device.
  received,

  /// A browser downloaded a shared file.
  sent,
}

enum WebTransferStatus { active, done, failed }

/// One upload or download, for the screen (kept in memory only).
class WebTransfer {
  WebTransfer({required this.name, required this.direction, required this.client, required this.address, required this.size})
      : id = newId(),
        startedAt = _now();

  final String id;
  String name;
  final WebDirection direction;
  final String client; // "Chrome on Windows"
  final String address;
  final int size;
  final int startedAt;
  int bytes = 0;
  WebTransferStatus status = WebTransferStatus.active;

  /// Where a received file was saved.
  String? path;
  String? error;

  final _samples = <(int, int)>[]; // (ms, bytes)

  bool get active => status == WebTransferStatus.active;

  /// Bytes per second over the last few seconds, 0 when stalled.
  double get rate {
    if (_samples.length < 2) return 0;
    final (t0, b0) = _samples.first;
    final (t1, b1) = _samples.last;
    if (_now() - t1 > 3000 || t1 <= t0) return 0;
    return max(0, (b1 - b0) / ((t1 - t0) / 1000));
  }

  void _moved(int n) {
    bytes += n;
    final t = _now();
    if (_samples.isNotEmpty && t - _samples.last.$1 < 100) {
      _samples.last = (t, bytes);
    } else {
      _samples.add((t, bytes));
    }
    while (_samples.length > 2 && t - _samples.first.$1 > 4000) {
      _samples.removeAt(0);
    }
  }

  void _finish() => status = WebTransferStatus.done;

  void _fail(String message) {
    status = WebTransferStatus.failed;
    error = message;
  }
}

/// An HTTP error with a message the web page shows as is.
class _Refused implements Exception {
  const _Refused(this.status, this.message);
  final int status;
  final String message;
}

class WebShareServer {
  WebShareServer({
    required this.receiveDir,
    required this.deviceName,
    this.freeSpace,
    this.ports = preferredWebPorts,
    InternetAddress? bindAddress,
  }) : bindAddress = bindAddress ?? InternetAddress.anyIPv4;

  final String Function() receiveDir;
  final String Function() deviceName;
  final FreeSpaceProbe? freeSpace;
  final List<int> ports;
  final InternetAddress bindAddress;

  static const cookieName = 'ferry_web';

  /// Uploads are written here first, then moved into place when complete.
  /// Separate from the transfer engine's `.ferry-partial`, whose cleanup
  /// doesn't know about uploads.
  static const partialDirName = '.ferry-web-partial';
  static const maxActivity = 100;
  static const maxUploads = 8;
  static const maxFailuresPerAddress = 5;
  static const maxFailuresTotal = 30;
  static const failureWindow = Duration(minutes: 5);

  HttpServer? _server;
  String _code = '';
  final _tokens = <String>{};
  final _failures = <String, List<DateTime>>{};
  final _allFailures = <DateTime>[];
  final _shared = <String, SharedFile>{};
  final _activity = <WebTransfer>[];
  final _changes = StreamController<void>.broadcast();
  final _random = Random.secure();
  Timer? _notifyTimer;
  Timer? _progressTimer;
  int _uploads = 0;
  (int, int?)? _freeCache; // (ms, bytes)

  bool get running => _server != null;
  int get port => _server?.port ?? 0;

  /// What a browser must enter. Empty while the server is off.
  String get accessCode => _code;

  /// Browsers that entered the code since the server started.
  int get browsers => _tokens.length;

  List<SharedFile> get shared => List.unmodifiable(_shared.values);

  /// Uploads and downloads, oldest first.
  List<WebTransfer> get activity => List.unmodifiable(_activity);
  int get activeTransfers => _activity.where((t) => t.active).length;

  /// Fires (coalesced) when anything above changes, and a few times a second
  /// while files move.
  Stream<void> get changes => _changes.stream;

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  Future<void> start() async {
    if (_server != null) return;
    HttpServer? server;
    for (final port in ports) {
      try {
        server = await HttpServer.bind(bindAddress, port);
        break;
      } on SocketException {
        // Taken; try the next one.
      }
    }
    server ??= await HttpServer.bind(bindAddress, 0);
    server
      ..idleTimeout = const Duration(seconds: 30)
      ..defaultResponseHeaders.clear();
    await _cleanPartials();
    _code = _random.nextInt(1000000).toString().padLeft(6, '0');
    _tokens.clear();
    _failures.clear();
    _allFailures.clear();
    _server = server;
    server.listen(_handle, onError: (Object e) => _log.fine('Web share accept failed: $e'));
    _log.info('Web share on port ${server.port}');
    _notify();
  }

  /// Stops the server. Browsers must enter the new code next time, and
  /// uploads in progress are dropped (their partial files deleted).
  Future<void> stop() async {
    final server = _server;
    if (server == null) return;
    _server = null;
    _code = '';
    _tokens.clear();
    await server.close(force: true);
    _log.info('Web share stopped');
    _notify();
  }

  Future<void> dispose() async {
    await stop();
    _progressTimer?.cancel();
    _notifyTimer?.cancel();
    await _changes.close();
  }

  // ---------------------------------------------------------------------------
  // What the user shares
  // ---------------------------------------------------------------------------

  void share(Iterable<SharedFile> files) {
    for (final f in files) {
      _shared[f.id] = f;
    }
    _notify();
  }

  /// Stops sharing a file. Returns it, so the caller can delete a temporary
  /// copy it made for sharing.
  SharedFile? unshare(String id) {
    final f = _shared.remove(id);
    _notify();
    return f;
  }

  List<SharedFile> unshareAll() {
    final all = _shared.values.toList();
    _shared.clear();
    _notify();
    return all;
  }

  /// Forgets finished uploads and downloads (received files stay saved).
  void clearActivity() {
    _activity.removeWhere((t) => !t.active);
    _notify();
  }

  void _notify() {
    if (_notifyTimer != null || _changes.isClosed) return;
    _notifyTimer = Timer(const Duration(milliseconds: 100), () {
      _notifyTimer = null;
      if (!_changes.isClosed) _changes.add(null);
    });
  }

  void _begin(WebTransfer t) {
    _activity.add(t);
    if (_activity.length > maxActivity) {
      final oldest = _activity.indexWhere((x) => !x.active);
      if (oldest >= 0) _activity.removeAt(oldest);
    }
    _progressTimer ??= Timer.periodic(const Duration(milliseconds: 300), (_) {
      if (activeTransfers == 0) {
        _progressTimer?.cancel();
        _progressTimer = null;
      }
      _notify();
    });
    _notify();
  }

  // ---------------------------------------------------------------------------
  // HTTP
  // ---------------------------------------------------------------------------

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    final method = req.method;
    _baseHeaders(req.response);
    try {
      if (method == 'GET' || method == 'HEAD') {
        switch (path) {
          case '/' || '/index.html':
            return await _asset(req, webIndexHtml, 'text/html; charset=utf-8');
          case '/app.js':
            return await _asset(req, webAppJs, 'text/javascript; charset=utf-8');
          case '/app.css':
            return await _asset(req, webAppCss, 'text/css; charset=utf-8');
          case '/icon.svg':
            return await _asset(req, webIconSvg, 'image/svg+xml');
          case '/api/hello':
            return await _json(req, {'device': deviceName(), 'authed': _authorized(req)});
        }
      }
      if (method == 'POST' && !_sameOrigin(req)) throw const _Refused(403, 'Request refused.');
      if (method == 'POST' && path == '/api/login') return await _login(req);
      if (!_authorized(req)) throw _Refused(401, 'Enter the code shown on ${deviceName()} first.');
      if (method == 'GET' && path == '/api/state') return await _state(req);
      if (method == 'POST' && path == '/api/logout') {
        _tokens.remove(_token(req));
        req.response.cookies.add(_cookie('')..maxAge = 0);
        _notify();
        return await _json(req, {'ok': true});
      }
      if (method == 'POST' && path == '/api/upload') return await _upload(req);
      if ((method == 'GET' || method == 'HEAD') && path.startsWith('/dl/')) {
        return await _download(req, path.substring(4));
      }
      throw const _Refused(404, 'Not found.');
    } on _Refused catch (e) {
      await _error(req, e.status, e.message);
    } catch (e) {
      _log.fine('Web share: $method $path failed: $e');
      await _error(req, 500, 'Something went wrong on ${deviceName()}.');
    }
  }

  void _baseHeaders(HttpResponse res) {
    res.headers
      ..set('X-Content-Type-Options', 'nosniff')
      ..set('X-Frame-Options', 'DENY')
      ..set('Referrer-Policy', 'no-referrer')
      ..set(HttpHeaders.cacheControlHeader, 'no-store')
      ..set(
        'Content-Security-Policy',
        "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; "
            "form-action 'self'; base-uri 'none'; frame-ancestors 'none'",
      );
  }

  Future<void> _asset(HttpRequest req, String body, String type) async {
    final bytes = utf8.encode(body);
    final res = req.response;
    res.headers.set(HttpHeaders.contentTypeHeader, type);
    res.contentLength = bytes.length;
    if (req.method != 'HEAD') res.add(bytes);
    await res.close();
  }

  Future<void> _json(HttpRequest req, Object body, {int status = HttpStatus.ok}) async {
    final bytes = utf8.encode(jsonEncode(body));
    final res = req.response..statusCode = status;
    res.headers.contentType = ContentType.json;
    res.contentLength = bytes.length;
    res.add(bytes);
    await res.close();
  }

  /// Best effort: the connection may be gone, or the headers already sent.
  Future<void> _error(HttpRequest req, int status, String message) async {
    try {
      // A refused upload's body is never read; don't keep the connection.
      req.response.persistentConnection = false;
      await _json(req, {'error': message}, status: status);
    } catch (_) {
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  /// POSTs must come from Ferry's own page: a header other sites can't send
  /// without a CORS preflight (which this server never approves), and an
  /// Origin, when the browser sends one, that matches this server.
  bool _sameOrigin(HttpRequest req) {
    if (req.headers.value('x-ferry') != '1') return false;
    final origin = req.headers.value('origin');
    if (origin == null) return true;
    final host = req.headers.value(HttpHeaders.hostHeader);
    return host != null && origin == 'http://$host';
  }

  // ---------------------------------------------------------------------------
  // Access
  // ---------------------------------------------------------------------------

  /// Read by hand: other apps on this host may set cookies that dart:io's
  /// strict parser would reject.
  String? _token(HttpRequest req) {
    for (final header in req.headers[HttpHeaders.cookieHeader] ?? const <String>[]) {
      for (final part in header.split(';')) {
        final i = part.indexOf('=');
        if (i > 0 && part.substring(0, i).trim() == cookieName) return part.substring(i + 1).trim();
      }
    }
    return null;
  }

  bool _authorized(HttpRequest req) {
    final t = _token(req);
    return t != null && _tokens.contains(t);
  }

  Cookie _cookie(String value) => Cookie(cookieName, value)
    ..httpOnly = true
    ..path = '/'
    ..sameSite = SameSite.strict;

  String _address(HttpRequest req) => req.connectionInfo?.remoteAddress.address ?? 'unknown';

  bool _limited(String address) {
    final now = DateTime.now();
    bool old(DateTime t) => now.difference(t) > failureWindow;
    _allFailures.removeWhere(old);
    _failures.removeWhere((_, list) => (list..removeWhere(old)).isEmpty);
    return (_failures[address]?.length ?? 0) >= maxFailuresPerAddress || _allFailures.length >= maxFailuresTotal;
  }

  Future<void> _login(HttpRequest req) async {
    final address = _address(req);
    if (_limited(address)) throw const _Refused(429, 'Too many wrong codes. Wait a few minutes, then try again.');
    var code = '';
    try {
      final body = jsonDecode(await _readSmall(req));
      if (body is Map) code = '${body['code'] ?? ''}'.replaceAll(RegExp(r'\D'), '');
    } on FormatException {
      // Treated as a wrong code.
    }
    if (_code.isEmpty || !_sameCode(code, _code)) {
      final now = DateTime.now();
      (_failures[address] ??= []).add(now);
      _allFailures.add(now);
      _log.info('Wrong Web share code from $address');
      throw _Refused(403, 'That code isn’t right. Check the code on ${deviceName()}.');
    }
    final token = base64Url.encode(List<int>.generate(32, (_) => _random.nextInt(256))).replaceAll('=', '');
    _tokens.add(token);
    req.response.cookies.add(_cookie(token));
    _log.info('A browser at $address entered the Web share code');
    _notify();
    await _json(req, {'ok': true});
  }

  static bool _sameCode(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  Future<String> _readSmall(HttpRequest req, {int limit = 4096}) async {
    final b = BytesBuilder(copy: false);
    await for (final chunk in req) {
      b.add(chunk);
      if (b.length > limit) throw const _Refused(413, 'Request too large.');
    }
    return utf8.decode(b.takeBytes(), allowMalformed: true);
  }

  // ---------------------------------------------------------------------------
  // Files
  // ---------------------------------------------------------------------------

  Future<int?> _free({bool fresh = false}) async {
    final probe = freeSpace;
    if (probe == null) return null;
    final c = _freeCache;
    if (!fresh && c != null && _now() - c.$1 < 15000) return c.$2;
    int? v;
    try {
      v = await probe(receiveDir());
    } catch (_) {}
    _freeCache = (_now(), v);
    return v;
  }

  Future<void> _state(HttpRequest req) async {
    await _json(req, {
      'device': deviceName(),
      'free': await _free(),
      'files': [
        for (final f in _shared.values) {'id': f.id, 'name': f.displayName, 'size': f.size},
      ],
    });
  }

  /// `POST /api/upload?name=<file name>&dir=<a/b>` with the raw file as the
  /// body. Saved into the receive folder once complete.
  Future<void> _upload(HttpRequest req) async {
    final q = req.uri.queryParameters;
    final name = safeFileName(q['name']);
    final List<String> dirs;
    final String target;
    final root = receiveDir();
    try {
      dirs = safeRelativeDir([for (final c in (q['dir'] ?? '').split('/')) if (c.isNotEmpty) c]);
      target = resolveInside(root, dirs, name);
    } on FormatException catch (e) {
      throw _Refused(400, e.message);
    }
    final size = req.contentLength;
    if (size < 0) throw const _Refused(411, 'The browser didn’t say how big the file is.');
    if (size > maxFileSize) throw const _Refused(413, 'This file is too big.');
    if (_uploads >= maxUploads) throw const _Refused(503, 'Too many uploads at once. Try again in a moment.');
    final free = await _free(fresh: true);
    if (free != null && free - size < minFreeSpaceBytes) throw _Refused(507, 'Not enough space on ${deviceName()}.');

    final temp = File(p.join(root, partialDirName, '${newId()}.part'));
    final t = WebTransfer(
      name: [...dirs, name].join('/'),
      direction: WebDirection.received,
      client: describeBrowser(req.headers.value(HttpHeaders.userAgentHeader)),
      address: _address(req),
      size: size,
    );
    _uploads++;
    _begin(t);
    RandomAccessFile? raf;
    try {
      await temp.parent.create(recursive: true);
      raf = await temp.open(mode: FileMode.write);
      // `await for` pauses the request while each chunk is written, so
      // memory stays bounded however big the file is.
      await for (final chunk in req) {
        await raf.writeFrom(chunk);
        t._moved(chunk.length);
      }
      await raf.flush();
      await raf.close();
      raf = null;
      if (t.bytes != size) throw const _Refused(400, 'The upload was cut short.');
      await Directory(p.dirname(target)).create(recursive: true);
      // Picking the name and moving the file happen without a gap, so two
      // uploads with the same name can't pick the same one.
      final dest = uniquePath(p.dirname(target), name);
      try {
        temp.renameSync(dest);
      } on FileSystemException {
        await temp.copy(dest); // the receive folder spans file systems
        await temp.delete();
      }
      t
        ..path = dest
        ..name = [...dirs, p.basename(dest)].join('/')
        .._finish();
      _log.info('Received a file from ${t.client} at ${t.address}');
      await _json(req, {'ok': true, 'name': p.basename(dest)});
    } catch (e) {
      await raf?.close().catchError((_) {});
      try {
        if (await temp.exists()) await temp.delete();
      } catch (_) {}
      t._fail(e is _Refused ? e.message : 'The connection was lost.');
      if (e is _Refused) rethrow;
      throw const _Refused(400, 'The upload didn’t finish.');
    } finally {
      _uploads--;
      _notify();
    }
  }

  Future<void> _download(HttpRequest req, String id) async {
    final f = _shared[id];
    if (f == null) throw const _Refused(404, 'This file isn’t shared any more.');
    final file = File(f.path);
    final st = await file.stat();
    if (st.type != FileSystemEntityType.file) throw const _Refused(410, 'This file is no longer on the device.');
    final total = st.size;
    final res = req.response;

    // One byte range, so browsers can resume a download. Anything else gets
    // the whole file, which RFC 9110 allows.
    var start = 0;
    var end = total - 1;
    var partial = false;
    final m = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(req.headers.value(HttpHeaders.rangeHeader)?.trim() ?? '');
    if (m != null && total > 0) {
      final a = int.tryParse(m[1]!);
      final b = int.tryParse(m[2]!);
      if (m[1]!.isEmpty && b != null) {
        start = max(0, total - b); // the last b bytes
        partial = true;
      } else if (a != null && (m[2]!.isEmpty || b != null)) {
        start = a;
        if (b != null) end = min(end, b);
        partial = true;
      }
      if (partial && (start > end || start >= total)) {
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
        throw const _Refused(416, 'Range not satisfiable.');
      }
    }
    final length = total == 0 ? 0 : end - start + 1;

    res.statusCode = partial ? HttpStatus.partialContent : HttpStatus.ok;
    res.headers
      ..contentType = ContentType.binary
      ..set('Content-Disposition', contentDisposition(f.name))
      ..set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..set(HttpHeaders.lastModifiedHeader, HttpDate.format(st.modified));
    if (partial) res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$total');
    res.contentLength = length;
    if (req.method == 'HEAD') return await res.close();

    final t = WebTransfer(
      name: f.displayName,
      direction: WebDirection.sent,
      client: describeBrowser(req.headers.value(HttpHeaders.userAgentHeader)),
      address: _address(req),
      size: length,
    );
    _begin(t);
    try {
      await res.addStream(file.openRead(start, start + length).map((chunk) {
        t._moved(chunk.length);
        return chunk;
      }));
      await res.close();
      if (t.bytes != length) throw const HttpException('cut short');
      t._finish();
    } catch (_) {
      // The headers are out, so there's nothing to tell the browser.
      t._fail('The download stopped.');
      try {
        await res.close();
      } catch (_) {}
    } finally {
      _notify();
    }
  }

  Future<void> _cleanPartials() async {
    try {
      final dir = Directory(p.join(receiveDir(), partialDirName));
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (e) {
      _log.fine('Could not remove old partial uploads: $e');
    }
  }
}

/// `attachment` with an ASCII fallback and the exact UTF-8 name (RFC 6266).
String contentDisposition(String name) {
  final ascii = name.replaceAll(RegExp(r'[^\x20-\x7e]|["\\]'), '_');
  final exact = Uri.encodeComponent(name).replaceAllMapped(
    RegExp(r"[!'()*]"),
    (m) => '%${m[0]!.codeUnitAt(0).toRadixString(16).toUpperCase()}',
  );
  return "attachment; filename=\"$ascii\"; filename*=UTF-8''$exact";
}

/// "Chrome on Windows", from a User-Agent header. Only for showing people
/// which browser did what; never for decisions.
String describeBrowser(String? userAgent) {
  final ua = userAgent ?? '';
  final browser = ua.contains('Edg/') || ua.contains('EdgA/') || ua.contains('EdgiOS/')
      ? 'Edge'
      : ua.contains('OPR/') || ua.contains('Opera')
          ? 'Opera'
          : ua.contains('SamsungBrowser/')
              ? 'Samsung Internet'
              : ua.contains('Firefox/') || ua.contains('FxiOS/')
                  ? 'Firefox'
                  : ua.contains('Chrome/') || ua.contains('CriOS/')
                      ? 'Chrome'
                      : ua.contains('Safari/')
                          ? 'Safari'
                          : null;
  final os = ua.contains('iPhone')
      ? 'iPhone'
      : ua.contains('iPad')
          ? 'iPad'
          : ua.contains('Android')
              ? 'Android'
              : ua.contains('Windows')
                  ? 'Windows'
                  : ua.contains('CrOS')
                      ? 'ChromeOS'
                      : ua.contains('Macintosh') || ua.contains('Mac OS X')
                          ? 'Mac'
                          : ua.contains('Linux')
                              ? 'Linux'
                              : null;
  if (browser == null) return os == null ? 'A browser' : 'A browser on $os';
  return os == null ? browser : '$browser on $os';
}
