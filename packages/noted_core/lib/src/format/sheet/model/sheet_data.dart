// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import '../engine/address.dart';
import '../engine/calculation.dart';
import '../engine/source.dart';
import '../engine/value.dart';
import 'json_value.dart';
import 'sheet_cell.dart';
import 'sheet_rows.dart';
import 'sheet_style.dart';

/// One sheet of a box. It never changes; a changed copy shares every chunk of
/// rows it can.
final class Worksheet {
  Worksheet({
    required this.id,
    required this.name,
    this.header = false,
    this.widths = const {},
    this.chunks = const [],
    this.extra = const {},
  });

  /// Fixed for the life of the sheet.
  final String id;

  /// Unique in its box without case.
  final String name;

  /// Whether the first row is a header.
  final bool header;

  /// The set column widths, in page units, by column.
  final Map<int, double> widths;

  /// The rows in chunks of [RowChunk.size]; null for one without a cell.
  final List<RowChunk?> chunks;

  /// Keys this version doesn't know.
  final Map<String, Object?> extra;

  Worksheet copyWith({String? name, bool? header, Map<int, double>? widths, List<RowChunk?>? chunks}) => Worksheet(
    id: id,
    name: name ?? this.name,
    header: header ?? this.header,
    widths: widths ?? this.widths,
    chunks: chunks ?? this.chunks,
    extra: extra,
  );

  /// The stored cells of [row], or null.
  SheetRow? rowAt(int row) {
    final chunk = row ~/ RowChunk.size;
    return chunk < chunks.length ? chunks[chunk]?.rows[row % RowChunk.size] : null;
  }

  SheetCell? cellAt(int row, int column) => rowAt(row)?[column];

  /// Visits the rows with a stored cell from [top] to [bottom]; false ends the
  /// visit.
  void visitRows(int top, int bottom, bool Function(int row, SheetRow cells) visit) {
    final last = math.min(bottom ~/ RowChunk.size, chunks.length - 1);
    for (var at = top ~/ RowChunk.size; at <= last; at++) {
      final chunk = chunks[at];
      if (chunk == null) continue;
      final first = at * RowChunk.size;
      final end = math.min(bottom - first, RowChunk.size - 1);
      for (var i = math.max(top - first, 0); i <= end; i++) {
        final row = chunk.rows[i];
        if (row != null && !visit(first + i, row)) return;
      }
    }
  }

  /// Visits every stored cell.
  void visitStored(void Function(int row, int column, SheetCell cell) visit) => visitRows(0, maxRows - 1, (row, cells) {
    for (var i = 0; i < cells.length; i++) {
      visit(row, cells.columnAt(i), cells.cells[i]);
    }
    return true;
  });

  /// One past the last row with a filled cell.
  late final int usedRows = _last((chunk) => chunk.lastFilled) + 1;

  /// One past the last row with a stored cell, one with only a style included.
  late final int storedRows = _last((chunk) => chunk.lastStored) + 1;

  /// One past the last column with a filled cell.
  late final int usedColumns = chunks.fold(0, (count, chunk) => math.max(count, (chunk?.lastFilledColumn ?? -1) + 1));

  late final int storedColumns = chunks.fold(0, (count, chunk) => math.max(count, (chunk?.lastStoredColumn ?? -1) + 1));

  int _last(int Function(RowChunk chunk) lastOf) {
    for (var at = chunks.length - 1; at >= 0; at--) {
      final last = chunks[at] == null ? -1 : lastOf(chunks[at]!);
      if (last >= 0) return at * RowChunk.size + last;
    }
    return -1;
  }

  /// How many cells are filled.
  late final int filled = chunks.fold(0, (sum, chunk) => sum + (chunk?.filled ?? 0));

  /// At least the UTF-8 bytes of the stored sheet, without the digits of style
  /// indexes.
  late final int bytes = () {
    // {"id":,"name":,"header":true,"cols":{},"rows":[]},
    var bytes = 50 + jsonTextBytes(id) + jsonTextBytes(name) + (extra.isEmpty ? 0 : jsonBytes(extra));
    widths.forEach((column, width) => bytes += 4 + '$column'.length + '${jsonNumber(width)}'.length);
    var blank = false;
    for (final chunk in chunks) {
      // A run of blank chunks and the rows beside it are one number.
      bytes += chunk?.bytes ?? (blank ? 0 : 8);
      blank = chunk == null;
    }
    return bytes;
  }();

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Worksheet &&
          other.id == id &&
          other.name == name &&
          other.header == header &&
          jsonEquals(other.widths, widths) &&
          _sameChunks(other.chunks, chunks) &&
          jsonEquals(other.extra, extra);

