// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:noted_connector/src/authority.dart';
import 'package:noted_connector/src/client_metadata.dart';
import 'package:noted_connector/src/clients.dart';
import 'package:noted_connector/src/consent.dart';
import 'package:noted_connector/src/data_folder.dart';
import 'package:noted_connector/src/owner_sessions.dart';
import 'package:noted_connector/src/server.dart';
import 'package:noted_connector/src/store.dart';
import 'package:noted_connector/src/tokens.dart';
import 'package:noted_connector/src/web.dart';

import 'faulty_files.dart';

/// The public address the servers under test have.
const String origin = 'https://noted.example.com';
const String resource = '$origin/mcp';

/// A client metadata address, as Claude Code's is.
const String clientId = 'https://client.example.com/oauth/metadata';

/// A connector on loopback over a folder of its own, with a clock, a name
/// service and metadata documents the test sets.
final class Bench {
  Bench._(this.temp, this.ownerKey, this._documents);

  static Future<Bench> start() async {
    final temp = Directory.systemTemp.createTempSync('noted_connector_bench');
    final folder = DataFolder.open('${temp.path}/data', create: true);
    final key = ConnectorStore.create(StoreFiles(folder));
    folder.close();
    final documents = await HttpServer.bind('127.0.0.1', 0);
    final bench = Bench._(temp, key, documents);
    documents.listen((r) async {
      bench.fetched.add('${r.headers.host}${r.uri}');
      await bench.serveDocument(r);
    });
    await bench.restart();
    return bench;
  }

  final Directory temp;
  String ownerKey;
  final HttpServer _documents;

  DateTime now = DateTime.utc(2026, 12, 24, 10);

  /// The metadata documents, by address.
  final Map<String, Object?> documents = {
    clientId: {
      'client_id': clientId,
      'client_name': 'Claude',
      'redirect_uris': [claudeCallback, 'http://localhost/callback', 'http://127.0.0.1/callback'],
      'token_endpoint_auth_method': 'none',
    },
  };
  final List<String> fetched = [];
  late Future<void> Function(HttpRequest r) serveDocument = (r) async {
    final document = documents['https://${r.headers.host}${r.uri}'];
    r.response.statusCode = document == null ? 404 : 200;
    if (document != null) r.response.write(document is String ? document : jsonEncode(document));
    await r.response.close();
  };

  /// What the name service answers.
  List<InternetAddress> addresses = [InternetAddress('93.184.216.34')];

  late DataFolder _folder;
  late FaultyFiles files;
  late ConnectorStore store;
  late Authority authority;
  late OwnerSessions sessions;
  late ConnectorServer server;
  final List<String> problems = [];
  Map<String, String> binderNames = {'b1': 'Trips', 'b2': 'Taxes'};

  String get dataPath => '${temp.path}/data';

  /// Stops the server and starts another on the same folder.
  Future<void> restart() async {
    if (_running) await stop();
    _folder = DataFolder.open(dataPath);
    files = FaultyFiles(_folder);
    store = ConnectorStore.open(files);
    final metadata = ClientMetadata(
      lookUp: (host) async => addresses,
      dial: (address, port, host) => Socket.connect('127.0.0.1', _documents.port),
    );
    authority = Authority(store, metadata, () => now, origin: origin);
    sessions = OwnerSessions(store, () => now);
    server = await ConnectorServer.start(
      store: store,
      authority: authority,
      consent: ConsentPages(store, authority, sessions, () async => binderNames),
      mcp: (r) =>
          Reply.error(authority.callerOf((r.header('authorization') ?? '').replaceFirst('Bearer ', '')) == null ? 401 : 200, 'none'),
      setup: (show: (_) => Reply.error(200, 'setup'), answer: (_) => Reply.error(200, 'changed')),
      problem: problems.add,
    );
    _running = true;
  }

  bool _running = false;

  Future<void> stop() async {
    if (!_running) return;
    _running = false;
    await server.close();
    _folder.close();
  }

  Future<void> dispose() async {
    await stop();
    await _documents.close(force: true);
    temp.deleteSync(recursive: true);
  }

  final HttpClient _http = HttpClient()..autoUncompress = false;

  /// One request, sent as a proxy would pass it on. A header given as null is
  /// left out.
  Future<Answer> send(String method, String target, {Map<String, String?> headers = const {}, Object? body}) async {
    final r = await _http.openUrl(method, Uri.parse('http://127.0.0.1:${server.port}$target'));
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

  final Bench bench;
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

/// An AI's side of the protocol.
final class Client {
  Client(this.bench, {this.id = clientId, this.redirect = claudeCallback});

  final Bench bench;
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

  /// The id of this client's connection.
  String get connectionId => bench.store.state.connections.values.singleWhere((c) => c.access.containsKey(hashOf(access!))).id;
}
