// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The work of opening a table without measured sizes (an imported one) grows
// with its cells, not faster (M-5). Counted, never timed: the reads of the
// cells' data and the changes applied to the document.

import 'dart:collection';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

int _reads = 0;

/// A cell's attributes that count how often they are read. [Node.attributes]
/// copies them, so each read lists the keys once.
class _CountedAttributes extends MapBase<String, dynamic> {
  _CountedAttributes(this._values);

  final Map<String, dynamic> _values;

  @override
  Iterable<String> get keys {
    _reads++;
    return _values.keys;
  }

  @override
  dynamic operator [](Object? key) => _values[key];

  @override
  void operator []=(String key, dynamic value) => _values[key] = value;

  @override
  void clear() => _values.clear();

  @override
  dynamic remove(Object? key) => _values.remove(key);
}

Node _table(int rows, int cols, {double height = 40, bool byRow = false}) {
  Node cell(int col, int row) => Node(
    type: TableCellBlockKeys.type,
    attributes: _CountedAttributes({
      TableCellBlockKeys.colPosition: col,
      TableCellBlockKeys.rowPosition: row,
      TableCellBlockKeys.height: height,
      TableCellBlockKeys.width: 80.0,
    }),
    children: [paragraphNode(text: 'r$row c$col')],
  );
  return Node(
    type: TableBlockKeys.type,
    attributes: {
      TableBlockKeys.colsLen: cols,
      TableBlockKeys.rowsLen: rows,
      TableBlockKeys.colDefaultWidth: 80.0,
      TableBlockKeys.rowDefaultHeight: 40.0,
      TableBlockKeys.colMinimumWidth: 40.0,
    },
    children: [
      if (byRow)
        for (var r = 0; r < rows; r++)
          for (var c = 0; c < cols; c++) cell(c, r)
      else
        for (var c = 0; c < cols; c++)
          for (var r = 0; r < rows; r++) cell(c, r),
    ],
  );
}

typedef _Opened = ({Node table, int reads, int changes});

void main() {
  Future<_Opened> open(WidgetTester t, Node table) async {
    t.view.physicalSize = const Size(1600, 1200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final editor = EditorState(
      document: Document(root: pageNode(children: [table])),
    );
    addTearDown(editor.dispose);
    var changes = 0;
    editor.transactionStream.listen((value) {
      if (value.$1 == TransactionTime.after) changes++;
    });
    _reads = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AppFlowyEditor(key: UniqueKey(), editorState: editor)),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    return (table: table, reads: _reads, changes: changes);
  }

  // The height the editor finds for a row of one line.
  Future<double> measured(WidgetTester t) async {
    final one = await open(t, _table(1, 1));
    return one.table.children.first.attributes[TableCellBlockKeys.height] as double;
  }

  testWidgets('each cell is read as often in a table four times as large', (t) async {
    // Rows that already have their height: the counted attributes stay.
    final height = await measured(t);
    Future<double> perCell(int rows, int cols) async =>
        (await open(t, _table(rows, cols, height: height))).reads / (rows * cols);

    final small = await perCell(6, 5);
    expect(small, greaterThan(0));
    for (final (rows, cols) in [(12, 5), (24, 5), (6, 10), (6, 20)]) {
      expect(
        await perCell(rows, cols),
        lessThanOrEqualTo(small * 1.1),
        reason: '$rows rows of $cols cells; $small reads a cell in 6 rows of 5',
      );
    }
  });

  testWidgets('measuring a table is one change, whatever its rows', (t) async {
    for (final rows in [3, 12]) {
      final opened = await open(t, _table(rows, 3));
      expect(opened.changes, 1, reason: '$rows rows');
      final height = opened.table.children.first.attributes[TableCellBlockKeys.height] as double;
      expect(height, isNot(40));
      expect(
        opened.table.children.map((c) => c.attributes[TableCellBlockKeys.height]).toSet(),
        {height},
      );
      final border = TableDefaults.borderWidth;
      expect(
        opened.table.attributes[TableBlockKeys.colsHeight],
        rows * (height + border) + border,
      );
    }
  });

  testWidgets('a table stored row by row is measured the same', (t) async {
    final byColumn = await open(t, _table(4, 3));
    final byRow = await open(t, _table(4, 3, byRow: true));
    expect(byRow.changes, 1);
    expect(
      byRow.table.attributes[TableBlockKeys.colsHeight],
      byColumn.table.attributes[TableBlockKeys.colsHeight],
    );
  });

  // Pin: so it was before the handle's place was worked out only when seen.
  testWidgets("pin: a row's handle is at the left of the table for every column", (t) async {
    await open(t, _table(2, 3));
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    final lefts = <double>{};
    for (var col = 0; col < 3; col++) {
      await mouse.moveTo(t.getCenter(find.text('r1 c$col', findRichText: true)));
      await t.pump();
      // The row's handle and the column's; the row's is the one further left.
      final cards = find.byType(Card).evaluate().map((e) => t.getTopLeft(find.byWidget(e.widget)).dx);
      lefts.add(cards.reduce((a, b) => a < b ? a : b).roundToDouble());
    }
    expect(lefts, hasLength(1));
  });

  // Pin: so it was when a path was searched for.
  test('pin: a node knows its place after its siblings changed', () {
    final page = pageNode(children: [for (var i = 0; i < 4; i++) paragraphNode(text: '$i')]);
    final nodes = [...page.children];
    expect([for (final n in nodes) n.path], [[0], [1], [2], [3]]);
    page.insert(paragraphNode(text: 'new'), index: 0);
    expect([for (final n in nodes) n.path], [[1], [2], [3], [4]]);
    nodes[1].unlink();
    expect([nodes[0].path, nodes[2].path, nodes[3].path], [[1], [2], [3]]);
    page.insert(nodes[1]);
    expect(nodes[1].path, [4]);
  });
}
