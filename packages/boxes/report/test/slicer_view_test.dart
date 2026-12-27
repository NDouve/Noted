// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/noted_box_report.dart';
import 'package:noted_box_report/src/slicer/slicer_list.dart';
import 'package:noted_box_report/src/slicer/slicer_offers.dart';
import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'page_test_support.dart';
import 'slicer_test_support.dart';

const _rows = [
  ['Region', 'Amount', 'Day', 'Done'],
  ['North', 1, '2024-01-10', true],
  ['South', 2, '2024-02-05', false],
  ['North', 3, '2024-03-01', true],
  [null, 4, '2024-03-15', false],
];

final _sheet = sheet(_rows);
final _visual = visual('v', sumJson());

Map<String, Object?> _on(String field, {String type = 'text', Map<String, Object?> pick = const {'mode': 'all'}}) =>
    regionSlicer(pick, field: field, type: type);

BoxRecord _slicer([Map<String, Object?>? data]) => slicer('f', data ?? _on('Region'));

const _empty = {'v': 1};

/// A Visual over a JSON file of [rows] with the columns `Region` and `Amount`.
BoxRecord _fileVisual(List<Object?> rows, {String id = 'v', Map<String, Object?>? file}) => visual(
  id,
  sumJson(
    source: {
      'kind': 'file',
      'format': 'json',
      'header': true,
      'file': file ?? fileJson(jsonEncode(rows), name: 'sales.json', isEmbedded: true),
    },
  ),
);

Map<String, Object?> _fileSource(List<Object?> rows) => {'kind': 'file', 'hash': fileJson(jsonEncode(rows))['hash']};

List<Map<String, Object?>> _records(List<Object?> regions) => [
  for (final region in regions) {'Region': region, 'Amount': 1},
];

BoxRecord _sealed(BoxRecord box) => readNode(
  RawJson.trusted(
    jsonEncode({
      'id': box.id,
      'type': 'text',
      'x': 0,
      'y': 0,
      'width': 220,
      'height': 280,
      'text': '',
      'noted': {'type': box.typeId, 'v': 1, 'rev': 'r1', 'data': box.data!.decode(), 'seal': 'x'},
    }),
  ),
  fallbackId: box.id,
) as BoxRecord;

/// Whether the value [label] is checked.
bool _isChecked(SlicerWorld world, String label) => find
    .descendant(
      of: find.ancestor(of: world.text(label), matching: find.byType(Row)).first,
      matching: find.byIcon(Icons.check_box_rounded),
    )
    .evaluate()
    .isNotEmpty;

/// The text field [key] of the Slicer.
TextField _field(SlicerWorld world, String key) => world.t.widget<TextField>(world.key(key));

String typed(SlicerWorld world, String key) => _field(world, key).controller!.text;

