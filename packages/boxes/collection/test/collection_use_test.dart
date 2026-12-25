// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// How much work the box does, counted at its largest size, and how it is used
// by touch, at 200 % text, on a phone's width and by a screen reader.

import 'dart:ui' show Tristate;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_box_collection/src/model/collection_cell.dart' show cellReads;
import 'package:noted_canvas/noted_canvas.dart';

import 'collection_ui_support.dart';
import 'model_test_support.dart';

/// 10,000 records with 60 number fields, one of them filled per record.
CollectionData large() => box(
  {
    for (var i = 0; i < 10000; i++) 'r$i': {'f0': i, 'f${i % 60}': i},
  },
  fields: [
    for (var i = 0; i < 60; i++) {'id': 'f$i', 'name': 'Field $i', 'type': 'number'},
  ],
);

void main() {
  group('with 10,000 records of 60 fields', () {
    late CollectionWorld w;

    Future<void> open(WidgetTester t) async {
      w = CollectionWorld(t, large());
      RecordTableState.rowsBuilt = CollectionCellView.built = 0;
      cellReads = 0;
      await w.pump();
    }

    testWidgets('only the rows and columns that show are built and read', (t) async {
      await open(t);
      final window = w.table.window;
      final rows = window.lastRow - window.firstRow + 1, columns = window.lastColumn - window.firstColumn + 1;
      expect(rows, lessThan(20));
      expect(columns, lessThan(10));
      expect(CollectionCellView.built, rows * columns);
      expect(find.byType(CollectionCellView), findsNWidgets(rows * columns));
      expect(cellReads, lessThanOrEqualTo(2 * rows * columns));
    });

    testWidgets('one more row scrolled in builds one more row of cells', (t) async {
      await open(t);
      final columns = w.table.window.lastColumn + 1;
      CollectionCellView.built = 0;
      final queries = CollectionEditor.queries;
      await w.wheel(w.place('r2', 'f1'), Offset(0, w.table.window.sizes.row));
      expect(w.table.window.scroll.dy, w.table.window.sizes.row);
      expect(CollectionCellView.built, columns);
      expect(CollectionEditor.queries, queries);
    });

    testWidgets('typing encodes, decodes, filters and rebuilds nothing; its write encodes once', (t) async {
      await open(t);
      await w.click('r2', 'f1');
      await w.type('1');
      final (encodes, decodes, queries) = (w.codec.encodes, w.codec.decodes, CollectionEditor.queries);
      CollectionCellView.built = 0;
      CollectionRecord.measured = 0;
      cellReads = 0;
      for (final text in ['12', '123', '1234', '12345']) {
        await w.retype(text);
      }
      expect((w.codec.encodes, w.codec.decodes, CollectionEditor.queries), (encodes, decodes, queries));
      expect((CollectionCellView.built, CollectionRecord.measured, cellReads), (0, 0, 0));
      await w.enter();
      expect(w.codec.encodes - encodes, 1);
      expect(w.codec.decodes - decodes, 1, reason: 'the box host reads the box again after a write');
      expect(w.cell('r2', 'f1'), '12345');
      // The first write measures the box; the next ones only what is new.
      await w.type('7');
      CollectionRecord.measured = 0;
      await w.enter();
      expect(CollectionRecord.measured, 1);
      expect(w.cell('r3', 'f1'), '7');
    });

    testWidgets('moving the selection builds the two cells it touches', (t) async {
      await open(t);
      await w.click('r2', 'f1');
      final queries = CollectionEditor.queries;
      CollectionCellView.built = 0;
      await w.key(LogicalKeyboardKey.arrowDown);
      expect((CollectionCellView.built, CollectionEditor.queries), (2, queries));
    });
  });

  group('touch', () {
    Future<CollectionWorld> open(WidgetTester t, CollectionData data) async {
      final w = CollectionWorld(t, data);
      await w.pump(touch: true);
      return w;
    }

    Future<void> tap(CollectionWorld w, Offset at) async {
      await w.t.tapAt(at);
      await w.t.pump(const Duration(milliseconds: 400));
      await w.t.pump();
    }

    testWidgets('a tap selects, a second one opens the editor; rows and buttons are whole targets', (t) async {
      final w = await open(t, small);
      expect(w.table.window.sizes.row, greaterThanOrEqualTo(44));
      expect(w.table.window.sizes.button, greaterThanOrEqualTo(44));
      expect(w.table.window.sizes.heading, greaterThanOrEqualTo(44));
      await tap(w, w.place('r2', 'text'));
      expect((w.active, w.draft), ('r2.text', null));
      await tap(w, w.place('r2', 'text'));
      expect(w.draftText, 'Drill');
      await w.retype('typed');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      expect((w.cell('r2', 'text'), w.active), ('typed', 'r3.text'));
    });

    testWidgets('a tap on a checkbox turns it', (t) async {
      final w = await open(t, small);
      await tap(w, w.check('r2', 'checkbox'));
      expect(w.cell('r2', 'checkbox'), 'Yes');
      await tap(w, w.check('r2', 'checkbox'));
      expect(w.cell('r2', 'checkbox'), 'No');
    });

    testWidgets('a drag scrolls, the handle extends the selection, and another sets a width', (t) async {
      final w = await open(
        t,
        box({
          for (var i = 0; i < 60; i++) 'r$i': {'text': 'Item $i'},
        }),
      );
      await t.timedDragFrom(w.place('r5', 'text'), const Offset(0, -200), const Duration(milliseconds: 200));
      await t.pumpAndSettle();
      expect(w.table.window.scroll.dy, greaterThan(100));
      final first = w.editor.records[w.table.window.firstRow + 1];
      await tap(w, w.place(first, 'text'));
      await t.drag(find.byKey(const ValueKey('collection-handle-end')), const Offset(0, 90));
      await t.pump();
      expect(w.editor.selectedRecords, hasLength(3));
      await tap(w, w.heading('text'));
      await t.drag(find.byKey(const ValueKey('collection-width-handle')), const Offset(50, 0));
      await t.pump();
      expect(w.saved.views.single.fieldOf('text')!.width, 200);
    });

    testWidgets('the last row adds a record', (t) async {
      final w = await open(t, small);
      await tap(w, t.getCenter(find.byKey(const ValueKey('collection-add-record'))));
      expect(w.saved.records, hasLength(4));
    });
  });

  testWidgets('rows grow with the text, and nothing overflows at 200 %', (t) async {
    final w = CollectionWorld(t, small);
    await w.pump();
    final row = w.table.window.sizes.row;
    await t.pumpWidget(const SizedBox());
    await w.pump(text: 2);
    expect(w.table.window.sizes.row, greaterThan(row * 1.5));
    expect(t.getSize(find.text('Jigsaw')).height, lessThanOrEqualTo(w.table.window.sizes.row));
    await w.click('r1', 'choice');
    await w.key(LogicalKeyboardKey.f2);
    expect(t.takeException(), isNull);
    await w.key(LogicalKeyboardKey.escape);
    await t.pumpWidget(const SizedBox());
    final empty = CollectionWorld(t, codec.create(), size: const Size(320, 300));
    await empty.pump(text: 2);
    expect(t.takeException(), isNull);
  });

  testWidgets('at a phone\'s width the search takes the line of the views, and gives it back', (t) async {
    final w = CollectionWorld(t, small, size: const Size(330, 400));
    await w.pump(window: const Size(360, 720), touch: true);
    expect(t.takeException(), isNull);
    expect(find.byKey(collectionSearchKey), findsNothing);
    final tab = find.byKey(const ValueKey('collection-view-v'));
    expect(tab, findsOneWidget);
    await t.tap(find.byKey(const ValueKey('collection-more')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-collection-search')));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(find.byKey(collectionSearchKey)).focusNode!.hasFocus, isTrue);
    expect(tab, findsNothing);
    await t.enterText(find.byKey(collectionSearchKey), 'lamp');
    await t.pump(const Duration(milliseconds: 200));
    expect(w.editor.records, ['r3']);
    await t.tap(find.byKey(const ValueKey('collection-clear-search')));
    await w.settle();
    expect(tab, findsOneWidget);
    expect(w.editor.records, hasLength(3));
    // The list of choices stays in the box.
    await t.tapAt(w.heading('text'));
    await t.pump();
    w.editor.select(w.selection);
    for (var i = 0; i < 3; i++) {
      await w.key(LogicalKeyboardKey.arrowRight);
    }
    await w.key(LogicalKeyboardKey.f2);
    final area = t.getRect(find.byType(CollectionBoxView)), list = t.getRect(find.byKey(collectionChoicesKey));
    expect(area.contains(list.topLeft) && area.contains(list.bottomRight - const Offset(1, 1)), isTrue);
    expect(t.takeException(), isNull);
  });

  testWidgets('a screen reader hears cells, headings, records and buttons, and can select', (t) async {
    final handle = t.ensureSemantics();
    final w = CollectionWorld(t, changed(on(small).setCell('r3', 'checkbox', const CheckboxCell(true))).data);
    await w.pump();
    await w.click('r1', 'text');
    SemanticsNode node(String label) => t.getSemantics(find.bySemanticsLabel(label));
    expect(node('The text, record 1, Jigsaw').flagsCollection.isSelected, Tristate.isTrue);
    expect(find.bySemanticsLabel('The number (W), record 2, 800'), findsOneWidget);
    expect(find.bySemanticsLabel('The number (W), Number'), findsOneWidget);
    expect(find.bySemanticsLabel('Record 3'), findsOneWidget);
    expect(find.bySemanticsLabel('Add field'), findsWidgets);
    t.semantics.performAction(find.semantics.byLabel('The choice, record 3, Lamp'), SemanticsAction.tap);
    await t.pump();
    expect(w.active, 'r3.choice');
    // A text that doesn't fit is told by words and a sign, not by its colour.
    w.outsideEdit((c) => c.commitText('r3', 'number', 'heavy', forced: true));
    await t.pump();
    expect(find.bySemanticsLabel("The number (W), record 3, heavy, doesn't fit the field"), findsOneWidget);
    expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
    handle.dispose();
  });

  testWidgets('a screen reader\'s tap on the active cell edits it, and turns a checkbox', (t) async {
    final handle = t.ensureSemantics();
    final w = CollectionWorld(t, small);
    await w.pump(touch: true);
    Future<void> tap(String label) async {
      t.semantics.performAction(find.semantics.byLabel(label), SemanticsAction.tap);
      await w.settle();
    }

    await tap('The text, record 2, Drill');
    expect((w.active, w.draft), ('r2.text', null));
    await tap('The text, record 2, Drill');
    expect(w.draftText, 'Drill');
    await w.retype('typed');
    await tap('The checkbox, record 2, No');
    expect((w.active, w.cell('r2', 'text'), w.cell('r2', 'checkbox')), ('r2.checkbox', 'typed', 'No'));
    await tap('The checkbox, record 2, No');
    expect(w.cell('r2', 'checkbox'), 'Yes');
    handle.dispose();
  });

  group('the page', () {
    testWidgets('in Focus view the same editor fills it, and the tools stay on', (t) async {
      final w = CollectionWorld(t, small);
      await w.pump();
      w.c.select(w.id);
      w.c.enterFocusView(w.id);
      await w.settle();
      expect(w.enabled(CollectionTool.addRecord), isTrue);
      await w.key(LogicalKeyboardKey.arrowDown);
      expect(w.active, 'r2.text');
      expect(t.getSize(find.byType(CollectionBoxView)).width, greaterThan(900));
    });

    testWidgets('read-only: it scrolls, searches and switches views, and changes nothing', (t) async {
      final w = CollectionWorld(t, changed(on(small).addView('Other', CollectionViewKind.table)).data);
      w.c.readOnly = true;
      await w.pump();
      expect(find.byKey(const ValueKey('collection-add-record')), findsNothing);
      await t.tap(find.text('Other'), kind: PointerDeviceKind.mouse);
      await w.settle();
      expect(w.editor.view!.name, 'Other');
      await t.enterText(find.byKey(collectionSearchKey), 'lamp');
      await t.pump(const Duration(milliseconds: 200));
      expect(w.editor.records, ['r3']);
      await w.clickAt(w.check('r3', 'checkbox'));
      expect(w.saved, isNot(isNull));
      expect(w.cell('r3', 'checkbox'), '');
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('read-only: a click, a tap and a screen reader open a link', (t) async {
      final handle = t.ensureSemantics();
      final w = CollectionWorld(
        t,
        box({
          'r1': {
            'text': 'Jigsaw',
            'url': 'example.com/a',
            'page': {'page': pageA, 'title': 'Home'},
          },
          'r2': {'url': 'file:///etc/passwd'},
        }, view: {
          'fields': [
            {'id': 'text'},
            {'id': 'url'},
            {'id': 'page'},
          ],
        }),
      );
      final host = notedLinkHost = FakeLinkHost();
      w.c.readOnly = true;
      await w.pump();
      await w.click('r1', 'url');
      expect(w.opened, ['https://example.com/a']);
      await t.tapAt(w.place('r1', 'page'));
      await w.settle();
      expect(host.opened, [pageA]);
      t.semantics.performAction(find.semantics.byLabel('The url, record 1, example.com/a'), SemanticsAction.tap);
      await w.click('r1', 'text');
      await w.click('r2', 'url');
      expect((w.opened.length, host.opened.length), (2, 1));
      handle.dispose();
    });

    testWidgets('a type that is disallowed shows the snapshot, with no editor and no tool', (t) async {
      final w = CollectionWorld(t, small);
      w.c.disallowedTypes = {CollectionCodec.id};
      await w.pump();
      expect(find.byType(CollectionBoxView), findsNothing);
      expect(find.textContaining('Jigsaw'), findsOneWidget);
      expect((w.enabled(CollectionTool.addRecord), w.codec.decodes), (false, 0));
    });
  });

  group('the module', () {
    test('a template\'s box fits the columns and records of the first view, within its bounds', () {
      final module = CollectionModule();
      Size? size(CollectionData data) => module.templateSize(data, newCollectionBoxSize);
      expect(size(codec.create()), isNull);
      expect(size(emptyStart()), const Size(430, 200));
      final form = changed(on(small).addView('Form', CollectionViewKind.form));
      expect(size(changed(on(form.data).deleteView('v')).data), const Size(420, 342));
      expect(size(large()), CollectionModule.maxTemplateSize);
    });

    test('it exports a picture only', () {
      expect(CollectionModule().exportFormats(small), [ExportFormat.png]);
    });

    testWidgets('a picture of a box that isn\'t worked in has no tools, search or scrollbars', (t) async {
      final module = CollectionModule();
      await t.pumpWidget(
        MaterialApp(
          theme: notedThemeData(Brightness.light),
          home: SizedBox(
            width: 640,
            height: 360,
            child: Builder(
              builder: (context) => module.hostBuild(
                context,
                BoxBinding(
                  boxId: 'x',
                  data: small,
                  bounds: const Rect.fromLTWH(0, 0, 640, 360),
                  readOnly: true,
                  autoHeight: false,
                  autofocus: false,
                  offscreen: true,
                  commit: (_) => throw StateError('A picture writes nothing.'),
                  requestBounds: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text('Jigsaw'), findsOneWidget);
      expect(find.byKey(collectionSearchKey), findsNothing);
      expect(find.text('Add record'), findsNothing);
      expect(find.byKey(const ValueKey('collection-scrollbar-vertical')), findsNothing);
    });
  });
}
