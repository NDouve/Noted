// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

import '../engine/address.dart';
import 'sheet_cell.dart';
import 'sheet_data.dart';
import 'sheet_rows.dart';

/// A Sheet box's undoable change: small steps applied in order. Its inverse
/// holds only what the steps replaced.
final class SheetEdit implements BoxEdit {
  const SheetEdit(this.steps);

  final List<SheetStep> steps;

  @override
  (Object?, BoxEdit) apply(Object? data) => applyTo(data! as SheetData);

  (SheetData, SheetEdit) applyTo(SheetData data) {
    var next = data;
    final undo = <SheetStep>[];
    for (final step in steps) {
      final applied = step.apply(next);
      // Page history refuses a step over an outside change (0204), so this
      // isn't reached in practice; the data is left as it is.
      if (applied == null) return (data, const SheetEdit([]));
      next = applied.$1;
      undo.add(applied.$2);
    }
    return (next, SheetEdit(List.unmodifiable(undo.reversed)));
  }
}

/// One step of a [SheetEdit]. Formulas elsewhere don't follow it: the edit
/// has steps of its own for them.
sealed class SheetStep {
  const SheetStep();

  /// The changed data and the step back; null when its sheet is gone.
  (SheetData, SheetStep)? apply(SheetData data);
}

/// A step inside one sheet.
sealed class _InSheet extends SheetStep {
  const _InSheet(this.sheet);

  /// The sheet's id.
  final String sheet;

  @override
  (SheetData, SheetStep)? apply(SheetData data) {
    final at = data.indexOf(sheet);
    if (at < 0) return null;
    final (changed, undo) = change(data.sheets[at]);
    return (data.withSheet(changed), undo);
  }

  (Worksheet, SheetStep) change(Worksheet old);
}

/// Puts cells by [placeOf]; a null takes one away.
final class PutCells extends _InSheet {
  const PutCells(super.sheet, this.cells);

  final Map<int, SheetCell?> cells;

  @override
  (Worksheet, SheetStep) change(Worksheet old) => (
    old.copyWith(chunks: ChunkBuilder.change(old.chunks, cells)),
    PutCells(sheet, {for (final place in cells.keys) place: old.cellAt(rowOf(place), columnOf(place))}),
  );
}

/// Takes [remove] rows out at row [at] and puts [insert] in, with [rows] in
/// them.
final class SpliceRows extends _InSheet {
  const SpliceRows(super.sheet, this.at, {this.remove = 0, this.insert = 0, this.rows = const {}});

  final int at;
  final int remove;
  final int insert;

  /// The cells of the new rows, by their row in the sheet, in order.
  final Map<int, SheetRow> rows;

  @override
  (Worksheet, SheetStep) change(Worksheet old) {
    final kept = at ~/ RowChunk.size;
    final builder = ChunkBuilder()..takeOver(old.chunks, kept);
    bool add(int row, SheetRow cells) {
      builder.add(row, cells);
      return true;
    }

    old.visitRows(kept * RowChunk.size, at - 1, add);
    rows.forEach(add);
    old.visitRows(at + remove, maxRows - 1, (row, cells) => add(row - remove + insert, cells));
    final removed = <int, SheetRow>{};
    old.visitRows(at, at + remove - 1, (row, cells) {
      removed[row] = cells;
      return true;
    });
    return (
      old.copyWith(chunks: builder.finish()),
      SpliceRows(sheet, at, remove: insert, insert: remove, rows: removed),
    );
  }
}

/// Takes [remove] columns out at column [at] and puts [insert] in, with
/// [cells] in them.
final class SpliceColumns extends _InSheet {
  const SpliceColumns(super.sheet, this.at, {this.remove = 0, this.insert = 0, this.cells = const {}, this.widths});

  final int at;
  final int remove;
  final int insert;

  /// The cells of the new columns, by row.
  final Map<int, SheetRow> cells;

  /// Every width afterwards; null to move the ones there are.
  final Map<int, double>? widths;

  @override
  (Worksheet, SheetStep) change(Worksheet old) {
    final removed = <int, SheetRow>{};
    final builder = ChunkBuilder();
    // Rows that have cells now, and rows that only get some.
    final rows = <int>{};
    old.visitRows(0, maxRows - 1, (row, _) => rows.add(row) || true);
    final all = cells.keys.every(rows.contains) ? rows : ({...rows, ...cells.keys}.toList()..sort());
    for (final row in all) {
      final before = old.rowAt(row);
      if (remove > 0) {
        final gone = before?.part(at, at + remove - 1);
        if (gone != null) removed[row] = gone;
      }
      final parts = [
        before?.part(0, at - 1),
        cells[row],
        before?.part(at + remove, maxColumns - 1, insert - remove),
      ].nonNulls.toList();
      final joined = parts.length == 1
          ? parts.single
          : SheetRow.of(
              [
                for (final part in parts)
                  for (var i = 0; i < part.length; i++) part.columnAt(i),
              ],
              [for (final part in parts) ...part.cells],
            );
      if (joined != null) builder.add(row, joined);
    }
    final moved =
        widths ??
        {
          for (final MapEntry(key: column, value: width) in old.widths.entries)
            if (column < at)
              column: width
            else if (column >= at + remove && column - remove + insert < maxColumns)
              column - remove + insert: width,
        };
    return (
      old.copyWith(chunks: builder.finish(), widths: Map.unmodifiable(moved)),
      SpliceColumns(sheet, at, remove: insert, insert: remove, cells: removed, widths: old.widths),
    );
  }
}

/// Sets the parts of a sheet that aren't cells; a null leaves one as it is.
final class SetSheet extends _InSheet {
  const SetSheet(super.sheet, {this.name, this.header, this.widths});

  final String? name;
  final bool? header;

  /// Every width afterwards.
  final Map<int, double>? widths;

  @override
  (Worksheet, SheetStep) change(Worksheet old) => (
    old.copyWith(name: name, header: header, widths: widths),
    SetSheet(
      sheet,
      name: name == null ? null : old.name,
      header: header == null ? null : old.header,
      widths: widths == null ? null : old.widths,
    ),
  );
}

/// Puts a sheet at a place in the tab order.
final class PutSheet extends SheetStep {
  const PutSheet(this.at, this.sheet);

  final int at;
  final Worksheet sheet;

  @override
  (SheetData, SheetStep)? apply(SheetData data) {
    if (at > data.sheets.length || data.indexOf(sheet.id) >= 0) return null;
    return (data.withSheets([...data.sheets]..insert(at, sheet)), TakeSheet(sheet.id));
  }
}

final class TakeSheet extends SheetStep {
  const TakeSheet(this.sheet);

  final String sheet;

  @override
  (SheetData, SheetStep)? apply(SheetData data) {
    final at = data.indexOf(sheet);
    if (at < 0 || data.sheets.length == 1) return null;
    return (data.withSheets([...data.sheets]..removeAt(at)), PutSheet(at, data.sheets[at]));
  }
}

/// Moves a sheet to place [to] in the tab order.
final class MoveSheet extends SheetStep {
  const MoveSheet(this.sheet, this.to);

  final String sheet;
  final int to;

  @override
  (SheetData, SheetStep)? apply(SheetData data) {
    final at = data.indexOf(sheet);
    if (at < 0 || to >= data.sheets.length) return null;
    final sheets = [...data.sheets];
    sheets.insert(to, sheets.removeAt(at));
    return (data.withSheets(sheets), MoveSheet(sheet, at));
  }
}
