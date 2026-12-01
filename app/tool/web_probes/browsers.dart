// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Web spike probe tooling (throwaway, spike/web only).
//
// Browser launching and the two automation protocols: CDP (Chrome, Edge) and
// WebDriver BiDi (Firefox).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

const chromePath = r'C:\Program Files\Google\Chrome\Application\chrome.exe';
const edgePath =
    r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe';
const firefoxPath = r'C:\Program Files\Mozilla Firefox\firefox.exe';

String exePath(String b) => switch (b) {
  'chrome' => chromePath,
  'edge' => edgePath,
  'firefox' => firefoxPath,
  _ => throw ArgumentError(b),
};

/// A launched browser with a throwaway profile under %TEMP%.
class Browser {
  Browser(this.name, this.process, this.profile, this.port);
  final String name;
  final Process process;
  final Directory profile;
  final int port;

  static Future<Browser> launch(
    String name,
    String url, {
    required int port,
    String? profileDir,
    bool headless = true,
    List<String> extra = const [],
  }) async {
    final profile = Directory(
      profileDir ?? '${Directory.systemTemp.path}\\noted-probe-$name-$port',
    );
    if (profileDir == null && profile.existsSync()) {
      profile.deleteSync(recursive: true);
    }
    profile.createSync(recursive: true);
    final List<String> args;
    if (name == 'firefox') {
      args = [
        if (headless) '--headless',
        '--no-remote',
        '--profile',
        profile.path,
        '--remote-debugging-port=$port',
        ...extra,
        url,
      ];
    } else {
      args = [
        if (headless) '--headless=new',
        '--user-data-dir=${profile.path}',
        '--remote-debugging-port=$port',
        '--no-first-run',
        '--no-default-browser-check',
        '--disable-extensions',
        '--disable-sync',
        '--window-size=1280,800',
        ...extra,
        url,
      ];
    }
    final p = await Process.start(exePath(name), args);
    p.stdout.drain<void>();
    p.stderr.drain<void>();
    return Browser(name, p, profile, port);
  }

  /// Ends the browser abruptly: the whole process tree, like a crash.
  Future<void> kill() async {
    await Process.run('taskkill', ['/F', '/T', '/PID', '${process.pid}']);
    // A launcher process may have handed over: sweep what still runs on our
    // throwaway profile (and only that).
    await Process.run('powershell', [
      '-NoProfile',
      '-Command',
      "Get-CimInstance Win32_Process | Where-Object { \$_.CommandLine -like '*${profile.path}*' } | ForEach-Object { Stop-Process -Id \$_.ProcessId -Force -ErrorAction SilentlyContinue }",
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 1000));
  }
}

class CdpError implements Exception {
  CdpError(this.message);
  final String message;
  @override
  String toString() => 'CdpError: $message';
}

/// A Chrome DevTools Protocol session on one page target.
class Cdp {
  Cdp(this._ws) {
    _ws.listen((m) {
      final j = jsonDecode(m as String) as Map<String, dynamic>;
      final id = j['id'];
      if (id != null) {
        final c = _pending.remove(id);
        if (j['error'] != null) {
          c?.completeError(CdpError(jsonEncode(j['error'])));
        } else {
          c?.complete(j['result'] as Map<String, dynamic>? ?? {});
        }
      } else {
        events.add(j);
      }
    });
  }
  final WebSocket _ws;
  int _id = 0;
  final _pending = <int, Completer<Map<String, dynamic>>>{};
  final events = <Map<String, dynamic>>[];

  /// Waits for the browser's debugging port, then connects to a page target.
  static Future<Cdp> connect(int port, {String urlContains = ''}) async {
    for (var i = 0; i < 120; i++) {
      try {
        final c = HttpClient();
        final r = await (await c.getUrl(
          Uri.parse('http://127.0.0.1:$port/json/list'),
        )).close();
        final body = await utf8.decodeStream(r);
        c.close();
        final list = jsonDecode(body) as List;
        for (final t in list) {
          if (t['type'] == 'page' &&
              (t['url'] as String).contains(urlContains) &&
              t['webSocketDebuggerUrl'] != null) {
            return Cdp(
              await WebSocket.connect(t['webSocketDebuggerUrl'] as String),
            );
          }
        }
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    throw CdpError('no page target on port $port');
  }

  Future<Map<String, dynamic>> send(
    String method, [
    Map<String, dynamic> params = const {},
  ]) {
    final id = ++_id;
    final c = Completer<Map<String, dynamic>>();
    _pending[id] = c;
    _ws.add(jsonEncode({'id': id, 'method': method, 'params': params}));
    return c.future.timeout(const Duration(seconds: 60));
  }

  Future<dynamic> eval(String js, {bool awaitPromise = true}) async {
    final r = await send('Runtime.evaluate', {
      'expression': js,
      'returnByValue': true,
      'awaitPromise': awaitPromise,
    });
    if (r['exceptionDetails'] != null) {
      throw CdpError(jsonEncode(r['exceptionDetails']));
    }
    return (r['result'] as Map)['value'];
  }

  Future<void> screenshot(String path) async {
    final r = await send('Page.captureScreenshot', {'format': 'png'});
    File(path).writeAsBytesSync(base64Decode(r['data'] as String));
  }

  Future<void> close() => _ws.close();
}

/// A WebDriver BiDi session (Firefox).
class Bidi {
  Bidi(this._ws) {
    _ws.listen((m) {
      final j = jsonDecode(m as String) as Map<String, dynamic>;
      if (j['id'] != null) {
        final c = _pending.remove(j['id']);
        if (j['type'] == 'error') {
          c?.completeError(CdpError('${j['error']}: ${j['message']}'));
        } else {
          c?.complete(j['result'] as Map<String, dynamic>? ?? {});
        }
      } else {
        events.add(j);
      }
    });
  }
  final WebSocket _ws;
  int _id = 0;
  final _pending = <int, Completer<Map<String, dynamic>>>{};
  final events = <Map<String, dynamic>>[];
  String? context;

  static Future<Bidi> connect(int port) async {
    for (var i = 0; i < 120; i++) {
      try {
        final ws = await WebSocket.connect('ws://127.0.0.1:$port/session');
        final b = Bidi(ws);
        await b.send('session.new', {'capabilities': {}});
        final tree = await b.send('browsingContext.getTree');
        b.context = (tree['contexts'] as List).first['context'] as String;
        return b;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    }
    throw CdpError('no BiDi on port $port');
  }

  Future<Map<String, dynamic>> send(
    String method, [
    Map<String, dynamic> params = const {},
  ]) {
    final id = ++_id;
    final c = Completer<Map<String, dynamic>>();
    _pending[id] = c;
    _ws.add(jsonEncode({'id': id, 'method': method, 'params': params}));
    return c.future.timeout(const Duration(seconds: 60));
  }

  /// Evaluates [js] in the page; the result is a primitive's value (a string,
  /// number or boolean). Wrap objects in JSON.stringify.
  Future<dynamic> eval(String js) async {
    final r = await send('script.evaluate', {
      'expression': js,
      'target': {'context': context},
      'awaitPromise': true,
      'resultOwnership': 'none',
    });
    if (r['type'] == 'exception') {
      throw CdpError(jsonEncode(r['exceptionDetails']));
    }
    return (r['result'] as Map)['value'];
  }

  Future<void> screenshot(String path) async {
    final r = await send('browsingContext.captureScreenshot', {
      'context': context,
    });
    File(path).writeAsBytesSync(base64Decode(r['data'] as String));
  }

  Future<void> close() => _ws.close();
}
