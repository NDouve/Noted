// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/access_log.dart';
import 'package:noted_core/noted_core_read.dart';

import 'support/bench.dart';

void main() {
  late Bench bench;
  setUp(() async {
    bench = await Bench.start();
    bench.store
      ..change('default', {'binder': 'b1', 'folder': 'b1/Trips', 'permission': 'readAndFile'})
      ..change('default', {'binder': 'b2', 'folder': 'b2/Taxes', 'permission': 'read'});
  });
  tearDown(() => bench.dispose());

  File log() => File('${bench.dataPath}/${AccessLog.fileName}');
  List<Map<String, Object?>> lines() => [
    for (final l in const LineSplitter().convert(log().readAsStringSync())) jsonDecode(l) as Map<String, Object?>,
  ];

  test('one line for each thing a call reached: when, which connection, tool, binder and outcome, and nothing else', () async {
    final c = Client(bench);
    await c.connect(Browser(bench));
    final id = c.connectionId;
    await c.call('read_page', {'page_id': form});
    await c.call('read_box', {'box_id': 'b${lisbon.substring(1)}'});
    await c.call('read_page', {'page_id': 'SENTINEL-1'});
    await c.call('search', {'query': 'SENTINEL-2'});
    await c.call('file_to_inbox', {'text': 'SENTINEL-3', 'title': 'SENTINEL-4', 'entry_id': 'SENTINEL-5', 'binder': 'Trips'});
    Map<String, Object?> line(String tool, String? binder, String outcome) => {
      'v': 1,
      'time': '2026-12-24T10:00:00.000Z',
      'connection': id,
      'tool': tool,
      'binder': binder,
      'outcome': outcome,
    };
    expect(lines(), [
      line('read_page', 'b2', 'ok'),
      line('read_box', 'b1', 'ok'),
      line('read_page', null, 'no_such_page'),
      line('search', 'b1', 'ok'),
      line('search', 'b2', 'ok'),
      line('file_to_inbox', 'b1', 'started'),
      line('file_to_inbox', 'b1', 'filed'),
    ]);
    expect(log().readAsStringSync(), isNot(anyOf(contains('SENTINEL'), contains(c.access!), contains('Lisbon'), contains('Trips'))));
  });

  test('a page in a file of another name is still logged with its binder', () async {
    File('${bench.root}/Taxes/$form.canvas').renameSync('${bench.root}/Taxes/$form-PC.canvas');
    final c = Client(bench);
    await c.connect(Browser(bench));
    if ((await c.call('read_page', {'page_id': form})).$1 != 'ok') fail('not read');
    expect(lines().last['binder'], 'b2');
  });

  test('the line of a page and of a box names the binder they were read from, not one with a file of that name', () async {
    const other = 'a000000000000003';
    File('${bench.root}/Taxes/$form.canvas').renameSync('${bench.root}/Taxes/other.canvas');
    File('${bench.root}/Trips/$form.canvas').writeAsStringSync(writePage(note(other, 'Another page', 'Not asked for.')));
    final c = Client(bench);
    await c.connect(Browser(bench));
    if ((await c.call('read_page', {'page_id': form})).$1 != 'ok') fail('not read');
    if ((await c.call('read_box', {'box_id': 'b${form.substring(1)}'})).$1 != 'ok') fail('not read');
    expect([for (final l in lines()) (l['tool'], l['binder'])], [('read_page', 'b2'), ('read_box', 'b2')]);
  });

  test('a call that was refused before anything was read has its line too, with the outcome and never what was sent', () async {
    final c = Client(bench);
    await c.connect(Browser(bench));
    Future<Object?> code(Map<String, Object?> params) async =>
        ((await c.send({'id': 1, 'method': 'tools/call', 'params': params})).json['error']! as Map<String, Object?>)['code'];
    expect(await code({'name': 'SENTINEL-1', 'arguments': <String, Object?>{}}), -32602);
    expect(
      await code({
        'name': 'read_page',
        'arguments': ['SENTINEL-2'],
      }),
      -32602,
    );
    expect(await code({'name': 5}), -32602);
    expect((await c.call('read_page', {'page_id': form, 'SENTINEL-3': 'SENTINEL-4'})).$1, 'invalid_arguments');
    bench.storage.onRead = () async => throw const FileSystemException('SENTINEL-5');
    expect((await c.call('read_page', {'page_id': form})).$1, 'unavailable');
    bench.storage.onRead = () async => bench.store.change('callback', {'uri': 'https://app.example.com/callback'});
    await c.call('list_pages');
    bench.storage.onRead = () async => bench.store.change('label', {'connection': c.connectionId, 'label': 'New'});
    expect((await c.call('search', {'query': 'x'})).$1, 'try_again');
    expect([for (final l in lines()) (l['tool'], l['binder'], l['outcome'])], [
      (null, null, 'no_such_tool'),
      ('read_page', null, 'invalid_arguments'),
      (null, null, 'no_such_tool'),
      ('read_page', null, 'invalid_arguments'),
      ('read_page', null, 'unavailable'),
      ('list_pages', 'b1', 'ok'),
      ('list_pages', 'b2', 'ok'),
      ('search', null, 'try_again'),
    ]);
    expect({for (final l in lines()) l['connection']}, {c.connectionId});
    expect(log().readAsStringSync(), isNot(contains('SENTINEL')));
  });

  test('every way a tool call is refused at the door has one line, with nothing the client sent', () async {
    final c = Client(bench);
    await c.connect(Browser(bench));
    const call = {
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {'name': 'read_page', 'arguments': {'page_id': form}, 'x': 'SENTINEL'}, //
    };
    final auth = {'authorization': 'Bearer ${c.access}'};
    for (final (message, headers, status, outcome) in <(Object, Map<String, String>, int, String)>[
      ({...call, 'params': ['SENTINEL']}, {}, 200, 'invalid_arguments'),
      ({...call, 'params': 'SENTINEL'}, {}, 200, 'invalid_arguments'),
      ({...call, 'jsonrpc': 'SENTINEL'}, {}, 400, 'invalid_request'),
      ({...call, 'id': ['SENTINEL']}, {}, 400, 'invalid_request'),
      ({...call}..remove('id'), {}, 202, 'invalid_request'),
      ([call, call], {}, 400, 'invalid_request'),
      (call, {'accept': 'text/SENTINEL'}, 406, 'not_acceptable'),
      (call, {'mcp-protocol-version': 'SENTINEL'}, 400, 'unsupported_protocol_version'),
    ]) {
      final before = log().existsSync() ? lines().length : 0;
      final reason = '$message $headers';
      expect((await bench.postJson('/mcp', message, headers: {...auth, ...headers})).status, status, reason: reason);
      final all = log().existsSync() ? lines() : const <Map<String, Object?>>[];
      expect(
        [for (final l in all.skip(before)) (l['connection'], l['tool'], l['binder'], l['outcome'])],
        [(c.connectionId, null, null, outcome)],
        reason: reason,
      );
    }
    final before = lines().length;
    for (final m in [
      {'id': 1, 'method': 'ping', 'params': <Object?>[]},
      {'id': 1, 'method': 'SENTINEL'},
    ]) {
      await c.send(m);
    }
    expect(lines(), hasLength(before), reason: 'only tool calls are logged');
    expect(log().readAsStringSync(), isNot(contains('SENTINEL')));
  });

  test('a line a stop left half written stays, and the next is whole', () async {
    final c = Client(bench);
    await c.connect(Browser(bench));
    await c.call('list_pages');
    final whole = log().readAsStringSync();
    log().writeAsStringSync('$whole{"v":1,"ti');
    await c.call('read_page', {'page_id': lisbon});
    final now = const LineSplitter().convert(log().readAsStringSync());
    expect(log().readAsStringSync(), startsWith('$whole{"v":1,"ti\n'));
    expect(jsonDecode(now.last), containsPair('tool', 'read_page'));
  });

  test('a call that can\'t be logged gives nothing and files nothing', () async {
    final c = Client(bench);
    await c.connect(Browser(bench));
    bench.files.failAt = (operation) => operation.startsWith('append access-log');
    expect(await c.call('read_page', {'page_id': lisbon}), ('unavailable', null));
    expect((await c.call('file_to_inbox', {'text': 'x', 'entry_id': 'e'})).$1, 'unavailable');
    expect(bench.inbox.requests, isEmpty);
    bench.files.failAt = null;
    expect((await c.call('read_page', {'page_id': lisbon})).$1, 'ok');
  });
}
