// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.


import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/authority.dart';
import 'package:noted_connector/src/client_metadata.dart';
import 'package:noted_connector/src/clients.dart';
import 'package:noted_connector/src/journal.dart';
import 'package:noted_connector/src/tokens.dart';

import 'support/bench.dart';
import 'support/faulty_files.dart';

void main() {
  late Bench bench;
  setUp(() async => bench = await Bench.start());
  tearDown(() => bench.dispose());

  Future<int> mcp(String? token) async =>
      (await bench.postJson('/mcp', const {'jsonrpc': '2.0', 'id': 1, 'method': 'ping'}, headers: {if (token != null) 'authorization': 'Bearer $token'})).status;

  group('discovery', () {
    test('both documents say what Claude looks for', () async {
      for (final path in ['/.well-known/oauth-protected-resource/mcp', '/.well-known/oauth-protected-resource']) {
        final a = await bench.send('GET', path);
        expect(a.status, 200);
        expect(a.json, containsPair('resource', resource));
        expect(a.json, containsPair('authorization_servers', [origin]));
      }
      for (final path in ['/.well-known/oauth-authorization-server', '/.well-known/openid-configuration']) {
        final a = await bench.send('GET', path);
        expect(a.header('content-type'), startsWith('application/json'));
        expect(a.json, {
          'issuer': origin,
          'authorization_endpoint': '$origin/authorize',
          'token_endpoint': '$origin/token',
          'registration_endpoint': '$origin/register',
          'response_types_supported': ['code'],
          'grant_types_supported': ['authorization_code', 'refresh_token'],
          'code_challenge_methods_supported': ['S256'],
          'token_endpoint_auth_methods_supported': ['none'],
          'client_id_metadata_document_supported': true,
          'scopes_supported': ['noted', 'offline_access'],
        });
      }
    });
  });

  group('every request', () {
    const paths = ['/.well-known/oauth-authorization-server', '/register', '/token', '/authorize', '/setup', '/mcp', '/none'];

    test('another Host is refused on every path, and forwarded headers change nothing', () async {
      for (final path in paths) {
        for (final host in ['127.0.0.1:${bench.server.port}', 'evil.example.com', 'noted.example.com:8443']) {
          final a = await bench.send('POST', path, headers: {'host': host, 'x-forwarded-host': 'noted.example.com'});
          expect(a.status, 421, reason: '$path $host');
        }
      }
    });

    test('another Origin is refused on every path', () async {
      for (final path in paths) {
        for (final from in ['https://evil.example.com', 'null', 'http://noted.example.com', '$origin.evil.example.com']) {
          for (final method in ['GET', 'POST']) {
            expect((await bench.send(method, path, headers: {'origin': from})).status, 403, reason: '$method $path $from');
          }
        }
      }
    });

    test('the owner\'s forms need this very Origin, not none', () async {
      for (final path in ['/authorize', '/setup']) {
        expect((await bench.postForm(path, {'action': 'x'})).status, 403, reason: path);
      }
    });

    test('unknown paths, methods, media types and sizes have their answers, none of them kept or framed', () async {
      final answers = [
        (404, await bench.send('GET', '/none')),
        (405, await bench.send('POST', '/.well-known/oauth-authorization-server')),
        (405, await bench.send('GET', '/token')),
        (405, await bench.send('HEAD', '/authorize')),
        (415, await bench.send('POST', '/token', headers: {'content-type': 'application/json'}, body: '{}')),
        (415, await bench.send('POST', '/register', headers: {'content-type': 'text/plain'}, body: '{}')),
        (400, await bench.send('POST', '/register', headers: {'content-type': 'application/json'}, body: '{')),
        (400, await bench.send('POST', '/token', headers: {'content-type': 'application/x-www-form-urlencoded'}, body: 'a=1&a=2')),
        (400, await bench.send('POST', '/token', headers: {'content-type': 'application/x-www-form-urlencoded'}, body: 'a=%ff')),
        (400, await bench.send('GET', '/authorize?client_id=a&client_id=b')),
        (413, await bench.send('POST', '/register', headers: {'content-type': 'application/json'}, body: 'a' * (1024 * 1024 + 1))),
      ];
      for (final (status, a) in answers) {
        expect(a.status, status, reason: a.body);
        expect(a.header('cache-control'), 'no-store');
        expect(a.header('x-content-type-options'), 'nosniff');
        expect(a.header('referrer-policy'), 'same-origin');
        expect(a.header('server'), isNull);
      }
      expect(answers[2].$2.header('allow'), 'POST');
    });
  });

  group('registration', () {
    Map<String, Object?> asks(List<Object?> redirects) => {'client_name': 'Claude Code', 'redirect_uris': redirects};

    test('gives an id that works after a restart, and stores nothing', () async {
      final before = bench.files.done.length;
      final a = await bench.postJson('/register', {
        ...asks(['http://localhost:33418/callback']),
        'grant_types': ['authorization_code', 'refresh_token'],
        'response_types': ['code'],
        'token_endpoint_auth_method': 'client_secret_basic',
        'application_type': 'native',
      });
      expect(a.status, 201);
      expect(a.json['token_endpoint_auth_method'], 'none');
      expect(a.json.keys, isNot(contains('client_secret')));
      expect(bench.files.done.length, before);
      await bench.restart();
      final client = Client(bench, id: a.json['client_id']! as String, redirect: 'http://localhost:50123/callback');
      await client.connect(Browser(bench));
      expect(await mcp(client.access), 200);
    });

    test('an id that was changed or made up is nobody\'s', () async {
      final id = (await bench.postJson('/register', asks([claudeCallback]))).json['client_id']! as String;
      final parts = id.split('.');
      final other = base64Url
          .encode(
            utf8.encode(
              jsonEncode({
                'name': 'Claude',
                'redirects': ['https://evil.example.com/cb'],
              }),
            ),
          )
          .replaceAll('=', '');
      for (final made in [
        '${parts[0]}.$other.${parts[2]}',
        '${parts[0]}.${parts[1]}.${macOf('', parts[1])}',
        '${parts[0]}.${parts[1]}.',
        'x',
      ]) {
        final a = await bench.send('GET', Client(bench, id: made).target());
        expect((a.status, a.header('location')), (400, null), reason: made);
      }
    });

    test('addresses nobody allowed are refused, one bad among good ones too', () async {
      for (final uris in <List<Object?>>[
        ['https://evil.example.com/cb'], [claudeCallback, 'https://evil.example.com/cb'], [], [1], //
        ['$claudeCallback/'],
        ['$claudeCallback?x=1'],
        ['http://claude.ai/api/mcp/auth_callback'],
        ['https://claude.ai:444/api/mcp/auth_callback'],
        ['http://localhost/other'], ['http://localhost.evil.example.com/callback'], ['http://localhost:1@evil.example.com/callback'], //
        ['https://localhost/callback'],
        ['http://127.0.0.2/callback'],
        ['http://localhost:99999/callback'],
        ['javascript:alert(1)'],
        ['myapp://callback'],
      ]) {
        final a = await bench.postJson('/register', asks(uris));
        expect((a.status, a.json['error']), (400, 'invalid_client_metadata'), reason: '$uris');
      }
      bench.store.change('callback', {'uri': 'https://app.example.org/cb'});
      expect((await bench.postJson('/register', asks(['https://app.example.org/cb']))).status, 201);
    });
  });

  group('an authorization request', () {
    test('that isn\'t right is shown a page, and never sent anywhere', () async {
      final client = Client(bench);
      for (final (changes, says) in <(Map<String, String?>, String)>[
        ({'redirect_uri': 'https://evil.example.com/cb'}, 'isn&#39;t allowed'),
        ({'redirect_uri': '$claudeCallback?next=evil'}, 'isn&#39;t allowed'),
        ({'redirect_uri': null}, 'which app'),
        ({'client_id': null}, 'which app'),
        ({'client_id': 'https://unknown.example.com/m'}, 'identified'),
        ({'response_type': 'token'}, 'code'),
        ({'resource': 'https://other.example.com/mcp'}, 'another server address'),
        ({'resource': null}, 'another server address'),
        ({'state': null}, 'state'),
        ({'code_challenge': null}, 'security step'),
        ({'code_challenge': 'short'}, 'security step'),
        ({'code_challenge_method': 'plain'}, 'security step'),
        ({'code_challenge_method': null}, 'security step'),
        ({'scope': 'noted admin'}, 'scope'),
      ]) {
        final a = await bench.send('GET', client.target(changes));
        expect((a.status, a.header('location')), (400, null), reason: '$changes');
        expect(a.body, contains(says), reason: '$changes');
        expect(a.body, isNot(contains('evil')));
      }
      expect(bench.store.state.connections, isEmpty);
    });

    test('for an address nobody allowed is refused, though the client\'s own document names it', () async {
      const evil = 'https://evil.example.com/cb';
      (bench.documents[clientId]! as Map<String, Object?>)['redirect_uris'] = [claudeCallback, evil];
      final a = await bench.send('GET', Client(bench, redirect: evil).target());
      expect((a.status, a.header('location')), (400, null));
      expect(a.body, contains('isn&#39;t allowed'));
    });

    test('for an allowed address the client didn\'t name is refused', () async {
      bench.store.change('callback', {'uri': 'https://app.example.org/cb'});
      final a = await bench.send('GET', Client(bench, redirect: 'https://app.example.org/cb').target());
      expect(a.status, 400);
      expect(a.body, contains('isn&#39;t allowed'));
    });
  });

  group('a code', () {
    test('gives tokens once, bound to everything it was asked with', () async {
      final client = Client(bench);
      final to = await client.consent(Browser(bench));
      expect(to.toString(), startsWith('$claudeCallback?'));
      expect(to.queryParameters.keys, unorderedEquals(['code', 'state']));
      expect(to.queryParameters['state'], 'state-1');
      final code = to.queryParameters['code']!;
      for (final (changes, without, error) in <(Map<String, String>, Set<String>, String)>[
        ({}, {'code_verifier'}, 'invalid_request'),
        ({'code_verifier': newToken()}, {}, 'invalid_grant'),
        ({'code_verifier': challengeOf(client.verifier)}, {}, 'invalid_grant'),
        ({'redirect_uri': 'http://localhost/callback'}, {}, 'invalid_grant'),
        ({'client_id': 'https://other.example.com/m'}, {}, 'invalid_grant'),
        ({'resource': 'https://other.example.com/mcp'}, {}, 'invalid_grant'),
        ({}, {'resource'}, 'invalid_request'),
        ({'grant_type': 'password'}, {}, 'unsupported_grant_type'),
        ({'code': newToken()}, {}, 'invalid_grant'),
      ]) {
        final a = await client.exchange(code, changes: changes, without: without);
        expect((a.status, a.json['error'], a.json.length), (400, error, 1), reason: '$changes $without');
      }
      final a = await client.exchange(code);
      expect((a.status, a.json['token_type'], a.json['expires_in'], a.json['scope']), (200, 'Bearer', 3600, 'noted'));
      expect(await mcp(client.access), 200);
    });

    test('that comes back ends the tokens it gave', () async {
      final client = Client(bench);
      final code = (await client.consent(Browser(bench))).queryParameters['code']!;
      await client.exchange(code);
      final again = await client.exchange(code);
      expect((again.status, again.json['error']), (400, 'invalid_grant'));
      expect(await mcp(client.access), 401);
      expect((await client.renew()).status, 400);
    });

    test('works for five minutes', () async {
      final client = Client(bench);
      final code = (await client.consent(Browser(bench))).queryParameters['code']!;
      bench.now = bench.now.add(const Duration(minutes: 5));
      expect((await client.exchange(code)).status, 400);
    });
  });

  group('refresh', () {
    late Client client;
    setUp(() async {
      client = Client(bench);
      await client.connect(Browser(bench));
    });

    test('gives a new pair, and the access token ends after an hour', () async {
      final first = client.access;
      bench.now = bench.now.add(const Duration(hours: 1));
      expect(await mcp(first), 401);
      expect((await client.renew()).status, 200);
      expect(client.access, isNot(first));
      expect(await mcp(client.access), 200);
    });

    test('a lost answer is given again, after a restart and much later too', () async {
      final old = client.refresh!;
      final a = await client.renew(token: old);
      bench.now = bench.now.add(const Duration(days: 40));
      await bench.restart();
      final b = await client.renew(token: old);
      expect((b.status, b.json['refresh_token'], b.json['access_token']), (200, a.json['refresh_token'], a.json['access_token']));
      expect(await mcp(client.access), 200);
      expect((await client.renew()).status, 200);
    });

    test('a token used again after its successor was used ends the connection\'s tokens', () async {
      final stolen = client.refresh!;
      await client.renew();
      await client.renew();
      final a = await client.renew(token: stolen);
      expect((a.status, a.json['error'], a.json.length), (400, 'invalid_grant', 1));
      expect(await mcp(client.access), 401);
      expect((await client.renew()).status, 400);
      expect(bench.store.state.connections, hasLength(1), reason: 'the owner still sees it');
    });

    test('is for its own client and address', () async {
      final a = await client.renew(changes: {'client_id': 'https://other.example.com/m'});
      final b = await client.renew(changes: {'resource': 'https://other.example.com/mcp'});
      expect((a.status, b.status), (400, 400));
      expect((await client.renew()).status, 200);
    });

    test('many at once with one token all get the same pair', () async {
      final old = client.refresh!;
      final all = await Future.wait([
        for (var i = 0; i < 8; i++)
          bench.postForm('/token', {'grant_type': 'refresh_token', 'client_id': clientId, 'resource': resource, 'refresh_token': old}),
      ]);
      expect(all.map((a) => a.status), everyElement(200));
      expect(all.map((a) => a.json['refresh_token']).toSet(), hasLength(1));
      expect((await client.renew(token: all.first.json['refresh_token']! as String)).status, 200);
    });
  });

  test('a revoked connection\'s tokens are worth nothing, and another\'s are untouched', () async {
    final a = Client(bench), b = Client(bench);
    await a.connect(Browser(bench));
    await b.connect(Browser(bench));
    bench.store.change('revoke', {'connection': a.connectionId});
    expect((await mcp(a.access), await mcp(b.access)), (401, 200));
    expect((await a.renew()).json, {'error': 'invalid_grant'});
    expect((await b.renew()).status, 200);
  });

  test('a token for one public address is worth nothing at another', () async {
    final client = Client(bench);
    await client.connect(Browser(bench));
    final moved = Authority(bench.store, ClientMetadata(), () => bench.now, origin: 'https://moved.example.com');
    expect(bench.authority.callerOf(client.access!), isNotNull);
    expect(moved.callerOf(client.access!), isNull);
    for (final r in [resource, moved.resource]) {
      expect(moved.refresh(refresh: client.refresh!, clientId: clientId, resource: r), isNull);
    }
  });

  test('when the disk is full nothing is given out, and the next start knows no such token', () async {
    final client = Client(bench);
    await client.connect(Browser(bench));
    final old = client.refresh!;
    bench.files
      ..failAt = ((_) => true)
      ..written = 10;
    final a = await bench.postForm('/token', {
      'grant_type': 'refresh_token',
      'client_id': clientId,
      'resource': resource,
      'refresh_token': old,
    });
    expect((a.status, a.json['error'], a.json.length), (503, 'unavailable', 1));
    expect((await bench.send('POST', '/mcp', headers: {'authorization': 'Bearer ${client.access}'})).status, 503);
    expect(() => bench.store.state, throwsA(isA<StoreUnavailable>()));
    await bench.restart();
    expect((await client.renew(token: old)).status, 200);
  });

  test('a request that fails is told as its kind only, not what the error says', () async {
    await bench.answerMcpWith((r) => throw StateError('SENTINEL'));
    final a = await bench.postJson('/mcp', const <String, Object?>{});
    expect((a.status, a.body), (500, '{"error":"server_error"}'));
    expect(bench.problems, ['A request failed (StateError).']);
  });

  test('no token, code, key or verifier is in the data folder, an error or a problem', () async {
    final client = Client(bench);
    final browser = Browser(bench);
    final code = (await client.consent(browser)).queryParameters['code']!;
    await client.exchange(code);
    final firstRefresh = client.refresh!, firstAccess = client.access!;
    await client.renew();
    final secrets = [
      bench.ownerKey,
      code,
      client.verifier,
      firstRefresh,
      firstAccess,
      client.refresh!,
      client.access!,
      ...browser.cookies.values,
    ];
    final answers = [
      await client.exchange(code),
      await client.renew(token: firstRefresh),
      await bench.send('GET', client.target({'redirect_uri': 'https://evil.example.com/$code'})),
    ];
    final kept = filesOf(bench.dataPath).values;
    expect(kept.join(), contains('connect'));
    for (final secret in secrets) {
      expect([...kept, ...answers.map((a) => a.body), ...bench.problems].any((t) => t.contains(secret)), isFalse);
    }
  });
}
