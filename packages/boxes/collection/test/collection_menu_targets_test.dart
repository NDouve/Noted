// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What an open menu acts on when the page changes under it: the view, field and
// records it was opened for, or nothing.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';

import 'collection_ui_support.dart';
import 'model_test_support.dart';

const _viewGone = 'This view was deleted, so nothing was changed.';
const _fieldGone = 'This field was deleted, so nothing was changed.';
const _recordGone = 'This record was deleted, so nothing was changed.';
const _changed = 'The collection changed. Try again.';

Finder _key(String id) => find.byKey(ValueKey(id));
Finder _item(CollectionTool tool) => _key('menu-${tool.id}');

void main() {
  late CollectionWorld w;

  // Three tables; the first one, `v`, shows.
  final views = [
    for (final name in ['Second', 'Third']) name,
  ].fold(small, (data, name) => changed(on(data).addView(name, CollectionViewKind.table)).data);

  Future<void> open(WidgetTester t, {double width = 900, CollectionData? data}) async {
    w = CollectionWorld(t, data ?? views, size: Size(width, 420));
    await w.pump();
    await w.click('r1', 'number');
  }

  Future<void> press(Finder at) async {
    await w.t.tap(at, kind: PointerDeviceKind.mouse);
    await w.t.pumpAndSettle();
  }

  Future<void> openHeading(String field) async {
    final column = w.editor.columnOf(field), window = w.table.window;
    await w.clickAt(w.heading(field) + Offset(window.geometry.widthOf(column) - 20 - window.sizes.button / 2, 0));
    await w.t.pumpAndSettle();
  }

  /// Changes the page on another device, then chooses [at] in the open menu:
  /// nothing more is changed, no dialog opens, and [notice] says why.
  Future<void> refused(
    CollectionOutcome Function(CollectionCommands c) change,
    Finder at,
    String notice, {
    String? reason,
  }) async {
    w.outsideEdit(change);
    await w.settle();
    final before = w.saved, shown = w.editor.view!.id;
    await press(at);
    expect((w.saved, w.editor.view!.id), (before, shown), reason: reason);
    expect((w.notice, find.byType(Dialog).evaluate().length), (notice, 0), reason: reason);
  }

  group('a view that is deleted while its menu is open', () {
    for (final tool in [
      CollectionTool.deleteView,
      CollectionTool.renameView,
      CollectionTool.moveViewRight,
    ]) {
      testWidgets('is all that ${tool.name} would act on', (t) async {
        await open(t);
        await press(_key('collection-view-menu'));
        await refused((c) => c.deleteView('v'), _item(tool), _viewGone);
        expect(w.saved.views, hasLength(2));
      });
    }

    testWidgets('is all that the menu of a narrow box would filter', (t) async {
      await open(t, width: 330);
      await press(_key('collection-more'));
      await refused((c) => c.deleteView('v'), _item(CollectionTool.filter), _viewGone);
    });

    testWidgets('is not shown from the menu of a narrow box', (t) async {
      await open(t, width: 330);
      await press(_key('collection-more'));
      final other = views.views.last.id;
      await refused((c) => c.deleteView(other), _key('menu-collection-view-$other'), _viewGone);
    });

    testWidgets('has the last one say so too', (t) async {
      await open(t, data: changed(on(small).addView('Second', CollectionViewKind.table)).data);
      await press(_key('collection-view-menu'));
      await refused((c) => c.deleteView('v'), _item(CollectionTool.deleteView), _viewGone);
    });
  });

  group('a field that is deleted while its menu is open', () {
    for (final tool in [
      CollectionTool.deleteField,
      CollectionTool.hideField,
      CollectionTool.sortAscending,
      CollectionTool.renameField,
      CollectionTool.fieldSettings,
      CollectionTool.moveFieldLeft,
    ]) {
      testWidgets('is all that ${tool.name} would act on', (t) async {
        await open(t);
        await openHeading('number');
        await refused((c) => c.deleteField('number'), _item(tool), _fieldGone);
      });
    }

    testWidgets('does not give its place in another menu to the next one', (t) async {
      for (final (width, button) in const [(900.0, 'collection-view-menu'), (330.0, 'collection-more')]) {
        await open(t, width: width);
        await press(_key(button));
        await t.ensureVisible(_key('menu-collection-field'));
        await refused((c) => c.deleteField('number'), _key('menu-collection-field'), _fieldGone, reason: button);
        expect(_item(CollectionTool.deleteField), findsNothing, reason: button);
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('is not shown again when it was hidden', (t) async {
      await open(t, data: changed(on(views).setHidden('v', 'choice', hidden: true)).data);
      await openHeading('number');
      await refused((c) => c.deleteField('choice'), find.text('Show "The choice"'), _fieldGone);
    });

    testWidgets('and one that is hidden keeps the next one from being taken for it', (t) async {
      await open(t);
      await openHeading('number');
      await refused((c) => c.setHidden('v', 'number', hidden: true), _item(CollectionTool.deleteField), _changed);
    });
  });

  group('records that are deleted while the context menu is open', () {
    Finder entry(CollectionTool tool) => _key('context-${tool.id}');
    Future<void> rightClick(Offset at) async {
      await w.clickAt(at, buttons: kSecondaryButton);
      await w.settle();
    }

    for (final tool in [
      CollectionTool.deleteRecords,
      CollectionTool.duplicateRecords,
      CollectionTool.clearCells,
      CollectionTool.cut,
      CollectionTool.moveRecordDown,
      CollectionTool.openRecord,
    ]) {
      testWidgets('are all that ${tool.name} would act on', (t) async {
        await open(t);
        await rightClick(w.place('r1', 'number'));
        await refused((c) => c.deleteRecords({'r1'}), entry(tool), _recordGone);
        expect(w.order, ['r2', 'r3']);
        expect((w.editor.isRecordOpen, w.clipboard), (false, null));
      });
    }

    testWidgets('leave the others of a range alone', (t) async {
      await open(t);
      await w.key(LogicalKeyboardKey.arrowDown, shift: true);
      await w.key(LogicalKeyboardKey.contextMenu);
      await w.settle();
      await refused(
        (c) => c.deleteRecords({'r1'}),
        entry(CollectionTool.deleteRecords),
        'A selected record was deleted, so nothing was changed.',
      );
      expect(w.order, ['r2', 'r3']);
    });

    testWidgets('in cards too', (t) async {
      final cards = changed(on(small).addView('Cards', CollectionViewKind.cards));
      await open(t, data: cards.data);
      w.editor.showView(cards.item!);
      await w.settle();
      await rightClick(t.getCenter(_key('collection-card-r1')));
      await refused((c) => c.deleteRecords({'r1'}), entry(CollectionTool.deleteRecords), _recordGone);
      expect(w.order, ['r2', 'r3']);
    });

    testWidgets('and a view or a field says it', (t) async {
      await open(t);
      await rightClick(w.place('r1', 'number'));
      await refused((c) => c.deleteView('v'), entry(CollectionTool.filter), _viewGone);
      await rightClick(w.place('r1', 'number'));
      await refused((c) => c.deleteField('number'), entry(CollectionTool.fieldSettings), _fieldGone);
      await rightClick(w.place('r1', 'text'));
      await refused((c) => c.deleteField('text'), entry(CollectionTool.clearCells), _fieldGone);
    });

    testWidgets('do not keep the keys from the records that are left', (t) async {
      await open(t);
      await rightClick(w.place('r1', 'number'));
      await refused((c) => c.deleteRecords({'r1'}), entry(CollectionTool.deleteRecords), _recordGone);
      await w.run(CollectionTool.deleteRecords);
      expect(w.order, ['r3']);
      expect(w.notice, isNull);
    });
  });

  group("the toolbar's More menu", () {
    Future<void> openMore(WidgetTester t, CollectionTool tool) async {
      w = CollectionWorld(t, views, size: const Size(380, 420));
      await w.pump(window: const Size(440, 900));
      await w.click('r2', 'number');
      await press(find.byTooltip('More'));
      await t.ensureVisible(find.text(tool.label));
      await t.pumpAndSettle();
    }

    for (final tool in [
      CollectionTool.deleteRecords,
      CollectionTool.duplicateRecords,
      CollectionTool.moveRecordUp,
      CollectionTool.openRecord,
    ]) {
      testWidgets('has ${tool.name} act on the record it was opened for, or on none', (t) async {
        await openMore(t, tool);
        await refused((c) => c.deleteRecords({'r2'}), find.text(tool.label), _recordGone);
        expect((w.order.join(' '), w.editor.isRecordOpen), ('r1 r3', false));
      });
    }

    testWidgets('says that the field or the view was deleted', (t) async {
      await openMore(t, CollectionTool.fieldSettings);
      await refused((c) => c.deleteField('number'), find.text(CollectionTool.fieldSettings.label), _fieldGone);
      await t.pumpWidget(const SizedBox());
      await openMore(t, CollectionTool.filter);
      await refused((c) => c.deleteView('v'), find.text(CollectionTool.filter.label), _viewGone);
    });

    testWidgets('runs its command when that is still there, and leaves the later ones alone', (t) async {
      await openMore(t, CollectionTool.deleteRecords);
      w.outsideEdit((c) => c.deleteRecords({'r1'}));
      await w.settle();
      await press(find.text(CollectionTool.deleteRecords.label));
      expect((w.order.join(' '), w.notice), ('r3', null));
      await w.run(CollectionTool.deleteRecords);
      expect((w.order.length, w.notice), (0, null));
    });
  });

  testWidgets('a record deleted just as its form is asked to delete it takes no other one with it', (t) async {
    final form = changed(on(small).addView('Form', CollectionViewKind.form));
    w = CollectionWorld(t, form.data, size: const Size(900, 420));
    w.module.showsView(w.id, form.item!);
    await w.pump();
    await t.tap(_key('collection-delete-record'), kind: PointerDeviceKind.mouse);
    w.outsideEdit((c) => c.deleteRecords({'r1'}));
    await w.settle();
    expect(w.order, ['r2', 'r3']);
    expect(w.notice, _recordGone);
  });

  // Fails when a menu refuses too much, not when it refuses too little.
  testWidgets('what else changes does not keep a menu from what it was opened for', (t) async {
    await open(t);
    await w.click('r2', 'number');
    await press(_key('collection-view-menu'));
    w.outsideEdit((c) => c.deleteView(views.views[1].id));
    await w.settle();
    await press(_item(CollectionTool.moveViewRight));
    expect((w.saved.views.last.id, w.notice), ('v', null));

    await openHeading('number');
    w.outsideEdit((c) => c.deleteField('text'));
    await w.settle();
    await press(_item(CollectionTool.sortDescending));
    expect((w.saved.view('v')!.sort.single, w.notice), (const CollectionSort('number', descending: true), null));

    await w.clickAt(w.place('r3', 'number'), buttons: kSecondaryButton);
    await w.settle();
    w.outsideEdit((c) => c.deleteRecords({'r1'}));
    await w.settle();
    await press(_key('context-${CollectionTool.deleteRecords.id}'));
    expect(w.order, ['r2']);
    expect(w.notice, isNull);
  });
}
