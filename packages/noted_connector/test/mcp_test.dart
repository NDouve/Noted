// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/derivations.dart';
import 'package:noted_connector/src/local_storage.dart';
import 'package:noted_connector/src/mcp_endpoint.dart';
import 'package:noted_connector/src/state.dart';
import 'package:noted_connector/src/store.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import '../../noted_mcp/test/fixture.dart';
import 'support/bench.dart';

void main() {
  late Bench bench;
  late Browser browser;
  setUp(() async {
    bench = await Bench.start();
    browser = Browser(bench);
  });
  tearDown(() => bench.dispose());

  void give(String binder, String folder, [Permission permission = Permission.read]) =>
      bench.store.change('default', {'binder': binder, 'folder': '$binder/$folder', 'permission': permission.name});
  Future<Client> connected() async {
    final c = Client(bench);
    await c.connect(browser);
    return c;
  }

  Future<void> bind(String binder, String phrase, Fallback fallback) async => bench.store.change('bind', {
    'binder': binder,
    ...ConnectorState.bindingJson(Binding.forKey(await Bench.quickKey(phrase, bench.store.state.salt), fallback)),
  });

  test('a cut page names its boxes, not a heading written in a note', () async {
    Map<String, Object?> line(List<(String, String?)> parts) => {
      'type': 'paragraph',
      'data': {
        'delta': [
          for (final (text, look) in parts)
            {
              'insert': text,
              if (look != null) 'attributes': {look: true},
            },
        ],
      },
    };
    final said = {
      'document': {
        'type': 'page',
        'children': [
          line([('note', 'bold'), (' · box ', null), ('not-a-box', 'code')]),
          for (var i = 0; i < 40; i++) line([('word ' * 1000, null)]),
        ],
      },
    };
    bench.putBinder(
      'b1',
      'Trips',
      pages: [
        page(
          lisbon,
          'Lisbon',
          nodes: [
            box('first', 'noted.note', simpleNote('Short.'), const Bounds(0, 0, 100, 40)),
            box('second', 'noted.note', said, const Bounds(0, 100, 100, 40)),
            box('third', 'noted.note', simpleNote('Last.'), const Bounds(0, 200, 100, 40)),
          ],
        ),
      ],
    );
    give('b1', 'Trips');
    final c = await connected();
    final a = await c.send({
      'id': 1,
      'method': 'tools/call',
      'params': {
        'name': 'read_page',
        'arguments': {'page_id': lisbon},
      },
    });
    final content = (a.json['result']! as Map<String, Object?>)['content']! as List<Object?>;
    final json = jsonDecode((content.single! as Map<String, Object?>)['text']! as String) as Map<String, Object?>;
    expect(json['data'], contains('\n**note** · box `not-a-box`'), reason: 'as a box is headed');
    expect(json['boxes'], ['second', 'third']);
  });

  group('while the storage can\'t file,', () {
    Future<Object?> said(Client c, String method) async =>
        (await c.send({
          'id': 1,
          'method': method,
          'params': {'protocolVersion': '2025-11-25'},
        })).json['result'];

    test('the page and the AI\'s instructions say so, whatever is allowed; the grant keeps what was allowed', () async {
      give('b1', 'Trips', Permission.readAndFile);
      final promise = [contains('file to its inbox'), contains('adds an entry'), contains('Adds one entry')];
      for (final can in [true, false]) {
        if (!can) {
          bench.shipped = true;
          await bench.restart();
        }
        final c = Client(bench);
        final page = await browser.get(c.target());
        final consent = await browser.post('/authorize', {
          'transaction': page.field('transaction'),
          'csrf': page.field('csrf'),
          'action': 'sign_in',
          'owner_key': bench.ownerKey,
        });
        await c.connect(browser);
        final instructions = ((await said(c, 'initialize'))! as Map<String, Object?>)['instructions'];
        final tools = jsonEncode(await said(c, 'tools/list'));
        expect(consent.body, can ? promise[0] : isNot(promise[0]));
        expect(instructions, can ? promise[1] : isNot(promise[1]));
        expect(tools, can ? promise[2] : isNot(promise[2]));
        if (can) continue;
        const says = 'This server can\'t file to an inbox now';
        expect(consent.body, contains('Filing to its inbox is allowed too, but this server can&#39;t do that now.'));
        expect(instructions, contains(says));
        expect(tools, contains(says));
        expect(await c.call('file_to_inbox', {'text': 'x', 'entry_id': 'e'}), ('not_filed', LocalStorage.noFiling));
        expect(bench.store.state.connections[c.connectionId]!.grants, {'b1': (permission: Permission.readAndFile, folderId: 'b1/Trips')});
      }
    });
  });

  group('the transport', () {
    test('without a token that stands, 401 says where to look, whatever the method', () async {
      await connected();
      for (final token in [null, 'Bearer ', 'Bearer nonsense', 'Basic x']) {
        for (final method in ['POST', 'GET', 'DELETE']) {
          final a = await bench.send(method, '/mcp', headers: {'authorization': token});
          expect(a.status, 401, reason: '$method $token');
          expect(a.header('www-authenticate'), 'Bearer resource_metadata="$origin/.well-known/oauth-protected-resource/mcp"');
        }
      }
    });

    test('initialize agrees on a version it knows, and offers tools only', () async {
      final c = await connected();
      for (final (asked, given) in [('2025-11-25', '2025-11-25'), ('2025-06-18', '2025-06-18'), ('2024-11-05', '2025-11-25'), ('2099-01-01', '2025-11-25')]) {
        final a = await c.send(
          {
            'id': 'one',
            'method': 'initialize',
            'params': {
              'protocolVersion': asked,
              'capabilities': <String, Object?>{},
              'clientInfo': {'name': 'x', 'version': '1'},
            },
          },
          headers: {'mcp-protocol-version': null},
        );
        expect((a.status, a.json['id'], a.header('content-type')), (200, 'one', 'application/json'));
        final result = a.json['result']! as Map<String, Object?>;
        expect(result['protocolVersion'], given);
        expect(result['capabilities'], {'tools': <String, Object?>{}});
        expect(result['instructions'], RemoteTools.instructions);
        expect(a.header('mcp-session-id'), isNull);
      }
    });

    test('lists the remote tools as they are, and answers a ping', () async {
      final c = await connected();
      final a = await c.send({'id': 1, 'method': 'tools/list'});
      expect((a.json['result']! as Map<String, Object?>)['tools'], jsonDecode(jsonEncode(RemoteTools.tools)));
      expect((await c.send({'id': 2, 'method': 'ping'})).json, {'jsonrpc': '2.0', 'id': 2, 'result': <String, Object?>{}});
    });

    test('a notification or an answer gets 202 and no body', () async {
      final c = await connected();
      for (final m in [
        {'method': 'notifications/initialized'},
        {'id': 3, 'result': <String, Object?>{}},
      ]) {
        final a = await c.send(m);
        expect((a.status, a.body), (202, ''));
      }
    });

    test('GET and DELETE are 405, another protocol version or a batch 400, no JSON wanted 406', () async {
      final c = await connected();
      final auth = {'authorization': 'Bearer ${c.access}'};
      expect((await bench.send('GET', '/mcp', headers: auth)).status, 405);
      expect((await bench.send('DELETE', '/mcp', headers: auth)).status, 405);
      expect((await c.send({'id': 1, 'method': 'ping'}, headers: {'mcp-protocol-version': '1999-01-01'})).status, 400);
      expect((await bench.postJson('/mcp', [<String, Object?>{}], headers: auth)).status, 400);
      expect((await c.send({'id': null, 'method': 'ping'})).status, 400);
      expect((await c.send({'id': 1, 'method': 'ping'}, headers: {'accept': 'text/html'})).status, 406);
    });

    test('nothing else is offered, and an error repeats nothing of the request', () async {
      final c = await connected();
      for (final method in ['resources/list', 'prompts/list', 'logging/setLevel', 'completion/complete', 'roots/SENTINEL']) {
        final a = await c.send({'id': 1, 'method': method});
        expect((a.json['error']! as Map<String, Object?>)['code'], -32601);
        expect(a.body, isNot(contains('SENTINEL')));
      }
      for (final params in [
        {'name': 'SENTINEL'},
        {'name': 'write_box', 'arguments': <String, Object?>{}},
        {'name': 'read_page', 'arguments': 'SENTINEL'},
        'SENTINEL',
      ]) {
        final a = await c.send({'id': 1, 'method': 'tools/call', 'params': params});
        expect((a.json['error']! as Map<String, Object?>)['code'], -32602);
        expect(a.body, isNot(contains('SENTINEL')));
      }
      expect((await c.call('read_page', {'page': 'SENTINEL'})).$1, 'invalid_arguments');
    });
  });

  group('the grants', () {
    test('reads and files what the connection was given', () async {
      give('b1', 'Trips', Permission.readAndFile);
      final c = await connected();
      final (status, pages) = await c.call('list_pages');
      expect(status, 'ok');
      expect([for (final p in pages! as List<Object?>) (p! as Map<String, Object?>)['title']], ['Lisbon']);
      expect((await c.call('read_page', {'page_id': lisbon})).$2, contains('The tram is yellow.'));
      expect((await c.call('search', {'query': 'tram'})).$1, 'ok');
      expect((await c.call('file_to_inbox', {'text': 'Book it.', 'entry_id': 'e1'})).$1, 'filed');
      expect(utf8.decode(bench.inbox.files['b1/Trips']!.bytes), contains('Book it.'));
    });

    for (final isOther in [false, true]) {
      test('a binder folder with another name now, ${isOther ? 'another binder in' : 'nothing under'} the old one: read, not filed to', () async {
        give('b1', 'Trips', Permission.readAndFile);
        final c = await connected();
        bench.binderFolder('Trips').renameSync(bench.binderFolder('Moved').path);
        if (isOther) bench.putBinder('b9', 'Other', folder: 'Trips');
        expect((await c.call('read_page', {'page_id': lisbon})).$1, 'ok');
        final (status, why) = await c.call('file_to_inbox', {'text': 'x', 'entry_id': 'e1'});
        expect([status, why], ['not_filed', contains('in another folder now')]);
        expect(bench.inbox.writes, 0);
      });
    }

    test('one connection\'s token never reaches another\'s binders', () async {
      give('b1', 'Trips', Permission.readAndFile);
      final a = await connected();
      bench.store
        ..change('remove', {'binder': 'b1'})
        ..change('grant', {'connection': a.connectionId, 'binder': 'b1', 'folder': 'b1/Trips', 'permission': 'readAndFile'});
      give('b2', 'Taxes');
      final b = await connected();
      expect((await a.call('read_page', {'page_id': lisbon})).$1, 'ok');
      expect((await b.call('read_page', {'page_id': form})).$1, 'ok');
      expect(await b.call('read_page', {'page_id': lisbon}), ('no_such_page', null));
      expect(await a.call('read_page', {'page_id': form}), ('no_such_page', null));
      expect((await b.call('read_box', {'box_id': 'b${lisbon.substring(1)}'})).$1, 'no_such_box');
      expect((await b.call('file_to_inbox', {'text': 'x', 'entry_id': 'e', 'binder': 'Trips'})).$1, 'no_such_binder');
      expect(jsonEncode((await b.call('search', {'query': 'tram'})).$2), isNot(contains('yellow')));
      expect(bench.inbox.writes, 0);
    });

    test('a revoked connection fails on its next call, and another\'s goes on', () async {
      give('b1', 'Trips');
      final a = await connected(), b = await connected();
      bench.store.change('revoke', {'connection': a.connectionId});
      expect((await a.call('read_page', {'page_id': lisbon})).$1, '401');
      expect((await a.send({'id': 1, 'method': 'tools/list'})).status, 401);
      expect((await b.call('read_page', {'page_id': lisbon})).$1, 'ok');
    });

    test('revoked while the page is read: the page is not given', () async {
      give('b1', 'Trips');
      final c = await connected();
      final id = c.connectionId;
      bench.storage.onRead = () async => bench.store.change('revoke', {'connection': id});
      final a = await c.send({
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'read_page',
          'arguments': {'page_id': lisbon},
        },
      });
      expect(a.status, 401);
      expect(a.body, isNot(contains('yellow')));
    });

    test('taken back after the tools were done, before the answer leaves: it is not given', () async {
      // The access log is the last thing a call does; the settings change in it.
      give('b1', 'Trips');
      for (final change in ['revoke', 'grant']) {
        final c = await connected();
        final id = c.connectionId;
        bench.files.failAt = (operation) {
          if (operation.startsWith('append access-log')) {
            bench.files.failAt = null;
            bench.store.change(change, {
              'connection': id,
              if (change == 'grant') ...{'binder': 'b1', 'folder': 'b1/Trips', 'permission': null},
            });
          }
          return false;
        };
        expect(await c.call('read_page', {'page_id': lisbon}), (change == 'revoke' ? '401' : 'try_again', null));
      }
    });

    test('taken back after the tools gave their answer: this last check alone holds it back', () async {
      give('b1', 'Trips');
      for (final change in ['revoke', 'grant']) {
        final c = await connected();
        final id = c.connectionId;
        final endpoint = McpEndpoint(bench.authority, ConnectionGrants(bench.store, bench.storage.kind), Derivations(), (connection, tool, arguments, {required revision}) async {
          bench.store.change(change, {
            'connection': id,
            if (change == 'grant') ...{'binder': 'b1', 'folder': 'b1/Trips', 'permission': null},
          });
          return (text: '{"status":"ok","data":"The tram is yellow."}', isError: false, boxes: const <RenderedBox>[]);
        }, (_, _, _) {}, canFile: () => true);
        await bench.answerMcpWith(endpoint.handle);
        expect(await c.call('read_page', {'page_id': lisbon}), (change == 'revoke' ? '401' : 'try_again', null));
        await bench.restart();
      }
    });

    test('revoked just before a filing is written: nothing is written', () async {
      give('b1', 'Trips', Permission.readAndFile);
      for (final change in ['revoke', 'grant']) {
        final c = await connected();
        final id = c.connectionId;
        bench.storage.beforeCommit = () {
          bench.storage.beforeCommit = null;
          bench.store.change(change, {
            'connection': id,
            if (change == 'grant') ...{'binder': 'b1', 'folder': 'b1/Trips', 'permission': 'read'},
          });
        };
        expect((await c.call('file_to_inbox', {'text': 'x', 'entry_id': 'e1'})).$1, isNot('filed'));
        expect(bench.inbox.writes, 0);
      }
    });

    test('revoked just after a filing was written: the client is told it was filed', () async {
      give('b1', 'Trips', Permission.readAndFile);
      final c = await connected();
      final id = c.connectionId;
      var lines = 0;
      bench.files.failAt = (operation) {
        // Filing logs that it starts, then its outcome.
        if (operation.startsWith('append access-log') && ++lines == 2) bench.store.change('revoke', {'connection': id});
        return false;
      };
      expect((await c.call('file_to_inbox', {'text': 'x', 'entry_id': 'e1'})).$1, 'filed');
      expect((await c.call('list_pages')).$1, '401');
    });
  });

  test('a page too long for Claude is cut with the way to read the rest', () async {
    bench.putBinder(
      'b1',
      'Trips',
      pages: [
        page(
          lisbon,
          'Long',
          nodes: [
            for (var i = 1; i < 6; i++) box('b00000000000000$i', 'noted.note', simpleNote('word$i ' * 9000), Bounds(0, i * 100, 100, 40)),
          ],
        ),
      ],
    );
    give('b1', 'Trips');
    final c = await connected();
    final a = await c.send({
      'id': 1,
      'method': 'tools/call',
      'params': {
        'name': 'read_page',
        'arguments': {'page_id': lisbon},
      },
    });
    final content = ((a.json['result']! as Map<String, Object?>)['content']! as List<Object?>).single! as Map<String, Object?>;
    final text = content['text']! as String;
    expect(text.length, inInclusiveRange(100000, 150000));
    final json = jsonDecode(text) as Map<String, Object?>;
    expect(json['note'], contains('read_box'));
    final missing = json['boxes']! as List<Object?>;
    expect(missing.last, 'b000000000000005');
    expect((await c.call('read_box', {'box_id': missing.last, 'page_id': lisbon})).$2, contains('word5'));
  });

  test('a page cut in a code block names it and the sheet, plan and code boxes after it, not those shown whole', () async {
    Map<String, Object?> costs(String word) => {
      'v': 1,
      'sheets': [
        {
          'id': 's',
          'name': 'Costs',
          'rows': [
            [word, 7],
          ],
        },
      ],
    };
    Map<String, Object?> code(String text) => {'language': 'dart', 'text': text};
    Bounds row(int i) => Bounds(0, i * 100, 100, 40);
    Future<Map<String, Object?>> read(Client c, String long) async {
      bench.putBinder(
        'b1',
        'Trips',
        pages: [
          page(
            lisbon,
            'Lisbon',
            nodes: [
              box('sheet1', 'noted.sheet', costs('Rent'), row(0)),
              box('plan1', 'noted.plan', {'v': 1}, row(1), snapshot: 'Floor plan one'),
              box('code1', 'noted.code', code('first();'), row(2)),
              box('long', 'noted.code', code(long), row(3)),
              box('sheet2', 'noted.sheet', costs('Food'), row(4)),
              box('plan2', 'noted.plan', {'v': 1}, row(5), snapshot: 'Floor plan two'),
              box('code2', 'noted.code', code('last();'), row(6)),
            ],
          ),
        ],
      );
      final a = await c.send({
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'read_page',
          'arguments': {'page_id': lisbon},
        },
      });
      final content = (a.json['result']! as Map<String, Object?>)['content']! as List<Object?>;
      return jsonDecode((content.single! as Map<String, Object?>)['text']! as String) as Map<String, Object?>;
    }

    give('b1', 'Trips');
    final c = await connected();
    final json = await read(c, 'x' * 200000);
    expect(json['boxes'], ['long', 'sheet2', 'plan2', 'code2']);
    expect(json['data'], allOf(contains('Rent\t7'), contains('Floor plan one'), contains('first();')));
    expect(json['data'], allOf(isNot(contains('Food')), isNot(contains('Floor plan two')), isNot(contains('last();'))));
    for (final (id, text) in [('sheet2', 'Food\t7'), ('plan2', 'Floor plan two'), ('code2', 'last();')]) {
      expect((await c.call('read_box', {'box_id': id, 'page_id': lisbon})).$2, contains(text));
    }
    // A page that fits names none.
    expect((await read(c, 'x')).keys, ['status', 'data']);
  });

  test('a range of a sheet: only its cells, and the log has the binder but no range and no sheet name', () async {
    bench.putBinder(
      'b1',
      'Trips',
      pages: [
        page(
          lisbon,
          'Lisbon',
          nodes: [
            box('s1', 'noted.sheet', {
              'v': 1,
              'sheets': [
                {
                  'id': 's',
                  'name': 'Salaries',
                  'rows': [
                    ['north', 'east'],
                    ['south', 'west'],
                  ],
                },
              ],
            }, const Bounds(0, 0, 100, 40)),
          ],
        ),
      ],
    );
    give('b1', 'Trips');
    final c = await connected();
    final log = File('${bench.dataPath}/access-log.jsonl');
    Future<(String, Object?)> read(String range, String outcome, {String? binder = 'b1'}) async {
      final before = log.existsSync() ? log.readAsLinesSync().length : 0;
      final answer = await c.call('read_box', {'box_id': 's1', 'range': range});
      final line = log.readAsLinesSync().skip(before).single;
      expect(jsonDecode(line), {
        'v': 1,
        'time': bench.now.toIso8601String(),
        'connection': c.connectionId,
        'tool': 'read_box',
        'binder': binder,
        'outcome': outcome,
      });
      expect(line, allOf(isNot(contains(range)), isNot(contains('Salaries'))));
      return answer;
    }

    final (status, data) = await read('Salaries!B2', 'ok');
    expect(status, 'ok');
    expect(data, contains('Salaries!B2\n\tB\n2\twest\n'));
    for (final other in ['north', 'east', 'south']) {
      expect(data, isNot(contains(other)));
    }
    // One that is no range is refused before the box is looked for.
    for (final (bad, binder) in [('Secrets!A1', 'b1'), ('nonsense', null)]) {
      final (status, data) = await read(bad, 'invalid_arguments', binder: binder);
      expect(status, 'invalid_arguments');
      expect(data, startsWith('Give the range as '));
    }
  });

  group('the project phrase', () {
    late Map<String, Completer<void>> held;
    late List<String> derived;
    setUp(() {
      held = {};
      derived = [];
      bench.derive = (phrase, salt) async {
        derived.add(phrase);
        await held[phrase]?.future;
        return Bench.quickKey(phrase, salt);
      };
    });
    Future<void> until(bool Function() done) async {
      for (var i = 0; !done(); i++) {
        if (i == 2000) fail('It never came.');
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    test('opens a bound binder, and another phrase doesn\'t', () async {
      give('b1', 'Trips');
      await bind('b1', 'our phrase', Fallback.nothing);
      final c = await connected();
      final arguments = {'page_id': lisbon};
      expect((await c.call('read_page', {...arguments, 'project_key': 'our phrase'})).$1, 'ok');
      expect((await c.call('read_page', {...arguments, 'project_key': 'another'})).$1, 'no_such_page');
      expect((await c.call('read_page', arguments)).$1, 'no_such_page');
    });

    test('a flood of new phrases on one connection holds up neither another\'s phrase nor a call without one', () async {
      give('b1', 'Trips');
      final flooding = await connected(), other = await connected();
      final stop = Completer<void>();
      final flood = <Future<(String, Object?)>>[];
      for (var i = 0; i < 20; i++) {
        held['f$i'] = stop;
        flood.add(flooding.call('list_pages', {'project_key': 'f$i'}));
      }
      await until(() => derived.isNotEmpty);
      expect((await other.call('list_pages', {'project_key': 'mine'})).$1, 'ok');
      expect((await other.call('list_pages')).$1, 'ok');
      expect((await flooding.call('list_pages')).$1, 'ok', reason: 'without a phrase it waits for none of its own');
      expect(derived, hasLength(2));
      stop.complete();
      expect([for (final a in await Future.wait(flood)) a.$1], everyElement('ok'), reason: 'and none of the flood is refused');
      expect(derived, hasLength(21));
    });

    test('a call whose client has gone leaves the queue', () async {
      give('b1', 'Trips');
      final c = await connected();
      held['first'] = Completer();
      final first = c.call('list_pages', {'project_key': 'first'});
      await until(() => derived.isNotEmpty);
      Future<Socket> raw(String phrase) async {
        final body = jsonEncode({
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/call',
          'params': {
            'name': 'list_pages',
            'arguments': {'project_key': phrase},
          },
        });
        final s = await Socket.connect('127.0.0.1', bench.server.port);
        unawaited(s.done.then<void>((_) {}, onError: (_) {}));
        s.write(
          'POST /mcp HTTP/1.1\r\nhost: noted.example.com\r\nauthorization: Bearer ${c.access}\r\n'
          'content-type: application/json\r\ncontent-length: ${utf8.encode(body).length}\r\n\r\n$body',
        );
        await s.flush();
        return s;
      }

      final gone = [for (var i = 0; i < 5; i++) await raw('gone$i')];
      await until(() => bench.server.waitingPhrases == 5);
      for (final s in gone) {
        s.destroy();
      }
      await until(() => bench.server.waitingPhrases == 0);
      held['first']!.complete();
      expect((await first).$1, 'ok');
      expect((await c.call('list_pages', {'project_key': 'last'})).$1, 'ok');
      expect(derived, ['first', 'last']);
    });
  });
}
