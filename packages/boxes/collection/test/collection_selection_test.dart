// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What a command acts on is what shows as selected: in cards and in a form that
// is one record, on every way that leads there from a range of a table.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_box_collection/src/ui/table_selection.dart';

import 'collection_ui_support.dart';
import 'model_test_support.dart';

/// [small] with a fourth record.
final CollectionData _four = changed(on(small).addRecord()).data;

/// [data] with its view [id] of another [kind], as an outside edit makes it.
CollectionData _ofKind(CollectionData data, String id, CollectionViewKind kind) {
  final json = jsonOf(data);
  for (final view in json['views']! as List<Object?>) {
    if ((view! as Map<String, Object?>)['id'] == id) (view as Map<String, Object?>)['kind'] = kind.name;
  }
  return decoded(json);
}

/// The records that show as selected: the cards with the mark, or the one of
/// the form.
int _shownAsSelected(CollectionWorld w) => w.editor.isForm
    ? find.byKey(const ValueKey('collection-place')).evaluate().length
    : find
          .byWidgetPredicate(
            (widget) => widget is Semantics && widget.properties.selected == true && widget.properties.button == true &&
                (widget.properties.label ?? '').contains(', record '),
          )
          .evaluate()
          .length;

void main() {
  for (final kind in [CollectionViewKind.cards, CollectionViewKind.form]) {
    group('one record is selected in ${kind.name}', () {
      late CollectionWorld w;
      late String other;

      Future<void> tab(String view) async {
        await w.t.tap(find.byKey(ValueKey('collection-view-$view')), kind: PointerDeviceKind.mouse);
        await w.settle();
      }

      /// Selects the records r1 to r3 in the table that shows.
      Future<void> range() async {
        await w.click('r1', 'text');
        await w.key(LogicalKeyboardKey.arrowDown, shift: true);
        await w.key(LogicalKeyboardKey.arrowDown, shift: true);
        await w.key(LogicalKeyboardKey.arrowRight, shift: true);
        expect(w.editor.selectedRecords, ['r1', 'r2', 'r3']);
      }

      /// The table `v` and a view of [kind] after it; the table shows.
      Future<void> open(WidgetTester t) async {
        final two = changed(on(_four).addView('Other', kind));
        other = two.item!;
        w = CollectionWorld(t, two.data);
        w.module.showsView(w.id, 'v');
        await w.pump();
      }

      /// One record shows as selected, and it is the one Delete takes.
      Future<void> takesOne() async {
        await w.settle();
        expect(w.editor.isForm || w.editor.isCards, isTrue);
        final one = w.editor.activeRecord!;
        expect((w.editor.selectedRecords.join(' '), w.selection.isOne), (one, true));
        expect(_shownAsSelected(w), 1);
        final before = w.order;
        expect(w.enabled(CollectionTool.deleteRecords), isTrue);
        await w.run(CollectionTool.deleteRecords);
        expect(w.order, [...before]..remove(one));
      }

      testWidgets('when the user deletes the table', (t) async {
        await open(t);
        await range();
        await w.run(CollectionTool.deleteView);
        await takesOne();
      });

      testWidgets('when sync deletes the table', (t) async {
        await open(t);
        await range();
        w.outsideEdit((c) => c.deleteView('v'));
        await takesOne();
      });

      testWidgets('when an outside edit changes the kind of the table', (t) async {
        await open(t);
        await range();
        w.outside(_ofKind(w.saved, 'v', kind));
        await takesOne();
      });

      testWidgets('when Undo takes the table back', (t) async {
        w = CollectionWorld(t, _ofKind(_four, 'v', kind));
        await w.pump();
        await tab('v');
        await w.run(CollectionTool.addView);
        await range();
        await w.key(LogicalKeyboardKey.keyZ, ctrl: true);
        expect(w.saved.views, hasLength(1));
        await takesOne();
      });

      testWidgets('when Redo deletes the table again', (t) async {
        await open(t);
        await range();
        await w.run(CollectionTool.deleteView);
        await w.key(LogicalKeyboardKey.keyZ, ctrl: true);
        await tab('v');
        await range();
        await w.key(LogicalKeyboardKey.keyY, ctrl: true);
        expect(w.saved.view('v'), isNull);
        await takesOne();
      });

      testWidgets('when its tab is chosen', (t) async {
        await open(t);
        await range();
        await tab(other);
        await takesOne();
      });

      testWidgets('when a table whose range was left there comes back as another kind', (t) async {
        await open(t);
        await range();
        await tab(other);
        w.outside(_ofKind(w.saved, 'v', kind));
        await w.settle();
        await tab('v');
        await takesOne();
      });
    });
  }

  testWidgets('one record is selected when a record is opened over a range', (t) async {
    final w = CollectionWorld(t, _four);
    await w.pump();
    await w.click('r2', 'text');
    await w.key(LogicalKeyboardKey.arrowDown, shift: true);
    await w.key(LogicalKeyboardKey.enter, ctrl: true);
    expect((w.editor.isRecordOpen, w.editor.selectedRecords.join(' ')), (true, 'r2'));
    await w.run(CollectionTool.deleteRecords);
    expect(w.order.take(2), ['r1', 'r3']);
    expect(w.order, hasLength(3));
  });

  testWidgets('a range stays one in another table with the same records', (t) async {
    final two = changed(on(_four).addView('Other', CollectionViewKind.table)).data;
    final w = CollectionWorld(t, two);
    w.module.showsView(w.id, 'v');
    await w.pump();
    await w.click('r1', 'text');
    await w.key(LogicalKeyboardKey.arrowDown, shift: true);
    w.outsideEdit((c) => c.deleteView('v'));
    await w.settle();
    expect(w.selection, const TableSelection.range(0, 0, 1, 0));
    expect(w.editor.selectedRecords, ['r1', 'r2']);
  });
}
