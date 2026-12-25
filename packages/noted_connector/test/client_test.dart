// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_mcp/noted_mcp.dart' show Permission;

import 'support/bench.dart';

/// Claude's side of the protocol from its first request, which knows the
/// server's address and nothing else, and the owner's browser.
void main() {
  late Bench bench;
  late Owner owner;
  setUp(() async {
    bench = await Bench.start();
    owner = Owner(bench);
    await owner.signIn();
    expect((await owner.act('storage', {'kind': 'local'})).status, 303);
    expect((await owner.act('default', {'binder': 'b1', 'permission': 'readAndFile'})).status, 303);
  });
  tearDown(() => bench.dispose());

  /// 401, discovery, consent and token, each step taken from the last answer.
  Future<Client> discover() async {
    String path(String url) {
      expect(url, startsWith('$origin/'));
      return url.substring(origin.length);
    }

    final refused = await bench.postJson('/mcp', {'jsonrpc': '2.0', 'id': 1, 'method': 'initialize', 'params': <String, Object?>{}});
    expect(refused.status, 401);
    final metadata = RegExp('resource_metadata="([^"]+)"').firstMatch(refused.header('www-authenticate')!)![1]!;
    final protected = (await bench.send('GET', path(metadata))).json;
    expect(protected['resource'], resource);
    final issuer = (protected['authorization_servers']! as List<Object?>).single! as String;
    final server = (await bench.send('GET', '/.well-known/oauth-authorization-server${Uri.parse(issuer).path}')).json;
    expect(server['issuer'], issuer);
    expect(server['client_id_metadata_document_supported'], isTrue);
    expect(server['code_challenge_methods_supported'], ['S256']);
    expect(path(server['authorization_endpoint']! as String), '/authorize');
    expect(path(server['token_endpoint']! as String), '/token');
    final c = Client(bench);
    final to = await c.consent(owner.browser);
    expect('${to.origin}${to.path}', c.redirect);
    expect(to.queryParameters['state'], 'state-1');
    expect((await c.exchange(to.queryParameters['code']!)).status, 200);
    final hello = await c.send({
      'id': 1,
      'method': 'initialize',
      'params': {
        'protocolVersion': '2025-11-25',
        'capabilities': <String, Object?>{},
        'clientInfo': {'name': 'test', 'version': '1'},
      },
    });
    expect((hello.json['result']! as Map<String, Object?>)['protocolVersion'], '2025-11-25');
    expect((await c.send({'method': 'notifications/initialized'})).status, 202);
    return c;
  }

  Future<void> reads(Client c) async {
    final (status, pages) = await c.call('list_pages');
    expect(status, 'ok');
    expect([for (final p in pages! as List<Object?>) (p! as Map<String, Object?>)['title']], ['Lisbon']);
    expect((await c.call('read_page', {'page_id': lisbon})).$2, contains('The tram is yellow.'));
  }

  int filed(String text) => text.allMatches(utf8.decode(bench.inbox.files['b1/Trips']!.bytes)).length;

  test('from 401 to reading and filing, and the same after a restart: no grant lost, nothing filed twice', () async {
    final c = await discover();
    await reads(c);
    final entry = {'text': 'Book the tram.', 'entry_id': 'e1'};
    expect((await c.call('file_to_inbox', entry)).$1, 'filed');
    final id = c.connectionId;

    await bench.restart();
    // The second start reads what the first one compacted.
    await bench.restart();
    expect(bench.store.state.connections[id]!.grants, {'b1': (permission: Permission.readAndFile, folderId: 'b1/Trips')});
    await reads(c);
    expect((await c.call('file_to_inbox', entry)).$1, 'already_filed');
    expect(filed('Book the tram.'), 1);

    bench.now = bench.now.add(const Duration(hours: 2));
    expect((await c.call('list_pages')).$1, '401');
    expect((await c.renew()).status, 200);
    expect((await c.call('file_to_inbox', entry)).$1, 'already_filed', reason: 'the same connection after a refresh');
    expect(filed('Book the tram.'), 1);
  });

  test('a second client has its own connection: it can\'t use the first one\'s code or refresh token', () async {
    final first = await discover();
    bench.documents['https://other.example.com/client'] = {
      'client_id': 'https://other.example.com/client',
      'client_name': 'Other',
      'redirect_uris': [first.redirect],
      'token_endpoint_auth_method': 'none',
    };
    final second = Client(bench, id: 'https://other.example.com/client');
    await second.connect(owner.browser);
    expect(second.connectionId, isNot(first.connectionId));
    expect((await second.renew(token: first.refresh)).status, 400);
    final code = (await first.consent(owner.browser)).queryParameters['code']!;
    expect((await second.exchange(code, changes: {'code_verifier': first.verifier})).status, 400);
    await owner.act('revoke', {'connection': first.connectionId});
    expect((await first.call('list_pages')).$1, '401');
    await reads(second);
  });

  test('as shipped, filing says that nothing was filed, and no binder file changes', () async {
    bench.shipped = true;
    await bench.restart();
    final before = _bytes(bench);
    final c = await discover();
    await reads(c);
    expect((await c.call('file_to_inbox', {'text': 'x', 'entry_id': 'e1'})).$1, 'not_filed');
    expect(_bytes(bench), before);
  });
}

Map<String, String> _bytes(Bench bench) => {
  for (final f in bench.binderFiles()) f.path: '${f.lengthSync()} ${f.lastModifiedSync()} ${base64.encode(f.readAsBytesSync())}',
};
