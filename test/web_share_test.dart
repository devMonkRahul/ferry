import 'dart:convert';
import 'dart:io';

import 'package:ferry/web_share/web_share_server.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'helpers.dart' show waitFor;

class _Res {
  _Res(this.status, this.headers, this.body, this.cookies);
  final int status;
  final HttpHeaders headers;
  final List<int> body;
  final List<Cookie> cookies;
  String get text => utf8.decode(body);
  Map<String, Object?> get json => jsonDecode(text) as Map<String, Object?>;
}

void main() {
  late Directory dir;
  late String inbox;
  late WebShareServer web;
  int? free;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('ferry-web-');
    inbox = p.join(dir.path, 'inbox');
    free = null;
    web = WebShareServer(
      receiveDir: () => inbox,
      deviceName: () => 'Rahul’s laptop',
      freeSpace: (_) async => free,
      bindAddress: InternetAddress.loopbackIPv4,
      ports: const [],
    );
    await web.start();
  });

  tearDown(() async {
    await web.dispose();
    await dir.delete(recursive: true);
  });

  Future<_Res> call(String method, String path, {String? cookie, List<int>? body, Map<String, String> headers = const {}}) async {
    final client = HttpClient();
    try {
      final req = await client.openUrl(method, Uri.parse('http://127.0.0.1:${web.port}$path'));
      headers.forEach(req.headers.set);
      if (cookie != null) req.headers.set(HttpHeaders.cookieHeader, cookie);
      if (body != null) {
        req.contentLength = body.length;
        req.add(body);
      }
      final res = await req.close();
      final bytes = await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
      return _Res(res.statusCode, res.headers, bytes, res.cookies);
    } finally {
      client.close(force: true);
    }
  }

  const ferry = {'x-ferry': '1'};

  Future<_Res> login(String code) => call('POST', '/api/login',
      headers: {...ferry, 'content-type': 'application/json'}, body: utf8.encode(jsonEncode({'code': code})));

  Future<String> signIn() async {
    final r = await login(web.accessCode);
    expect(r.status, 200, reason: r.text);
    final c = r.cookies.singleWhere((c) => c.name == WebShareServer.cookieName);
    return '${c.name}=${c.value}';
  }

  Future<_Res> upload(String cookie, String name, List<int> bytes, {String? dirs}) {
    final q = Uri(queryParameters: {'name': name, 'dir': ?dirs}).query;
    return call('POST', '/api/upload?$q', cookie: cookie, headers: ferry, body: bytes);
  }

  String wrongCode() => web.accessCode == '000000' ? '111111' : '000000';

  test('the page loads without the code; nothing else does', () async {
    final page = await call('GET', '/');
    expect(page.status, 200);
    expect(page.headers.contentType?.mimeType, 'text/html');
    expect(page.headers.value('content-security-policy'), contains("script-src 'self'"));
    expect(page.headers.value('x-frame-options'), 'DENY');
    expect((await call('GET', '/app.js')).status, 200);
    expect((await call('GET', '/app.css')).status, 200);

    final hello = await call('GET', '/api/hello');
    expect(hello.json, {'device': 'Rahul’s laptop', 'authed': false});

    expect((await call('GET', '/api/state')).status, 401);
    expect((await upload('ferry_web=guess', 'a.txt', [1, 2, 3])).status, 401);
    expect((await call('GET', '/dl/anything')).status, 401);
    expect(await Directory(inbox).exists(), isFalse);
  });

  test('the right code gets an HttpOnly, SameSite=Strict cookie; wrong codes are rate limited', () async {
    final ok = await login(web.accessCode);
    expect(ok.status, 200);
    final setCookie = ok.headers[HttpHeaders.setCookieHeader]!.join();
    expect(setCookie, contains('HttpOnly'));
    expect(setCookie.toLowerCase(), contains('samesite=strict'));
    final cookie = '${WebShareServer.cookieName}=${ok.cookies.single.value}';
    expect((await call('GET', '/api/hello', cookie: cookie)).json['authed'], isTrue);
    expect(web.browsers, 1);

    for (var i = 0; i < WebShareServer.maxFailuresPerAddress; i++) {
      final r = await login(wrongCode());
      expect(r.status, 403);
      expect(r.json['error'], contains('isn’t right'));
    }
    // Even the right code now waits out the window.
    expect((await login(web.accessCode)).status, 429);
    // Browsers already in stay in.
    expect((await call('GET', '/api/state', cookie: cookie)).status, 200);
  });

  test('POSTs need Ferry’s header and, when sent, a matching Origin', () async {
    final body = utf8.encode(jsonEncode({'code': web.accessCode}));
    expect((await call('POST', '/api/login', body: body)).status, 403);
    expect(
      (await call('POST', '/api/login', body: body, headers: {...ferry, 'origin': 'http://evil.example'})).status,
      403,
    );
    expect(
      (await call('POST', '/api/login', body: body, headers: {...ferry, 'origin': 'http://127.0.0.1:${web.port}'})).status,
      200,
    );
  });

  test('uploads land in the receive folder with safe, unique names, folders kept', () async {
    final cookie = await signIn();
    final r1 = await upload(cookie, 'notes.txt', utf8.encode('first'));
    expect(r1.status, 200, reason: r1.text);
    expect(r1.json['name'], 'notes.txt');
    final r2 = await upload(cookie, 'notes.txt', utf8.encode('second'));
    expect(r2.json['name'], 'notes (1).txt');
    expect(await File(p.join(inbox, 'notes.txt')).readAsString(), 'first');
    expect(await File(p.join(inbox, 'notes (1).txt')).readAsString(), 'second');

    // A name can't choose a folder.
    final evil = await upload(cookie, '../../evil.sh', [1, 2, 3]);
    expect(evil.status, 200);
    expect(evil.json['name'], 'evil.sh');
    expect(await File(p.join(inbox, 'evil.sh')).exists(), isTrue);
    expect(await File(p.join(dir.path, 'evil.sh')).exists(), isFalse);

    // Folder uploads keep their structure, inside the receive folder only.
    expect((await upload(cookie, 'day1.jpg', [9, 9], dirs: 'Trip/Day 1')).status, 200);
    expect(await File(p.join(inbox, 'Trip', 'Day 1', 'day1.jpg')).readAsBytes(), [9, 9]);
    final escape = await upload(cookie, 'x.txt', [1], dirs: '../outside');
    expect(escape.status, 400);
    expect(await Directory(p.join(dir.path, 'outside')).exists(), isFalse);

    // Empty files work too.
    expect((await upload(cookie, 'empty.bin', const [])).status, 200);
    expect(await File(p.join(inbox, 'empty.bin')).length(), 0);

    final received = web.activity.where((t) => t.direction == WebDirection.received).toList();
    expect(received.where((t) => t.status == WebTransferStatus.done), hasLength(5));
    expect(received.first.path, p.join(inbox, 'notes.txt'));
    expect(received.first.client, 'A browser');
    expect(await Directory(p.join(inbox, WebShareServer.partialDirName)).list().isEmpty, isTrue);
  });

  test('a file that would fill the disk is refused before anything is written', () async {
    final cookie = await signIn();
    free = 64 * 1024 * 1024 + 10; // the reserve, plus 10 bytes
    final r = await upload(cookie, 'big.bin', List.filled(100, 1));
    expect(r.status, 507);
    expect(r.json['error'], contains('Not enough space on Rahul’s laptop'));
    expect(await File(p.join(inbox, 'big.bin')).exists(), isFalse);
    expect((await upload(cookie, 'small.bin', List.filled(5, 1))).status, 200);
  });

  test('an upload cut short leaves nothing behind', () async {
    final cookie = await signIn();
    final s = await Socket.connect(InternetAddress.loopbackIPv4, web.port);
    s.write('POST /api/upload?name=big.bin HTTP/1.1\r\n'
        'Host: 127.0.0.1:${web.port}\r\n'
        'X-Ferry: 1\r\n'
        'Cookie: $cookie\r\n'
        'Content-Length: 1000000\r\n\r\n');
    s.add(List.filled(4000, 7));
    await s.flush();
    await waitFor(() => web.activity.isNotEmpty && web.activity.last.bytes == 4000, what: 'partial upload');
    expect(web.activeTransfers, 1);
    s.destroy();
    await waitFor(() => web.activity.last.status == WebTransferStatus.failed, what: 'upload marked failed');
    expect(web.activeTransfers, 0);
    expect(await File(p.join(inbox, 'big.bin')).exists(), isFalse);
    expect(await Directory(p.join(inbox, WebShareServer.partialDirName)).list().isEmpty, isTrue);
  });

  test('shared files download whole or by range, as attachments; nothing else can be downloaded', () async {
    final cookie = await signIn();
    final src = File(p.join(dir.path, 'Résumé "final".txt'));
    await src.writeAsString('0123456789abcdef');
    final f = SharedFile(path: src.path, name: p.basename(src.path), size: 16);
    web.share([f]);

    final state = (await call('GET', '/api/state', cookie: cookie)).json;
    expect(state['files'], [
      {'id': f.id, 'name': 'Résumé "final".txt', 'size': 16},
    ]);

    final whole = await call('GET', '/dl/${f.id}', cookie: cookie);
    expect(whole.status, 200);
    expect(whole.text, '0123456789abcdef');
    expect(whole.headers.contentType?.mimeType, 'application/octet-stream');
    final disposition = whole.headers.value('content-disposition')!;
    expect(disposition, startsWith('attachment; filename="R_sum_ _final_.txt"'));
    expect(disposition, contains("filename*=UTF-8''R%C3%A9sum%C3%A9%20%22final%22.txt"));

    final mid = await call('GET', '/dl/${f.id}', cookie: cookie, headers: {'range': 'bytes=10-13'});
    expect(mid.status, 206);
    expect(mid.text, 'abcd');
    expect(mid.headers.value('content-range'), 'bytes 10-13/16');
    final tail = await call('GET', '/dl/${f.id}', cookie: cookie, headers: {'range': 'bytes=-3'});
    expect(tail.text, 'def');
    final open = await call('GET', '/dl/${f.id}', cookie: cookie, headers: {'range': 'bytes=14-'});
    expect(open.text, 'ef');
    final beyond = await call('GET', '/dl/${f.id}', cookie: cookie, headers: {'range': 'bytes=99-'});
    expect(beyond.status, 416);
    expect(beyond.headers.value('content-range'), 'bytes */16');

    await waitFor(() => web.activity.where((t) => t.direction == WebDirection.sent && !t.active).length == 4,
        what: 'downloads recorded');
    expect(web.activity.where((t) => t.direction == WebDirection.sent).every((t) => t.status == WebTransferStatus.done),
        isTrue);

    expect((await call('GET', '/dl/0123456789abcdef01234567', cookie: cookie)).status, 404);
    web.unshare(f.id);
    expect((await call('GET', '/dl/${f.id}', cookie: cookie)).status, 404);
  });

  test('turning Web share off signs every browser out and refuses connections', () async {
    final cookie = await signIn();
    final port = web.port;
    await web.stop();
    expect(web.running, isFalse);
    expect(web.accessCode, isEmpty);
    await expectLater(Socket.connect(InternetAddress.loopbackIPv4, port), throwsA(isA<SocketException>()));
    await web.start();
    expect(web.accessCode, matches(RegExp(r'^\d{6}$')));
    expect((await call('GET', '/api/state', cookie: cookie)).status, 401);
    expect(web.browsers, 0);
  });

  test('a port that is taken is skipped', () async {
    final taken = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final other = WebShareServer(
      receiveDir: () => inbox,
      deviceName: () => 'x',
      bindAddress: InternetAddress.loopbackIPv4,
      ports: [taken.port],
    );
    try {
      await other.start();
      expect(other.port, isNot(taken.port));
      expect(other.running, isTrue);
    } finally {
      await other.dispose();
      await taken.close();
    }
  });

  test('browsers are described by name, never trusted by it', () {
    expect(
      describeBrowser('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) '
          'Chrome/131.0.0.0 Safari/537.36'),
      'Chrome on Windows',
    );
    expect(
      describeBrowser('Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 '
          '(KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1'),
      'Safari on iPhone',
    );
    expect(
      describeBrowser('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) '
          'Chrome/131.0.0.0 Safari/537.36 Edg/131.0.0.0'),
      'Edge on Windows',
    );
    expect(describeBrowser('Mozilla/5.0 (X11; Linux x86_64; rv:133.0) Gecko/20100101 Firefox/133.0'), 'Firefox on Linux');
    expect(describeBrowser('Mozilla/5.0 (Linux; Android 15; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) '
        'SamsungBrowser/27.0 Chrome/125.0.0.0 Mobile Safari/537.36'), 'Samsung Internet on Android');
    expect(describeBrowser(null), 'A browser');
    expect(describeBrowser('curl/8.5.0'), 'A browser');
  });
}
