// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/noted_box_report.dart';
import 'package:noted_box_report/src/chart/chart_view.dart' show canDraw;
import 'package:noted_box_report/src/visual/setup_controls.dart' show SetupMenu, SetupSwitch;
import 'package:noted_box_report/src/visual/visual_setup.dart' show VisualSetupPanel;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'visual_ui_support.dart';

const List<List<Object?>> _sales = [
  ['Region', 'Day', 'Amount', 'Costs'],
  ['North', '2026-01-05', 10, 4],
  ['South', '2026-02-06', 20, 5],
  ['North', '2026-02-07', 30, 6],
];

Map<String, Object?> _json([Map<String, Object?> chart = const {}]) => {
  ...sumJson(chart: chart),
  'fields': [
    {'id': 'r', 'name': 'Region', 'type': 'text'},
    {'id': 'd', 'name': 'Day', 'type': 'date'},
    {'id': 'a', 'name': 'Amount', 'type': 'integer'},
    {'id': 'c', 'name': 'Costs', 'type': 'integer'},
  ],
};

void main() {
  setUpAll(loadUiFonts);

  Future<VisualWorld> open(
    WidgetTester t, {
    Map<String, Object?>? data,
    List<List<Object?>> rows = _sales,
    AttachmentStore? files,
    bool touch = false,
    Size window = const Size(1100, 1000),
    double textScale = 1,
  }) async {
    final w = VisualWorld(t, [placed(visual('v', data ?? _json())), sheetAt(rows)], files: files);
    await w.pump(touch: touch, window: window, textScale: textScale);
    await w.enter();
    return w;
  }

  /// [act] is one change that undo takes back whole.
  Future<void> isOneStep(VisualWorld w, Future<void> Function() act) async {
    final before = w.saved;
    await act();
    expect(w.saved, isNot(before));
    w.c.undo();
    await w.settle();
    expect(w.saved, before);
    expect(w.c.canUndo, isFalse);
    w.c.redo();
    await w.settle();
  }

  // Choices ------------------------------------------------------------------

  testWidgets('the kinds that are drawn are offered, each a picture with its name', (t) async {
    final w = await open(t);
    for (final kind in ChartKind.values) {
      final choice = w.control('kind-${kind.name}');
      expect(choice, canDraw(kind) ? findsOneWidget : findsNothing, reason: kind.name);
      if (!canDraw(kind)) continue;
      expect(
        find.descendant(of: choice, matching: find.byType(Icon)),
        findsOneWidget,
        reason: kind.name,
      );
      expect(
        find.descendant(of: choice, matching: find.byType(Text)),
        findsOneWidget,
        reason: kind.name,
      );
    }
  });

  testWidgets('each change shows at once and is one undo step', (t) async {
    final w = await open(t);
    await isOneStep(w, () => w.press(w.control('kind-bar')));
    expect(w.snapshot, startsWith('Bar chart'));
    w.c.undo();
    await w.settle();
    await isOneStep(w, () => w.choose('dimension', 'Day'));
    expect(w.snapshot, contains('2026'));
    await w.choose('bucket', 'Month');
    expect(w.saved.chart.bucket, DateBucket.month);
    await w.choose('series', 'Region');
    expect(w.saved.chart.series, 'r');
    await w.press(w.control('stacked'));
    expect(w.saved.chart.isStacked, isTrue);
    await w.choose('summary-m', 'Average');
    expect(w.saved.chart.measures.single.aggregation, Aggregation.average);
    await w.choose('value-m', 'Costs');
    expect(w.saved.chart.measures.single.field, 'c');
    expect(w.saved.chart.measures.single.aggregation, Aggregation.average);
    await w.choose('value-m', 'Rows');
    expect(w.saved.chart.measures.single.aggregation, Aggregation.count);
    expect(w.control('summary-m'), findsNothing);
  });

  testWidgets('a kind shows only the fields it uses', (t) async {
    final w = await open(t);
    void shows(List<String> yes, List<String> no) {
      for (final name in yes) {
        expect(w.control(name), findsOneWidget, reason: name);
      }
      for (final name in no) {
        expect(w.control(name), findsNothing, reason: name);
      }
    }

    shows(['dimension', 'series', 'value-m', 'summary-m', 'sort', 'top'], ['x', 'y', 'rows', 'bucket', 'stacked']);
    await w.press(w.control('kind-scatter'));
    shows(['x', 'y', 'series'], ['dimension', 'value-m', 'sort', 'top']);
    expect(await w.choicesOf('x'), ['Amount', 'Costs']);
    await w.press(w.control('kind-pie'));
    shows(['dimension', 'value-m'], ['series', 'add-value', 'x']);
    await w.press(w.control('kind-kpi'));
    shows(['value-m'], ['dimension', 'series', 'sort', 'top', 'add-value']);
    await w.press(w.control('kind-table'));
    shows(['rows', 'dimension', 'value-m'], ['x', 'stacked']);
  });

  testWidgets('dates can be grouped by week, month and quarter, times also by day', (t) async {
    final w = await open(t, data: _json({'dimension': 'd'}));
    expect(await w.choicesOf('bucket'), ['Each date', 'Week', 'Month', 'Quarter']);
    await w.choose('field', 'Day');
    await w.choose('type', 'Date and time');
    expect(await w.choicesOf('bucket'), ['Each time', 'Day', 'Week', 'Month', 'Quarter']);
  });

  testWidgets('values are added, named and removed', (t) async {
    final w = await open(t);
    await w.press(w.control('add-value'));
    expect(w.saved.chart.measures.map((measure) => measure.field), ['a', 'c']);
    final added = w.saved.chart.measures.last.id;
    await w.type('name-$added', 'Spent');
    await w.key(LogicalKeyboardKey.enter);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect(w.saved.chart.measures.last.name, 'Spent');
    expect(w.snapshot, contains('Region\tSum of Amount\tSpent'));
    await w.press(w.control('add-value'));
    expect(w.saved.chart.measures.last.aggregation, Aggregation.count);
    await w.press(w.control('remove-$added'));
    expect(w.saved.chart.measures.map((measure) => measure.field), ['a', null]);
  });

  testWidgets('a table shows rows of chosen columns, or groups, and never no column', (t) async {
    final w = await open(t, data: _json({'kind': 'table'}));
    await w.choose('rows', 'Every row');
    expect(w.saved.chart.columns, ['r', 'd', 'a', 'c']);
    for (final id in ['r', 'd', 'c']) {
      await w.press(w.control('column-$id'));
    }
    expect(w.saved.chart.columns, ['a']);
    await w.press(w.control('column-a'));
    expect(w.saved.chart.columns, ['a']);
    expect(find.text('A table needs a column.'), findsOneWidget);
    await w.press(w.control('column-r'));
    expect(w.saved.chart.columns, ['r', 'a']);
    expect(find.text('A table needs a column.'), findsNothing);
    await w.choose('sort', 'Amount');
    expect((w.saved.chart.sort!.by, w.saved.chart.sort!.descending), ('a', false));
    await w.choose('sort', 'Order of the source');
    expect(w.saved.chart.sort, isNull);
    await w.choose('rows', 'Groups');
    expect(w.saved.chart.columns, isEmpty);
    expect(w.saved.chart.dimension, 'r');
  });

  testWidgets('a table goes from sorted groups to every row, and back', (t) async {
    final w = await open(t, data: _json({'kind': 'table'}));
    await w.choose('sort', 'Sum of Amount');
    await w.choose('rows', 'Every row');
    expect(w.saved.chart.sort, isNull);
    expect(t.widget<Text>(find.byKey(visualStatusKey)).data, 'Main');
    expect(w.snapshot, contains('North\t2026-01-05\t10\t4'));

    await w.choose('sort', 'Amount');
    await w.choose('direction', 'Descending');
    await w.choose('rows', 'Groups');
    expect(w.saved.chart.sort, isNull);
    expect(t.widget<SetupMenu<bool>>(w.control('direction')).value, isFalse);
  });

  testWidgets('the direction of groups with a stored sort by a field is that of what they are shown by', (t) async {
    final w = await open(
      t,
      data: _json({
        'kind': 'table',
        'sort': {'by': 'a', 'direction': 'descending'},
      }),
    );
    expect(t.widget<SetupMenu<bool>>(w.control('direction')).value, isFalse);
    await w.choose('direction', 'Descending');
    expect((w.saved.chart.sort!.by, w.saved.chart.sort!.descending), (null, true));
    expect(w.snapshot, contains('South\t20\nNorth\t40'));
  });

  testWidgets('sorting by a value starts with the highest, and top N keeps the highest', (t) async {
    final w = await open(t);
    await w.choose('sort', 'Sum of Amount');
    expect((w.saved.chart.sort!.by, w.saved.chart.sort!.descending), ('m', true));
    await w.choose('direction', 'Ascending');
    expect(w.saved.chart.sort!.descending, isFalse);
    await w.type('top', '1');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect(w.saved.chart.top!.n, 1);
    expect(t.widget<Text>(find.byKey(visualStatusKey)).data, 'Main · Top 1 of 2');
    for (final bad in ['0', 'many', '1.5']) {
      await w.type('top', bad);
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle();
      expect(find.text('Type a whole number from 1, or nothing for all.'), findsOneWidget, reason: bad);
      expect(w.saved.chart.top!.n, 1);
    }
    await w.type('top', '');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect(w.saved.chart.top, isNull);
  });

  testWidgets('unit and type are set per field', (t) async {
    final w = await open(t);
    await w.type('unit-a', 'kg');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect(w.saved.field('a')!.unit, 'kg');
    await w.choose('field', 'Costs');
    expect(w.control('unit-c'), findsOneWidget);
    await w.choose('field', 'Region');
    expect(w.control('unit-r'), findsNothing);
    await w.choose('type', 'Yes or no');
    expect(w.saved.field('r')!.type, FieldType.boolean);
    // A look at the Sheet doesn't take it back.
    await w.editSheet([
      ..._sales,
      ['West', '2026-03-01', 1, 1],
    ]);
    await w.press(w.control('kind-bar'));
    expect(w.saved.field('r')!.type, FieldType.boolean);
  });

  testWidgets('a column that the Sheet got since is offered', (t) async {
    final w = await open(t);
    final before = w.saved;
    await w.editSheet([
      [..._sales[0], 'Team'],
      for (final row in _sales.skip(1)) [...row, 'Red'],
    ]);
    expect(w.saved, before);
    await w.choose('series', 'Team');
    final series = w.saved.field(w.saved.chart.series)!;
    expect((series.name, series.type), ('Team', FieldType.text));
    expect(w.saved.fields.take(4).map((field) => field.id), ['r', 'd', 'a', 'c']);
    expect(w.snapshot, contains('Red'));
  });

  testWidgets('a column that is gone is said, and another one picked for it', (t) async {
    final w = await open(t);
    await w.editSheet([
      ['Region', 'Day', 'Weight', 'Costs'],
      ..._sales.skip(1),
    ]);
    expect(find.text('The source has no column “Amount” any more.'), findsOneWidget);
    await w.choose('value-m', 'Weight');
    expect(find.text('The source has no column “Amount” any more.'), findsNothing);
    expect(w.snapshot, contains('Sum of Weight'));
  });

  // Source -------------------------------------------------------------------

  testWidgets('a range and the header row of a Sheet', (t) async {
    final w = await open(t);
    await w.type('range', 'a1:c2');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect(t.widget<TextField>(w.control('range')).controller!.text, 'A1:C2');
    expect((w.saved.source! as SheetRef).range, isNotNull);
    expect(w.snapshot, isNot(contains('South')));
    expect(w.snapshot, contains('Main, A1:C2'));
    expect(t.widget<Text>(find.byKey(visualStatusKey)).data, startsWith('Main, A1:C2'));
    final before = w.saved;
    await w.type('range', 'here');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect(w.saved, before);
    expect(find.descendant(of: w.setup, matching: find.byIcon(Icons.warning_rounded)), findsOneWidget);
    await w.type('range', '');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect((w.saved.source! as SheetRef).range, isNull);
    await w.press(w.control('header'));
    expect((w.saved.source! as SheetRef).header, isFalse);
    expect(w.saved.fields.map((field) => field.name), ['A', 'B', 'C', 'D']);
  });

  testWidgets('the separator and the header row of a CSV file', (t) async {
    final files = PageFiles()..picksText('a.csv', 'Region;Amount\nNorth;1\nSouth;2\n');
    final w = await open(t, files: files);
    await w.press(w.control('replace'));
    await w.press(find.byKey(chooseFileKey));
    expect(w.control('range'), findsNothing);
    expect(await w.choicesOf('separator'), ['Comma', 'Semicolon', 'Tab', 'None']);
    await w.choose('separator', 'Comma');
    expect(w.saved.file!.delimiter, ',');
    expect(w.saved.fields.single.name, 'Region;Amount');
    await w.choose('separator', 'Semicolon');
    expect(w.saved.fields.map((field) => field.name), ['Region', 'Amount']);
    await w.press(w.control('header'));
    expect(w.saved.file!.header, isFalse);
    expect(w.saved.fields, hasLength(2));
  });

  testWidgets('another source in the setup keeps a chart whose fields it has', (t) async {
    final w = VisualWorld(t, [
      placed(visual('v', _json({'kind': 'bar'}))),
      sheetAt(_sales),
      sheetAt(_sales.take(3).toList(), id: 'other', y: 700),
    ]);
    await w.pump(window: const Size(1100, 1000));
    await w.enter();
    await w.press(w.control('replace'));
    await w.press(find.text('Cancel'));
    expect(w.c.canUndo, isFalse);
    await w.press(w.control('replace'));
    await w.press(find.byKey(sheetOfferKey('other', 'id-Main')));
    expect(((w.saved.source! as SheetRef).box, w.saved.chart.kind), ('other', ChartKind.bar));
    expect(w.control('replace'), findsOneWidget);
    w.c.undo();
    expect(w.c.canUndo, isFalse);
  });

  // Nothing is awaited between two options: the first is still being read.
  void setHeader(VisualWorld w, bool value) => w.t.widget<SetupSwitch>(w.control('header')).onChanged(value);

  testWidgets('a range and the header row picked at once both hold, and are one step back', (t) async {
    final w = await open(t);
    final before = w.saved;
    await w.type('range', 'A1:C3');
    await t.testTextInput.receiveAction(TextInputAction.done);
    setHeader(w, false);
    await w.settle();
    final source = w.saved.source! as SheetRef;
    expect((source.range, source.header), ((top: 0, left: 0, bottom: 2, right: 2), false));
    w.c.undo();
    await w.settle();
    expect((w.saved, w.c.canUndo), (before, false));

    // The other way round, with the page saved while the header is read.
    await w.type('range', 'A1:D3');
    setHeader(w, false);
    w.c.commitOpenEditors();
    expect((w.saved.source! as SheetRef).range, isNotNull);
    await w.settle();
    final both = w.saved.source! as SheetRef;
    expect((both.range, both.header), ((top: 0, left: 0, bottom: 2, right: 3), false));
    w.c.undo();
    await w.settle();
    final first = w.saved.source! as SheetRef;
    expect((first.range, first.header), (both.range, true));
    expect(find.byKey(visualStatusKey), findsOneWidget);
  });

  testWidgets('the separator and the header row of a file picked at once both hold', (t) async {
    final files = PageFiles()..picksText('a.csv', 'Region;Amount\nNorth;1\nSouth;2\n');
    final w = await open(t, files: files);
    await w.press(w.control('replace'));
    await w.press(find.byKey(chooseFileKey));
    final before = w.saved;
    t.widget<SetupMenu<String>>(w.control('separator')).onChosen(',');
    setHeader(w, false);
    await w.settle();
    expect((w.saved.file!.delimiter, w.saved.file!.header), (',', false));
    w.c.undo();
    await w.settle();
    expect(w.saved, before);
    // The same file, chosen again, is read as it was.
    setHeader(w, false);
    await w.settle();
    await w.choose('separator', 'Comma');
    final now = w.saved;
    await w.press(w.control('replace'));
    await w.press(find.byKey(chooseFileKey));
    expect(w.saved, now);
    // Another one is read anew.
    files.picksText('b.csv', 'Region;Amount\nEast;1\n');
    await w.press(w.control('replace'));
    await w.press(find.byKey(chooseFileKey));
    expect((w.saved.file!.delimiter, w.saved.file!.header), (';', true));
  });

  testWidgets('the sheet it is already, picked again, keeps its range, header row and chart', (t) async {
    final w = await open(
      t,
      data: {
        ..._json({'kind': 'pie'}),
        'source': {
          ...mainSheet,
          'range': {'top': 0, 'left': 0, 'bottom': 2, 'right': 3},
        },
      },
    );
    final before = w.saved;
    await w.press(w.control('replace'));
    await w.press(find.byKey(sheetOfferKey('s', 'id-Main')));
    expect((w.saved, w.c.canUndo), (before, false));
    expect(w.control('replace'), findsOneWidget);
    // The header row is taken as the user set it, not guessed again.
    setHeader(w, false);
    await w.settle();
    await w.press(w.control('replace'));
    await w.press(find.byKey(sheetOfferKey('s', 'id-Main')));
    expect((w.saved.source! as SheetRef).header, isFalse);
  });

  testWidgets('a file pick that is cancelled leaves the option that is being read', (t) async {
    final w = await open(t, files: PageFiles());
    final edits = t.widget<VisualSetupPanel>(find.byType(VisualSetupPanel)).edits;
    setHeader(w, false);
    final cancelled = edits.pickFile();
    await w.settle();
    expect(await cancelled, isFalse);
    expect((w.saved.source! as SheetRef).header, isFalse);
    expect(edits.asked?.json, w.saved.source!.json);
    expect(t.widget<SetupSwitch>(w.control('header')).value, isFalse);
  });

  testWidgets('an option that is being read is dropped when another device changes the source', (t) async {
    final w = await open(t);
    final theirs = boxOf('v', 'noted.visual', {
      ..._json(),
      'source': {
        ...mainSheet,
        'range': {'top': 0, 'left': 0, 'bottom': 2, 'right': 3},
      },
    }, rev: 'r2');
    setHeader(w, false);
    w.c.applyExternal(w.c.page.replaceNode(placed(theirs)), save: false);
    await t.pump();
    // The switch shows what the page has, and the next option starts from it.
    expect(t.widget<SetupSwitch>(w.control('header')).value, isTrue);
    await w.settle();
    final range = (top: 0, left: 0, bottom: 2, right: 3);
    var source = w.saved.source! as SheetRef;
    expect((source.range, source.header), (range, true));

    setHeader(w, false);
    await w.settle();
    source = w.saved.source! as SheetRef;
    expect((source.range, source.header), (range, false));
  });

  // What a newer version wrote ------------------------------------------------

  /// A chart of a file with keys that this version doesn't know.
  (PageFiles, Map<String, Object?>) newerFile(String text, {Map<String, Object?> options = const {}}) {
    final file = fileJson(text, name: 'a.csv');
    final files = PageFiles()..folder[file['file']! as String] = bytesOf(text);
    return (
      files,
      {
        ...sumJson(
          source: {
            'kind': 'file',
            'format': 'csv',
            'encoding': 'utf-16',
            ...options,
            'file': {
              ...file,
              'origin': {'url': 'x'},
            },
          },
        ),
      },
    );
  }

  void keepsFileKeys(VisualWorld w, String when) {
    final source = w.saved.source!.json;
    expect(source['encoding'], 'utf-16', reason: when);
    expect((source['file']! as Map)['origin'], {'url': 'x'}, reason: when);
  }

  testWidgets('a title typed in the setup keeps what this version doesn\'t know of a file', (t) async {
    final (files, data) = newerFile('Region;Amount\nNorth;1\nSouth;2\n', options: {'header': true});
    final w = await open(t, data: data, files: files);
    await w.type('title', 'Mine');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect((w.saved.title, w.saved.file!.delimiter), ('Mine', ';'));
    keepsFileKeys(w, 'title');
  });

  testWidgets('so do its separator, its header row and the same file chosen again, but not another file', (t) async {
    const text = 'Region;Amount\nNorth;1\nSouth;2\n';
    final (files, data) = newerFile(text, options: {'delimiter': ';', 'header': true});
    final w = await open(t, data: data, files: files);
    await w.choose('separator', 'Comma');
    expect(w.saved.file!.delimiter, ',');
    keepsFileKeys(w, 'separator');
    await w.press(w.control('header'));
    expect(w.saved.file!.header, isFalse);
    keepsFileKeys(w, 'header');

    files.picksText('renamed.csv', text);
    for (final storage in [AttachmentStorage.embedded, AttachmentStorage.folder]) {
      files.storage = storage;
      await w.press(w.control('replace'));
      await w.press(find.byKey(chooseFileKey));
      final file = w.saved.file!;
      expect((file.name, file.delimiter, file.header), ('renamed.csv', ',', false));
      final isEmbedded = storage == AttachmentStorage.embedded;
      expect((file.file.containsKey('data'), file.file.containsKey('file')), (isEmbedded, !isEmbedded));
      keepsFileKeys(w, 'the same file, $storage');
    }

    files.picksText('b.csv', 'Region;Amount\nEast;1\n');
    await w.press(w.control('replace'));
    await w.press(find.byKey(chooseFileKey));
    expect(w.saved.source!.json.keys, unorderedEquals(['kind', 'format', 'delimiter', 'header', 'file']));
    expect(w.saved.file!.file.keys, unorderedEquals(['name', 'size', 'hash', 'file']));
  });

  for (final storage in [AttachmentStorage.folder, AttachmentStorage.embedded]) {
    testWidgets('a file that is missing is kept with the page when it is chosen again, ${storage.name}', (t) async {
      const text = 'Region;Amount\nNorth;1\nSouth;2\n';
      final (files, data) = newerFile(text, options: {'delimiter': ';', 'header': true});
      files
        ..folder.clear()
        ..storage = storage
        ..picksText('a.csv', text);
      final w = await open(t, data: data, files: files);
      expect(find.byKey(visualStatusKey), findsNothing);
      await w.press(w.control('replace'));
      await w.press(find.byKey(chooseFileKey));
      final file = w.saved.file!.file;
      if (storage == AttachmentStorage.folder) {
        expect(files.folder.keys, [file['file']]);
      } else {
        expect(file, contains('data'));
        expect(w.snapshot, contains('South\t2'));
      }
      keepsFileKeys(w, 'chosen again');
      expect(t.widget<Text>(find.byKey(visualStatusKey)).data, 'a.csv');
    });
  }

  testWidgets('a range, a header row and the same sheet picked again keep what this version doesn\'t know', (t) async {
    final w = await open(
      t,
      data: {
        ..._json(),
        'source': {
          ...mainSheet,
          'hidden': 'skip',
          'range': {'top': 0, 'left': 0, 'bottom': 2, 'right': 3, 'grows': true},
        },
      },
    );
    void keeps(String when) {
      final source = w.saved.source!.json;
      expect(source['hidden'], 'skip', reason: when);
      expect((source['range']! as Map)['grows'], isTrue, reason: when);
    }

    setHeader(w, false);
    await w.settle();
    expect((w.saved.source! as SheetRef).header, isFalse);
    keeps('header');
    await w.type('range', 'A1:C3');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect((w.saved.source! as SheetRef).range!.right, 2);
    keeps('range');
    await w.type('range', 'A1:D2');
    w.c.commitOpenEditors();
    expect((w.saved.source! as SheetRef).range!.bottom, 1);
    keeps('range, unread');
    await w.settle();
    keeps('range, read');
    await w.press(w.control('replace'));
    await w.press(find.byKey(sheetOfferKey('s', 'id-Main')));
    keeps('the same sheet');
    await w.type('range', '');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect((w.saved.source!.json['hidden'], w.saved.source!.json.containsKey('range')), ('skip', false));
  });

  testWidgets('text that isn\'t taken isn\'t spoken of once its chart is gone', (t) async {
    final files = PageFiles();
    final w = await open(t, files: files);
    await w.type('range', 'here');
    w.c.delete('v');
    await w.settle();
    expect((w.record(), files.notices.length), (null, 0));
    w.c.undo();
    await w.settle();
    // Another device deletes it: the text is asked for just before.
    await w.enter();
    await w.type('range', 'here');
    w.c.applyExternal(w.c.page.removeNode('v'), save: false);
    await w.settle();
    expect((w.record(), files.notices.length), (null, 0));
    expect(t.takeException(), isNull);
  });

  // Typing -------------------------------------------------------------------

  for (final (name, text, sentence) in [
    ('range', 'here', '“Cells” of the chart wasn\'t changed. Type the first and the last cell, such as A1:D20.'),
    ('top', '0', '“Show top” of the chart wasn\'t changed. Type a whole number from 1, or nothing for all.'),
  ]) {
    for (final (how, leave) in <(String, Future<void> Function(VisualWorld w))>[
      ('the setup closes', (w) => w.press(w.control('close'))),
      ('the box is left', (w) async => w.c.leaveFocusView()),
      ('the page is saved and closed', (w) async {
        w.c.commitOpenEditors();
        await w.settle();
        await w.t.pumpWidget(const SizedBox());
      }),
    ]) {
      testWidgets('text in $name that isn\'t taken is said once when $how', (t) async {
        final files = PageFiles();
        final w = await open(t, files: files);
        final before = w.saved;
        await w.type(name, text);
        expect(files.notices, isEmpty);
        await leave(w);
        await w.settle();
        expect(files.notices, [sentence]);
        expect(w.saved, before);
        expect(t.takeException(), isNull);
      });
    }
  }

  for (final (how, leave) in <(String, Future<void> Function(WidgetTester t, VisualWorld w))>[
    ('on Enter', (t, w) => t.testTextInput.receiveAction(TextInputAction.done)),
    ('when the field is left', (t, w) => w.key(LogicalKeyboardKey.tab)),
    ('when the page is saved', (t, w) async => w.c.commitOpenEditors()),
    ('when Focus view is left', (t, w) async => w.c.leaveFocusView()),
    ('when the setup is closed', (t, w) => w.press(w.control('close'))),
  ]) {
    testWidgets('typing is one step, kept $how', (t) async {
      final w = await open(t);
      final before = w.saved;
      await w.press(w.control('title'));
      for (final text in ['S', 'Sa', 'Sales']) {
        t.testTextInput.enterText(text);
        await t.pump(const Duration(milliseconds: 100));
      }
      expect((w.saved, w.c.canUndo), (before, false));
      await leave(t, w);
      await w.settle();
      expect(w.saved.title, 'Sales');
      w.c.undo();
      await w.settle();
      expect((w.saved, w.c.canUndo), (before, false));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('a range typed as the page is saved is kept without waiting', (t) async {
    final w = await open(t);
    await w.type('range', 'A1:D2');
    w.c.commitOpenEditors();
    expect((w.saved.source! as SheetRef).range, isNotNull);
    await w.settle();
    expect(w.snapshot, isNot(contains('South')));
  });

  testWidgets('Escape drops what was typed, then leaves Focus view', (t) async {
    final w = await open(t);
    await w.type('title', 'No');
    await w.key(LogicalKeyboardKey.escape);
    expect(t.widget<TextField>(w.control('title')).controller!.text, isEmpty);
    expect((w.saved.title, w.c.focusViewId), ('', 'v'));
    await w.key(LogicalKeyboardKey.escape);
    expect((w.saved.title, w.c.focusViewId), ('', null));
  });

  testWidgets('undo and redo keys work in the setup', (t) async {
    final w = await open(t);
    await w.press(w.control('kind-bar'));
    await w.key(LogicalKeyboardKey.keyZ, isControl: true);
    expect(w.saved.chart.kind, ChartKind.column);
    await w.key(LogicalKeyboardKey.keyZ, isControl: true, isShift: true);
    expect(w.saved.chart.kind, ChartKind.bar);
    await w.key(LogicalKeyboardKey.keyZ, isControl: true);
    await w.key(LogicalKeyboardKey.keyY, isControl: true);
    expect(w.saved.chart.kind, ChartKind.bar);
  });

  // Changes from elsewhere ---------------------------------------------------

  testWidgets('sync leaves the open field alone, unless the same thing changed', (t) async {
    final w = await open(t);
    await w.type('title', 'Mine');
    await w.takeIn(placed(visual('v', _json({'kind': 'bar'}))));
    expect(t.widget<TextField>(w.control('title')).controller!.text, 'Mine');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect((w.saved.title, w.saved.chart.kind), ('Mine', ChartKind.bar));

    await w.type('title', 'Mine again');
    await w.takeIn(placed(visual('v', {..._json(), 'title': 'Theirs'})));
    expect(t.widget<TextField>(w.control('title')).controller!.text, 'Theirs');
    w.c.commitOpenEditors();
    expect(w.saved.title, 'Theirs');
  });

  testWidgets('the source deleted with the setup open', (t) async {
    final semantics = t.ensureSemantics();
    final w = await open(t);
    expect(w.words(), contains(contains('40')));
    w.c.applyExternal(w.c.page.removeNode('s'), save: false);
    await w.settle();
    expect(find.text('The Sheet isn\'t on this page any more.'), findsOneWidget);
    expect(w.setup, findsOneWidget);
    expect(w.words(), isNot(contains(contains('40'))));
    expect(w.snapshot, isNot(contains('40')));
    // The setup still works.
    await w.press(w.control('kind-bar'));
    expect(w.saved.chart.kind, ChartKind.bar);
    semantics.dispose();
  });

  testWidgets('a chart that another device deletes stays, with what is typed in it; otherwise it goes', (t) async {
    final w = await open(t);
    final without = w.c.page.removeNode('v');
    await w.type('title', 'Kept');
    w.c.applyExternal(without, save: false);
    await w.settle();
    expect(w.saved.title, 'Kept');
    w.c.applyExternal(without, save: false);
    await w.settle();
    expect(t.takeException(), isNull);
    expect(w.record(), isNull);
    expect(w.c.focusViewId, isNull);
  });

  testWidgets('the chart sealed with something typed', (t) async {
    final w = await open(t);
    await w.type('title', 'Lost');
    w.c.applyExternal(
      w.c.page.replaceNode(w.record()!.withSeal(BoxSeal(rev: 'r1', at: 5, by: 'steward'))),
      save: false,
    );
    await w.settle();
    expect(t.takeException(), isNull);
    expect(w.setup, findsNothing);
    expect(w.saved.title, '');
  });

  testWidgets('the title is apart from what belongs to one column', (t) async {
    final w = await open(t);
    // A kind of chart is called "Column" too.
    double top(String text) => t.getTopLeft(find.descendant(of: w.setup, matching: find.text(text)).last).dy;
    final order = ['Title', 'Chart title', 'Settings of a column', 'Column', 'Kind of data', 'Unit'];
    final tops = [for (final text in order) top(text)];
    expect(tops, [...tops]..sort());
  });

  // Reach --------------------------------------------------------------------

  testWidgets('Tab goes through every control, and Enter or Space works it', (t) async {
    final w = await open(t, window: const Size(1100, 700));
    final seen = <String>{};
    for (var i = 0; i < 60; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      final at = FocusManager.instance.primaryFocus?.context;
      at?.visitAncestorElements((element) {
        if (element.widget.key case final ValueKey<String> key when key.value.startsWith('visual-setup-')) {
          seen.add(key.value.substring('visual-setup-'.length));
          return false;
        }
        return true;
      });
    }
    expect(
      seen,
      containsAll([
        'close', 'replace', 'header', 'range', 'kind-bar', 'kind-table', 'dimension', 'series', //
        'value-m', 'summary-m', 'name-m', 'add-value', 'sort', 'direction', 'top', 'title', 'field', 'type', 'unit-a',
      ]),
    );
    // Work one of each sort.
    Future<void> goTo(String name) async {
      for (var i = 0; i < 60; i++) {
        final at = FocusManager.instance.primaryFocus?.context;
        var isThere = false;
        at?.visitAncestorElements((element) => !(isThere = element.widget.key == setupKey(name)));
        if (isThere) return;
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
      }
      fail('$name isn\'t reached');
    }

    await goTo('kind-bar');
    await w.key(LogicalKeyboardKey.space);
    expect(w.saved.chart.kind, ChartKind.bar);
    await goTo('add-value');
    await w.key(LogicalKeyboardKey.enter);
    expect(w.saved.chart.measures, hasLength(2));
    await goTo('header');
    await w.key(LogicalKeyboardKey.space);
    expect((w.saved.source! as SheetRef).header, isFalse);
  });

  testWidgets('every control has a name', (t) async {
    final semantics = t.ensureSemantics();
    final w = await open(t, window: const Size(1100, 1600));
    await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
    final said = w.words();
    for (final label in ['Chart setup', 'Close setup', 'Column', 'Group by', 'First row has the names', 'Title']) {
      expect(said, contains(contains(label)), reason: label);
    }
    semantics.dispose();
  });

  for (final textScale in [1.0, 2.0]) {
    testWidgets('a phone has chart and setup, with targets of 44 px, text at $textScale', (t) async {
      final semantics = t.ensureSemantics();
      final w = await open(t, window: const Size(390, 800), touch: true, textScale: textScale);
      expect(t.takeException(), isNull);
      final panel = t.getRect(w.setup), chart = t.getRect(find.byKey(visualStatusKey));
      expect(panel.top, greaterThanOrEqualTo(chart.bottom));
      expect((panel.width, panel.height > 250), (390, true));
      final targets = find.descendant(
        of: w.box,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is IconButton || widget is OutlinedButton || widget is PopupMenuButton || widget is TextField,
        ),
      );
      expect(targets.evaluate().length, greaterThan(8));
      for (final target in targets.evaluate()) {
        final size = target.size!;
        expect(size.shortestSide, greaterThanOrEqualTo(44), reason: '${target.widget}');
      }
      // The last control can be used, by touch.
      await w.press(w.control('kind-line'), kind: PointerDeviceKind.touch);
      expect(w.saved.chart.kind, ChartKind.line);
      await w.type('unit-a', 'kg');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle();
      expect(w.saved.field('a')!.unit, 'kg');
      expect(t.takeException(), isNull);
      semantics.dispose();
    });
  }
}
