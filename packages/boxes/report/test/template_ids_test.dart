// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A page made from a template: its charts and filters read the new Sheet.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/noted_box_report.dart';
import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_core/noted_core.dart';

import 'page_test_support.dart';

const _rows = 'Column chart\nSource: Main\n\nRegion\tSum of Amount\nNorth\t4';

/// Counts what is decoded of the filters.
final class _CountingFilters extends BoxCodec<Object> {
  int decodes = 0;

  @override
  String get typeId => SlicerCodec.id;
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  Object create() => const {};
  @override
  Object decode(Object? json, int storedVersion) {
    decodes++;
    return json!;
  }

  @override
  Object encode(Object data) => data;
  @override
  String snapshotText(Object data) => '';
  @override
  AiExposure aiExposure(Object data) => const AiHidden();
}

CodecRegistry _codecs({_CountingFilters? filters, bool hasCharts = true}) {
  final codecs = CodecRegistry()..register(const SheetCodec());
  filters == null ? codecs.register(const SlicerCodec()) : codecs.register(filters);
  if (hasCharts) codecs.register(const VisualCodec());
  return codecs;
}

NotedPage _page(List<BoxRecord> boxes, {String id = 'p'}) =>
    NotedPage.fromParts(RawObject.parse('{}'), PageMeta.create(id: id, title: 'T', order: 0), boxes);

List<BoxRecord> _boxes() => [
  sheet(regions),
  visual('v', sumJson(), text: _rows),
  slicer('f', regionSlicer(values(['North'])), text: 'Chart filter\nRegion: North'),
];

BoxRecord _of(NotedPage page, String type) => page.nodes.whereType<BoxRecord>().singleWhere((b) => b.typeId == type);

/// A page made from a template of [boxes], in their order.
List<BoxRecord> _made(List<BoxRecord> boxes, {CodecRegistry? codecs, Set<String> skipTypes = const {}}) {
  final ids = <String, String>{};
  final page = NotedTemplate.forPage(name: 'T', page: _page(boxes)).instantiatePage(order: 0, boxIds: ids);
  return withBoxIds(page, ids, codecs ?? _codecs(), skipTypes: skipTypes).nodes.cast();
}

Map<String, Object?> _source(BoxRecord box) =>
    (box.data!.decode()! as Map<String, Object?>)['source']! as Map<String, Object?>;

/// [box] as it is stored, without what every new box gets.
String _bytes(BoxRecord box) => box.withId('x').toRaw().text.replaceFirst('"rev":"${box.rev}"', '"rev":""');

/// The chart and the filter of [page] read its Sheet, and the texts stayed.
Future<void> _expectReads(WidgetTester tester, NotedPage page) async {
  final cells = _of(page, SheetCodec.id), chart = _of(page, VisualCodec.id), filter = _of(page, SlicerCodec.id);
  expect(cells.id, isNot('s'));
  expect((_source(chart)['box'], _source(filter)['box']), (cells.id, cells.id));
  expect(chart.snapshotText, _rows);
  expect(filter.snapshotText, 'Chart filter\nRegion: North');
  final rig = ReportRig(tester, [cells, chart, filter]);
  final reader = rig.read(chart.id);
  await rig.wait();
  expect(rowsOf(reader.settled), [
    ['North', 4.0],
  ]);
  rig.dispose();
}

void main() {
  testWidgets('a page made from a template: its chart and filter read the new Sheet', (tester) async {
    await _expectReads(tester, _page(_made(_boxes())));
  });

  testWidgets('a binder made from a template: each page reads its own Sheet', (tester) async {
    final made = NotedTemplate.forBinder(
      name: 'T',
      binder: Binder.create(title: 'B', color: '#123456'),
      pages: [_page(_boxes(), id: 'a'), _page(_boxes(), id: 'b')],
    ).instantiateBinder();
    expect(made.pages, hasLength(2));
    for (final page in made.pages) {
      await _expectReads(tester, withBoxIds(page, made.boxIds[page.id]!, _codecs()));
    }
  });

  test('two Sheets: each chart follows its own; one whose Sheet is not on the page stays as it was', () {
    Map<String, Object?> from(String box) => sumJson(source: {...mainSheet, 'box': box});
    final boxes = [
      sheet(regions, id: 's'),
      sheet(regions, id: 't'),
      visual('v', from('s')),
      visual('w', from('t')),
      visual('g', from('gone')),
    ];
    final made = _made(boxes);
    expect([for (final b in made.skip(2)) _source(b)['box']], [made[0].id, made[1].id, 'gone']);
    expect(_bytes(made.last), _bytes(boxes.last));
  });

  test("only the id changes, also in a chart this version can't draw: unknown keys stay, and so does a chart of a file", () {
    final source = {...mainSheet, 'later': {'x': 1}};
    final data = {...sumJson(source: source, chart: {'kind': 'sunburst'}), 'new': [2.5]};
    final file = visual('w', sumJson(source: {'kind': 'file', 'format': 'csv', 'file': fileJson('Region,Amount\nNorth,1')}), text: 'own');
    final made = _made([sheet(regions), visual('v', data, text: 'kept'), file]);
    expect(made[1].data!.decode(), {
      ...data,
      'source': {...source, 'box': made[0].id},
    });
    expect((made[1].snapshotText, made[1].baseRev), ('kept', null));
    expect(made[1].rev, isNot('r1'));
    expect(_bytes(made[2]), _bytes(file));
  });

  test('a type switched off, one of a newer version and an encrypted box stay byte for byte', () {
    BoxRecord newer() {
      final json = jsonDecode(visual('n', sumJson()).toRaw().text) as Map<String, Object?>;
      (json['noted']! as Map)['v'] = 2;
      return readNode(RawJson.encode(json), fallbackId: 'n') as BoxRecord;
    }

    final off = visual('v', sumJson(), text: _rows);
    final sealed = boxOf('e', VisualCodec.id, sumJson(), isEncrypted: true);
    expect(_bytes(_made([sheet(regions), off], codecs: _codecs(hasCharts: false))[1]), _bytes(off));
    final made = _made([sheet(regions), newer(), sealed]);
    expect([for (final b in made.skip(1)) _bytes(b)], [_bytes(newer()), _bytes(sealed)]);
  });

  test('a type the page disallows is not decoded', () {
    final boxes = _boxes(), filters = _CountingFilters();
    final made = _made(boxes, codecs: _codecs(filters: filters), skipTypes: {SlicerCodec.id});
    expect(_source(made[1])['box'], made[0].id);
    expect(_bytes(made[2]), _bytes(boxes[2]));
    expect(filters.decodes, 0);
  });

  test('the template of a page whose Sheet was signed off: its chart names the copy', () {
    final json = jsonDecode(sheet(regions).toRaw().text) as Map<String, Object?>;
    (json['noted']! as Map)['seal'] = {'rev': 'r1', 'at': 1, 'by': 'steward', 'box': 's'};
    final page = _page([readNode(RawJson.encode(json), fallbackId: 's') as BoxRecord, ..._boxes().skip(1)]);
    final filters = _CountingFilters();
    final copy = withoutCopiedSettings(page, _codecs(filters: filters), skipTypes: {SlicerCodec.id});
    final cells = _of(copy, SheetCodec.id);
    expect(cells.id, isNot('s'));
    expect(_source(_of(copy, VisualCodec.id))['box'], cells.id);
    expect(_bytes(_of(copy, SlicerCodec.id)), _bytes(_boxes()[2]));
    expect(filters.decodes, 0);
  });
}
