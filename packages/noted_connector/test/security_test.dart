// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/command_line.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'support/bench.dart';
import 'support/faulty_files.dart';
import 'support/listening.dart';

void main() {
  late Bench bench;
  late Owner owner;
  setUp(() async {
    bench = await Bench.start();
    owner = Owner(bench);
    await owner.signIn();
    await owner.act('storage', {'kind': 'local'});
    await owner.act('default', {'binder': 'b1', 'permission': 'readAndFile'});
  });
  tearDown(() => bench.dispose());

  test('refreshes, a revoke and filings at once: one rotation, and nothing given or written after the revoke', () async {
    // The revoke comes just before the n-th filing is written.
    for (final n in [1, 2, 4]) {
      final c = Client(bench);
      await c.connect(owner.browser);
      final id = c.connectionId, used = c.refresh!;
      final writesBefore = bench.inbox.writes;
      var commits = 0, revoked = false;
      bench.storage.beforeCommit = () {
        if (++commits != n) return;
        bench.store.change('revoke', {'connection': id});
        revoked = true;
      };
      final late = <String>[];
      final (renewed, filings) = await (
        [
          for (var i = 0; i < 6; i++)
            c.renew(token: used).then((a) {
              if (a.status == 200) return a.json['refresh_token'];
              return null;
            }),
        ].wait,
        [
          for (var i = 0; i < 6; i++) c.call('file_to_inbox', {'text': 'run $n entry $i', 'entry_id': 'r$n-$i'}).then((a) => a.$1),
        ].wait,
      ).wait;
      expect(revoked, isTrue);
      expect(renewed.whereType<String>().toSet().length, lessThanOrEqualTo(1), reason: 'one rotation');
      expect(bench.inbox.writes - writesBefore, n - 1, reason: 'no write after the revoke');
      expect(filings.where((s) => s == 'filed').length, lessThanOrEqualTo(n - 1));
      expect(filings.where((s) => s != 'filed').toSet().difference({'401', 'unknown', 'try_again', 'not_filed'}), isEmpty);
      for (final token in {used, ...renewed.whereType<String>()}) {
        late.add('${(await c.renew(token: token)).status}');
      }
      late.add((await c.call('list_pages')).$1);
      expect(late.toSet(), {'400', '401'});
      bench.storage.beforeCommit = null;
    }
  });

  test('a refresh token used again after its successor ends the tokens while a page is read: it is not given', () async {
    final c = Client(bench);
    await c.connect(owner.browser);
    final stolen = c.refresh!;
    await c.renew();
    await c.renew();
    bench.storage.onRead = () async {
      bench.storage.onRead = null;
      expect((await c.renew(token: stolen)).status, 400);
    };
    expect(await c.call('read_page', {'page_id': lisbon}), ('401', null));
  });

  for (final (name, end) in [
    ('a refresh token used again', (Client c, String code, String spent) => c.renew(token: spent)),
    ('a code used again', (Client c, String code, String spent) => c.exchange(code)),
  ]) {
    test('$name ends the tokens while a filing is under way: it isn\'t written', () async {
      final c = Client(bench);
      final code = (await c.consent(owner.browser)).queryParameters['code']!;
      await c.exchange(code);
      final spent = c.refresh!;
      await c.renew();
      await c.renew();
      bench.storage.onRead = () async {
        bench.storage.onRead = null;
        expect((await end(c, code, spent)).status, 400);
      };
      expect(await c.call('file_to_inbox', {'text': 'x', 'entry_id': 'e'}), ('401', null));
      expect(bench.inbox.writes, 0);
    });
  }

  test('what changes between a request\'s authentication and its grants being read: nothing is filed or given', () async {
    for (final (event, answer) in [('end_tokens', '401'), ('label', 'try_again')]) {
      for (final (tool, arguments) in [
        ('file_to_inbox', {'text': 'x', 'entry_id': 'e'}),
        ('read_page', {'page_id': lisbon}),
      ]) {
        final c = Client(bench);
        await c.connect(owner.browser);
        final id = c.connectionId;
        bench.storage.beforeTools = () {
          bench.storage.beforeTools = null;
          bench.store.change(event, {'connection': id, if (event == 'label') 'label': 'New'});
        };
        expect(await c.call(tool, arguments), (answer, null), reason: '$event $tool');
        expect(bench.storage.beforeTools, isNull);
        expect(bench.inbox.requests, isEmpty);
      }
    }
  });

  test('each filing\'s write is checked by its own grant, not by the last one queued', () async {
    // Both are queued before the first is written.
    InboxRequest from(String connection) => InboxRequest(
      connectionId: connection,
      binderId: 'b1',
      folderId: 'b1/Trips',
      revision: '1',
      entryId: 'e',
      label: connection,
      text: connection,
    );
    final inbox = bench.storage.inbox((r) => r.connectionId == 'granted');
    final (revoked, granted) = (inbox.append(from('revoked')), inbox.append(from('granted')));
    await expectLater(revoked, throwsStateError);
    expect(await granted, InboxOutcome.filed);
    expect(bench.inbox.writes, 1);
  });

  test('no key, phrase, token, code or page text in a log, a page, an error or on an output', () async {
    const phrase = 'SENTINEL-PHRASE', wrong = 'SENTINEL-WRONG', filed = 'SENTINEL-FILED', query = 'SENTINEL-QUERY';
    final seen = <String>[];
    void see(Answer a) => seen.add('${a.status} ${a.headers} ${a.body}');
    see(await owner.act('bind', {'binder': 'b1', 'phrase': phrase, 'fallback': 'nothing'}));
    final c = Client(bench);
    final code = (await c.consent(owner.browser)).queryParameters['code']!;
    await c.exchange(code);
    final oldRefresh = c.refresh!, oldAccess = c.access!;
    await c.renew();
    expect((await c.call('read_page', {'page_id': lisbon, 'project_key': phrase})).$1, 'ok');
    expect((await c.call('file_to_inbox', {'text': filed, 'entry_id': 'e', 'project_key': phrase})).$1, 'filed');
    final cookies = [...owner.browser.cookies.values];
    // Errors of every endpoint, each with something of value in the request.
    see(
      await c.send({
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'read_page',
          'arguments': {'page_id': lisbon, 'project_key': wrong},
        },
      }),
    );
    see(
      await c.send({
        'id': 2,
        'method': wrong,
        'params': {'x': phrase},
      }),
    );
    see(
      await c.send({
        'id': 3,
        'method': 'tools/call',
        'params': {
          'name': 'search',
          'arguments': {'query': 1, 'project_key': phrase, 'x': query},
        },
      }),
    );
    see(
      await bench.send(
        'POST',
        '/mcp',
        headers: {'authorization': 'Bearer ${c.access}', 'content-type': 'application/json'},
        body: '{"$phrase',
      ),
    );
    see(await bench.postJson('/mcp', {'x': phrase}, headers: {'authorization': 'Bearer ${c.refresh}'}));
    see(
      await bench.postJson('/register', {
        'client_name': phrase,
        'redirect_uris': ['https://evil.example.com/$oldAccess'],
      }),
    );
    see(await bench.send('GET', '/${c.access}?${c.refresh}'));
    see(await c.exchange(code));
    see(await owner.act('bind', {'binder': 'none', 'phrase': phrase, 'fallback': 'nothing'}));
    see(await owner.act(phrase, {'owner_key': bench.ownerKey}));
    bench.files.failAt = (operation) => operation.startsWith('append');
    see(await owner.act('bind', {'binder': 'b1', 'phrase': wrong, 'fallback': 'nothing'}));
    see(await owner.page());
    bench.files.failAt = null;
    await bench.restart();
    await owner.signIn();
    see(await owner.page());
    final kept = filesOf(bench.dataPath);
    expect(kept.keys, contains('access-log.jsonl'));
    expect(kept['access-log.jsonl'], contains('read_page'), reason: 'the scan reads a log with something in it');
    await bench.stop();
    final out = StringBuffer(), err = StringBuffer(), stop = Completer<void>();
    final running = runConnector(
      ['--data-dir', bench.dataPath, '--binder-root', bench.root, '--public-origin', origin, '--port', '0'],
      out: out,
      err: err,
      stop: stop.future,
      // The program that runs this test isn't noted_connector (see start_test.dart).
      isLockHeld: (_) async => true,
    );
    await untilListening(running, err);
    stop.complete();
    expect(await running, 0);

    final secrets = {
      'the owner key': bench.ownerKey, 'the phrase': phrase, 'a wrong phrase': wrong, 'the filed text': filed, 'the query': query, //
      'the code': code, 'the verifier': c.verifier, 'a spent refresh token': oldRefresh, 'the refresh token': c.refresh!,
      'a spent access token': oldAccess, 'the access token': c.access!, 'the page': 'The tram is yellow',
      for (final (i, cookie) in cookies.indexed) 'cookie $i': cookie,
    };
    final places = {'an answer': seen.join('\n'), ...kept, 'problems': bench.problems.join('\n'), 'stdout': '$out', 'stderr': '$err'};
    for (final MapEntry(key: name, value: secret) in secrets.entries) {
      for (final MapEntry(key: place, value: text) in places.entries) {
        for (final form in {secret, jsonEncode(secret), base64.encode(utf8.encode(secret))}) {
          expect(text.contains(form), isFalse, reason: '$name in $place');
        }
      }
    }
  });
}
