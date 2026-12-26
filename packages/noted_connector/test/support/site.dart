// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:noted_connector/src/clients.dart';
import 'package:noted_connector/src/tokens.dart';

/// The public address the servers under test have.
const String origin = 'https://noted.example.com';
const String resource = '$origin/mcp';

/// A client metadata address, as Claude Code's is.
const String clientId = 'https://client.example.com/oauth/metadata';

/// A connector that runs, as a proxy in front of it reaches it.
abstract class Site {
  String get ownerKey;

  /// Its port on this computer.
  int get port;

  final HttpClient _http = HttpClient()..autoUncompress = false;

  /// One request, sent as a proxy would pass it on. A header given as null is
  /// left out.
  Future<Answer> send(String method, String target, {Map<String, String?> headers = const {}, Object? body}) async {
    final r = await _http.openUrl(method, Uri.parse('http://127.0.0.1:$port$target'));
    r.followRedirects = false;
    final all = <String, String?>{'host': Uri.parse(origin).authority, ...headers};
    all.forEach((k, v) => v == null ? r.headers.removeAll(k) : r.headers.set(k, v));
    if (body != null) {
      final bytes = body is List<int> ? body : utf8.encode(body as String);
      r.contentLength = bytes.length;
      r.add(bytes);
    }
    final response = await r.close();
    final bytes = await response.expand((b) => b).toList();
    final h = <String, List<String>>{};
    response.headers.forEach((k, v) => h[k] = v);
    return Answer(response.statusCode, h, utf8.decode(bytes));
  }

  Future<Answer> postForm(String target, Map<String, String> fields, {Map<String, String?> headers = const {}}) => send(
    'POST',
    target,
    headers: {'content-type': 'application/x-www-form-urlencoded', ...headers},
    body: Uri(queryParameters: fields).query,
  );

  Future<Answer> postJson(String target, Object? json, {Map<String, String?> headers = const {}}) =>
      send('POST', target, headers: {'content-type': 'application/json', ...headers}, body: jsonEncode(json));
}

/// What came back.
final class Answer {
  Answer(this.status, this.headers, this.body);

  final int status;
  final Map<String, List<String>> headers;
  final String body;

  String? header(String name) => headers[name]?.join(', ');
  Map<String, Object?> get json => jsonDecode(body) as Map<String, Object?>;

  /// The value of the first hidden field [name] of a page.
  String field(String name) => RegExp('name="$name" value="([^"]*)"').firstMatch(body)![1]!;
}

/// A browser: it keeps cookies and sends the headers browsers send.
final class Browser {
  Browser(this.bench);

  final Site bench;
  final Map<String, String> cookies = {};

  Map<String, String?> get _cookie => {
    if (cookies.isNotEmpty) 'cookie': [for (final c in cookies.entries) '${c.key}=${c.value}'].join('; '),
  };

  Answer _keep(Answer a) {
    for (final line in a.headers['set-cookie'] ?? const <String>[]) {
      final first = line.split(';').first;
      cookies[first.substring(0, first.indexOf('='))] = first.substring(first.indexOf('=') + 1);
    }
    return a;
  }

  Future<Answer> get(String target) async => _keep(await bench.send('GET', target, headers: _cookie));

  Future<Answer> post(String target, Map<String, String> fields, {Map<String, String?> headers = const {}}) async =>
      _keep(await bench.postForm(target, fields, headers: {..._cookie, 'origin': origin, ...headers}));
}

/// The owner at the setup page, signed in.
final class Owner {
  Owner(this.bench) : browser = Browser(bench);

  final Site bench;
  final Browser browser;

  Future<void> signIn() async {
    final page = await browser.get('/setup');
    final a = await browser.post('/setup', {'csrf': page.field('csrf'), 'action': 'login', 'owner_key': bench.ownerKey});
    if (a.status != 303) throw StateError('${a.status}');
  }

  Future<Answer> page() => browser.get('/setup');

  /// Sends the form of [action] as the page now has it, with [changes]. Where that
  /// form names the binder's folder, so does this.
  Future<Answer> act(String action, [Map<String, String> fields = const {}, Map<String, String> changes = const {}]) async {
    final p = await page();
    final folder = fields['permission'] == 'none' ? null : _folderIn(p.body, action, fields);
    return browser.post('/setup', {
      'csrf': p.field('csrf'),
      'revision': p.field('revision'),
      'action': action,
      'folder': ?folder,
      ...fields,
      ...changes,
    });
  }

