// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The context menu and the menus of the box, by pointer and by keyboard, and
// how the header, the headings and the starting points look.

import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'collection_ui_support.dart';
import 'model_test_support.dart';

Finder _key(String id) => find.byKey(ValueKey(id));

/// What the menu of a heading has that no toolbar has.
const _fieldTools = [
  CollectionTool.sortAscending,
  CollectionTool.sortDescending,
  CollectionTool.clearSort,
  CollectionTool.renameField,
  CollectionTool.moveFieldLeft,
  CollectionTool.moveFieldRight,
  CollectionTool.hideField,
  CollectionTool.deleteField,
];
const _viewTools = [
  CollectionTool.renameView,
  CollectionTool.moveViewLeft,
  CollectionTool.moveViewRight,
  CollectionTool.deleteView,
];
const _newViewTools = [CollectionTool.addView, CollectionTool.addCardsView, CollectionTool.addFormView];

/// The tools of the open menu of the box, and which of them are on.
Map<CollectionTool, bool> _shown(WidgetTester t) => {
  for (final tool in CollectionTool.values)
    for (final item in _key('menu-${tool.id}').evaluate())
      tool: (item.widget as NotedMenuItem<String>).enabled,
};

void main() {
  late CollectionWorld w;

  Future<void> open(WidgetTester t, {double width = 900, CollectionData? data}) async {
    w = CollectionWorld(t, data ?? small, size: Size(width, 420));
    await w.pump();
  }

  Future<void> press(Finder at) async {
    await w.t.tap(at, kind: PointerDeviceKind.mouse);
    await w.t.pumpAndSettle();
  }

  /// Opens the menu of the header's button [id] by Tab, or Shift+Tab, and Enter.
  Future<void> openByKeys(String id, {bool back = true}) async {
    await w.key(LogicalKeyboardKey.keyL, ctrl: true, shift: true);
    await w.settle();
    final button = _key(id);
    for (var i = 0; ; i++) {
      // The ring is just around the button.
      if (FocusManager.instance.primaryFocus!.rect == w.t.getRect(button)) break;
      if (i == 12) fail('Tab does not reach $id.');
      await w.key(LogicalKeyboardKey.tab, shift: back);
    }
    await w.enter();
    await w.t.pumpAndSettle();
  }

  /// Chooses the entry [id] of the open menu with the arrows and Enter.
  Future<void> choose(String id) async {
    for (var i = 0; ; i++) {
      final focus = FocusManager.instance.primaryFocus?.context;
      if (focus != null &&
          find.ancestor(of: find.byElementPredicate((e) => e == focus), matching: _key(id)).evaluate().isNotEmpty) {
        break;
      }
      if (i == 40) fail('The arrows do not reach $id.');
      await w.key(LogicalKeyboardKey.arrowDown);
    }
    await w.enter();
    await w.t.pumpAndSettle();
  }

  group('the context menu', () {
    /// The box's commands in the open menu, with whether they are on.
    Map<String, bool> entries(WidgetTester t) => {
      for (final tool in CollectionTool.values)
        if (_key('context-${tool.id}').evaluate().isNotEmpty)
          tool.name: t.widget<GestureDetector>(_key('context-${tool.id}')).onTap != null,
    };

    Future<Map<String, bool>> menu(WidgetTester t) async {
      await w.key(LogicalKeyboardKey.contextMenu);
      await w.settle();
      final all = entries(t);
      await w.key(LogicalKeyboardKey.escape);
      await w.settle();
      return all;
    }

    Set<String> off(Map<String, bool> entries) => {
      for (final MapEntry(:key, :value) in entries.entries)
        if (!value) key,
    };

    testWidgets('has the commands of the toolbar, and says which are off', (t) async {
      final views = changed(on(small).addView('Cards', CollectionViewKind.cards));
      await open(t, data: changed(on(views.data).addView('Form', CollectionViewKind.form)).data);
      await w.click('r1', 'text');
      final first = await menu(t);
      expect(first.keys.toSet(), {
        for (final id in collectionTools.expand((group) => group)) id.substring('noted.collection.'.length),
      });
      expect(off(first), {'moveRecordUp', 'openLink', 'group'}, reason: 'the first record');
      await w.click('r2', 'text');
      expect(off(await menu(t)), {'openLink', 'group'}, reason: 'between two records');
      await w.click('r3', 'text');
      expect(off(await menu(t)), {'moveRecordDown', 'openLink', 'group'}, reason: 'the last record');

      w.outsideEdit((c) => c.setSort('v', const [CollectionSort('number')]));
      await w.settle();
      await w.click('r1', 'text');
      expect(off(await menu(t)), {'moveRecordUp', 'moveRecordDown', 'openLink', 'group'}, reason: 'sorted');

      await press(find.text('Cards'));
      expect(off(await menu(t)), {
        'cut',
        'paste',
        'clearCells',
        'moveRecordUp',
        'openLink',
        'fieldSettings',
      }, reason: 'the first card');
      w.editor.showView(w.saved.views.last.id);
      await w.settle();
      expect(
        off(await menu(t)),
        {'moveRecordUp', 'openRecord', 'openLink', 'group'},
        reason: 'the first record of a form',
      );
    });

    testWidgets('has Open link on for an address, and nothing for records that aren\'t there', (t) async {
      await open(t, width: 1360, data: box({'r1': {'text': 'Jigsaw', 'url': 'example.com/a'}}));
      await w.click('r1', 'url');
      expect((await menu(t))['openLink'], isTrue);
      await w.chooseByKeys('Open link');
      expect(w.opened, ['https://example.com/a']);
      await w.run(CollectionTool.deleteRecords);
      expect(off(await menu(t)), {
        'cut',
        'copyCells',
        'clearCells',
        'duplicateRecords',
        'deleteRecords',
        'moveRecordUp',
        'moveRecordDown',
        'openRecord',
        'openLink',
        'group',
      });
    });

    testWidgets('runs what is chosen with the keys, on the selected records', (t) async {
      await open(t);
      await w.click('r1', 'text');
      await w.key(LogicalKeyboardKey.arrowDown, shift: true);
      await w.chooseByKeys('Delete records');
      expect(w.order, ['r3']);
      expect(w.active, 'r3.text');
    });

    testWidgets('of a right click selects the cell under it, and keeps a range it is in', (t) async {
      await open(t);
      await w.click('r1', 'text');
      await w.key(LogicalKeyboardKey.arrowDown, shift: true);
      await w.clickAt(w.place('r2', 'text'), buttons: kSecondaryButton);
      expect((_key('context-menu').evaluate().length, w.editor.selectedRecords.length), (1, 2));
      await w.key(LogicalKeyboardKey.escape);
      await w.settle();
      await w.clickAt(w.place('r3', 'number'), buttons: kSecondaryButton);
      expect((_key('context-menu').evaluate().length, w.active, w.editor.selectedRecords.length), (1, 'r3.number', 1));
    });
  });

  group('what the toolbar leaves out', () {
    final two = changed(on(small).addView('Other', CollectionViewKind.table)).data;

    testWidgets('is in the menus of a heading, a view and the new view, by pointer', (t) async {
      await open(t, data: two);
      await w.click('r1', 'number');
      final heading = w.heading('number');
      final column = w.editor.columnOf('number'), window = w.table.window;
      await w.clickAt(heading + Offset(window.geometry.widthOf(column) - 20 - window.sizes.button / 2, 0));
      await t.pumpAndSettle();
      expect(_shown(t).keys, containsAll(_fieldTools));
      await w.key(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      await press(_key('collection-view-menu'));
      expect(_shown(t).keys, containsAll(_viewTools));
      await w.key(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      await press(_key('collection-add-view'));
      expect(_shown(t).keys, containsAll(_newViewTools));
    });

    testWidgets('and by keyboard in a wide box', (t) async {
      await open(t, data: two);
      await w.click('r1', 'number');
      for (final tool in _fieldTools) {
        await openByKeys('collection-view-menu');
        await choose('menu-collection-field');
        expect(_shown(t).keys, containsAll(_fieldTools));
        if (tool != CollectionTool.sortDescending) {
          await w.key(LogicalKeyboardKey.escape);
          await t.pumpAndSettle();
          continue;
        }
        await choose('menu-${tool.id}');
      }
      expect(w.saved.view('v')!.sort, const [CollectionSort('number', descending: true)]);
      await openByKeys('collection-view-menu');
      await choose('menu-${CollectionTool.moveViewRight.id}');
      expect(w.saved.views.last.id, 'v');
      await openByKeys('collection-add-view');
      await choose('menu-${CollectionTool.addFormView.id}');
      expect(w.editor.isForm, isTrue);
    });

    testWidgets('and by keyboard in a narrow box, which can also switch views', (t) async {
      await open(t, width: 330, data: two);
      final other = two.views.last.id;
      await w.click('r1', 'number');
      await openByKeys('collection-more', back: false);
      expect(_shown(t).keys, containsAll([..._viewTools, ..._newViewTools]));
      bool checked(String view) => t
          .widget<MenuCheckMark>(
            find.descendant(of: _key('menu-collection-view-$view'), matching: find.byType(MenuCheckMark)),
          )
          .checked;
      expect((checked('v'), checked(other)), (true, false));
      await choose('menu-collection-view-$other');
      expect(w.editor.view!.id, other);
      await openByKeys('collection-more', back: false);
      expect((checked('v'), checked(other)), (false, true));
      await choose('menu-collection-field');
      await choose('menu-${CollectionTool.hideField.id}');
      expect(w.saved.view(other)!.fields.where((field) => field.hidden), hasLength(1));
    });

    testWidgets('Clear sort is in the view\'s menu of cards, which have no headings', (t) async {
      final cards = changed(on(small).addView('Cards', CollectionViewKind.cards));
      await open(t, data: changed(on(cards.data).setSort(cards.item!, const [CollectionSort('number')])).data);
      await press(find.text('Cards'));
      await openByKeys('collection-view-menu');
      await choose('menu-${CollectionTool.clearSort.id}');
      expect(w.saved.view(cards.item!)!.sort, isEmpty);
    });
  });

  test('no two commands have the same icon, and only Delete records has the trash can', () {
    expect({for (final tool in CollectionTool.values) tool.icon}, hasLength(CollectionTool.values.length));
    expect(
      [
        for (final tool in CollectionTool.values)
          if (tool.icon == Icons.delete_outline_rounded) tool,
      ],
      [CollectionTool.deleteRecords],
    );
  });

  group('the tabs', () {
    final many = [
      for (final name in ['Warranty ends in 90 days', 'By status', 'Form', 'Another'])
        (name, CollectionViewKind.table),
    ].fold(small, (data, view) => changed(on(data).addView(view.$1, view.$2)).data);

    /// Whether the tab [view] is all in the row of tabs.
    bool isWhole(WidgetTester t, String view) {
      final tab = t.getRect(_key('collection-view-$view'));
      final row = t.getRect(find.ancestor(of: _key('collection-view-$view'), matching: find.byType(SingleChildScrollView)).first);
      return tab.left >= row.left - 0.01 && tab.right <= row.right + 0.01;
    }

    for (final width in [330.0, 640.0]) {
      testWidgets('of the shown view is in view in a box $width wide', (t) async {
        await open(t, width: width, data: many);
        await w.click('r1', 'text');
        for (final view in [...many.views, ...many.views.reversed]) {
          w.editor.showView(view.id);
          await w.settle();
          expect(isWhole(t, view.id), isTrue, reason: view.name);
        }
        w.editor.showView(many.views.last.id);
        await w.settle();
        expect(isWhole(t, many.views.first.id), isFalse, reason: 'they do not all fit');
      });
    }

    for (final (text, byButton) in const [('', false), ('dri', false), ('dri', true)]) {
      final how = '${text.isEmpty ? 'an empty' : 'a'} search left with ${byButton ? 'its button' : 'Escape'}';
      testWidgets('of the shown form is in view again after $how in a narrow box', (t) async {
        final form = changed(on(many).addView('Form 2', CollectionViewKind.form));
        await open(t, width: 320, data: form.data);
        await w.click('r1', 'text');
        w.editor.showView(form.item!);
        await w.settle();
        await w.key(LogicalKeyboardKey.keyL, ctrl: true, shift: true);
        await w.settle();
        expect(_key('collection-view-${form.item!}'), findsNothing, reason: 'the search has the line');
        if (text.isNotEmpty) await t.enterText(find.byKey(collectionSearchKey), text);
        await t.pump(const Duration(milliseconds: 200));
        byButton ? await press(_key('collection-clear-search')) : await w.key(LogicalKeyboardKey.escape);
        await w.settle();
        expect((w.editor.search, isWhole(t, form.item!)), ('', true));
      });
    }

    testWidgets('of the shown view stays in view while it moves, and while others get longer names', (t) async {
      await open(t, width: 640, data: many);
      await w.click('r1', 'text');
      for (var i = 1; i < many.views.length; i++) {
        await w.run(CollectionTool.moveViewRight);
        expect(isWhole(t, 'v'), isTrue, reason: 'move $i');
      }
      w.outsideEdit((c) => c.renameView(many.views[2].id, 'By status and by the place it is in'));
      await w.settle();
      expect(isWhole(t, 'v'), isTrue, reason: 'renamed');
    });

    testWidgets('too long for the row is cut with an ellipsis', (t) async {
      final long = changed(on(small).addView('A view with a very long name indeed', CollectionViewKind.table));
      await open(t, width: 240, data: long.data);
      w.editor.showView(long.item!);
      await w.settle();
      expect(isWhole(t, long.item!), isTrue);
      final name = find.descendant(of: _key('collection-view-${long.item!}'), matching: find.byType(RichText));
      expect(t.renderObject<RenderParagraph>(name).didExceedMaxLines, isTrue);
    });

    /// Whether the row of tabs shows that it goes on to the left and the right.
    (bool, bool) cues(WidgetTester t) => (
      _key('collection-tabs-cut-left').evaluate().isNotEmpty,
      _key('collection-tabs-cut-right').evaluate().isNotEmpty,
    );

    testWidgets('that do not fit a new Equipment box are in its menu, with the new views, and show it', (t) async {
      final data = CollectionStart.equipment.make();
      await open(t, width: newCollectionBoxSize.width, data: data);
      await w.clickAt(t.getCenter(find.byKey(recordTableKey)));
      expect((isWhole(t, data.views.last.id), cues(t)), (false, (false, true)));
      await openByKeys('collection-more');
      expect(_shown(t).keys, containsAll(_newViewTools));
      for (final view in data.views) {
        expect(_key('menu-collection-view-${view.id}'), findsOneWidget, reason: view.name);
      }
      await choose('menu-collection-view-${data.views[2].id}');
      expect((w.editor.view!.name, isWhole(t, data.views[2].id), cues(t)), ('By status', true, (true, true)));
      await openByKeys('collection-more');
      await choose('menu-${CollectionTool.addFormView.id}');
      expect((w.saved.views.length, w.editor.isForm), (5, true));
    });

    testWidgets('have a menu of their own only where they do not fit, at any width', (t) async {
      final two = changed(on(small).addView('Other', CollectionViewKind.table)).data;
      final has = <bool>[];
      for (var width = 400.0; width <= 1000; width += 20) {
        // With two answers in turn this would not settle.
        await open(t, width: width, data: two);
        await w.click('r1', 'text');
        await t.pumpAndSettle();
        final more = _key('collection-more').evaluate().isNotEmpty;
        final row = t.state<ScrollableState>(
          find.descendant(
            of: find.ancestor(of: _key('collection-view-v'), matching: find.byType(SingleChildScrollView)).first,
            matching: find.byType(Scrollable),
          ),
        );
        if (!more) expect((row.position.maxScrollExtent, cues(t)), (0, (false, false)), reason: '$width');
        has.add(more);
        await t.pumpWidget(const SizedBox());
      }
      expect((has.first, has.last), (true, false));
      expect(has.lastIndexOf(true), has.indexOf(false) - 1, reason: 'one width where it goes');
    });

    testWidgets('keep the keyboard when one is chosen with it', (t) async {
      await open(t, data: many);
      await w.click('r1', 'text');
      final other = many.views[1].id;
      await openByKeys('collection-view-$other');
      expect(w.editor.view!.id, other);
      expect(FocusManager.instance.primaryFocus!.rect, t.getRect(_key('collection-view-$other')));
    });
  });

  testWidgets('the count has its unit, and a full label', (t) async {
    final handle = t.ensureSemantics();
    await open(t);
    String text() => t.widget<Text>(_key('collection-count')).data!;
    expect((text(), find.bySemanticsLabel('3 records').evaluate().length), ('3 records', 1));
    await t.enterText(find.byKey(collectionSearchKey), 'dri');
    await t.pump(const Duration(milliseconds: 200));
    expect((text(), find.bySemanticsLabel('1 of 3 records').evaluate().length), ('1 of 3', 1));
    await t.enterText(find.byKey(collectionSearchKey), '');
    await t.pump(const Duration(milliseconds: 200));
    w.outsideEdit((c) => c.deleteRecords({'r1', 'r2'}));
    await w.settle();
    expect((text(), find.bySemanticsLabel('1 record').evaluate().length), ('1 record', 1));
    handle.dispose();
  });

  testWidgets('a cut label of a card has the whole one as its tooltip', (t) async {
    final cards = changed(on(small).addView('Cards', CollectionViewKind.cards));
    await open(t, data: changed(on(cards.data).editField('number', name: 'A very long heading of a number', unit: 'W')).data);
    w.editor.showView(cards.item!);
    await w.settle();
    expect(
      find.descendant(of: _key('collection-card-r1'), matching: find.byTooltip('A very long heading of a number (W)')),
      findsOneWidget,
    );
  });

  testWidgets('a rule with days reads as a sentence', (t) async {
    final fields = box({
      'r1': {'date': '2026-12-26'},
    });
    await open(
      t,
      data: changed(
        on(fields).setFilter('v', const CollectionFilter(rules: [CollectionRule('date', 'nextDays', value: 30)])),
      ).data,
    );
    await press(_key('collection-filter'));
    expect(find.text('is in the next'), findsOneWidget);
    expect(find.text('30'), findsOneWidget);
    expect(find.text('days').hitTestable(), findsOneWidget);
    final next = t.getCenter(find.text('is in the next')).dx, number = t.getCenter(find.text('30')).dx;
    expect([next, number, t.getCenter(find.text('days')).dx], [next, greaterThan(next), greaterThan(number)]);
  });

  testWidgets('a starting point keeps its outline under the pointer', (t) async {
    await open(t, data: codec.create());
    w.c.select(w.id);
    await t.pump();
    final button = _key('collection-start-empty');
    Future<Color> edge() async {
      final at = t.getRect(button).centerLeft;
      final image = (await t.runAsync(() => captureImage(t.element(find.byType(MaterialApp)))))!;
      final bytes = (await t.runAsync(() => image.toByteData(format: ui.ImageByteFormat.rawRgba)))!;
      final i = (at.dy.round() * image.width + at.dx.floor()) * 4;
      final pixel = Uint8List.sublistView(bytes, i, i + 4);
      image.dispose();
      return Color.fromARGB(pixel[3], pixel[0], pixel[1], pixel[2]);
    }

    final outline = await edge();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(t.getCenter(button));
    await t.pumpAndSettle();
    expect(await edge(), outline);
    final colors = NotedColors.of(t.element(button));
    expect(outline.computeLuminance(), closeTo(colors.outlineControl.computeLuminance(), 0.02));
  });
}
