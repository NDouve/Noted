// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'fixture.dart';

// The local server's read answers and tool definitions, byte for byte as they
// were before the remote tools (run 2026-12-24-01): fixtures/local_answers.json
// was made from the commit before them. It holds what a remote connection is
// not shown: a seal's source ids, a box link that could lead to two boxes, a
// link to a hidden page in a flow's snapshot.
// The 'code page' answers were made the same way from ed94dabc, before the server
// showed Plan boxes and filtered links in code; the page has no `noted:` link.
// Changed since, by design: the descriptions, and where a match in the code page
// is (lane ai-reads).

const _at = Bounds(0, 0, 100, 40);
const _sealed = 'b0c0000000000001', _dup = 'b0c0000000000002', _far = 'b0c0000000000003';

NotedPage _extraPage() => page(
  'f1c0000000000001',
  'Links',
  ai: 'open',
  nodes: [
    (box(_sealed, 'noted.note', simpleNote('walrus sealed'), _at)).withSeal(
      BoxSeal(
        rev: 'r',
        at: 1,
        by: 'steward',
        from: 0,
        to: 86400000,
        reason: 'done',
        source: const BoxSealSource(page: Ids.hidden, box: 'n3', title: 'Hidden diary'),
      ),
    ),
    box(_dup, 'noted.note', simpleNote('walrus one'), const Bounds(0, 100, 100, 40)),
    box('links', 'noted.note', {
      'document': {
        'type': 'page',
        'children': [
          for (final (text, href) in [
            ('to two', 'noted:box/$_dup'),
            ('to hidden', 'noted:box/$_far'),
            ('to one', 'noted:box/$_sealed'),
            ('page', 'noted:page/${Ids.hidden}'),
          ])
            {
              'type': 'paragraph',
              'data': {
                'delta': [
                  {
                    'insert': text,
                    'attributes': {'href': href},
                  },
                ],
              },
            },
        ],
      },
    }, const Bounds(0, 200, 100, 40)),
    box('flow', 'noted.flow', {
      'view': 'timeline',
      'statuses': [
        {'id': 'todo', 'label': 'Not started', 'order': 'a'},
      ],
      'groups': <Object?>[],
      'items': [
        {
          'id': 'i1',
          'title': 'walrus [diary](noted:page/${Ids.hidden})',
          'notes': '[plans](noted:page/${Ids.public}) noted:page/${Ids.hidden}',
          'status': 'todo',
          'order': 'a',
        },
      ],
      'links': <Object?>[],
    }, const Bounds(0, 300, 100, 40)),
  ],
);

NotedPage _secondPage() =>
    page('f1c0000000000002', 'Links two', ai: 'open', nodes: [box(_dup, 'noted.note', simpleNote('walrus two'), _at)]);

NotedPage _hiddenPage() =>
    page('f1c0000000000003', 'Links hidden', ai: 'guarded', nodes: [box(_far, 'noted.note', simpleNote('walrus far'), _at)]);

NotedPage _codePage() => page(
  'f1c0000000000004',
  'Code',
  ai: 'open',
  nodes: [
    box('code', 'noted.code', {'language': 'dart', 'text': 'final gnu = a[i](j); // [x](https://example.com) ```'}, _at),
    box('text', 'noted.textfile', {
      'file': {'name': 'R&D (1).txt', 'size': 9000, 'hash': 'h', 'file': 'h.txt'},
      'preview': 'gnu preview',
    }, const Bounds(0, 100, 100, 40)),
    box('draft', 'noted.textfile', {
      'file': {'name': 'b.md', 'size': 3, 'hash': 'h', 'data': 'YWJj'},
      'preview': 'abc',
      'draft': 'gnu draft [a](b)',
      'draftBy': 'd',
    }, const Bounds(0, 200, 100, 40)),
    box('bad', 'noted.code', {'text': 'gnu'}, const Bounds(0, 300, 100, 40)),
  ],
);

Future<Map<String, Object?>> _answers() async {
  final root = Directory.systemTemp.createTempSync('noted_mcp_local');
  try {
    final data = writeFixture(root);
    for (final p in [_extraPage(), _secondPage(), _hiddenPage()]) {
      File('${data.path}/pages/${p.id}.canvas').writeAsStringSync(writePage(p));
    }
    final library = await NotedLibrary.load(data);
    final out = <String, Object?>{};
    void put(String name, ToolOutput o) => out[name] = [o.text, o.isError];
    for (final (who, tools) in [('no code', NotedTools(library)), ('granted', NotedTools(library, granted: privilegedIds))]) {
      put('$who list_pages', tools.listPages());
      for (final id in [...openIds, ...privilegedIds, ...guardedIds, 'f1c0000000000001', 'f1c0000000000002', 'nowhere']) {
        put('$who read_page $id', tools.readPage(id));
      }
      for (final id in ['note', _dup, 'links', 'flow', _sealed, _far, 'n3', 'n20', 'enc', 'nowhere']) {
        put('$who read_box $id', tools.readBox(id));
      }
      for (final q in ['zebra', 'walrus', 'diary', Ids.hidden, 'giraffe', '"zebra socks"', '', 'nothingatall']) {
        put('$who search $q', tools.search(q));
      }
    }
    // A library of its own, so the answers above stay as they were recorded.
    File('${data.path}/pages/f1c0000000000004.canvas').writeAsStringSync(writePage(_codePage()));
    final tools = NotedTools(await NotedLibrary.load(data));
    put('code page read_page', tools.readPage('f1c0000000000004'));
    for (final id in ['code', 'text', 'draft', 'bad']) {
      put('code page read_box $id', tools.readBox(id));
    }
    for (final q in ['gnu', 'R&D', 'example.com']) {
      put('code page search $q', tools.search(q));
    }
    for (final t in [NotedMcpServer.listPagesTool, NotedMcpServer.readPageTool, NotedMcpServer.readBoxTool, NotedMcpServer.searchTool]) {
      out['tool ${t.name}'] = jsonEncode(t);
    }
    return out;
  } finally {
    root.deleteSync(recursive: true);
  }
}

void main() {
  test('every local read answer and tool definition is as it was, byte for byte', () async {
    final saved = jsonDecode(File('test/fixtures/local_answers.json').readAsStringSync()) as Map<String, Object?>;
    final now = await _answers();
    expect(now.keys, saved.keys);
    for (final e in saved.entries) {
      expect(now[e.key], e.value, reason: e.key);
    }
    // What makes it a guard: the local answers do show these.
    expect('${saved['no code read_page f1c0000000000001']}', allOf(contains('n3'), contains('noted:box/$_dup')));
    expect('${saved['no code search diary']}', contains(Ids.hidden));
  });
}
