// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_core/src/format/link_filter.dart' show linkFilterSteps, resetLinkFilterSteps;
import 'package:noted_mcp/noted_mcp.dart';

import 'fixture.dart';

// The flow box (noted.flow) is read from saved data through noted_core's
// flowAiText, without the module: the snapshot and the canonical data, with
// links in notes filtered like a note's. A v2 flow box is never parsed.

const _flowPage = 'f10e000000000001';

Map<String, Object?> _flowData() => {
  'view': 'timeline',
  'zoom': 'week',
  'statuses': [
    {'id': 'todo', 'label': 'Not started', 'order': 'a'},
    {'id': 'doing', 'label': 'In progress', 'order': 'b'},
    {'id': 'done', 'label': 'Done', 'done': true, 'order': 'd'},
  ],
  'groups': <Object?>[],
  'items': [
    {
      'id': 'i1',
      'title': 'Design review',
      'notes': 'See [diary](noted:page/${Ids.hidden}) and [plans](noted:page/${Ids.public})',
      'status': 'doing',
      'owner': 'Sam',
      'start': '2026-12-01',
      'end': '2026-12-05',
      'order': 'a',
    },
    {'id': 'i2', 'title': 'Build', 'status': 'todo', 'start': '2026-12-08', 'order': 'b'},
  ],
  'links': [
    {'id': 'l1', 'from': 'i1', 'to': 'i2', 'kind': 'depends'},
  ],
};

void main() {
  late Directory root;
  late Directory data;
  late List<String> decoded;

  Object? counting(RawJson r) {
    decoded.add(r.text);
    return r.decode();
  }

  BoxRecord flowBox(String id, Object? d, int v) => BoxRecord.create(
    id: id,
    typeId: 'noted.flow',
    dataVersion: v,
    bounds: const Bounds(0, 0, 700, 300),
    data: RawJson.encode(d),
    snapshotText: '',
    rev: 'r',
  );

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_flow');
    data = writeFixture(root);
    decoded = [];
    final p = page(_flowPage, 'Flow page', ai: 'open', nodes: [
      flowBox('flow1', _flowData(), 1),
      flowBox('flow2', {..._flowData(), 'x-secret': secret}, 2),
    ]);
    File('${data.path}/pages/$_flowPage.canvas').writeAsStringSync(writePage(p));
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('read_box shows a v1 flow box as its snapshot and canonical data', () async {
    final tools = NotedTools(await NotedLibrary.load(data), decode: counting);
    final out = tools.readBox('flow1');
    expect(out.isError, isFalse);
    expect(out.text, contains('**flow** · box `flow1`'));
    expect(out.text, contains('2 items: 1 not started, 1 in progress'));
    expect(out.text, contains('- [In progress] Design review · owner Sam · 2026-12-01 → 2026-12-05'));
    expect(out.text, contains('Links:\n- Build depends on Design review'));
    expect(out.text, contains('```json'));
    final json = RegExp(r'```json\n([\s\S]*?)\n```').firstMatch(out.text)!.group(1)!;
    expect((jsonDecode(json) as Map<String, Object?>)['items'], hasLength(2));
  });

  test('a link in notes to a page AI can\'t see keeps only its text, in both parts', () async {
    final tools = NotedTools(await NotedLibrary.load(data));
    final text = tools.readBox('flow1').text;
    expect(text, isNot(contains(Ids.hidden)));
    expect(text, contains('See diary and'));
    expect(text, contains(Ids.public));
  });

  test('read_page and read_box say each link as a sentence; a label link and an unknown kind keep the arrow', () async {
    final flow = {
      'items': [
        {'id': 'a', 'title': 'Strip out', 'start': '2026-12-01', 'end': '2026-12-05', 'order': 'a'},
        {'id': 'b', 'title': 'Rewiring', 'start': '2026-12-03', 'order': 'b'},
      ],
      'links': [
        for (final (id, kind) in [('l1', 'depends'), ('l2', 'leads'), ('l3', 'reports'), ('l4', 'label'), ('l5', 'blocks'), ('l6', null)])
          {'id': id, 'from': 'a', 'to': 'b', 'kind': ?kind, if (id == 'l1') 'label': 'cables', if (id == 'l1') 'x': 1},
      ],
    };
    final p = page(_flowPage, 'Flow page', ai: 'open', nodes: [flowBox('flow1', flow, 1)]);
    File('${data.path}/pages/$_flowPage.canvas').writeAsStringSync(writePage(p));
    final tools = NotedTools(await NotedLibrary.load(data));
    for (final text in [tools.readBox('flow1').text, tools.readPage(_flowPage).text]) {
      final at = text.indexOf('Links:\n');
      final lines = text.substring(at).split('\n').skip(1).take(6).toList();
      expect(lines[0], allOf(startsWith('- Rewiring depends on Strip out · cables · violated'), contains('x')));
      expect(lines[1], '- Strip out leads to Rewiring');
      expect(lines[2], '- Strip out reports to Rewiring');
      expect(lines[3], '- Strip out → Rewiring (label)');
      expect(lines[4], startsWith('- Strip out → Rewiring (blocks)'));
      expect(lines[5], startsWith('- Strip out → Rewiring (no kind)'));
    }
    // Search keeps the saved text.
    expect(tools.search('"Strip out → Rewiring (leads to)"').text, contains(_flowPage));
    expect(tools.search('"Strip out leads to"').text, isNot(contains(_flowPage)));
  });

  test('a note of 256 Ki "[" is read in linear work', () async {
    const size = 256 * 1024;
    final flow = _flowData();
    ((flow['items']! as List).first as Map<String, Object?>)['notes'] = '[' * size;
    final p = page(_flowPage, 'Flow page', ai: 'open', nodes: [flowBox('flow1', flow, 1)]);
    File('${data.path}/pages/$_flowPage.canvas').writeAsStringSync(writePage(p));
    final tools = NotedTools(await NotedLibrary.load(data));
    resetLinkFilterSteps();
    expect(tools.readBox('flow1').text, contains('[' * size));
    expect(linkFilterSteps, inInclusiveRange(size, 3 * size));
  });

  test('search matches the snapshot only', () async {
    final tools = NotedTools(await NotedLibrary.load(data));
    expect(tools.search('Design review').text, contains(_flowPage));
    // "notes" is only a key in the data, never in the snapshot.
    expect(tools.search('notes').text, isNot(contains(_flowPage)));
  });

  test('a v2 flow box is a placeholder and its data is never parsed', () async {
    final tools = NotedTools(await NotedLibrary.load(data), decode: counting);
    final out = tools.readBox('flow2');
    expect(out.text, contains('**unsupported** · box `flow2`'));
    expect(out.text, isNot(contains(secret)));
    expect(tools.search(secret).text, isNot(contains(_flowPage)));
    expect(decoded.where((t) => t.contains(secret)), isEmpty);
  });
}
