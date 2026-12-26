// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

/// Box data written in a style `jsonEncode` would change: float formatting,
/// exponents, unicode escapes, odd whitespace and key order.
const String oddData =
    '{ "z":1.0,"a" :[1e2,  -0.0, 1E+2],\n "s":"\\u00e9\\/", "n":{ } }';

final String oddNode =
    '{"id":"b1","type":"text","x":10,"y":20,"width":300,"height":80,'
    '"text":"caf\\u00e9","color":"4","futureField":{"k":[ 1 ]},'
    '"noted":{"type":"vendor.future","v":7,"rev":"r1","baseRev":"r0",'
    '"data":$oddData,"later":true}}';

final String foreignNode =
    '{ "id" : "f1", "type":"file", "file":"a.png", "x":0,"y":0,"width":5,"height":5 }';

final String source =
    '{"edges":[{"id":"e1","fromNode":"b1","toNode":"f1"}],'
    '"nodes":[$oddNode, $foreignNode],'
    '"noted":{"format":1,"pageId":"p1","parentId":null,"title":"T","order":0,"extra":1.50},'
    '"other":{"keep":  "me"}}';

void main() {
  test('reads geometry, header and snapshot', () {
    final page = readPage(source);
    expect(page.id, 'p1');
    expect(page.meta.title, 'T');
    final box = page.nodes.first as BoxRecord;
    expect(box.typeId, 'vendor.future');
    expect(box.dataVersion, 7);
    expect(box.rev, 'r1');
    expect(box.baseRev, 'r0');
    expect(box.snapshotText, 'café');
    expect(box.bounds, const Bounds(10, 20, 300, 80));
    expect(page.nodes[1], isA<ForeignNode>());
  });

  test('unchanged nodes and unknown fields round-trip byte-for-byte', () {
    final out = writePage(readPage(source));
    expect(out, contains(oddNode));
    expect(out, contains(foreignNode));
    expect(out, contains('"edges": [{"id":"e1","fromNode":"b1","toNode":"f1"}]'));
    expect(out, contains('"other": {"keep":  "me"}'));
    expect(out, contains('"extra":1.50'));
    // Writing what was read gives the same file again.
    expect(writePage(readPage(out)), out);
  });

  test('moving a box keeps its module data verbatim', () {
    final page = readPage(source);
    final box = page.nodes.first as BoxRecord;
    final moved = page.replaceNode(box.withBounds(const Bounds(15.4, 25.6, 300, 80)));
    final out = writePage(moved);
    expect(out, contains('"data":$oddData'));
    expect(out, contains('"futureField":{"k":[ 1 ]}'));
    expect(out, contains('"x":15,"y":26'));
    final reread = readPage(out).nodes.first as BoxRecord;
    expect(reread.data!.text, oddData);
    expect(reread.rev, 'r1');
  });

  test('committing content rolls the revision', () {
    final page = readPage(source);
    final box = page.nodes.first as BoxRecord;
    final next = box.withContent(
      data: RawJson.encode({'x': 1}),
      dataVersion: 7,
      snapshotText: 'new',
      newRev: 'r2',
    );
    expect(next.rev, 'r2');
    expect(next.baseRev, 'r1');
    final reread = readPage(writePage(page.replaceNode(next))).nodes.first as BoxRecord;
    expect(reread.rev, 'r2');
    expect(reread.baseRev, 'r1');
    expect(reread.snapshotText, 'new');
    expect(reread.noted['later']!.text, 'true');
  });

  test('a new page round-trips', () {
    final page = NotedPage.create(PageMeta.create(id: 'p2', title: 'New', order: 3));
    final reread = readPage(writePage(page));
    expect(reread.id, 'p2');
    expect(reread.meta.title, 'New');
    expect(reread.meta.order, 3);
    expect(reread.meta.parentId, isNull);
    expect(reread.nodes, isEmpty);
  });

  test('duplicate node ids become read-only foreign nodes', () {
    final dup = source.replaceFirst(', $foreignNode', ', $oddNode');
    final page = readPage(dup);
    expect(page.nodes[0], isA<BoxRecord>());
    expect(page.nodes[1], isA<ForeignNode>());
    expect(page.nodes[1].id, isNot('b1'));
    expect(writePage(page), contains('$oddNode,\n    $oddNode'));
  });

  group('made-up ids', () {
    String node(String id, String text) =>
        '{"id":"$id","type":"text","x":0,"y":0,"width":5,"height":5,"text":"$text",'
        '"noted":{"type":"vendor.future","v":1,"rev":"r-$text","data":$oddData}}';
    String pageWith(List<String> nodes) =>
        '{"nodes":[${nodes.join(',')}],"noted":{"format":1,"pageId":"p1","parentId":null,"title":"T","order":0}}';
    List<String> ids(NotedPage p) => [for (final n in p.nodes) n.id];
    List<String> raws(NotedPage p) => [for (final n in p.nodes) n.toRaw().text];

    test('one for a repeated id is never a stored id: deleting the other node keeps it', () {
      final nodes = [node('#dup2', 'a'), node('x', 'b'), node('x', 'c')];
      final page = readPage(pageWith(nodes));
      expect(ids(page).toSet(), hasLength(3));
      expect(ids(page).take(2), ['#dup2', 'x']);
      expect(raws(page), nodes);
      final left = readPage(writePage(page.removeNode('#dup2')));
      expect(raws(left), [nodes[1], nodes[2]]);
    });

    test('one from the position is never a stored id, before or after it: the stored one stays a box', () {
      final nodes = [node('#node1', 'a'), '1', '2', node('#node2', 'b'), '{"id":7}'];
      final page = readPage(pageWith(nodes));
      expect(page.node('#node1'), isA<BoxRecord>());
      expect(page.node('#node2'), isA<BoxRecord>());
      expect(ids(page).toSet(), hasLength(5));
      expect(raws(page), nodes);
      expect(ids(readPage(pageWith(nodes))), ids(page), reason: 'the same for the same file');
      expect(page.nodes.where(hasOwnId), isEmpty, reason: 'every one still reads as a positional id');
    });

    test('without a collision they are as before', () {
      final page = readPage(pageWith([node('x', 'a'), node('x', 'b'), '1', node('x', 'c')]));
      expect(ids(page), ['x', '#dup1', '#node2', '#dup3']);
    });

    test('one gives way to an id added later, and one added again to an id there', () {
      final page = readPage(pageWith([node('x', 'a'), node('x', 'b')]));
      final box = BoxRecord.tryRead(RawObject.parse(node('#dup1', 'c')), RawJson.trusted(node('#dup1', 'c')))!;
      final added = page.insertNode(box, 0);
      expect(added.node('#dup1'), same(box));
      expect(ids(added).toSet(), hasLength(3));
      expect(raws(added.removeNode('#dup1')), raws(page));
      // The other way round: the made-up one is put back.
      final back = page.removeNode('#dup1').insertNode(box).insertNode(page.nodes[1]);
      expect(back.node('#dup1'), same(box));
      expect(ids(back).toSet(), hasLength(3));
    });

    test('parts put together from two pages keep every node apart', () {
      final one = readPage(pageWith([node('x', 'a'), node('x', 'b')]));
      final two = readPage(pageWith([node('y', 'c'), node('y', 'd'), node('#dup1', 'e')]));
      final page = NotedPage.fromParts(one.top, one.meta, [...one.nodes, ...two.nodes]);
      expect(ids(page).toSet(), hasLength(5));
      expect(page.node('#dup1'), isA<BoxRecord>());
      expect(raws(page), [...raws(one), ...raws(two)]);
    });
  });

  test('pageReadProblem says what readPage would refuse, without reading the page', () {
    final page = readPage(source);
    NotedPage at(int depth) => page.replaceNode((page.nodes.first as BoxRecord).withContent(
      data: RawJson.trusted('${'[' * depth}1${']' * depth}'),
      dataVersion: 7,
      snapshotText: '',
      newRev: 'r2',
    ));
    final twice = ForeignNode.read(const RawJson.trusted('{"id":"t","type":"text","type":"file"}'), fallbackId: 't');
    final (top, meta) = (page.top, page.meta);
    final cases = {
      'as read': (page, null),
      'at the limit': (at(508), null),
      'past the limit': (at(509), 'Nesting too deep'),
      'a node field twice': (page.insertNode(twice), 'duplicate page field'),
      'a top-level field twice': (
        NotedPage.fromParts(RawObject([...top.entries, ('other', RawJson.nullValue)]), meta, page.nodes),
        'duplicate page field',
      ),
      'nodes twice, written once': (
        NotedPage.fromParts(RawObject([...top.entries, ('nodes', RawJson.nullValue)]), meta, page.nodes),
        null,
      ),
    };
    for (final MapEntry(key: name, value: (p, why)) in cases.entries) {
      expect(pageReadProblem(p), why == null ? isNull : contains(why), reason: name);
      final Matcher reads = why == null ? returnsNormally : throwsA(isA<PageFormatException>());
      expect(() => readPage(writePage(p)), reads, reason: name);
    }
  });

  test('rejects files that are not Noted pages', () {
    expect(() => readPage('not json'), throwsA(isA<PageFormatException>()));
    expect(() => readPage('{"nodes":[]}'), throwsA(isA<PageFormatException>()));
    expect(
      () => readPage('{"noted":{"format":2,"pageId":"x"}}'),
      throwsA(isA<UnsupportedPageFormatException>()),
    );
  });

  test('accepts a byte order mark', () {
    expect(readPage('${String.fromCharCode(0xFEFF)}$source').id, 'p1');
  });

  group('duplicate structural fields', () {
    final refused = throwsA(
      isA<PageFormatException>().having((e) => e.message, 'message', 'duplicate page field'),
    );
    String pageWith({String top = '', String header = '', String node = '', String noted = ''}) =>
        '{"nodes":[{"id":"b1","type":"text","x":1,"y":2,"width":3,"height":4,"text":"t","color":"1",'
        '"noted":{"type":"vendor.future","v":7,"rev":"r1","baseRev":"r0","data":{"a":1,"a":2},"device":"PC",'
        '"at":5,"fixedHeight":true,"conflicts":[],"landed":{"at":1},"layout":{},"label":"DIGEST","seal":{},'
        '"encrypted":false,"cipher":"","picture":"","later":1$noted}$node}],'
        '"noted":{"format":1,"pageId":"p1","parentId":null,"title":"T","order":0,"extra":1$header},"other":1$top}';

    test('a second "nodes", literal or escaped, is refused: it may hold the only copy of a box', () {
      expect(readPage(pageWith()).nodes, hasLength(1));
      const only = '[{"id":"b2","type":"text","x":0,"y":0,"width":1,"height":1,"noted":{"type":"vendor.other","v":1}}]';
      expect(() => readPage(pageWith(top: ',"nodes":$only')), refused);
      expect(() => readPage(pageWith(top: r',"no\u0064es":' '$only')), refused);
    });

    test('a second header is refused, a newer one too, and every header that reads is given', () {
      const second = '{"format":2,"pageId":"p1","parentId":"up","ai":"guarded","boxTypes":{"noted.note":false}}';
      final Object error;
      try {
        readPage(pageWith(top: ',"noted":$second'));
        fail('the page was read');
      } on PageFormatException catch (e) {
        error = e;
      }
      expect(error, isA<DuplicatePageFieldException>());
      final headers = (error as DuplicatePageFieldException).headers;
      expect([for (final h in headers) h.parentId], [null, 'up']);
      expect(headers.last.boxTypeChoice('noted.note'), isFalse);
      expect(() => readPage(pageWith(top: r',"\u006eoted":' '$second')), refused);
    });

    test('a field twice in one header gives a reading with each value', () {
      try {
        readPage(pageWith(header: ',"parentId":"up","ai":"open","ai":"guarded"'));
        fail('the page was read');
      } on DuplicatePageFieldException catch (e) {
        expect({for (final h in e.headers) h.parentId}, {null, 'up'});
        expect({for (final h in e.headers) h.aiAccess}, {AiAccess.open, AiAccess.guarded});
      }
    });

    test('every name at the top level and in the header is structural', () {
      for (final k in ['nodes', 'noted', 'other']) {
        expect(() => readPage(pageWith(top: ',"$k":[]')), refused, reason: k);
      }
      for (final k in ['format', 'pageId', 'parentId', 'title', 'order', 'extra']) {
        expect(() => readPage(pageWith(header: ',"$k":1')), refused, reason: k);
      }
      expect(() => readPage(pageWith(header: r',"title":"a","t\u0069tle":"b"')), refused);
    });

    test('every structural name of a node and of its box header', () {
      for (final k in ['id', 'type', 'x', 'y', 'width', 'height', 'text', 'noted', 'color']) {
        expect(() => readPage(pageWith(node: ',"$k":1')), refused, reason: k);
      }
      for (final k in [
        'type', 'v', 'rev', 'baseRev', 'data', 'device', 'at', 'fixedHeight', 'conflicts', 'landed', //
        'layout', 'label', 'seal', 'encrypted', 'cipher', 'picture',
      ]) {
        expect(() => readPage(pageWith(noted: ',"$k":1')), refused, reason: k);
      }
      expect(() => readPage(pageWith(noted: r',"\u0072ev":"r2"')), refused);
    });

    test('a malformed or foreign node with one is refused, never kept as foreign', () {
      const head = '"noted":{"format":1,"pageId":"p1"}}';
      // No size, so not a box; its header could hide a seal or a cipher.
      expect(() => readPage('{"nodes":[{"id":"b1","noted":{"type":"a.b","v":1,"cipher":"x","cipher":"y"}}],$head'), refused);
      expect(() => readPage('{"nodes":[{"id":"f1","type":"file","file":"a.png","id":"f2"}],$head'), refused);
      expect(() => readPage('{"nodes":[{"id":"b1","noted":1,"noted":{"type":"a.b","v":1}}],$head'), refused);
    });

    test('names Noted gives no meaning, and box data, may repeat and are kept as written', () {
      final text = pageWith(node: ',"file":"a","file":"b"', noted: ',"later":2');
      final page = readPage(text);
      expect(writePage(page), contains('"data":{"a":1,"a":2}'));
      expect(writePage(page), contains('"file":"a","file":"b"'));
      expect(writePage(readPage(writePage(page))), writePage(page));
    });
  });

  test('decodePageBytes keeps one byte order mark, so the text encodes back to the bytes', () {
    final marked = [0xEF, 0xBB, 0xBF, ...utf8.encode(source)];
    final text = decodePageBytes(marked);
    expect(text, '\uFEFF$source');
    expect(utf8.encode(text), marked);
    expect(readPage(text).id, 'p1');
    expect(decodePageBytes(utf8.encode(source)), source);
    expect(decodePageBytes(const []), '');
    // Two marks are not a page; nothing is dropped to make it one.
    expect(() => readPage(decodePageBytes([0xEF, 0xBB, 0xBF, ...marked])), throwsA(isA<PageFormatException>()));
    expect(() => decodePageBytes(const [0xEF, 0xBB, 0xBF, 0xFF]), throwsFormatException);
  });

  test('pageFileText keeps the mark of the text it replaces, once; a new page has none', () {
    final page = readPage('\uFEFF$source');
    expect(writePage(page), startsWith('{'));
    expect(pageFileText(page, '\uFEFF$source'), '\uFEFF${writePage(page)}');
    expect(pageFileText(page, source), writePage(page));
    expect(pageFileText(page, null), writePage(page));
  });

  test('fixedHeight round-trips and leaves module data verbatim', () {
    final page = readPage(source);
    final box = page.nodes.first as BoxRecord;
    expect(box.fixedHeight, isFalse);
    final fixed = box.withFixedHeight(true);
    final out = writePage(page.replaceNode(fixed));
    expect(out, contains('"fixedHeight":true'));
    expect(out, contains('"data":$oddData'));
    final reread = readPage(out).nodes.first as BoxRecord;
    expect(reread.fixedHeight, isTrue);
    expect(reread.rev, box.rev);
    expect(writePage(page.replaceNode(reread.withFixedHeight(false))), isNot(contains('fixedHeight')));
  });
}
