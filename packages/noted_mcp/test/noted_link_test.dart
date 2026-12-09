// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'fixture.dart';

// Page and box links in what the AI reads: kept when their page is reachable,
// reduced to their text when it isn't (a box id is resolved to its page).

const _openBox = 'b000000000000001';
const _hiddenBox = 'b000000000000002';
const _linker = 'c000000000000001';

Map<String, Object?> _links(List<(String, String)> links) => {
  'document': {
    'type': 'page',
    'children': [
      {
        'type': 'paragraph',
        'data': {
          'delta': [
            for (final (text, href) in links) ...[
              {
                'insert': text,
                'attributes': {'href': href},
              },
              {'insert': ' '},
            ],
          ],
        },
      },
    ],
  },
};

void main() {
  late Directory root;
  late NotedLibrary library;

  setUpAll(() async {
    root = Directory.systemTemp.createTempSync('noted_mcp_links');
    final data = writeFixture(root);
    const small = Bounds(0, 0, 100, 40);
    void save(NotedPage p) => File('${data.path}/pages/${p.id}.canvas').writeAsStringSync(writePage(p));
    save(page('c000000000000002', 'Open target', ai: 'open', nodes: [box(_openBox, 'noted.note', simpleNote('x'), small)]));
    save(page('c000000000000003', 'Hidden target', ai: 'guarded', nodes: [box(_hiddenBox, 'noted.note', simpleNote('y'), small)]));
    save(
      page(
        _linker,
        'Linker',
        ai: 'open',
        nodes: [
          box('lnk', 'noted.note', _links([
            ('openpage', 'noted:page/c000000000000002'),
            ('hiddenpage', 'noted:page/c000000000000003'),
            ('openbox', 'noted:box/$_openBox'),
            ('hiddenbox', 'noted:box/$_hiddenBox'),
            ('nobox', 'noted:box/b0000000000000ff'),
            ('nobox2', 'noted:box/b0000000000000fe'),
            ('upper', 'NOTED:page/c000000000000003'),
            ('other', 'noted:page/c000000000000002/../x'),
            ('web', 'https://example.com'),
          ]), small),
        ],
      ),
    );
    library = await NotedLibrary.load(data);
  });
  tearDownAll(() => root.deleteSync(recursive: true));

  test('links to reachable pages and boxes are kept, the rest are plain text', () {
    final text = NotedTools(library).readPage(_linker).text;
    expect(text, contains('[openpage](noted:page/c000000000000002)'));
    expect(text, contains('[openbox](noted:box/$_openBox)'));
    expect(text, contains('[web](https://example.com)'));
    for (final hidden in ['hiddenpage', 'hiddenbox', 'nobox', 'nobox2', 'upper', 'other']) {
      expect(text, contains(hidden));
      expect(text, isNot(contains('[$hidden]')), reason: hidden);
    }
    expect(text, isNot(contains('c000000000000003')));
    expect(text, isNot(contains(_hiddenBox)));
    expect(text.toLowerCase(), isNot(contains('noted:page/c000000000000003')));
  });
}
