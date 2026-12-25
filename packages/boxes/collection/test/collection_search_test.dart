// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The search and the header's buttons with the keyboard, in a wide and a narrow
// box, and what the tooltips and commands say of keys on each platform.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'collection_ui_support.dart';
import 'model_test_support.dart';

void main() {
  late CollectionWorld w;

  Future<void> open(WidgetTester t, {double width = 900, CollectionData? data}) async {
    w = CollectionWorld(t, data ?? small, size: Size(width, 420));
    await w.pump();
  }

  bool isSearching() {
    final field = find.byKey(collectionSearchKey);
    return field.evaluate().isNotEmpty && w.t.widget<TextField>(field).focusNode!.hasPrimaryFocus;
  }

  bool hasKeyboard() => find
      .ancestor(
        of: find.byElementPredicate((element) => element == FocusManager.instance.primaryFocus?.context),
        matching: find.byType(CollectionBoxView),
      )
      .evaluate()
      .isNotEmpty;

  Future<void> search(String text) async {
    await w.key(LogicalKeyboardKey.keyL, ctrl: true, shift: true);
    expect(isSearching(), isTrue);
    await w.t.enterText(find.byKey(collectionSearchKey), text);
    await w.t.pump(const Duration(milliseconds: 200));
  }

  for (final (what, width) in [('a wide box', 900.0), ('a narrow box', 330.0)]) {
    group('in $what', () {
      testWidgets('Ctrl+Shift+L searches, and Escape clears it and goes back to the record', (t) async {
        await open(t, width: width);
        await w.click('r2', 'text');
        await search('lamp');
        expect((w.editor.records.join(' '), w.active), ('r3', 'r3.text'));
        await w.key(LogicalKeyboardKey.escape);
        expect((w.editor.search, w.editor.records.length, w.active), ('', 3, 'r2.text'));
        expect(isSearching(), isFalse);
        await w.key(LogicalKeyboardKey.arrowDown);
        expect(w.active, 'r3.text', reason: 'the records have the keyboard');
        expect(find.byKey(const ValueKey('collection-view-v')), findsOneWidget);
      });

      testWidgets('Escape comes back also from a search without a result', (t) async {
        await open(t, width: width);
        await w.click('r3', 'number');
        await search('no such thing');
        expect(w.editor.records, isEmpty);
        await w.key(LogicalKeyboardKey.escape);
        expect(w.active, 'r3.number');
      });

      testWidgets('Enter goes to the found record, which stays when the search is cleared', (t) async {
        await open(t, width: width);
        await w.click('r2', 'text');
        await search('lamp');
        await t.testTextInput.receiveAction(TextInputAction.done);
        await w.settle();
        expect((isSearching(), w.active, w.editor.search), (false, 'r3.text', 'lamp'));
        await w.key(LogicalKeyboardKey.keyL, ctrl: true, shift: true);
        await w.key(LogicalKeyboardKey.escape);
        expect((w.editor.records.length, w.active), (3, 'r3.text'));
      });

      testWidgets('the context menu has it, opened and chosen by keys', (t) async {
        await open(t, width: width);
        await w.click('r2', 'text');
        await w.chooseByKeys('Search records');
        expect(isSearching(), isTrue);
      });

      testWidgets('it writes an open draft first', (t) async {
        await open(t, width: width);
        await w.click('r1', 'text');
        await w.type('Router');
        await w.key(LogicalKeyboardKey.keyL, ctrl: true, shift: true);
        expect((w.draft, w.cell('r1', 'text'), isSearching()), (null, 'Router', true));
      });
    });
  }

  testWidgets('a text that was searched for is selected, so typing replaces it', (t) async {
    await open(t);
    await w.click('r1', 'text');
    await search('lamp');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.key(LogicalKeyboardKey.keyL, ctrl: true, shift: true);
    final text = t.widget<TextField>(find.byKey(collectionSearchKey)).controller!;
    expect((text.text, text.selection), ('lamp', const TextSelection(baseOffset: 0, extentOffset: 4)));
  });

  testWidgets('a new box that has the keyboard has nothing to search', (t) async {
    await open(t, data: codec.create());
    for (var i = 0; i < 10 && !hasKeyboard(); i++) {
      await w.key(LogicalKeyboardKey.tab);
    }
    expect(hasKeyboard(), isTrue);
    expect(w.enabled(CollectionTool.search), isFalse);
  });

  group('Tab reaches the header\'s buttons, and Enter presses one:', () {
    /// The key of what has the focus in the header, by the ring around it.
    String? at() {
      final context = FocusManager.instance.primaryFocus?.context;
      String? found;
      void look(Element element) {
        if (found != null) return;
        if (element.widget.key case ValueKey<String>(:final value) when value.startsWith('collection-')) {
          found = value;
          return;
        }
        element.visitChildren(look);
      }

      (context as Element?)?.visitChildren(look);
      return found;
    }

    Future<List<String?>> tabs(int count, {bool back = false}) async {
      final seen = <String?>[];
      for (var i = 0; i < count; i++) {
        await w.key(LogicalKeyboardKey.tab, shift: back);
        seen.add(at());
      }
      return seen;
    }

    testWidgets('wide', (t) async {
      await open(t);
      await w.click('r1', 'text');
      await search('');
      expect(await tabs(4), ['collection-clear-search', 'collection-filter', 'collection-sort', 'collection-fields']);
      await w.enter();
      await t.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      await w.key(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      await search('');
      final back = await tabs(3, back: true);
      expect(back, containsAll(['collection-add-view', 'collection-view-menu', 'collection-view-v']));
    });

    testWidgets('narrow', (t) async {
      await open(t, width: 330);
      await w.click('r1', 'text');
      await search('');
      final seen = await tabs(2);
      expect(seen, contains('collection-more'));
      if (seen.last != 'collection-more') await w.key(LogicalKeyboardKey.tab, shift: true);
      await w.key(LogicalKeyboardKey.space);
      await t.pumpAndSettle();
      expect(find.byKey(ValueKey('menu-${CollectionTool.filter.id}')), findsOneWidget);
    });

    testWidgets('another view\'s tab', (t) async {
      await open(t, data: changed(on(small).addView('Other', CollectionViewKind.table)).data);
      await w.click('r1', 'text');
      await search('');
      final other = 'collection-view-${w.saved.views.last.id}';
      for (var i = 0; i < 8 && at() != other; i++) {
        await w.key(LogicalKeyboardKey.tab, shift: true);
      }
      expect(at(), other);
      await w.enter();
      await w.settle();
      expect(w.editor.view!.name, 'Other');
    });
  });

  group('the keys are said', () {
    const apple = TargetPlatformVariant({TargetPlatform.macOS, TargetPlatform.iOS});

    Future<void> check(WidgetTester t, String key) async {
      await open(t);
      expect(find.byTooltip('Open record ($key+Enter)'), findsWidgets);
      expect(w.commands[CollectionTool.search.id]!.tooltip, 'Search records ($key+Shift+L)');
      expect(w.commands[CollectionTool.addRecord.id]!.tooltip, 'Add record ($key+Shift+N)');
      expect(w.commands[CollectionTool.moveRecordUp.id]!.tooltip, 'Move records up (Alt+Arrow Up)');
      expect(w.commands[CollectionTool.filter.id]!.tooltip, 'Filter');
      await w.click('r1', 'text');
      await w.run(CollectionTool.openRecord);
      expect(find.byTooltip('Add record ($key+Shift+N)'), findsWidgets);
    }

    testWidgets('with Cmd on macOS and iOS', (t) => check(t, 'Cmd'), variant: apple);
    testWidgets(
      'with Ctrl elsewhere',
      (t) => check(t, 'Ctrl'),
      variant: const TargetPlatformVariant({TargetPlatform.windows, TargetPlatform.linux, TargetPlatform.android}),
    );
  });

  group('Cmd does what Ctrl does elsewhere', () {
    testWidgets('in a table, a form and cards', (t) async {
      final two = changed(on(small).addView('Cards', CollectionViewKind.cards));
      await open(t, data: two.data);
      Future<void> cmd(LogicalKeyboardKey key, {bool shift = false}) async {
        await w.key(key, meta: true, shift: shift);
        await w.settle();
      }

      await w.click('r1', 'text');
      await cmd(LogicalKeyboardKey.arrowDown);
      expect(w.active, 'r3.text');
      await cmd(LogicalKeyboardKey.home);
      expect(w.active, 'r1.text');
      await cmd(LogicalKeyboardKey.keyC);
      expect(w.clipboard, 'Jigsaw\r\n');
      await w.key(LogicalKeyboardKey.arrowDown);
      await cmd(LogicalKeyboardKey.keyV);
      expect(w.cell('r2', 'text'), 'Jigsaw');
      await cmd(LogicalKeyboardKey.keyZ);
      expect(w.cell('r2', 'text'), 'Drill');
      await cmd(LogicalKeyboardKey.keyZ, shift: true);
      expect(w.cell('r2', 'text'), 'Jigsaw');
      await cmd(LogicalKeyboardKey.keyX);
      expect(w.cell('r2', 'text'), '');
      await cmd(LogicalKeyboardKey.keyA);
      expect(w.editor.selectedRecords, hasLength(3));
      await cmd(LogicalKeyboardKey.keyN, shift: true);
      expect(w.order, hasLength(4));
      await cmd(LogicalKeyboardKey.home);
      await cmd(LogicalKeyboardKey.enter);
      expect((w.editor.isRecordOpen, w.active), (true, 'r1.text'));
      await cmd(LogicalKeyboardKey.end);
      expect(w.editor.activeRecord, w.order.last);
      await w.key(LogicalKeyboardKey.escape);
      await cmd(LogicalKeyboardKey.keyL, shift: true);
      expect(isSearching(), isTrue);
      await w.key(LogicalKeyboardKey.escape);
      await cmd(LogicalKeyboardKey.pageDown);
      expect(w.editor.isCards, isTrue);
      await w.key(LogicalKeyboardKey.home);
      await cmd(LogicalKeyboardKey.enter);
      expect((w.editor.isRecordOpen, w.editor.activeRecord), (true, 'r1'));
      // The table comes back at its own record; a draft there is written first.
      await w.key(LogicalKeyboardKey.escape);
      await cmd(LogicalKeyboardKey.pageUp);
      await w.type('Vice');
      await cmd(LogicalKeyboardKey.enter);
      expect((w.editor.isRecordOpen, w.cell(w.order.last, 'text')), (true, 'Vice'));
    }, variant: const TargetPlatformVariant({TargetPlatform.macOS, TargetPlatform.iOS}));
  });

  testWidgets('a blank checkbox has the outline of a control, not the colour of what is off', (t) async {
    await open(t);
    final icon = t.widget<Icon>(
      find.descendant(
        of: find.byKey(const ValueKey('collection-cell-r3-checkbox')),
        matching: find.byIcon(Icons.check_box_outline_blank_rounded),
      ),
    );
    final colors = NotedColors.of(t.element(find.byType(CollectionBoxView)));
    expect((w.cell('r3', 'checkbox'), icon.color), ('', colors.outlineControl));
  });
}
