// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/clients.dart';
import 'package:noted_connector/src/web.dart';

import 'support/bench.dart';

/// Senders that never finish a request's body.
void main() {
  late Bench bench;
  late Owner owner;
  late Client ai;
  setUp(() async {
    bench = await Bench.start();
    bench.bodyTime = const Duration(milliseconds: 600);
    await bench.restart();
    owner = Owner(bench);
    await owner.signIn();
    await owner.act('storage', {'kind': 'local'});
    await owner.act('default', {'binder': 'b1', 'permission': 'readAndFile'});
    ai = Client(bench);
    await ai.connect(owner.browser);
  });
  tearDown(() => bench.dispose());

  test('a body may take 30 seconds', () => expect(maxBodyTime, const Duration(seconds: 30)));

  // What comes back on a connection that sends [body] but for its last byte, at once or
  // a byte [every] so often, until the server ends it, and after how long.
  Future<(String, Duration)> send(String target, String type, String body, Map<String, String> headers, {Duration? every}) async {
    final socket = await Socket.connect('127.0.0.1', bench.port);
    addTearDown(socket.destroy);
    final bytes = utf8.encode(body), came = <int>[], ended = Completer<void>(), since = Stopwatch()..start();
    void end([Object? _]) {
      if (!ended.isCompleted) ended.complete();
    }

    socket.listen(came.addAll, onError: end, onDone: end);
    socket.done.ignore();
    final head = {'host': Uri.parse(origin).authority, 'content-type': type, 'content-length': '${bytes.length}', ...headers};
    socket.add(ascii.encode(['POST $target HTTP/1.1', for (final h in head.entries) '${h.key}: ${h.value}', '', ''].join('\r\n')));
    Timer? next;
    if (every == null) {
      socket.add(bytes.sublist(0, bytes.length - 1));
    } else {
      var at = 0;
      next = Timer.periodic(every, (_) {
        if (at < bytes.length - 1) socket.add([bytes[at++]]);
      });
    }
    await ended.future.timeout(const Duration(seconds: 10), onTimeout: () => fail('$target: the connection is still open'));
    next?.cancel();
    return (latin1.decode(came), since.elapsed);
  }

  for (final (how, every) in [('stops', null), ('trickles in', const Duration(milliseconds: 40))]) {
    test('a body that $how: 408, the connection ends, and nothing changed, at every place that reads one', () async {
      const form = 'application/x-www-form-urlencoded', json = 'application/json';
      final code = (await Client(bench).consent(owner.browser)).queryParameters['code']!;
      final page = await owner.page();
      final asked = await owner.browser.get(Client(bench).target());
      String cookies() => [for (final c in owner.browser.cookies.entries) '${c.key}=${c.value}'].join('; ');
      String query(Map<String, String> fields) => Uri(queryParameters: fields).query;
      final own = {'origin': origin, 'cookie': cookies()};
      final revision = bench.store.state.revision, files = bench.inbox.writes;
      for (final (target, type, body, headers) in [
        ('/register', json, jsonEncode({'client_name': 'Slow', 'redirect_uris': [claudeCallback], 'token_endpoint_auth_method': 'none'}), <String, String>{}),
        ('/token', form, query({'grant_type': 'authorization_code', 'client_id': clientId, 'resource': resource, 'redirect_uri': claudeCallback, 'code': code}), <String, String>{}),
        ('/authorize', form, query({'transaction': asked.field('transaction'), 'csrf': asked.field('csrf'), 'revision': asked.field('revision'), 'action': 'allow'}), own),
        ('/setup', form, query({'csrf': page.field('csrf'), 'revision': page.field('revision'), 'action': 'default', 'binder': 'b2', 'permission': 'read'}), own),
        (
          '/mcp',
          json,
          jsonEncode({
            'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call',
            'params': {'name': 'file_to_inbox', 'arguments': {'text': 'Milk', 'entry_id': 'e1'}}, //
          }),
          {'authorization': 'Bearer ${ai.access}', 'accept': 'application/json, text/event-stream'},
        ),
      ]) {
        final (answer, time) = await send(target, type, body, headers, every: every);
        expect(answer, startsWith('HTTP/1.1 408 '), reason: target);
        expect(answer, contains('connection: close'), reason: target);
        expect(answer, endsWith('{"error":"too_slow"}'), reason: target);
        expect(time, greaterThan(const Duration(milliseconds: 500)), reason: target);
        expect([bench.store.state.revision, bench.inbox.writes], [revision, files], reason: target);
      }
      expect(bench.problems, isEmpty);
      expect((await ai.call('list_pages')).$1, 'ok', reason: 'the others are answered');
    });
  }

  test('a slow body that is whole in time is taken', () async {
    final socket = await Socket.connect('127.0.0.1', bench.port);
    addTearDown(socket.destroy);
    final answer = latin1.decoder.bind(socket).firstWhere((t) => t.contains('HTTP/1.1'));
    final body = jsonEncode({'client_name': 'Slow', 'redirect_uris': [claudeCallback], 'token_endpoint_auth_method': 'none'});
    socket.write('POST /register HTTP/1.1\r\nhost: ${Uri.parse(origin).authority}\r\ncontent-type: application/json\r\ncontent-length: ${body.length}\r\n\r\n');
    for (final part in [body.substring(0, 20), body.substring(20)]) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      socket.write(part);
    }
    expect(await answer, startsWith('HTTP/1.1 201 '));
  });
}