void main() {
  Future<SlicerWorld> open(
    WidgetTester t,
    List<BoxRecord> boxes, {
    bool isReadOnly = false,
    bool touch = false,
    double textScale = 1,
  }) async {
    final world = SlicerWorld(t, boxes, isReadOnly: isReadOnly);
    await world.pump(touch: touch, textScale: textScale);
    return world;
  }

  group('the module', () {
    testWidgets('inserts a 220 by 280 box and selects it', (t) async {
      final world = await open(t, []);
      await world.canvas.currentState!.commands[SlicerCommandIds.insert]!.run();
      await world.settle();
      final box = world.c.page.nodes.single as BoxRecord;
      expect(box.typeId, SlicerCodec.id);
      expect((box.bounds.width, box.bounds.height), (220, 280));
      expect(world.c.selectedId, box.id);
      expect(world.module.hostExportFormats(world.c.boxes[box.id]!.data), isEmpty);
    });

    testWidgets('inserts and clears nothing on a read-only page', (t) async {
      final world = await open(t, [
        _sheet,
        _slicer(_on('Region', pick: values(['North']))),
      ], isReadOnly: true);
      await world.pick('South');
      final commands = world.canvas.currentState!.commands;
      expect(commands[SlicerCommandIds.insert]?.enabled ?? false, isFalse);
      expect(commands[SlicerCommandIds.clear]?.enabled ?? false, isFalse);
    });

    test('fits a template box to its field', () {
      final module = SlicerModule(), size = const Size(500, 500);
      SlicerData data(Map<String, Object?> json) => const SlicerCodec().decode(json, 1);
      expect(module.templateSize(data(_empty), size), newSlicerBoxSize);
      expect(module.templateSize(data(_on('Region')), size), newSlicerBoxSize);
      expect(module.templateSize(data(_on('Amount', type: 'number')), size), rangeSlicerSize);
      expect(module.templateSize(data(_on('Day', type: 'date')), size), rangeSlicerSize);
    });

    testWidgets('clears the Slicer worked in, and no other', (t) async {
      final world = await open(t, [
        _sheet,
        _visual,
        _slicer(_on('Region', pick: values(['North']))),
        placed(slicer('g', _on('Done', type: 'boolean', pick: values([true]))), 580, 340, 220, 280),
      ]);
      Command clear() => world.canvas.currentState!.commands[SlicerCommandIds.clear]!;
      expect(clear().enabled, isFalse);
      await world.pick('South', 'f');
      expect(clear().enabled, isTrue);
      await clear().run();
      await world.settle();
      expect(world.storedPick(), {'mode': 'all'});
      expect(world.storedPick('g'), values([true]));
      expect(clear().enabled, isFalse);
    });
  });

  group('empty', () {
    testWidgets('says that a chart is needed first', (t) async {
      final world = await open(t, [_sheet, _slicer(_empty)]);
      expect(world.text('This filters the charts on this page. Add a chart first.'), findsOneWidget);
      expect(world.key('slicer-menu'), findsNothing);
    });

    testWidgets('skips to the fields of the one source; a field is one step', (t) async {
      final world = await open(t, [_sheet, _visual, _slicer(_empty)]);
      expect(world.text('Filter by'), findsOneWidget);
      await world.pick('Region');
      expect(world.slicerData().json['source'], mainSheet);
      expect(world.slicerData().field!.name, 'Region');
      expect(world.text('South'), findsOneWidget);
      await world.undo();
      expect(world.slicerData().json, _empty);
      expect(world.c.canUndo, isFalse);
    });

    testWidgets('offers the sources that the charts read, each once', (t) async {
      final world = await open(t, [
        _sheet,
        sheet(_rows, id: 'other'),
        _visual,
        placed(visual('w', sumJson()), 340, 200, 200, 100),
        placed(visual('x', sumJson(source: {...mainSheet, 'box': 'other'})), 340, 340, 200, 100),
        _slicer(_empty),
      ]);
      expect(world.text('Filter the charts that read'), findsOneWidget);
      expect(world.within(find.byType(TextButton)), findsNWidgets(2));
      // The two sheets have one name.
      expect(world.text('Main · 1st Sheet on the page'), findsOneWidget);
      await world.pick('Main · 2nd Sheet on the page');
      await world.pick('Done');
      expect((world.slicerData().source! as SheetRef).box, 'other');
      expect(world.slicerData().field!.type, FieldType.boolean);
      expect(world.text('true'), findsOneWidget);
    });

    group('tells sources of one name apart', () {
      List<String> offered(WidgetTester t, List<BoxRecord> boxes) {
        final world = SlicerWorld(t, boxes);
        return [for (final offer in slicerOffers(world.c.boxes)) offer.name];
      }

      BoxRecord titled(BoxRecord box, String title) =>
          visual(box.id, {...box.data!.decode()! as Map<String, Object?>, 'title': title});

      testWidgets('by the title of a chart that reads them', (t) async {
        final one = _fileVisual(_records(['East'])), two = _fileVisual(_records(['West']), id: 'w');
        expect(offered(t, [titled(one, 'Sales'), titled(two, 'Costs')]), ['sales.json · Sales', 'sales.json · Costs']);
        final again = titled(_fileVisual(_records(['West']), id: 'x'), 'Costs');
        expect(offered(t, [one, two, again]), ['sales.json', 'sales.json · Costs']);
      });

      testWidgets('else by a number', (t) async {
        BoxRecord file(String id, String region) => _fileVisual(_records([region]), id: id);
        expect(offered(t, [file('v', 'a'), file('w', 'b'), file('x', 'c')]), [
          'sales.json',
          'sales.json (2)',
          'sales.json (3)',
        ]);
        expect(offered(t, [titled(file('v', 'a'), 'Sales'), titled(file('w', 'b'), 'Sales')]), [
          'sales.json',
          'sales.json (2)',
        ]);
      });

      testWidgets('a range with and without a header', (t) async {
        final range = {
          ...mainSheet,
          'range': {'top': 0, 'left': 0, 'bottom': 2, 'right': 1},
        };
        final boxes = [
          _sheet,
          visual('v', sumJson(source: range)),
          visual('w', sumJson(source: {...range, 'header': false})),
        ];
        expect(offered(t, boxes), ['Main · A1:B3', 'Main · A1:B3 (2)']);
      });

      testWidgets('without a title of an encrypted Sheet', (t) async {
        final boxes = [
          boxOf('s', SheetCodec.id, 'secret', isEncrypted: true),
          visual('v', sumJson()),
          visual('w', sumJson(source: {...mainSheet, 'header': false})),
        ];
        expect(offered(t, boxes), ['Encrypted box', 'Encrypted box (2)']);
      });
    });

    testWidgets('goes back from the fields of a source to the sources', (t) async {
      final world = await open(t, [
        _sheet,
        sheet(_rows, id: 'other'),
        _visual,
        placed(visual('x', sumJson(source: {...mainSheet, 'box': 'other'})), 340, 340, 200, 100),
        _slicer(_empty),
      ]);
      await world.tap(world.within(find.byType(TextButton)).first);
      await world.pick('Cancel');
      expect(world.text('Filter the charts that read'), findsOneWidget);
      // The same by keyboard, with Escape.
      final label = find.descendant(of: world.within(find.byType(TextButton)).first, matching: find.byType(Text));
      Focus.of(t.element(label.first)).requestFocus();
      await world.settle();
      await world.press(LogicalKeyboardKey.enter);
      expect(world.text('Filter by'), findsOneWidget);
      await world.press(LogicalKeyboardKey.escape);
      expect(world.text('Filter the charts that read'), findsOneWidget);
    });

    testWidgets('offers an encrypted source by nothing of it', (t) async {
      final world = await open(t, [
        boxOf('s', SheetCodec.id, 'secret', isEncrypted: true),
        sheet(_rows, id: 'other'),
        _visual,
        placed(visual('x', sumJson(source: {...mainSheet, 'box': 'other'})), 340, 340, 200, 100),
        _slicer(_empty),
      ]);
      expect(world.within(find.byType(TextButton)), findsNWidgets(2));
      await world.tap(world.within(find.byType(TextButton)).first);
      expect(world.text('The source is encrypted.'), findsOneWidget);
      expect(world.shownText(), isNot(contains('secret')));
    });

    testWidgets('a new one covers no chart, and is in view', (t) async {
      final world = await open(t, [_sheet, _visual]);
      final chart = placed(_visual, 300, 200, 700, 400);
      world.c.applyExternal(world.c.page.replaceNode(chart), save: false);
      await world.settle();
      await world.canvas.currentState!.commands[SlicerCommandIds.insert]!.run();
      await world.settle();
      final id = world.c.selectedId!, at = world.c.page.node(id)!.bounds!.rect;
      expect(at.topLeft, const Offset(1024, 200));
      final window = Offset.zero & const Size(1400, 900);
      expect(window.expandToInclude(t.getRect(world.view(id))), window);
    });

    testWidgets('keeps the box while a source and a field are picked by keyboard', (t) async {
      final world = await open(t, [
        _sheet,
        sheet(_rows, id: 'other'),
        _visual,
        placed(visual('x', sumJson(source: {...mainSheet, 'box': 'other'})), 340, 340, 200, 100),
      ]);
      await world.canvas.currentState!.commands[SlicerCommandIds.insert]!.run();
      await world.settle();
      final id = world.c.selectedId!;
      await world.press(LogicalKeyboardKey.tab);
      await world.press(LogicalKeyboardKey.enter);
      expect(world.c.boxes[id], isNotNull);
      expect(world.text('Filter by', id), findsOneWidget);
      await world.press(LogicalKeyboardKey.enter);
      expect(world.slicerData(id).field!.name, 'Region');
    });

    testWidgets('keeps the keyboard in the box while the fields are read', (t) async {
      final east = _records(['East']), west = _records(['West']);
      final first = fileJson(jsonEncode(east), name: 'east.json');
      final second = fileJson(jsonEncode(west), name: 'west.json');
      final world = SlicerWorld(t, [
        _fileVisual(east, file: first),
        placed(_fileVisual(west, id: 'x', file: second), 340, 340, 200, 100),
        _slicer(_empty),
      ]);
      world.files.folder[first['file']! as String] = bytesOf(jsonEncode(east));
      world.files.folder[second['file']! as String] = bytesOf(jsonEncode(west));
      final gate = world.files.gate = Completer<void>();
      await world.pump();
      // Focus that didn't come from inside the box.
      final label = find.descendant(of: world.within(find.byType(TextButton)).first, matching: find.byType(Text));
      Focus.of(t.element(label)).requestFocus();
      await world.settle();
      await world.press(LogicalKeyboardKey.enter);
      expect(world.c.page.node('f'), isNotNull);
      expect(world.text('Reading…'), findsOneWidget);
      // Not on the canvas, where Delete would take the box.
      expect(FocusManager.instance.primaryFocus!.debugLabel, 'Slicer');
      gate.complete();
      await world.settle();
      expect(world.text('Filter by'), findsOneWidget);
    });

    testWidgets('reads the file of a chart, and keeps its hash only', (t) async {
      final rows = _records(['East', 'West']);
      final world = await open(t, [_fileVisual(rows), _slicer(_empty)]);
      await world.pick('Region');
      expect(world.slicerData().json['source'], _fileSource(rows));
      await world.pick('East');
      expect(world.chart(), 'sum 1');
    });
  });

  group('a list of values', () {
    testWidgets('filters the chart; each pick is saved and one undo step', (t) async {
      final world = await open(t, [_sheet, _visual, _slicer()]);
      expect(world.chart(), 'sum 10');
      expect(world.key('slicer-clear'), findsNothing);
      await world.pick('North');
      expect(world.chart(), 'sum 4');
      expect(world.storedPick(), values(['North']));
      expect(_isChecked(world, 'North'), isTrue);
      expect(_isChecked(world, 'South'), isFalse);
      await world.pick('South');
      expect(world.chart(), 'sum 6');
      expect(world.snapshot(), 'Chart filter\nRegion: North, South');
      await world.undo();
      expect(world.chart(), 'sum 4');
      expect(_isChecked(world, 'South'), isFalse);
      await world.undo();
      expect(world.chart(), 'sum 10');
      expect(world.c.canUndo, isFalse);
    });

    testWidgets('unpicking the last value and Clear filter nothing', (t) async {
      final world = await open(t, [_sheet, _visual, _slicer()]);
      await world.pick('North');
      await world.pick('North');
      expect(world.storedPick(), {'mode': 'all'});
      expect(world.chart(), 'sum 10');
      await world.pick('South');
      await world.tap(world.key('slicer-clear'));
      expect(world.storedPick(), {'mode': 'all'});
      expect(world.chart(), 'sum 10');
    });

    testWidgets('says that a pick of none lets nothing pass', (t) async {
      final world = await open(t, [
        _sheet,
        _visual,
        _slicer(_on('Region', pick: {'mode': 'none'})),
      ]);
      expect(world.chart(), 'No rows match.');
      expect(world.text('Nothing passes.'), findsOneWidget);
      expect(world.key('slicer-clear'), findsOneWidget);
      await world.pick('South');
      expect(world.storedPick(), values(['South']));
      expect(world.text('Nothing passes.'), findsNothing);
    });

    testWidgets('keeps a missing value apart from empty text', (t) async {
      final rows = _records(['', null, null, 'a']);
      final world = await open(t, [
        _fileVisual(rows),
        _slicer({
          'v': 1,
          'source': _fileSource(rows),
          'field': {'name': 'Region', 'type': 'text'},
        }),
      ]);
      await world.pick('(blank)');
      expect(world.storedPick(), values([null]));
      expect(world.chart(), 'sum 2');
      await world.pick('(blank)');
      await world.pick('(empty text)');
      expect(world.storedPick(), values(['']));
      expect(world.chart(), 'sum 1');
    });

    testWidgets('marks a picked value that is not in the data, until unpicked', (t) async {
      final world = await open(t, [
        _sheet,
        _visual,
        _slicer(_on('Region', pick: values(['Gone', 'North']))),
      ]);
      expect(world.text('not in the data'), findsOneWidget);
      expect(_isChecked(world, 'Gone'), isTrue);
      await world.pick('South');
      expect(world.storedPick(), values(['Gone', 'North', 'South']));
      expect(world.text('Gone'), findsOneWidget);
      await world.pick('Gone');
      expect(world.storedPick(), values(['North', 'South']));
      expect(world.text('Gone'), findsNothing);
      expect(world.text('not in the data'), findsNothing);
    });

    testWidgets('choices are those of all rows, whatever another Slicer picks', (t) async {
      final world = await open(t, [
        _sheet,
        _visual,
        _slicer(),
        placed(slicer('g', _on('Done', type: 'boolean', pick: values([true]))), 580, 340, 220, 280),
      ]);
      expect(world.text('South'), findsOneWidget);
    });

    testWidgets('two Slicers are ANDed; another source is left alone', (t) async {
      final world = await open(t, [
        _sheet,
        _visual,
        _slicer(),
        placed(slicer('g', _on('Done', type: 'boolean')), 580, 340, 220, 280),
        sheet(_rows, id: 'other'),
        placed(visual('w', sumJson(source: {...mainSheet, 'box': 'other'})), 340, 200, 200, 100),
      ]);
      await world.pick('North');
      await world.pick('false', 'g');
      expect(world.chart(), 'No rows match.');
      expect(world.chart('w'), 'sum 10');
      await world.pick('South');
      expect(world.chart(), 'sum 2');
      await world.undo();
      await world.undo();
      expect(world.chart(), 'sum 4');
    });

    testWidgets('a Slicer on one page does nothing to a chart on another', (t) async {
      final world = await open(t, [_sheet, _visual, _slicer()]);
      final other = ReportRig(t, [_sheet, _visual]);
      addTearDown(other.dispose);
      final reader = other.read('v');
      await world.settle();
      await world.pick('North');
      expect(world.chart(), 'sum 4');
      expect(rowsOf(reader.state).fold<double>(0, (sum, row) => sum + (row.last! as double)), 10);
    });

    testWidgets('a search field comes with more than 8 values; Escape clears it', (t) async {
      final eight = [for (var i = 1; i <= 8; i++) 'item $i'];
      final world = await open(t, [_fileVisual(_records(eight)), _slicer(_fileSlicer(_records(eight)))]);
      expect(world.key('slicer-search'), findsNothing);

      final nine = [...eight, 'other'];
      final more = SlicerWorld(t, [_fileVisual(_records(nine)), _slicer(_fileSlicer(_records(nine)))]);
      await t.pumpWidget(const SizedBox());
      await more.pump();
      await more.type('slicer-search', 'OTH');
      expect(more.text('other'), findsOneWidget);
      expect(more.text('item 1'), findsNothing);
      await more.press(LogicalKeyboardKey.escape);
      expect(more.text('item 1'), findsOneWidget);
      await more.type('slicer-search', 'zz');
      expect(more.text('No value matches.'), findsOneWidget);
    });

    testWidgets('over 1,000 values are built lazily, counted and searched whole', (t) async {
      final many = _records([for (var i = 0; i < 1500; i++) 'v${i.toString().padLeft(4, '0')}']);
      final world = await open(t, [_fileVisual(many), _slicer(_fileSlicer(many))]);
      expect(world.text('1,500 values'), findsOneWidget);
      expect(world.within(find.byIcon(Icons.check_box_outline_blank_rounded)).evaluate().length, lessThan(30));
      await world.type('slicer-search', 'v1499');
      await world.tap(world.within(find.text('v1499')).last);
      expect(world.storedPick(), values(['v1499']));
    });

    testWidgets('says when there are too many values to list', (t) async {
      final world = SlicerWorld(t, [
        _sheet,
        _slicer(_on('Region', pick: values(['North']))),
      ]);
      PageReport.of(world.c.boxes).limits = const ReportLimits(groups: 2);
      await world.pump();
      expect(world.text('More than 2 different values, too many to list.'), findsOneWidget);
      expect(world.text('not in the data'), findsNothing);
      await world.pick('North');
      expect(world.storedPick(), {'mode': 'all'});
    });

    testWidgets('a pick over 64 KB is refused and said', (t) async {
      final data = {..._on('Region'), 'later': 'x' * (reportBoxBytes - 200)};
      final long = 'n' * 300;
      final world = await open(t, [
        _fileVisual(_records([long])),
        _slicer({
          ...data,
          'source': _fileSource(_records([long])),
        }),
      ]);
      await world.tap(world.within(find.byType(Icon)).last);
      expect(
        world.text('The settings of this box would take more than 64 KB, so nothing was changed.'),
        findsOneWidget,
      );
      expect(world.storedPick(), {'mode': 'all'});
      expect(world.c.canUndo, isFalse);
    });
  });

  group('a range', () {
    BoxRecord amount([Map<String, Object?> pick = const {'mode': 'all'}]) =>
        _slicer(_on('Amount', type: 'number', pick: pick));

    testWidgets('hints the lowest and highest value; Enter commits one step', (t) async {
      final world = await open(t, [_sheet, _visual, amount()]);
      expect(_field(world, 'slicer-from').decoration!.hintText, '1');
      expect(_field(world, 'slicer-to').decoration!.hintText, '4');
      await world.type('slicer-from', '2');
      expect(world.chart(), 'sum 10');
      await world.enter();
      expect(world.storedPick(), {'mode': 'range', 'min': 2});
      expect(world.chart(), 'sum 9');
      await world.type('slicer-to', '3');
      await world.enter();
      // Both ends are in the range.
      expect(world.chart(), 'sum 5');
      await world.undo();
      expect(world.chart(), 'sum 9');
      expect(typed(world, 'slicer-to'), '');
      await world.undo();
      expect(world.c.canUndo, isFalse);
      expect(typed(world, 'slicer-from'), '');
    });

    testWidgets('commits when a field is left', (t) async {
      final world = await open(t, [_sheet, _visual, amount()]);
      await world.type('slicer-from', '3');
      await t.tap(world.key('slicer-to'));
      await world.settle();
      expect(world.storedPick(), {'mode': 'range', 'min': 3});
    });

    testWidgets('commits what is typed when the page asks for drafts', (t) async {
      final world = await open(t, [_sheet, _visual, amount()]);
      await world.type('slicer-from', '3');
      expect(world.c.hasOpenEditorCommits, isTrue);
      world.c.commitOpenEditors();
      await world.settle();
      expect(world.storedPick(), {'mode': 'range', 'min': 3});
      expect(world.c.hasOpenEditorCommits, isFalse);
    });

    testWidgets('commits what is typed when its type is disallowed meanwhile', (t) async {
      final world = await open(t, [_sheet, _visual, amount()]);
      await world.type('slicer-from', '3');
      world.c.disallowedTypes = {SlicerCodec.id};
      await world.settle();
      final record = world.c.page.node('f')! as BoxRecord;
      expect((record.data!.decode()! as Map)['pick'], {'mode': 'range', 'min': 3});
    });

    testWidgets('refuses From above To and keeps the last good pick', (t) async {
      final world = await open(t, [
        _sheet,
        _visual,
        amount({'mode': 'range', 'min': 2, 'max': 3}),
      ]);
      await world.type('slicer-from', '4');
      await world.enter();
      expect(world.text('“From” is above “To”.'), findsOneWidget);
      expect(world.storedPick(), {'mode': 'range', 'min': 2, 'max': 3});
      expect(typed(world, 'slicer-from'), '4');
      // Both as typed, once they fit.
      await world.type('slicer-to', '5');
      await world.enter();
      expect(world.storedPick(), {'mode': 'range', 'min': 4, 'max': 5});
      expect(world.text('“From” is above “To”.'), findsNothing);
    });

    testWidgets('refuses a text that is no number; Escape gives it up', (t) async {
      final world = await open(t, [_sheet, _visual, amount()]);
      await world.type('slicer-from', 'two');
      await world.enter();
      expect(world.text('“From” needs a number such as 1250.5.'), findsOneWidget);
      expect(world.storedPick(), {'mode': 'all'});
      await world.press(LogicalKeyboardKey.escape);
      expect(typed(world, 'slicer-from'), '');
      expect(world.text('“From” needs a number such as 1250.5.'), findsNothing);
    });

    testWidgets('of dates is typed, and both days are in it', (t) async {
      final world = await open(t, [_sheet, _visual, _slicer(_on('Day', type: 'date'))]);
      expect(_field(world, 'slicer-from').decoration!.hintText, '2024-01-10');
      expect(_field(world, 'slicer-to').decoration!.hintText, '2024-03-15');
      await world.type('slicer-from', '2024-02-05');
      await world.enter();
      await world.type('slicer-to', '2024-03-01');
      await world.enter();
      expect(world.storedPick(), {'mode': 'range', 'min': '2024-02-05', 'max': '2024-03-01'});
      expect(world.chart(), 'sum 5');
      await world.type('slicer-to', '1 March');
      await world.enter();
      expect(world.text('“To” needs a date such as 2024-02-29.'), findsOneWidget);
    });

    testWidgets('of dates has a date picker', (t) async {
      final world = await open(t, [_sheet, _visual, _slicer(_on('Day', type: 'date'))]);
      await world.tap(world.within(find.byTooltip('Pick the “From” date')));
      await world.tap(find.text('17'));
      await world.tap(find.text('OK'));
      // The picker opens at the lowest date.
      expect(world.storedPick(), {'mode': 'range', 'min': '2024-01-17'});
      expect(world.chart(), 'sum 9');
      expect(typed(world, 'slicer-from'), '2024-01-17');
    });
  });

  group('the header', () {
    testWidgets('has the field\'s name until the user names it', (t) async {
      final world = await open(t, [_sheet, _visual, _slicer()]);
      expect(world.text('Region'), findsOneWidget);
      await world.menu('Rename');
      await t.enterText(world.key('slicer-title'), 'Where');
      expect(world.c.hasOpenEditorCommits, isTrue);
      await world.enter();
      expect(world.text('Where'), findsOneWidget);
      expect(world.slicerData().title, 'Where');
      await world.undo();
      expect(world.text('Region'), findsOneWidget);
      expect(world.c.canUndo, isFalse);
    });

    testWidgets('a typed title is written when the page asks for drafts', (t) async {
      final world = await open(t, [_sheet, _visual, _slicer()]);
      await world.menu('Rename');
      await t.enterText(world.key('slicer-title'), 'Where');
      world.c.commitOpenEditors();
      await world.settle();
      expect(world.slicerData().title, 'Where');
    });

    testWidgets('changes the field and forgets the pick, in one step', (t) async {
      final world = await open(t, [
        _sheet,
        _visual,
        _slicer(_on('Region', pick: values(['North']))),
      ]);
      await world.menu('Change field');
      await world.pick('Done');
      expect(world.slicerData().field!.name, 'Done');
      expect(world.storedPick(), isNull);
      expect(world.chart(), 'sum 10');
      await world.undo();
      expect(world.storedPick(), values(['North']));
      expect(world.c.canUndo, isFalse);
    });

    testWidgets('the same field again keeps the pick; Cancel changes nothing', (t) async {
      final world = await open(t, [
        _sheet,
        _visual,
        _slicer(_on('Region', pick: values(['North']))),
      ]);
      await world.menu('Change field');
      await world.tap(world.within(find.widgetWithText(TextButton, 'Region')));
      expect(world.storedPick(), values(['North']));
      await world.menu('Change field');
      await world.pick('Cancel');
      expect(world.text('South'), findsOneWidget);
      expect(world.c.canUndo, isFalse);
    });

    testWidgets('changes the source', (t) async {
      final world = await open(t, [
        _sheet,
        sheet(_rows, id: 'other'),
        _visual,
        placed(visual('x', sumJson(source: {...mainSheet, 'box': 'other'})), 340, 340, 200, 100),
        _slicer(_on('Region', pick: values(['North']))),
      ]);
      await world.menu('Change source');
      await world.tap(world.within(find.byType(TextButton)).at(1));
      // It has the field too.
      expect((world.slicerData().source! as SheetRef).box, 'other');
      expect(world.storedPick(), values(['North']));
      expect(world.chart(), 'sum 10');
      expect(world.chart('x'), 'sum 4');
      await world.undo();
      expect((world.slicerData().source! as SheetRef).box, 's');
      expect(world.c.canUndo, isFalse);
    });

    testWidgets('changes the source to one without the field, which is asked for', (t) async {
      final world = await open(t, [
        _sheet,
        sheet(const [
          ['Place', 'Amount'],
          ['North', 1],
        ], id: 'other'),
        _visual,
        placed(visual('x', sumJson(source: {...mainSheet, 'box': 'other'})), 340, 340, 200, 100),
        _slicer(_on('Region', pick: values(['North']))),
      ]);
      await world.menu('Change source');
      await world.tap(world.within(find.byType(TextButton)).at(1));
      expect((world.slicerData().source! as SheetRef).box, 's');
      await world.tap(world.within(find.widgetWithText(TextButton, 'Place')));
      expect((world.slicerData().source! as SheetRef).box, 'other');
      expect(world.storedPick(), isNull);
    });

    group('and moves by itself only to the source that was offered:', () {
      const places = [
        ['Place', 'Amount'],
        ['North', 1],
      ];
      BoxRecord chartOn(String box, [String id = 'v']) =>
          placed(visual(id, sumJson(source: {...mainSheet, 'box': box})), 340, 340, 200, 100);
      final onRegion = _slicer(_on('Region', pick: values(['North'])));

      void expectStill(SlicerWorld world) {
        expect((world.slicerData().source! as SheetRef).box, 's');
        expect(world.storedPick(), values(['North']));
        expect(world.c.canUndo, isFalse);
      }

      testWidgets('not to another that comes with a sync', (t) async {
        final world = await open(t, [
          _sheet,
          sheet(places, id: 'other'),
          sheet(_rows, id: 'third'),
          chartOn('other'),
          onRegion,
        ]);
        await world.menu('Change source');
        expect(world.text('Place'), findsOneWidget);
        await world.replace(chartOn('third'));
        expectStill(world);
        // It is offered instead.
        await world.pick('Main');
        expect((world.slicerData().source! as SheetRef).box, 'third');
        expect(world.storedPick(), values(['North']));
      });

      testWidgets('not when it gets the field with a sync', (t) async {
        final world = await open(t, [_sheet, sheet(places, id: 'other'), chartOn('other'), onRegion]);
        await world.menu('Change source');
        await world.replace(sheet(_rows, id: 'other'));
        expect(world.text('Region'), findsWidgets);
        expectStill(world);
      });

      testWidgets('not to the last of a list', (t) async {
        final world = await open(t, [_sheet, sheet(_rows, id: 'other'), chartOn('s'), chartOn('other', 'x'), onRegion]);
        await world.menu('Change source');
        await world.remove('v');
        expectStill(world);
        expect(world.text('Filter the charts that read'), findsOneWidget);
      });
    });
  });

  group('a source that no chart reads', () {
    const unused = 'No chart on this page uses this data.', again = 'Pick the source again';
    const maybe = 'A chart that can\'t be read here may use this data.';
    const range = {'top': 0, 'left': 0, 'bottom': 2, 'right': 1};
    final onRange = visual('v', sumJson(source: {...mainSheet, 'range': range}));

    // The other boxes, and what is done to the page.
    final unread = <String, (List<BoxRecord>, void Function(SlicerWorld world)?)>{
      'encrypted': ([boxOf('w', VisualCodec.id, 'secret', isEncrypted: true)], null),
      'unreadable': ([visual('w', 3)], null),
      'of a newer version': (
        [
          visual('w', {
            ...sumJson(source: {...mainSheet, 'range': range}),
            'v': 9,
          }),
        ],
        null,
      ),
      'in conflict': (
        [
          onRange.withConflicts([BoxConflict.other(node: _visual.toRaw(), at: 5)]),
        ],
        null,
      ),
      'switched off': ([onRange], (world) => world.c.disallowedTypes = {VisualCodec.id}),
      'not allowed': ([onRange], (world) => world.c.fileDisallowedTypes = {VisualCodec.id}),
    };
    for (final MapEntry(key: how, value: (boxes, change)) in unread.entries) {
      testWidgets('isn\'t called so next to a chart that is $how', (t) async {
        final rows = _records(['East']);
        for (final (isFile, source) in [(false, _on('Region')), (true, _fileSlicer(rows))]) {
          // Another Visual, or an encrypted one is taken for the file's.
          final off = visual('u', {
            'v': 1,
            'chart': {'kind': 'radar'},
          });
          final world = await open(t, [_sheet, ...boxes, if (isFile && how == 'encrypted') off, _slicer(source)]);
          change?.call(world);
          await world.settle();
          expect(world.text(maybe), findsOneWidget, reason: 'a file: $isFile');
          expect(world.shownText(), isNot(contains(unused)), reason: 'a file: $isFile');
          await t.pumpWidget(const SizedBox());
        }
      });
    }

    testWidgets('of a Sheet says so, and picked again keeps the field and the pick', (t) async {
      final slicer = _slicer(_on('Region', pick: values(['North'])));
      final world = await open(t, [_sheet, _visual, slicer]);
      expect(world.shownText(), isNot(contains(unused)));
      expect(world.chart(), 'sum 4');
      await world.replace(onRange);
      expect(world.chart(), 'sum 3', reason: 'it isn\'t filtered');
      expect(world.text(unused), findsOneWidget);
      expect(world.text('North'), findsOneWidget);
      await world.tap(world.text(again));
      expect((world.slicerData().source! as SheetRef).range, isNotNull);
      expect(world.slicerData().field!.name, 'Region');
      expect(world.storedPick(), values(['North']));
      expect(world.chart(), 'sum 1');
      expect(world.shownText(), isNot(contains(unused)));
      await world.undo();
      expect((world.slicerData().source! as SheetRef).range, isNull);
      expect(world.c.canUndo, isFalse);
    });

    testWidgets('of a file says so, and picked again keeps the field and the pick', (t) async {
      final rows = _records(['East', 'West']), next = _records(['East', 'North', 'South']);
      final world = await open(t, [
        _fileVisual(rows),
        _slicer(_fileSlicer(rows, pick: values(['East']))),
      ]);
      expect(world.chart(), 'sum 1');
      await world.replace(_fileVisual(next));
      expect(world.chart(), 'sum 3');
      expect(world.text(unused), findsOneWidget);
      await world.tap(world.text(again));
      expect(world.storedPick(), values(['East']));
      expect(world.chart(), 'sum 1');
      expect(world.text('South'), findsOneWidget);
    });

    testWidgets('has its range under the sentence, and a draft that the button gives up', (t) async {
      final world = await open(t, [_sheet, onRange, _slicer(_on('Amount', type: 'number'))]);
      expect(world.text(unused), findsOneWidget);
      await world.type('slicer-from', '2');
      await world.tap(world.text(again));
      expect(world.storedPick(), {'mode': 'all'});
      expect(typed(world, 'slicer-from'), '');
      expect(world.shownText(), isNot(contains(unused)));
    });

    testWidgets('is said on a read-only page, without the button', (t) async {
      final world = await open(t, [_sheet, onRange, _slicer()], isReadOnly: true);
      expect(world.text(unused), findsOneWidget);
      expect(world.text(again), findsNothing);
    });

    testWidgets('and that is gone says that, with the button for another', (t) async {
      final world = await open(t, [
        sheet(_rows, id: 'other'),
        visual('v', sumJson(source: {...mainSheet, 'box': 'other'})),
        _slicer(_on('Region', pick: values(['North']))),
      ]);
      expect(world.text('The Sheet isn\'t on this page any more.'), findsOneWidget);
      expect(world.shownText(), isNot(contains(unused)));
      await world.tap(world.text(again));
      expect((world.slicerData().source! as SheetRef).box, 'other');
      expect(world.chart(), 'sum 4');
    });
  });

  group('a source that can\'t be read', () {
    /// Only [sentence] is left, and nothing of the source.
    void expectOnly(SlicerWorld world, String sentence) {
      expect(world.text(sentence), findsOneWidget);
      final shown = world.shownText();
      for (final value in ['North', 'South', 'East', 'West']) {
        expect(shown, isNot(contains(value)), reason: value);
      }
      expect(world.within(find.byType(SlicerList)), findsNothing);
    }

    Future<SlicerWorld> picked(WidgetTester t) async {
      final world = await open(t, [
        _sheet,
        _visual,
        _slicer(_on('Region', pick: values(['North']))),
      ]);
      expect(world.shownText(), contains('South'));
      return world;
    }

    testWidgets('gone', (t) async {
      final world = await picked(t);
      await world.remove('s');
      expectOnly(world, 'The Sheet isn\'t on this page any more.');
      expect(world.key('slicer-menu'), findsOneWidget);
    });

    testWidgets('encrypted: the stored pick is cleared without an undo step', (t) async {
      final world = await picked(t);
      await world.replace(boxOf('s', SheetCodec.id, 'secret', isEncrypted: true));
      expectOnly(world, 'The source is encrypted.');
      expect(world.storedPick(), {'mode': 'all'});
      expect(world.snapshot(), isNot(contains('North')));
      expect(world.c.canUndo, isFalse);
    });

    testWidgets('encrypted on a read-only page: nothing is written', (t) async {
      final world = await open(t, [
        boxOf('s', SheetCodec.id, 'secret', isEncrypted: true),
        _slicer(_on('Region', pick: values(['North']))),
      ], isReadOnly: true);
      expectOnly(world, 'The source is encrypted.');
      expect(world.storedPick(), values(['North']));
    });

    testWidgets('perhaps there, in the other version of a chart: the pick stays', (t) async {
      final rows = _records(['North', 'South']);
      final owner = _fileVisual(rows);
      final world = await open(t, [
        boxOf('w', VisualCodec.id, 'secret', isEncrypted: true),
        visual('v', sumJson()).withConflicts([BoxConflict.other(node: owner.toRaw(), at: 5)]),
        _sheet,
        _slicer(_fileSlicer(rows, pick: values(['North']))),
      ]);
      expect(world.storedPick(), values(['North']));
      expect(world.c.canUndo, isFalse);
    });

    testWidgets('encrypted, for a sealed box: nothing is written', (t) async {
      final world = await open(t, [
        boxOf('s', SheetCodec.id, 'secret', isEncrypted: true),
        _sealed(_slicer(_on('Region', pick: values(['North'])))),
      ]);
      expect((world.c.page.node('f')! as BoxRecord).isSealed, isTrue);
      expectOnly(world, 'The source is encrypted.');
      expect(world.storedPick(), values(['North']));
    });

    testWidgets('not allowed on this page', (t) async {
      final world = await picked(t);
      world.c.fileDisallowedTypes = {SheetCodec.id};
      await world.settle();
      expectOnly(world, 'Sheet boxes aren\'t allowed on this page.');
    });

    testWidgets('switched off on this device', (t) async {
      final world = await picked(t);
      world.c.disallowedTypes = {SheetCodec.id};
      await world.settle();
      expectOnly(world, 'Sheet boxes are switched off on this device.');
    });

    testWidgets('unreadable', (t) async {
      final world = await picked(t);
      await world.replace(boxOf('s', SheetCodec.id, 3));
      expectOnly(world, 'This version of Noted can\'t read the source.');
    });

    testWidgets('a column that is gone', (t) async {
      final world = await picked(t);
      await world.replace(
        sheet([
          ['Area', 'Amount'],
          ['North', 1],
        ]),
      );
      expectOnly(world, 'The source has no column “Region” any more.');
    });

    testWidgets('a column whose name another one has now, until picked again', (t) async {
      final world = await picked(t);
      await world.replace(
        sheet([
          ['Region', 'Region'],
          ['North', 'South'],
        ]),
      );
      expectOnly(world, 'The source has or had several columns “Region”. Pick the column again.');
      await world.menu('Change field');
      await world.tap(world.within(find.widgetWithText(TextButton, 'Region')));
      expect(world.slicerData().field!.of, 2);
      expect(world.text('North'), findsOneWidget);
    });

    testWidgets('a file whose only chart is encrypted: the pick is cleared', (t) async {
      final rows = _records(['East', 'West']);
      final world = await open(t, [
        _fileVisual(rows),
        _slicer(_fileSlicer(rows, pick: values(['East']))),
      ]);
      await world.replace(boxOf('v', VisualCodec.id, 'secret', isEncrypted: true));
      expectOnly(world, 'The source is encrypted.');
      expect(world.storedPick(), {'mode': 'all'});
    });

    testWidgets('too large', (t) async {
      final world = SlicerWorld(t, [_sheet, _slicer()]);
      PageReport.of(world.c.boxes).limits = const ReportLimits(rows: 2);
      await world.pump();
      expectOnly(world, 'The source has more than 2 rows.');
    });

    testWidgets('a file that no chart reads any more', (t) async {
      final rows = _records(['East', 'West']);
      final world = await open(t, [_fileVisual(rows), _slicer(_fileSlicer(rows))]);
      expect(world.shownText(), contains('East'));
      await world.remove('v');
      expectOnly(world, 'No chart on this page uses this data.');
      expect(world.text('Pick the source again'), findsNothing, reason: 'there is none');
    });

    testWidgets('a file that is still syncing, and then comes', (t) async {
      final rows = _records(['East', 'West']), content = jsonEncode(rows);
      final file = fileJson(content, name: 'sales.json');
      final world = await open(t, [_fileVisual(rows, file: file), _slicer(_fileSlicer(rows))]);
      expectOnly(world, 'The file is still syncing.');
      world.files.arrive(file['file']! as String, bytesOf(content));
      await world.settle();
      expect(world.text('East'), findsOneWidget);
    });

    testWidgets('a file that comes while a field is chosen', (t) async {
      final rows = _records(['East']), content = jsonEncode(rows);
      final file = fileJson(content, name: 'sales.json');
      final world = await open(t, [_fileVisual(rows, file: file), _slicer(_empty)]);
      expect(world.text('The file is still syncing.'), findsOneWidget);
      world.files.arrive(file['file']! as String, bytesOf(content));
      await world.settle();
      expect(world.text('Filter by'), findsOneWidget);
    });

    testWidgets('a damaged file', (t) async {
      final rows = _records(['East', 'West']);
      final file = fileJson(jsonEncode(rows), name: 'sales.json');
      final world = SlicerWorld(t, [_fileVisual(rows, file: file), _slicer(_fileSlicer(rows))]);
      // As long as the file, and not it.
      world.files.folder[file['file']! as String] = Uint8List(file['size']! as int);
      await world.pump();
      expectOnly(world, 'The file is damaged.');
    });

    testWidgets('a Slicer of a newer version is left alone', (t) async {
      final world = await open(t, [
        _sheet,
        _visual,
        _slicer(_on('Region', pick: {'mode': 'like'})),
      ]);
      expectOnly(world, 'A newer version of Noted made this chart filter.');
      expect(world.key('slicer-menu'), findsNothing);
    });

    testWidgets('while a field is chosen: its columns go at once', (t) async {
      final world = await open(t, [_sheet, _visual, _slicer(_empty)]);
      expect(world.text('Amount'), findsOneWidget);
      await world.replace(boxOf('s', SheetCodec.id, 'secret', isEncrypted: true));
      expect(world.text('Amount'), findsNothing);
      expect(world.text('The source is encrypted.'), findsOneWidget);
    });
  });

  group('shown, not changeable', () {
    Future<void> expectFixed(SlicerWorld world) async {
      expect(world.text('South'), findsOneWidget);
      expect(world.key('slicer-menu'), findsNothing);
      expect(world.key('slicer-clear'), findsNothing);
      final before = world.storedPick();
      await world.pick('South');
      expect(world.storedPick(), before);
    }

    testWidgets('on a read-only page', (t) async {
      final world = await open(t, [
        _sheet,
        _visual,
        _slicer(_on('Region', pick: values(['North']))),
      ], isReadOnly: true);
      await expectFixed(world);
    });

    testWidgets('for a sealed box', (t) async {
      final world = await open(t, [
        _sheet,
        _visual,
        _sealed(_slicer(_on('Region', pick: values(['North'])))),
      ]);
      await expectFixed(world);
    });

    testWidgets('a range', (t) async {
      final world = await open(t, [_sheet, _slicer(_on('Day', type: 'date'))], isReadOnly: true);
      expect(_field(world, 'slicer-from').readOnly, isTrue);
      expect(world.within(find.byTooltip('Pick the “From” date')), findsNothing);
    });
  });

  group('keyboard, touch and size', () {
    testWidgets('Tab goes from the header to the search and the list', (t) async {
      final many = _records([for (var i = 0; i < 9; i++) 'v$i']);
      final world = await open(t, [_fileVisual(many), _slicer(_fileSlicer(many))]);
      await t.tap(world.key('slicer-search'));
      await t.pump();
      await world.press(LogicalKeyboardKey.tab);
      expect(FocusManager.instance.primaryFocus!.debugLabel, 'Slicer values');
      await world.press(LogicalKeyboardKey.space);
      expect(world.storedPick(), values(['v0']));
    });

    testWidgets('arrows, Home, End and Space work the list; Tab leaves it', (t) async {
      final world = await open(t, [_sheet, _visual, _slicer()]);
      await world.pick('North');
      // North, South, (blank); the cursor is on North.
      await world.press(LogicalKeyboardKey.arrowDown);
      await world.press(LogicalKeyboardKey.space);
      expect(world.storedPick(), values(['North', 'South']));
      await world.press(LogicalKeyboardKey.end);
      await world.press(LogicalKeyboardKey.space);
      expect(world.storedPick(), values(['North', 'South', null]));
      await world.press(LogicalKeyboardKey.home);
      await world.press(LogicalKeyboardKey.space);
      expect(world.storedPick(), values(['South', null]));
      await world.press(LogicalKeyboardKey.arrowDown);
      await world.press(LogicalKeyboardKey.arrowUp);
      await world.press(LogicalKeyboardKey.space);
      expect(world.storedPick(), values(['South', null, 'North']));
      final list = FocusManager.instance.primaryFocus;
      await world.press(LogicalKeyboardKey.tab);
      expect(FocusManager.instance.primaryFocus, isNot(list));
    });

    testWidgets('the cursor is scrolled into view', (t) async {
      final many = _records([for (var i = 0; i < 40; i++) 'v${i.toString().padLeft(2, '0')}']);
      final world = await open(t, [_fileVisual(many), _slicer(_fileSlicer(many))]);
      await world.pick('v00');
      await world.press(LogicalKeyboardKey.end);
      expect(world.text('v39').hitTestable(), findsOneWidget);
      await world.press(LogicalKeyboardKey.home);
      expect(world.text('v00').hitTestable(), findsOneWidget);
    });

    group('long values', () {
      Future<SlicerWorld> listOf(WidgetTester t, List<String> labels, {double textScale = 1}) async {
        final rows = _records(labels);
        final world = SlicerWorld(t, [_fileVisual(rows), _slicer(_fileSlicer(rows))]);
        await world.pump(textScale: textScale);
        return world;
      }

      List<String> shown(SlicerWorld world) => [
        for (final text in world.t.widgetList<Text>(
          find.descendant(of: find.byType(SlicerList), matching: find.byType(Text)),
        ))
          // A tooltip has a span.
          ?text.data,
      ];
      final alike = [for (var i = 1; i < 6; i++) 'Extremely long category name that goes on and on, number $i'];

      testWidgets('take two lines, and short ones one', (t) async {
        const long = 'Some category';
        final world = await listOf(t, ['Fish', 'Meat', 'Rice', long]);
        expect(t.getSize(world.text(long)).height, greaterThan(t.getSize(world.text('Fish')).height * 1.5));
        double top(String label) => t.getTopLeft(world.text(label)).dy;
        expect(top('Rice') - top('Meat'), top('Meat') - top('Fish'));
        expect(t.renderObject<RenderParagraph>(world.text(long)).didExceedMaxLines, isFalse);
        // One that shows whole has no tooltip.
        expect(find.descendant(of: find.byType(SlicerList), matching: find.byType(Tooltip)), findsNothing);
      });

      for (final scale in [1.0, 2.0]) {
        testWidgets('that differ after the cut are cut in the middle, text at $scale', (t) async {
          final world = await listOf(t, alike, textScale: scale);
          final texts = shown(world);
          expect(texts, isNotEmpty);
          for (final (i, text) in texts.indexed) {
            expect(text, allOf(startsWith('Ext'), contains('…'), endsWith('${i + 1}')));
            expect(t.renderObject<RenderParagraph>(world.text(text)).didExceedMaxLines, isFalse, reason: text);
          }
        });
      }

      testWidgets('that are cut for a long word are told apart too', (t) async {
        // Of 14 px a character the word has a line for itself.
        final world = await listOf(t, ['A category12 11', 'A category12 22']);
        expect(shown(world), [endsWith('11'), endsWith('22')]);
        expect(shown(world), everyElement(contains('…')));
      });

      for (final scale in [1.0, 2.0]) {
        testWidgets('that differ only in the middle show where, text at $scale', (t) async {
          String name(int region, int product) =>
              'A long name of sales in region $region of this company and of product $product with the same words at the end';
          final labels = [
            for (final region in [3, 4])
              for (final product in [5, 6]) name(region, product),
          ];
          final world = await listOf(t, labels, textScale: scale);
          final texts = shown(world);
          expect(texts.toSet(), hasLength(texts.length));
          expect(texts.first, allOf(contains('3'), contains('5'), contains('…')));
          if (scale == 1) {
            expect(texts.first, startsWith('A l'));
            expect(texts, hasLength(4));
            expect(texts[1], allOf(contains('3'), contains('6')));
          }
          for (final text in texts) {
            expect(t.renderObject<RenderParagraph>(world.text(text)).didExceedMaxLines, isFalse, reason: text);
          }
          // All of it is still read aloud.
          expect(world.shownText(), contains(labels.first));
        });
      }

      testWidgets('that differ before the cut keep their start', (t) async {
        final labels = [
          for (final name in ['Apples', 'Pears']) '$name are a category with a very long name indeed, really',
        ];
        final world = await listOf(t, labels);
        expect(shown(world), labels);
      });

      testWidgets('say all of it to a pointer, to a finger, to the keyboard and read aloud', (t) async {
        final semantics = t.ensureSemantics();
        final world = await listOf(t, alike);
        final first = shown(world).first, whole = find.text(alike.first);
        expect(world.within(find.bySemanticsLabel(alike.first)), findsOneWidget);
        final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(t.getCenter(world.text(first)));
        await t.pump(const Duration(seconds: 1));
        expect(whole, findsOneWidget);
        await mouse.moveTo(Offset.zero);
        await mouse.removePointer();
        await t.pumpAndSettle(const Duration(seconds: 1));
        expect(whole, findsNothing);

        await t.longPress(world.text(first));
        await t.pump();
        expect(whole, findsOneWidget);
        await t.pumpAndSettle(const Duration(seconds: 2));
        expect(whole, findsNothing);

        await world.pick(shown(world)[1]);
        await world.press(LogicalKeyboardKey.home);
        expect(whole, findsOneWidget);
        await world.press(LogicalKeyboardKey.arrowDown);
        expect(whole, findsNothing);
        expect(find.text(alike[1]), findsOneWidget);
        // Gone with the keyboard.
        await world.press(LogicalKeyboardKey.tab);
        expect(find.text(alike[1]), findsNothing);
        semantics.dispose();
      });

      testWidgets('are scrolled to by keyboard, among short ones', (t) async {
        final labels = [for (var i = 10; i < 50; i++) i.isEven ? '$i' : '$i is an extremely long category name'];
        final world = await listOf(t, labels);
        await world.pick('10');
        await world.press(LogicalKeyboardKey.end);
        // The tooltip says it too.
        final row = world.text(shown(world).last).first;
        expect(shown(world).last, endsWith(labels.last.substring(labels.last.length - 3)));
        expect(t.getRect(row).bottom, lessThanOrEqualTo(t.getRect(world.view()).bottom));
        await world.press(LogicalKeyboardKey.home);
        expect(world.text('10').hitTestable(), findsOneWidget);
      });
    });

    testWidgets('says that nothing is picked, until something is', (t) async {
      const line = 'Nothing picked: all rows are shown.';
      final world = await open(t, [_sheet, _visual, _slicer()]);
      expect(t.getTopLeft(world.text(line)).dy, lessThan(t.getTopLeft(world.text('North')).dy));
      await world.pick('North');
      expect(world.text(line), findsNothing);
      await world.pick('North');
      expect(world.text(line), findsOneWidget);
    });

    testWidgets('a value has its checked state in semantics', (t) async {
      final handle = t.ensureSemantics();
      final world = await open(t, [
        _sheet,
        _visual,
        _slicer(_on('Region', pick: values(['North', 'Gone']))),
      ]);
      for (final (label, isChecked) in [('North', true), ('South', false), ('Gone, not in the data', true)]) {
        expect(
          t.getSemantics(world.within(find.bySemanticsLabel(label))),
          matchesSemantics(
            label: label,
            hasCheckedState: true,
            isChecked: isChecked,
            hasEnabledState: true,
            isEnabled: true,
            isFocusable: true,
            hasTapAction: true,
          ),
        );
      }
      handle.dispose();
    });

    testWidgets('rows are 44 px on touch', (t) async {
      final world = await open(t, [_sheet, _visual, _slicer()], touch: true);
      final rows = [
        for (final label in ['North', 'South']) t.getTopLeft(world.text(label)).dy,
      ];
      expect(rows[1] - rows[0], 44);
    });

    for (final (name, size, scale) in [
      ('120 by 80', const Size(120, 80), 1.0),
      ('120 by 80 at 200% text', const Size(120, 80), 2.0),
      ('a phone\'s width at 200% text', const Size(360, 280), 2.0),
      ('its own size at 200% text', const Size(220, 280), 2.0),
    ]) {
      testWidgets('does not overflow at $name', (t) async {
        final many = _records([for (var i = 0; i < 12; i++) 'a rather long value $i']);
        for (final boxes in [
          [
            _sheet,
            _visual,
            _slicer(_on('Day', type: 'date', pick: {'mode': 'range', 'min': '2024-01-01'})),
          ],
          [
            _fileVisual(many),
            _slicer(_fileSlicer(many, pick: values(['not there']))),
          ],
          [_sheet, _visual, _slicer(_empty)],
          [_slicer(_empty)],
        ]) {
          final world = SlicerWorld(t, boxes);
          await t.pumpWidget(const SizedBox());
          await world.pump(textScale: scale, touch: true);
          world.c.requestBounds('f', Bounds(580, 40, size.width, size.height));
          await world.settle();
          expect(world.c.page.node('f')!.bounds!.width, size.width);
          expect(t.takeException(), isNull);
        }
      });
    }
  });

  group('what is typed in a range', () {
    // Touch keeps a text field focused on a tap elsewhere, a desktop doesn't
    // unless told to.
    final platforms = TargetPlatformVariant({TargetPlatform.android, TargetPlatform.windows});
    bool isMouse() => defaultTargetPlatform == TargetPlatform.windows;

    Map<String, Object?> between(num min, num max) => {'mode': 'range', 'min': min, 'max': max};
    Map<String, Object?> amount([Map<String, Object?> pick = const {'mode': 'all'}]) =>
        _on('Amount', type: 'number', pick: pick);

    Future<SlicerWorld> openRange(WidgetTester t, Map<String, Object?> pick, [List<BoxRecord> more = const []]) =>
        open(t, [_sheet, _visual, _slicer(amount(pick)), ...more], touch: !isMouse());

    Future<void> click(SlicerWorld world, Finder finder) async {
      await world.t.tap(finder, kind: isMouse() ? PointerDeviceKind.mouse : PointerDeviceKind.touch);
      await world.settle();
    }

    Future<void> drafts(SlicerWorld world) async {
      world.c.commitOpenEditors();
      await world.settle();
    }

    testWidgets('is still asked for after a refusal', (t) async {
      final world = await openRange(t, const {'mode': 'all'});
      await world.type('slicer-from', 'two');
      await world.enter();
      expect(world.c.hasOpenEditorCommits, isTrue);
      await world.type('slicer-from', '2');
      await drafts(world);
      expect(world.storedPick(), {'mode': 'range', 'min': 2});
      expect(world.c.hasOpenEditorCommits, isFalse);
    }, variant: platforms);

    testWidgets('is still asked for after From above To', (t) async {
      final world = await openRange(t, const {'mode': 'all'});
      await world.type('slicer-from', '3');
      await world.enter();
      await world.type('slicer-to', '2');
      await world.enter();
      await world.type('slicer-to', '4');
      await drafts(world);
      expect(world.storedPick(), between(3, 4));
    }, variant: platforms);

    testWidgets('is what undo takes back first, also after a refusal', (t) async {
      final world = await openRange(t, const {'mode': 'all'});
      await world.type('slicer-from', '2');
      await world.enter();
      await world.type('slicer-to', 'x');
      await world.enter();
      await world.type('slicer-to', '3');
      await world.undo();
      expect(world.storedPick(), {'mode': 'range', 'min': 2});
    }, variant: platforms);

    testWidgets('is asked for after a date is picked beside a refused bound', (t) async {
      final world = await open(t, [_sheet, _visual, _slicer(_on('Day', type: 'date'))], touch: !isMouse());
      await world.type('slicer-to', 'x');
      await world.enter();
      await click(world, world.within(find.byTooltip('Pick the “From” date')));
      await click(world, find.text('17'));
      await click(world, find.text('OK'));
      await world.type('slicer-to', '2024-03-01');
      await drafts(world);
      expect(world.storedPick(), {'mode': 'range', 'min': '2024-01-17', 'max': '2024-03-01'});
    }, variant: platforms);

    testWidgets('is written on a click on another box', (t) async {
      final world = await openRange(t, const {'mode': 'all'});
      await world.type('slicer-from', '2');
      await click(world, find.byKey(const ValueKey('chart-v')));
      expect(world.storedPick(), {'mode': 'range', 'min': 2});
    }, variant: platforms);

    testWidgets('is given up by the header\'s Clear; undo brings the pick back', (t) async {
      final world = await openRange(t, between(2, 3));
      await world.type('slicer-to', '4');
      await click(world, world.key('slicer-clear'));
      expect(world.storedPick(), {'mode': 'all'});
      expect((typed(world, 'slicer-from'), typed(world, 'slicer-to')), ('', ''));
      await drafts(world);
      expect(world.storedPick(), {'mode': 'all'});
      await world.undo();
      expect(world.storedPick(), between(2, 3));
      expect(world.c.canUndo, isFalse);
    }, variant: platforms);

    testWidgets('is given up by the Clear command', (t) async {
      final world = await openRange(t, between(2, 3));
      await world.type('slicer-to', '4');
      await world.canvas.currentState!.commands[SlicerCommandIds.clear]!.run();
      await world.settle();
      expect(world.storedPick(), {'mode': 'all'});
      expect(typed(world, 'slicer-to'), '');
      await world.undo();
      expect(world.storedPick(), between(2, 3));
      expect(world.c.canUndo, isFalse);
    }, variant: platforms);

    testWidgets('is given up by Change field', (t) async {
      final world = await openRange(t, between(2, 3));
      await world.type('slicer-to', '4');
      await click(world, world.key('slicer-menu'));
      await click(world, find.text('Change field'));
      await click(world, world.within(find.widgetWithText(TextButton, 'Region')));
      expect(world.slicerData().field!.name, 'Region');
      await world.undo();
      expect(world.storedPick(), between(2, 3));
      expect(world.c.canUndo, isFalse);
    }, variant: platforms);

    testWidgets('is given up by Change source', (t) async {
      final world = await openRange(t, between(2, 3));
      await world.type('slicer-to', '4');
      await click(world, world.key('slicer-menu'));
      await click(world, find.text('Change source'));
      await click(world, world.within(find.widgetWithText(TextButton, 'Cancel')));
      expect(world.storedPick(), between(2, 3));
      expect(typed(world, 'slicer-to'), '3');
      expect(world.c.canUndo, isFalse);
    }, variant: platforms);

    testWidgets('stays when the menu is closed again', (t) async {
      final world = await openRange(t, between(2, 3));
      await world.type('slicer-to', '4');
      await click(world, world.key('slicer-menu'));
      await t.tapAt(const Offset(5, 890), kind: isMouse() ? PointerDeviceKind.mouse : PointerDeviceKind.touch);
      await world.settle();
      expect(world.storedPick(), between(2, 3));
      expect(typed(world, 'slicer-to'), '4');
      await drafts(world);
      expect(world.storedPick(), between(2, 4));
    }, variant: platforms);

    testWidgets('is written before a rename', (t) async {
      final world = await openRange(t, between(2, 3));
      await world.type('slicer-to', '4');
      await click(world, world.key('slicer-menu'));
      await click(world, find.text('Rename'));
      expect(world.storedPick(), between(2, 4));
      await t.enterText(world.key('slicer-title'), 'Where');
      await world.enter();
      await world.undo();
      expect(world.slicerData().title, '');
      expect(world.storedPick(), between(2, 4));
    }, variant: platforms);

    testWidgets('of another box is written before a pick from a list', (t) async {
      final world = await openRange(t, const {'mode': 'all'}, [placed(slicer('g', _on('Region')), 580, 340, 220, 280)]);
      await world.type('slicer-from', '2');
      await click(world, world.text('South', 'g'));
      expect(world.storedPick('g'), values(['South']));
      await world.undo();
      expect(world.storedPick(), {'mode': 'range', 'min': 2});
      expect(world.storedPick('g'), {'mode': 'all'});
    }, variant: platforms);

    testWidgets('as a title is written before a pick from the list', (t) async {
      final world = await open(t, [_sheet, _visual, _slicer()], touch: !isMouse());
      await click(world, world.key('slicer-menu'));
      await click(world, find.text('Rename'));
      await t.enterText(world.key('slicer-title'), 'Where');
      await click(world, world.text('South'));
      await world.undo();
      expect(world.slicerData().title, 'Where');
      expect(world.storedPick(), {'mode': 'all'});
    }, variant: platforms);

    testWidgets('outlasts a pick that comes by sync, which gives the other bound', (t) async {
      final world = await openRange(t, between(2, 3));
      await world.type('slicer-to', '4');
      await world.replace(_slicer(amount(between(1, 2))));
      expect((typed(world, 'slicer-from'), typed(world, 'slicer-to')), ('1', '4'));
      await drafts(world);
      expect(world.storedPick(), between(1, 4));
    }, variant: platforms);

    testWidgets('stays with its focus while a long read calculates', (t) async {
      List<List<Object?>> many(int first) => [
        ['Region', 'Amount'],
        for (var i = 0; i < 2500; i++) ['North', first + i],
      ];
      final world = await open(t, [sheet(many(1)), _visual, _slicer(amount(between(2, 3)))], touch: !isMouse());
      expect(_field(world, 'slicer-from').decoration!.hintText, '1');
      await world.type('slicer-to', '4');
      // Each pause of the read takes a second.
      await runZoned(
        () async {
          await world.replace(sheet(many(5)));
          expect(world.text('Calculating…'), findsOneWidget);
          expect(typed(world, 'slicer-to'), '4');
          expect(_field(world, 'slicer-to').focusNode!.hasFocus, isTrue);
          expect(_field(world, 'slicer-from').decoration!.hintText, '');
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (_, parent, zone, delay, run) =>
              parent.createTimer(zone, delay == Duration.zero ? const Duration(seconds: 1) : delay, run),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await world.settle();
      }
      expect(world.text('Calculating…'), findsNothing);
      expect(typed(world, 'slicer-to'), '4');
      expect(_field(world, 'slicer-from').decoration!.hintText, '5');
      await drafts(world);
      expect(world.storedPick(), between(2, 4));
    }, variant: platforms);

    testWidgets('stays when its chart gets another source, which is said above it', (t) async {
      final world = await openRange(t, between(2, 3), [sheet(_rows, id: 'other')]);
      await world.type('slicer-to', '4');
      await world.replace(visual('v', sumJson(source: {...mainSheet, 'box': 'other'})));
      expect(world.text('No chart on this page uses this data.'), findsOneWidget);
      expect(typed(world, 'slicer-to'), '4');
      expect(_field(world, 'slicer-to').focusNode!.hasFocus, isTrue);
      await drafts(world);
      expect(world.storedPick(), between(2, 4));
    }, variant: platforms);

    testWidgets('is not written for a source that changed in the same frame', (t) async {
      final world = await openRange(t, between(2, 3), [sheet(_rows, id: 'other')]);
      await world.type('slicer-to', '4');
      final other = _slicer(
        regionSlicer(between(1, 2), field: 'Amount', type: 'number', source: {...mainSheet, 'box': 'other'}),
      );
      world.c
        ..applyExternal(world.c.page.replaceNode(other.withBounds(world.c.page.node('f')!.bounds!)))
        ..commitOpenEditors();
      await world.settle();
      expect(world.storedPick(), between(1, 2));
    }, variant: platforms);

    testWidgets('is never written against another source', (t) async {
      final world = await openRange(t, between(2, 3), [sheet(_rows, id: 'other')]);
      await world.type('slicer-to', '4');
      await world.replace(
        _slicer(regionSlicer(between(1, 2), field: 'Amount', type: 'number', source: {...mainSheet, 'box': 'other'})),
      );
      expect(typed(world, 'slicer-to'), '2');
      await drafts(world);
      expect(world.storedPick(), between(1, 2));
    }, variant: platforms);
  });
}

Map<String, Object?> _fileSlicer(List<Object?> rows, {Map<String, Object?> pick = const {'mode': 'all'}}) => {
  'v': 1,
  'source': _fileSource(rows),
  'field': {'name': 'Region', 'type': 'text'},
  'pick': pick,
};