  static bool _sameChunks(List<RowChunk?> a, List<RowChunk?> b) {
    if (a.length != b.length) return false;
    for (var at = 0; at < a.length; at++) {
      final one = a[at], other = b[at];
      if (identical(one, other)) continue;
      if (one == null || other == null) return false;
      for (var i = 0; i < RowChunk.size; i++) {
        if (one.rows[i] != other.rows[i]) return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(id, name, header, filled);
}

/// The content of a Sheet box. It never changes, and it serves the formula
/// engine its cells without a copy.
final class SheetData implements SheetSource {
  SheetData(this.sheets, {this.extra = const {}, this.keptStyles = const []});

  /// At least one, in tab order.
  final List<Worksheet> sheets;

  /// Keys this version doesn't know.
  final Map<String, Object?> extra;

  /// The stored styles that hold something this version doesn't know. They are
  /// written back even when no cell uses them.
  final List<SheetStyle> keptStyles;

  SheetData withSheets(List<Worksheet> sheets) =>
      SheetData(List.unmodifiable(sheets), extra: extra, keptStyles: keptStyles);

  /// This box with [sheet] in the place of the one with its id.
  SheetData withSheet(Worksheet sheet) => withSheets([for (final old in sheets) old.id == sheet.id ? sheet : old]);

  /// The position of the sheet with [id], or -1.
  int indexOf(String id) => sheets.indexWhere((sheet) => sheet.id == id);

  SheetCell? cell(CellAddress at) => sheets[at.sheet].cellAt(at.row, at.column);

  /// Filled cells, all sheets together.
  late final int filled = sheets.fold(0, (sum, sheet) => sum + sheet.filled);

  /// A hash over every cell, which [hashCode] isn't: equal data have the same,
  /// and other data as good as never. For this session only. Only chunks that
  /// are new since the last one are looked into.
  late final int digest = Object.hashAll([
    for (final sheet in sheets) ...[sheet.id, sheet.name, sheet.header, for (final chunk in sheet.chunks) chunk?.digest],
  ]);

  Iterable<RowChunk> get _chunks => sheets.expand((sheet) => sheet.chunks).nonNulls;

  /// Every style there is, the unused [keptStyles] included.
  late final Set<SheetStyle> styles = {for (final chunk in _chunks) ...chunk.styles, ...keptStyles};

  /// At least the UTF-8 bytes of the encoded data. Only chunks that are new
  /// since the last estimate are looked into.
  late final int estimatedBytes = () {
    // {"v":1,"styles":[],"sheets":[]}
    var bytes = 40 + (extra.isEmpty ? 0 : jsonBytes(extra));
    for (final style in styles) {
      bytes += style.bytes + 1;
    }
    for (final sheet in sheets) {
      bytes += sheet.bytes;
    }
    var styled = 0, unknown = 0;
    for (final chunk in _chunks) {
      styled += chunk.styled;
      unknown += chunk.unknownStyled;
    }
    // A cell with an unknown style index can cost an empty style.
    return bytes + styled * '${styles.length + unknown}'.length + unknown * 3;
  }();

  /// How many single cells were read and cells visited, all boxes together,
  /// for the tests that count reads.
  static int reads = 0;

  @override
  int get sheetCount => sheets.length;

  @override
  String sheetName(int sheet) => sheets[sheet].name;

  @override
  int rowCount(int sheet) => sheets[sheet].usedRows;

  @override
  CellContent? cellAt(int sheet, int row, int column) {
    reads++;
    return sheets[sheet].cellAt(row, column)?.engineContent;
  }

  @override
  void visitCells(
    int sheet, {
    required int top,
    required int left,
    required int bottom,
    required int right,
    required CellVisitor visit,
  }) {
    sheets[sheet].visitRows(top, bottom, (row, cells) {
      for (var i = cells.firstAt(left); i < cells.length; i++) {
        final column = cells.columnAt(i);
        if (column > right) break;
        final content = cells.cells[i].engineContent;
        if (content == null) continue;
        reads++;
        if (!visit(row, column, content)) return false;
      }
      return true;
    });
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! SheetData || other.sheets.length != sheets.length || !jsonEquals(other.extra, extra)) return false;
    for (var i = 0; i < sheets.length; i++) {
      if (other.sheets[i] != sheets[i]) return false;
    }
    return _unusedStyles.length == other._unusedStyles.length && _unusedStyles.containsAll(other._unusedStyles);
  }

  Set<SheetStyle> get _unusedStyles => {...keptStyles}..removeAll(_chunks.expand((chunk) => chunk.styles));

  @override
  int get hashCode => Object.hash(sheets.length, filled, sheets.first);
}

/// The cells whose content differs between two versions of a box, for
/// [SheetCalculation.changed]. Null when the sheets themselves differ, so
/// everything has to be calculated. Shared chunks aren't looked into.
List<CellAddress>? changedCells(SheetData before, SheetData after) {
  if (before.sheets.length != after.sheets.length) return null;
  for (var i = 0; i < before.sheets.length; i++) {
    if (before.sheets[i].id != after.sheets[i].id || before.sheets[i].name != after.sheets[i].name) return null;
  }
  final changed = <CellAddress>[];
  for (var sheet = 0; sheet < before.sheets.length; sheet++) {
    final old = before.sheets[sheet].chunks, now = after.sheets[sheet].chunks;
    for (var at = 0; at < math.max(old.length, now.length); at++) {
      final a = at < old.length ? old[at] : null, b = at < now.length ? now[at] : null;
      if (identical(a, b)) continue;
      for (var i = 0; i < RowChunk.size; i++) {
        final one = a?.rows[i], other = b?.rows[i];
        if (identical(one, other)) continue;
        for (final column in {
          for (var c = 0; c < (one?.length ?? 0); c++) one!.columnAt(c),
          for (var c = 0; c < (other?.length ?? 0); c++) other!.columnAt(c),
        }) {
          if (one?[column]?.engineContent != other?[column]?.engineContent) {
            changed.add(CellAddress(sheet, at * RowChunk.size + i, column));
          }
        }
      }
    }
  }
  return changed;
}
