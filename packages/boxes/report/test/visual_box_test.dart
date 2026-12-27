// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/noted_box_report.dart';
import 'package:noted_box_report/src/visual/box_place.dart';
import 'package:noted_box_report/src/visual/visual_box_view.dart' show VisualBoxView;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'visual_ui_support.dart';

const List<List<Object?>> _odd = [
  ['Region', 'Amount'],
  ['North', 4711],
  ['South', 815],
];

/// A host whose command was chosen from a menu that was opened at [point].
class _PointedAt implements CommandHost {
  _PointedAt(this.controller, this.point);

  @override
  final CanvasController controller;
  final Offset point;

  @override
  Offset? get viewCentre => const Offset(500, 300);

  @override
  CommandInvocation? get invocation => CommandInvocation(point, () => true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  /// Everywhere a value of the source could be left.
  void expectNowhere(VisualWorld w, List<String> values) {
    // The digits of an id can be those of a value.
    final saved = w.text.replaceAll(RegExp('"[0-9a-f]{16}"'), '""');
    final places = {'the screen': w.words().join('\n'), 'the saved page': saved};
    for (final MapEntry(key: place, value: text) in places.entries) {
      for (final value in values) {
        // Random ids have digits too.
        final alone = RegExp('(?<![0-9a-f])${RegExp.escape(value)}(?![0-9a-f])');
        expect(text, isNot(contains(alone)), reason: '$value on $place');
      }
    }
  }

  Finder buttons(VisualWorld w) => find.descendant(of: w.box, matching: find.byType(OutlinedButton));

  void expectSetup(VisualWorld w) {
    expect(w.c.focusViewId, 'v');
    expect(w.setup, findsOneWidget);
  }

  testWidgets('a person picks a Sheet, edits it, undoes, and deletes it', (t) async {
    final semantics = t.ensureSemantics();
    final w = VisualWorld(t, [sheetAt(_odd)]);
    await w.pump();
    w.canvas.currentState!.commands[VisualCommandIds.insert]!.run();
    await w.settle();
    final id = w.c.page.nodes.whereType<BoxRecord>().firstWhere((box) => box.typeId == VisualCodec.id).id;
    expect(find.text('Pick a Sheet to make a chart from.'), findsOneWidget);
    expect(w.c.canUndo, isTrue);

    // One click, and there is a chart.
    await w.press(find.byKey(sheetOfferKey('s', 'id-Main')));
    VisualData saved() => const VisualCodec().decode(w.record(id)!.data!.decode(), 1);
    expect(saved().chart.kind, ChartKind.column);
    expect(w.words(), contains(contains('4,711')));
    expect(w.snapshotOf(id), contains('North\t4,711'));

    await w.editSheet([
      ['Region', 'Amount'],
      ['North', 4711],
      ['South', 999],
    ]);
    expect(w.words(), contains(contains('999')));
    expect(w.words(), isNot(contains(contains('815'))));
    expect(w.snapshotOf(id), contains('South\t999'));

    w.c.undo();
    await w.settle();
    expect(w.words(), contains(contains('815')));
    expect(w.snapshotOf(id), contains('South\t815'));

    w.c.select('s');
    w.canvas.currentState!.commands[CanvasCommands.delete]!.run();
    await w.settle();
    expect(w.record('s'), isNull);
    expect(find.text('The Sheet isn\'t on this page any more.'), findsOneWidget);
    expectNowhere(w, ['4711', '4,711', '815', '999', 'North', 'South']);

    // The chart comes back with the Sheet; one more undo takes the pick back.
    w.c.undo();
    await w.settle();
    expect(w.words(), contains(contains('4,711')));
    w.c.undo();
    await w.settle();
    expect(saved(), VisualData.empty());
    expect(find.byKey(sheetOfferKey('s', 'id-Main')), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('every sheet of the page is offered, told apart', (t) async {
    final two = boxOf('two', 'noted.sheet', {
      'v': 1,
      'sheets': [
        {
          'id': 'a',
          'name': 'Income',
          'rows': [
            ['x', 1],
          ],
        },
        {'id': 'b', 'name': 'Costs', 'rows': []},
      ],
    }, text: 'x 1');
    final w = VisualWorld(t, [
      placed(visual('v', {'v': 1})),
      sheetAt(_odd),
      sheetAt(_odd, id: 't', y: 700),
      placed(two, const Bounds(600, 40, 300, 200)),
    ]);
    await w.pump();
    List<String> offer(String box, String sheet) => [
      for (final text in t.widgetList<Text>(
        find.descendant(of: find.byKey(sheetOfferKey(box, sheet)), matching: find.byType(Text)),
      ))
        text.data!,
    ];
    // Two that read the same are told apart, and only those.
    expect(offer('s', 'id-Main'), ['Main', '1st Sheet on the page · 3 rows · Region, Amount']);
    expect(offer('t', 'id-Main'), ['Main', '2nd Sheet on the page · 3 rows · Region, Amount']);
    expect(offer('two', 'a'), ['Income', '1 row, 2 columns']);
    expect(offer('two', 'b'), ['Costs', 'Empty']);
    await w.press(find.byKey(sheetOfferKey('two', 'b')));
    expect(find.text('There is nothing in it yet.'), findsOneWidget);
    expect(w.saved, VisualData.empty());
    await w.press(find.byKey(sheetOfferKey('two', 'a')));
    expect((w.saved.source! as SheetRef).sheet, 'a');
  });

  testWidgets('a long line of an offer stays one line', (t) async {
    final w = VisualWorld(t, [
      placed(visual('v', {'v': 1})),
      sheetAt([
        [for (var i = 1; i < 13; i++) 'A long column name $i'],
        [for (var i = 1; i < 13; i++) i],
      ]),
    ]);
    await w.pump();
    final details = find.textContaining('2 rows · A long column name 1, A long column name 2');
    expect(t.widget<Text>(details).data, endsWith('A long column name 8, …'));
    expect(t.getSize(details).height, lessThan(24));
  });

  /// Puts a box in with [command], and gives its id.
  Future<String> insert(VisualWorld w, String command) async {
    final before = {for (final node in w.c.page.nodes) node.id};
    w.canvas.currentState!.commands[command]!.run();
    await w.settle();
    return w.c.page.nodes.map((node) => node.id).singleWhere((id) => !before.contains(id));
  }

  Rect rectOf(VisualWorld w, String id) => w.c.page.node(id)!.bounds!.rect;

  testWidgets('a new one takes the keyboard on its first offer; Tab goes through them, Enter picks', (t) async {
    final w = VisualWorld(t, [sheetAt(_odd, y: 40), sheetAt(_odd, id: 't', y: 280)], files: PageFiles());
    await w.pump();
    final id = await insert(w, VisualCommandIds.insert);
    bool isOn(Key key) {
      final at = FocusManager.instance.primaryFocus!.context!;
      return find.descendant(of: find.byKey(key), matching: find.byElementPredicate((e) => e == at)).evaluate().isNotEmpty;
    }

    final keys = [sheetOfferKey('s', 'id-Main'), sheetOfferKey('t', 'id-Main'), chooseFileKey];
    expect(isOn(keys[0]), isTrue);
    await w.key(LogicalKeyboardKey.tab);
    expect(isOn(keys[1]), isTrue);
    await w.key(LogicalKeyboardKey.tab);
    expect(isOn(keys[2]), isTrue);
    await w.key(LogicalKeyboardKey.tab, isShift: true);
    expect(isOn(keys[1]), isTrue);
    // Out of the box and in again.
    await w.key(LogicalKeyboardKey.tab, isShift: true);
    await w.key(LogicalKeyboardKey.tab, isShift: true);
    expect(keys.where(isOn), isEmpty);
    await w.key(LogicalKeyboardKey.tab);
    await w.key(LogicalKeyboardKey.tab);
    expect(isOn(keys[1]), isTrue);
    await w.key(LogicalKeyboardKey.enter);
    final data = const VisualCodec().decode(w.record(id)!.data!.decode(), 1);
    expect((data.source! as SheetRef).box, 't');
    // The canvas has the keyboard again.
    expect(w.c.selectedId, id);
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'PageCanvas');
  });

  testWidgets('a new one goes beside what it would cover, in view: right, then below, then further right', (t) async {
    final w = VisualWorld(t, [placed(sheet(_odd), const Bounds(200, 150, 600, 300))]);
    await w.pump();
    final view = t.getRect(find.byType(PageCanvas));
    final placedAt = <Rect>[const Rect.fromLTWH(200, 150, 600, 300)];
    for (final expected in const [Offset(824, 150), null, null]) {
      final id = await insert(w, VisualCommandIds.insert), at = rectOf(w, id);
      if (expected != null) expect(at.topLeft, expected);
      expect(placedAt.where((other) => other.overlaps(at)), isEmpty);
      placedAt.add(at);
      final shown = t.getRect(find.byWidgetPredicate((widget) => widget is VisualBoxView && widget.box.boxId == id));
      expect(view.expandToInclude(shown), view, reason: 'in view');
    }
    expect(w.c.selectedId, isNot('s'));
  });

  testWidgets('a new one goes where the user points, over what is there too', (t) async {
    final w = VisualWorld(t, [placed(sheet(_odd), const Bounds(200, 150, 600, 300))]);
    await w.pump();
    insertInFreePlace(_PointedAt(w.c, const Offset(700, 400)), const VisualCodec(), const Size(100, 80));
    expect(rectOf(w, w.c.selectedId!), const Rect.fromLTWH(650, 360, 100, 80));
    await w.settle();
  });

  test('a free place is right of all that is covered, else below, else further right', () {
    const wanted = Rect.fromLTWH(50, 50, 100, 100);
    expect(freePlace(wanted, const [Rect.fromLTWH(200, 0, 50, 50)]), wanted);
    const covered = [Rect.fromLTWH(0, 0, 100, 100), Rect.fromLTWH(120, 20, 100, 60)];
    expect(freePlace(wanted, covered).topLeft, const Offset(244, 0));
    const atRight = Rect.fromLTWH(300, 50, 50, 50), below = Rect.fromLTWH(20, 180, 10, 10);
    expect(freePlace(wanted, [...covered, atRight]).topLeft, const Offset(0, 124));
    expect(freePlace(wanted, [...covered, atRight, below]).topLeft, const Offset(374, 0));
  });

  testWidgets('a new one on a phone is as wide as the view, with its button for the setup in it', (t) async {
    final w = VisualWorld(t, [placed(sheet(_odd), const Bounds(20, 40, 300, 200))]);
    await w.pump(window: const Size(390, 800), touch: true);
    final id = await insert(w, VisualCommandIds.insert);
    expect(rectOf(w, id).width, 390 - 48);
    await w.press(find.byKey(sheetOfferKey('s', 'id-Main')), kind: PointerDeviceKind.touch);
    final button = t.getRect(find.byKey(visualSetupButtonKey));
    expect(const Rect.fromLTWH(0, 0, 390, 800).expandToInclude(button), const Rect.fromLTWH(0, 0, 390, 800));
    expect(w.canvas.currentState!.scale, 1);
  });

  testWidgets('a scatter chart of one number says that it needs a second one', (t) async {
    final w = VisualWorld(t, [
      placed(visual('v', sumJson(chart: {'kind': 'scatter', 'x': 'a'}))),
      sheetAt(regions),
    ]);
    await w.pump();
    expect(find.text('Pick a second number field, for “Up”.'), findsOneWidget);
  });

  testWidgets('a header is found where the Sheet doesn\'t mark one', (t) async {
    Object? plain(List<List<Object?>> rows) => {
      'v': 1,
      'sheets': [
        {'id': 'id-Main', 'name': 'Main', 'rows': rows},
      ],
    };
    final w = VisualWorld(t, [
      placed(visual('v', {'v': 1})),
      placed(boxOf('s', 'noted.sheet', plain(_odd)), const Bounds(40, 440, 480, 200)),
      placed(
        boxOf(
          'words',
          'noted.sheet',
          plain([
            ['a', 'b'],
            ['c', 'd'],
          ]),
        ),
        const Bounds(560, 40, 300, 200),
      ),
    ]);
    await w.pump();
    await w.press(find.byKey(sheetOfferKey('s', 'id-Main')));
    expect(w.saved.fields.map((field) => field.name), ['Region', 'Amount']);
    w.c.undo();
    await w.settle();
    await w.press(find.byKey(sheetOfferKey('words', 'id-Main')));
    expect(w.saved.fields.map((field) => field.name), ['A', 'B']);
  });

  testWidgets('without a Sheet the page says so, and offers the file', (t) async {
    final files = PageFiles()..picksText('Sales 2026.csv', 'Region;Amount\nNorth;10\nSouth;20\n');
    final w = VisualWorld(t, [
      placed(visual('v', {'v': 1})),
    ], files: files);
    await w.pump();
    expect(find.text('There is no Sheet on this page. Choose a CSV or JSON file.'), findsOneWidget);
    await w.press(find.byKey(chooseFileKey));
    final source = w.saved.source! as FileRef;
    expect((source.name, source.isCsv, source.delimiter, source.header), ('Sales 2026.csv', true, ';', true));
    expect(files.folder.keys, [source.file['file']]);
    expect(source.file.containsKey('data'), isFalse);
    expect(w.saved.chart.kind, ChartKind.column);
    expect(t.widget<Text>(find.byKey(visualStatusKey)).data, 'Sales 2026.csv');
    expect(w.snapshot, contains('South\t20'));
    w.c.undo();
    await w.settle();
    expect((w.saved, w.c.canUndo), (VisualData.empty(), false));
  });

  testWidgets('a JSON file, embedded where the page keeps its files so', (t) async {
    final files = PageFiles()
      ..storage = AttachmentStorage.embedded
      ..picksText('a.json', '[{"day":"2026-01-01","n":1},{"day":"2026-01-02","n":2}]');
    final w = VisualWorld(t, [
      placed(visual('v', {'v': 1})),
    ], files: files);
    await w.pump();
    await w.press(find.byKey(chooseFileKey));
    expect(w.saved.file!.file['data'], isNotNull);
    expect((w.saved.file!.isCsv, files.folder.length), (false, 0));
    expect(w.saved.chart.kind, ChartKind.line);
  });

  for (final (what, name, text, sentence) in [
    ('another type', 'a.png', 'x', 'Pick a CSV or JSON file.'),
    ('a file that isn\'t a table', 'a.json', '{"a":', null),
    ('a file with nothing in it', 'a.csv', '', null),
  ]) {
    testWidgets('$what is refused with a reason, and isn\'t kept', (t) async {
      final files = PageFiles()..picksText(name, text);
      final w = VisualWorld(t, [
        placed(visual('v', {'v': 1})),
      ], files: files);
      await w.pump();
      await w.press(find.byKey(chooseFileKey));
      expect(find.byIcon(Icons.warning_rounded), findsOneWidget);
      if (sentence != null) expect(find.text(sentence), findsOneWidget);
      expect((w.saved, files.folder.length, w.c.canUndo), (VisualData.empty(), 0, false));
      expect(find.text('Choose a file'), findsOneWidget);
    });
  }

  testWidgets('a file that can\'t be kept is said, and changes nothing', (t) async {
    final files = PageFiles()
      ..picksText('a.csv', 'a,b\nx,1\n')
      ..trouble = const FileSystemException('full');
    final w = VisualWorld(t, [
      placed(visual('v', {'v': 1})),
    ], files: files);
    await w.pump();
    await w.press(find.byKey(chooseFileKey));
    expect(find.text('The file couldn\'t be kept with the page.'), findsOneWidget);
    expect(w.saved, VisualData.empty());
  });

  testWidgets('an empty one stays when the focus leaves it', (t) async {
    final w = VisualWorld(t, [
      placed(visual('v', {'v': 1})),
      sheetAt(_odd),
    ], files: PageFiles());
    await w.pump();
    await w.enter();
    await w.key(LogicalKeyboardKey.tab);
    expect(w.c.editingId, 'v');
    // As the window that picks a file does.
    unawaited(
      showDialog<void>(
        context: w.canvas.currentContext!,
        builder: (_) => const Dialog(child: TextField(autofocus: true)),
      ),
    );
    await t.pumpAndSettle();
    expect(w.c.editingId, isNull);
    expect(w.record(), isNotNull);
  });

  testWidgets('the keyboard picks a source in Focus view, and gets to the setup', (t) async {
    final w = VisualWorld(t, [
      placed(visual('v', {'v': 1})),
      sheetAt(_odd),
    ]);
    await w.pump();
    await w.enter();
    await w.key(LogicalKeyboardKey.tab);
    await w.key(LogicalKeyboardKey.enter);
    expect(w.saved.source, isA<SheetRef>());
    expect(w.setup, findsOneWidget);
    await w.key(LogicalKeyboardKey.escape);
    expect(w.c.focusViewId, isNull);
  });

  // States -------------------------------------------------------------------

  final encrypted = boxOf('s', 'noted.sheet', {'v': 1}, isEncrypted: true);
  for (final (what, others, sentence, button) in <(String, List<BoxRecord>, String, String?)>[
    ('gone', [], 'The Sheet isn\'t on this page any more.', 'Pick another source'),
    ('encrypted', [encrypted], 'The source is encrypted.', 'Pick another source'),
    (
      'without the column',
      [
        sheetAt([
          ['Region', 'Weight'],
          ['North', 4711],
        ]),
      ],
      'The source has no column “Amount” any more.',
      'Set up chart',
    ),
    (
      'filtered to nothing',
      [
        sheetAt(_odd),
        slicer('f', regionSlicer(values(['West']))),
      ],
      'No rows match. Pick something else in a chart filter.',
      null,
    ),
    (
      'without rows',
      [
        sheetAt([
          ['Region', 'Amount'],
        ]),
      ],
      'No rows match. The source has no rows.',
      'Pick another source',
    ),
  ]) {
    testWidgets('a source $what is one sentence, with what to do', (t) async {
      final w = VisualWorld(t, [placed(visual('v', sumJson(), text: shownRows)), ...others]);
      await w.pump();
      expect(find.text(sentence), findsOneWidget);
      expect(buttons(w), button == null ? findsNothing : findsOneWidget);
      if (button != null) await w.press(find.widgetWithText(OutlinedButton, button));
      if (button == 'Pick another source') {
        expect(find.text('Cancel'), findsOneWidget);
        await w.press(find.text('Cancel'));
        expect(find.text(sentence), findsOneWidget);
      }
      if (button == 'Set up chart') expectSetup(w);
      expect(w.snapshot, isNot(contains('99')));
    });
  }

  testWidgets('a chart of a newer version is left alone', (t) async {
    final data = sumJson(chart: {'kind': 'hologram'});
    final w = VisualWorld(t, [placed(visual('v', data)), sheetAt(_odd)]);
    await w.pump();
    final before = w.text;
    expect(find.text('A newer version of Noted made this chart. Update Noted to see it.'), findsOneWidget);
    expect(buttons(w), findsNothing);
    expect(find.byKey(visualSetupButtonKey), findsNothing);
    await w.enter();
    expect(w.setup, findsNothing);
    expect(w.text, before);
  });

  testWidgets('a source that is gone is replaced on the page, and the chart stays', (t) async {
    final w = VisualWorld(t, [
      placed(visual('v', sumJson(chart: {'kind': 'pie'}))),
      sheetAt(_odd, id: 'other'),
    ]);
    await w.pump();
    await w.press(find.text('Pick another source'));
    await w.press(find.byKey(sheetOfferKey('other', 'id-Main')));
    expect(((w.saved.source! as SheetRef).box, w.saved.chart.kind), ('other', ChartKind.pie));
    expect(find.text('Cancel'), findsNothing);
    w.c.undo();
    await w.settle();
    expect(w.saved, const VisualCodec().decode(sumJson(chart: {'kind': 'pie'}), 1));
  });

  testWidgets('the line under the chart names source and slicers, all of it in its tooltip', (t) async {
    final w = VisualWorld(t, [
      placed(
        visual(
          'v',
          sumJson(
            title: 'A title that goes on and on ' * 8,
            chart: {
              'top': {'n': 1, 'measure': 'm'},
            },
          ),
        ),
      ),
      sheetAt([
        ..._odd,
        ['East', 'many'],
      ]),
      slicer('f', regionSlicer(values(['North', 'South']), title: 'Region')),
      slicer('g', regionSlicer(values(['x']), field: 'Gone', title: 'Other')),
      slicer('h', regionSlicer(values(['North', 'South', 'East']), title: 'More')),
    ]);
    await w.pump();
    final line = t.widget<Text>(find.byKey(visualStatusKey));
    const full = 'Main · Filtered by “Region”, “More” · Not filtered by “Other”: no such column · Top 1 of 2';
    expect(line.data, 'Main · Filtered by 2 chart filters · Not filtered by “Other”: no such column · Top 1 of 2');
    expect(line.semanticsLabel, full);
    expect(find.byTooltip(full), findsOneWidget);
    expect(find.byTooltip(('A title that goes on and on ' * 8).trim()), findsOneWidget);
    expect(find.descendant(of: w.box, matching: find.byIcon(Icons.warning_rounded)), findsOneWidget);
  });

  testWidgets('values that don\'t fit are counted under the chart', (t) async {
    final w = VisualWorld(t, [
      placed(visual('v', sumJson())),
      sheetAt([
        ..._odd,
        ['East', 'many'],
      ]),
    ]);
    await w.pump();
    expect(t.widget<Text>(find.byKey(visualStatusKey)).data, 'Main · 1 value in “Amount” can\'t be used');
    expect(w.snapshot, isEmpty, reason: 'nothing was edited');
    await w.editSheet([
      ..._odd,
      ['East', 'none'],
      ['East', 'many'],
    ]);
    expect(w.snapshot, endsWith('\nSouth\t815\n2 values in “Amount” can\'t be used'));
  });

  testWidgets('a date with a time, or a text among yes and no, is never left out without a word', (t) async {
    for (final (type, first, next) in [('date', '2024-02-29', '2024-02-29T10:30:00Z'), ('boolean', true, 'maybe')]) {
      final w = VisualWorld(t, [
        placed(
          visual('v', {
            ...sumJson(),
            'fields': [
              {'id': 'r', 'name': 'Region', 'type': type},
              {'id': 'a', 'name': 'Amount', 'type': 'number'},
            ],
          }),
          // Too small for the line when all is well.
          const Bounds(40, 40, 480, 90),
        ),
        sheetAt([
          ['Region', 'Amount'],
          [first, 1],
        ]),
      ]);
      await w.pump();
      expect(find.byKey(visualStatusKey), findsNothing);
      await w.editSheet([
        ['Region', 'Amount'],
        [first, 1],
        [next, 2],
      ]);
      expect(t.widget<Text>(find.byKey(visualStatusKey)).data, 'Main · 1 value in “Region” can\'t be used');
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('no row that matches names the values that don\'t fit', (t) async {
    final w = VisualWorld(t, [
      placed(visual('v', sumJson())),
      sheetAt([
        ['Region', 'Amount'],
        ['North', 'many'],
      ]),
      slicer('f', regionSlicer({'mode': 'range', 'min': 1}, field: 'Amount', type: 'number')),
    ]);
    await w.pump();
    expect(
      t.widget<Text>(find.byKey(visualStatusKey)).data,
      'Filtered by “Amount” · 1 value in “Amount” can\'t be used',
    );
  });

  // Setup opens --------------------------------------------------------------

  testWidgets('the button, a double click and the command open the setup', (t) async {
    final w = VisualWorld(t, [placed(visual('v', sumJson())), sheetAt(_odd)]);
    await w.pump();
    final commands = w.canvas.currentState!.commands;
    expect(commands[VisualCommandIds.setup]!.enabled, isFalse);
    await w.press(find.byKey(visualSetupButtonKey));
    expectSetup(w);
    expect(commands[VisualCommandIds.setup]!.checked, isTrue);
    // There it closes and opens the panel.
    commands[VisualCommandIds.setup]!.run();
    await w.settle();
    expect(w.c.focusViewId, 'v');
    expect(w.setup, findsNothing);
    w.c.leaveFocusView();
    await w.settle();

    final chart = t.getCenter(w.box);
    await t.tapAt(chart, kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 60));
    await t.tapAt(chart, kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 350));
    await w.settle();
    expectSetup(w);
    w.c.leaveFocusView();
    await w.settle();

    w.c.select('v');
    await w.settle();
    expect(commands[VisualCommandIds.setup]!.enabled, isTrue);
    commands[VisualCommandIds.setup]!.run();
    await w.settle();
    expect(w.setup, findsOneWidget);
    w.c.leaveFocusView();
    w.c.select('s');
    await w.settle();
    expect(commands[VisualCommandIds.setup]!.enabled, isFalse);
  });

  testWidgets('a read-only page and a sealed box show the chart, without a setup, and write nothing', (t) async {
    final sealed = placed(visual('v', sumJson(), text: 'old')).withSeal(BoxSeal(rev: 'r1', at: 5, by: 'steward'));
    for (final isReadOnly in [true, false]) {
      final w = VisualWorld(t, [
        isReadOnly ? placed(visual('v', sumJson(), text: 'old')) : sealed,
        sheetAt(_odd),
      ], isReadOnly: isReadOnly);
      await w.pump();
      final before = w.text;
      expect(find.byKey(visualStatusKey), findsOneWidget);
      expect(find.byKey(visualSetupButtonKey), findsNothing);
      expect(w.c.enterFocusView('v'), isTrue);
      await w.settle();
      expect(w.setup, findsNothing);
      if (!isReadOnly) await w.editSheet(regions);
      expect(w.record()!.snapshotText, 'old');
      if (isReadOnly) expect(w.text, before);
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('opening a page writes nothing', (t) async {
    final w = VisualWorld(t, [placed(visual('v', sumJson(), text: shownRows)), sheetAt(_odd)]);
    final before = w.text;
    await w.pump();
    await w.enter();
    w.c.leaveFocusView();
    await w.settle();
    expect(find.byKey(visualStatusKey), findsOneWidget);
    expect(w.text, before);
    expect(w.c.canUndo, isFalse);
  });

  testWidgets('a type that is switched off shows the snapshot, also from Focus view', (t) async {
    final w = VisualWorld(t, [placed(visual('v', sumJson(), text: shownRows)), sheetAt(_odd)]);
    await w.pump();
    await w.enter();
    final data = w.record()!.data!.text;
    w.c.disallowedTypes = {VisualCodec.id};
    await w.settle();
    expect(w.c.focusViewId, isNull);
    expect(w.box, findsNothing);
    expect(find.textContaining('North'), findsWidgets);
    expect(w.record()!.data!.text, data);
    expect(t.takeException(), isNull);
  });

  testWidgets('away from its page a chart of a Sheet says where it shows, one of a file is drawn', (t) async {
    final module = VisualModule();
    Future<void> pump(Object? data) => t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(Brightness.light),
        home: Material(
          child: Builder(
            builder: (context) => module.hostBuild(
              context,
              BoxBinding(
                boxId: 'v',
                data: const VisualCodec().decode(jsonDecode(jsonEncode(data)), 1),
                bounds: const Rect.fromLTWH(0, 0, 480, 360),
                readOnly: true,
                autoHeight: false,
                autofocus: false,
                commit: (_) => fail('a preview writes nothing'),
                requestBounds: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await pump(sumJson());
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text('The chart shows on its page.'), findsOneWidget);
    await pump(
      sumJson(
        source: {
          'kind': 'file',
          'format': 'csv',
          'header': true,
          'file': fileJson('Region,Amount\nNorth,5\n', isEmbedded: true),
        },
      ),
    );
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(find.text('data.csv'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
