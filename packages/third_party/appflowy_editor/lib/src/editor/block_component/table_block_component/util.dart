import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:collection/collection.dart';

Node? getCellNode(Node tableNode, int col, int row) {
  bool matches(Node n) {
    final attributes = n.attributes;

    return attributes[TableCellBlockKeys.colPosition] == col &&
        attributes[TableCellBlockKeys.rowPosition] == row;
  }

  // Noted patch: cells are stored column by column, so look there first; the
  // search below is for a table in another order.
  final rowsLen = tableNode.attributes[TableBlockKeys.rowsLen];
  if (rowsLen is int && row >= 0 && row < rowsLen) {
    final cell = tableNode.childAtIndexOrNull(col * rowsLen + row);
    if (cell != null && matches(cell)) {
      return cell;
    }
  }

  return tableNode.children.firstWhereOrNull(matches);
}

/// Noted patch: the cells of [tableNode] by (column, row), in one pass. A
/// place with more than one cell lists them all.
Map<(Object?, Object?), List<Node>> cellNodesByPosition(Node tableNode) {
  final cells = <(Object?, Object?), List<Node>>{};
  for (final n in tableNode.children) {
    final attributes = n.attributes;
    cells.putIfAbsent(
      (
        attributes[TableCellBlockKeys.colPosition],
        attributes[TableCellBlockKeys.rowPosition],
      ),
      () => [],
    ).add(n);
  }

  return cells;
}

extension TableCellNodeDynamicExtension on dynamic {
  double toDouble({double defaultValue = 0.0}) {
    if (this is int) {
      return this.toDouble();
    } else if (this is double) {
      return this;
    } else {
      return double.tryParse(toString()) ?? defaultValue;
    }
  }
}

extension TableCellNodeAttributesExtension on Node {
  double get cellWidth {
    assert(type == TableCellBlockKeys.type);

    return attributes[TableCellBlockKeys.width]?.toDouble() ??
        TableDefaults.colWidth;
  }

  double get cellHeight {
    assert(type == TableCellBlockKeys.type);

    return attributes[TableCellBlockKeys.height]?.toDouble() ??
        TableDefaults.rowHeight;
  }

  double get colHeight {
    assert(type == TableBlockKeys.type);

    return attributes[TableBlockKeys.colsHeight]?.toDouble() ??
        TableDefaults.rowHeight;
  }
}
