// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/access_log.dart';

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
