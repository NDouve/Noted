// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The first column, which holds the record's name, stays while the others
// scroll under it.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'collection_ui_support.dart';
import 'model_test_support.dart';

void main() {
  testWidgets('the name column stays at the far end of 60 fields, and can be clicked', (t) async {
    final w = CollectionWorld(
      t,
      box(
        {
          'r0': {'f0': 1, 'f58': 58, 'f59': 59},
          'r1': {'f0': 2},
        },
        fields: [
          for (var i = 0; i < 60; i++) {'id': 'f$i', 'name': 'Field $i', 'type': 'number'},
        ],
      ),
    );
    await w.pump();
    final before = w.place('r0', 'f0');
    await w.clickAt(w.place('r0', 'f1'));
    await w.wheel(before, const Offset(100000, 0));
    final table = w.table.window;
    expect(table.scroll.dx, greaterThan(1000));
    expect(table.shows(0, 0), isTrue);
    expect(table.shows(0, 59), isTrue);
    expect(w.place('r0', 'f0'), before);
    expect(find.text('Field 0'), findsOneWidget);
    expect(find.byKey(const ValueKey('collection-cell-r0-f0')), findsOneWidget);
    await w.clickAt(before);
    expect(w.active, 'r0.f0');
    expect(w.table.window.scroll.dx, table.scroll.dx, reason: 'selecting it moves nothing');
    // A column under it is brought out beside it, not behind it.
    await w.clickAt(w.place('r0', 'f59'));
    w.editor.select(w.selection.to(0, 59), show: false);
    await w.clickAt(before);
    expect(w.active, 'r0.f0');
  });

  testWidgets('a column selected from under the name column comes out beside it', (t) async {
    final w = CollectionWorld(
      t,
      box(
        {
          'r0': {'f0': 1},
        },
        fields: [
          for (var i = 0; i < 20; i++) {'id': 'f$i', 'name': 'Field $i', 'type': 'number'},
        ],
      ),
    );
    await w.pump();
    await w.wheel(w.place('r0', 'f0'), const Offset(100000, 0));
    final table = w.table.window;
    final shown = table.showing(0, 3);
    expect(shown.dx, table.geometry.left(3) - table.geometry.widthOf(0));
    expect(table.showing(0, 0).dx, table.scroll.dx);
  });
}