  static String? _folderIn(String page, String action, Map<String, String> fields) {
    final binder = fields['binder'];
    if (binder == null || (action != 'default' && action != 'grant')) return null;
    for (final form in RegExp('<form .*?</form>', dotAll: true).allMatches(page)) {
      final hidden = {
        for (final f in RegExp('type="hidden" name="([^"]*)" value="([^"]*)"').allMatches(form[0]!)) f[1]!: _plain(f[2]!),
      };
      if (hidden['action'] != action || hidden['connection'] != fields['connection'] || hidden['permission'] == 'none') continue;
      if (hidden['binder'] == binder) return hidden['folder'];
      if (hidden['binder'] != null) continue;
      for (final o in RegExp('<option value="([^"]*)"').allMatches(form[0]!)) {
        if (_plain(o[1]!).startsWith('$binder/')) return _plain(o[1]!);
      }
    }
    return null;
  }

  static String _plain(String html) => html.replaceAll('&#47;', '/').replaceAll('&#39;', "'").replaceAll('&quot;', '"').replaceAll('&amp;', '&');
}

/// An AI's side of the protocol.
final class Client {
  Client(this.bench, {this.id = clientId, this.redirect = claudeCallback});

  final Site bench;
  final String id;
  final String redirect;
  final String verifier = newToken();
  String? access;
  String? refresh;

  Map<String, String> get request => {
    'response_type': 'code',
    'client_id': id,
    'redirect_uri': redirect,
    'resource': resource,
    'state': 'state-1',
    'code_challenge': challengeOf(verifier),
    'code_challenge_method': 'S256',
  };

  String target([Map<String, String?> changes = const {}]) {
    final q = <String, String>{...request};
    changes.forEach((k, v) => v == null ? q.remove(k) : q[k] = v);
    return '/authorize?${Uri(queryParameters: q).query}';
  }

  /// The owner opens the request in [browser], signs in if asked, and presses
  /// [action]. Returns where the browser is sent.
  Future<Uri> consent(Browser browser, {String action = 'allow'}) async {
    var page = await browser.get(target());
    if (page.body.contains('name="owner_key"')) {
      page = await browser.post('/authorize', {
        'transaction': page.field('transaction'),
        'csrf': page.field('csrf'),
        'action': 'sign_in',
        'owner_key': bench.ownerKey,
      });
    }
    final sent = await browser.post('/authorize', {
      'transaction': page.field('transaction'),
      'csrf': page.field('csrf'),
      'revision': page.field('revision'),
      'action': action,
    });
    if (sent.status != 303) throw StateError('${sent.status} ${sent.body}');
    return Uri.parse(sent.header('location')!);
  }

  Future<Answer> exchange(String code, {Map<String, String> changes = const {}, Set<String> without = const {}}) async => _keep(
    await bench.postForm(
      '/token',
      {
        'grant_type': 'authorization_code',
        'client_id': id,
        'resource': resource,
        'code': code,
        'redirect_uri': redirect,
        'code_verifier': verifier,
        ...changes,
      }..removeWhere((k, _) => without.contains(k)),
    ),
  );

  Future<Answer> renew({String? token, Map<String, String> changes = const {}}) async => _keep(
    await bench.postForm('/token', {
      'grant_type': 'refresh_token',
      'client_id': id,
      'resource': resource,
      'refresh_token': token ?? refresh!,
      ...changes,
    }),
  );

  Answer _keep(Answer a) {
    if (a.status == 200) {
      access = a.json['access_token']! as String;
      refresh = a.json['refresh_token']! as String;
    }
    return a;
  }

  /// Consent and exchange.
  Future<void> connect(Browser browser) async {
    final to = await consent(browser);
    final got = await exchange(to.queryParameters['code']!);
    if (got.status != 200) throw StateError('${got.status} ${got.body}');
  }

  /// One JSON-RPC message with this client's token, as Claude sends it.
  Future<Answer> send(Map<String, Object?> message, {Map<String, String?> headers = const {}}) => bench.postJson(
    '/mcp',
    {'jsonrpc': '2.0', ...message},
    headers: {
      'authorization': 'Bearer $access',
      'accept': 'application/json, text/event-stream',
      'mcp-protocol-version': '2025-11-25',
      ...headers,
    },
  );

  /// Calls a tool: its status and data.
  Future<(String, Object?)> call(String tool, [Map<String, Object?> arguments = const {}]) async {
    final a = await send({
      'id': 7,
      'method': 'tools/call',
      'params': {'name': tool, 'arguments': arguments},
    });
    if (a.status != 200) return ('${a.status}', null);
    return toolAnswer(a);
  }
}

/// The status and data in the answer of a tool call.
(String, Object?) toolAnswer(Answer a) {
  final content = (a.json['result']! as Map<String, Object?>)['content']! as List<Object?>;
  final text = jsonDecode((content.single! as Map<String, Object?>)['text']! as String) as Map<String, Object?>;
  return (text['status']! as String, text['data']);
}
