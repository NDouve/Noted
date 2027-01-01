// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A page whose boxes get new ids (from a template, a binder template, or an
// unfinished save put beside its page): its chart reads the Sheet of that page.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/trouble_world.dart';

const _sheet = 'noted.sheet', _visual = 'noted.visual';
const _id = '3228df0a9d05254f';

String _box(String id, String type, Object data) => jsonEncode({
  'id': id, 'type': 'text', 'x': 0, 'y': type == _sheet ? 0 : 200, 'width': 300, 'height': 160, 'text': 'kept',
  'noted': {'type': type, 'v': 1, 'rev': '00000000000000c1', 'data': data},
});

final _nodes = [
  _box('00000000000000a1', _sheet, {
    'v': 1,
    'sheets': [
      {'id': 'id-Main', 'name': 'Main', 'header': true, 'rows': [['Region'], ['North']]},
    ],
  }),
  _box('00000000000000b1', _visual, {
    'v': 1,
    'source': {'kind': 'sheet', 'box': '00000000000000a1', 'sheet': 'id-Main', 'header': true},
    'fields': [{'id': 'r', 'name': 'Region', 'type': 'text'}],
  }),
];

String _page({String title = 'Plan'}) => writePage(readPage(
  '{"nodes":[${_nodes.join(',')}],"edges":[],'
  '"noted":{"format":1,"pageId":"$_id","parentId":null,"title":"$title","order":0}}',
));

/// The id of the Sheet on [page] and the one its chart names.
(String, Object?) _ids(NotedPage page) {
  BoxRecord of(String type) => page.nodes.whereType<BoxRecord>().singleWhere((b) => b.typeId == type);
  final chart = of(_visual);
  expect(chart.snapshotText, 'kept');
  return (of(_sheet).id, ((chart.data!.decode()! as Map)['source']! as Map)['box']);
}

void main() {
  late TroubleWorld w;
  setUp(() async {
    w = TroubleWorld();
    await w.init();
  });
  tearDown(() => w.dispose());

  void expectFollows(NotedPage page) {
    final (sheet, named) = _ids(page);
    expect(sheet, isNot('00000000000000a1'));
    expect(named, sheet);
  }

  Future<Notebook> start() async {
    w.pageFile(_id, w.pages).writeAsStringSync(_page());
    final nb = w.make();
    await nb.load();
    await nb.unfinishedIdleForTest;
    return nb;
  }

  NotedPage stored(String id, Directory dir) => readPage(w.pageFile(id, dir).readAsStringSync());

  test('a page made from a template', () async {
    final nb = await start();
    final template = await nb.savePageAsTemplate(_id, name: 'T');
    expectFollows(stored(await nb.createPageFromTemplate(template), w.pages));
    expect(_ids(stored(_id, w.pages)), ('00000000000000a1', '00000000000000a1'));
  });

  test('a page made from a template where its charts are disallowed: the chart stays as it was', () async {
    final nb = await start();
    await nb.setBoxType(_id, _visual, false);
    await nb.flush();
    final template = await nb.savePageAsTemplate(_id, name: 'T');
    final (sheet, named) = _ids(stored(await nb.createPageFromTemplate(template), w.pages));
    expect(sheet, isNot(named));
    expect(named, '00000000000000a1');
  });

  test('a binder made from a template', () async {
    final nb = await start();
    final template = NotedTemplate.forBinder(
      name: 'T',
      binder: Binder.create(title: 'B', color: '#123456'),
      pages: [readPage(_page())],
    );
    final made = await Directory('${w.root.path}/made').create();
    await nb.createBinderFromTemplate(template, made.path);
    final file = made.listSync(recursive: true).whereType<File>().singleWhere((f) => f.path.endsWith('.canvas'));
    expectFollows(readPage(file.readAsStringSync()));
  });

  test('the page made of an unfinished save beside the original', () async {
    File('${w.pageFile(_id, Directory('${w.pages.path}/.')).path}.1700000000000000-0.tmp')
        .writeAsStringSync(_page(title: 'Plan B'));
    final nb = await start();
    await nb.keepUnfinishedSave(nb.unfinishedSaves.single.path);
    final kept = [
      for (final f in w.pages.listSync().whereType<File>())
        if (f.path.endsWith('.canvas')) readPage(f.readAsStringSync()),
    ].singleWhere((p) => p.meta.title == 'Plan B');
    expectFollows(kept);
  });
}
