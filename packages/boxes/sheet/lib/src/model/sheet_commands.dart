// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:noted_core/noted_core.dart' show newId;

import '../engine/address.dart';
import '../engine/limits.dart';
import '../engine/rewrite.dart';
import '../engine/text.dart';
import '../engine/value.dart';
import 'cell_text.dart';
import 'encoded_size.dart';
import 'sheet_cell.dart';
import 'sheet_clip.dart';
import 'sheet_data.dart';
import 'sheet_edit.dart';
import 'sheet_limits.dart';
import 'sheet_names.dart';
import 'sheet_rows.dart';
import 'sheet_style.dart';
import 'typed_input.dart';

/// What a command came to.
sealed class SheetOutcome {
  const SheetOutcome();
}

/// The changed box and the edit that takes the change back: one undo step.
final class SheetChanged extends SheetOutcome {
  const SheetChanged(this.data, this.undo, {this.at});

  final SheetData data;
  final SheetEdit undo;

  /// Where a commit went, and the first cell of a new sheet.
  final CellAddress? at;
}

/// There was nothing to change.
final class SheetUnchanged extends SheetOutcome {
  const SheetUnchanged();
}

/// Nothing was changed, because of a limit or a rule.
final class SheetRefused extends SheetOutcome {
  const SheetRefused(this.reason, this.limits);

  final SheetRefusalReason reason;
  final SheetLimits limits;

  /// The notice for the user, naming the limit.
  String get message => refusalMessage(reason, limits);
}

/// The commands on one version of a box. Each gives a whole change or none;
/// [data] stays as it is.
///
/// A sheet in a [CellAddress] or a [CellRange] is its position in [data].
final class SheetCommands {
  const SheetCommands(this.data, {this.limits = const SheetLimits()});

  final SheetData data;
  final SheetLimits limits;

  SheetRefused _refused(SheetRefusalReason reason) => SheetRefused(reason, limits);

  /// Applies [steps] unless the box would grow past a cap. A box already past
  /// one can change as long as it doesn't grow.
  SheetOutcome _apply(List<SheetStep> steps, {bool forced = false, CellAddress? at}) {
    final (after, undo) = SheetEdit(steps).applyTo(data);
    if (!forced) {
      final reason = overCap(data, after, limits);
      if (reason != null) return _refused(reason);
    }
    return SheetChanged(after, undo, at: at);
  }

  SheetOutcome _put(int sheet, Map<int, SheetCell?> cells, {bool forced = false, CellAddress? at}) =>
      cells.isEmpty ? const SheetUnchanged() : _apply([PutCells(data.sheets[sheet].id, cells)], forced: forced, at: at);

  // Cells

  /// Writes a typed [text] to the cell at [at]. The cell's style stays, and its
  /// unknown keys unless the text empties it.
  ///
  /// A [forced] commit is one the host asks for (a page switch, an exit, a
  /// lock): it takes the box over a cap before it loses a text.
  ///
  /// [edited] says the text was made from the cell's own, not typed anew: a
  /// number with more than 15 digits stays a number then, unless it is a plain
  /// run of digits, such as an account number.
  SheetOutcome commitText(CellAddress at, String text, {bool forced = false, bool edited = false}) {
    final old = data.cell(at);
    if (text == editTextOf(old)) return const SheetUnchanged();
    final read = readTyped(text, long: edited && isLongNumber(old));
    if (!forced) {
      if (_overLength(read.content, old?.content) case final reason?) return _refused(reason);
    }
    return _put(at.sheet, {placeOf(at.row, at.column): _typed(old, read)}, forced: forced, at: at);
  }

  static SheetCell? _typed(SheetCell? old, TypedInput read) {
    final cell = SheetCell.of(
      content: read.content,
      style: old?.style,
      unknownStyle: old?.unknownStyle,
      extra: read.content == null ? const {} : old?.extra ?? const {},
    );
    if (read.format == null || (old?.style?.json.containsKey('n') ?? false)) return cell;
    return cell!.withStyle(styleWithFormat(old?.style, read.format));
  }

  /// Why [content] is too long for a cell that held [old], or null. A cell
  /// already over can change as long as it doesn't grow.
  SheetRefusalReason? _overLength(CellContent? content, CellContent? old) {
    if (content is FormulaContent) {
      final length = content.source.length;
      final before = old is FormulaContent ? old.source.length : 0;
      return length > FormulaLimits.formulaLength && length > before ? SheetRefusalReason.formulaTooLong : null;
    }
    if (content is! TextValue || content.value.length <= limits.textLength) return null;
    return old is TextValue && old.value.length >= content.value.length ? null : SheetRefusalReason.textTooLong;
  }

  /// Empties the cells of [range], unknown keys included. Styles stay.
  SheetOutcome clear(CellRange range) {
    final cells = <int, SheetCell?>{};
    _visit(range, (row, column, cell) {
      if (!cell.isFilled) return;
      cells[placeOf(row, column)] = SheetCell.of(style: cell.style, unknownStyle: cell.unknownStyle);
    });
    return _put(range.sheet, cells);
  }

  void _visit(CellRange range, void Function(int row, int column, SheetCell cell) visit) {
    data.sheets[range.sheet].visitRows(range.top, range.bottom, (row, cells) {
      for (var i = cells.firstAt(range.left); i < cells.length && cells.columnAt(i) <= range.right; i++) {
        visit(row, cells.columnAt(i), cells.cells[i]);
      }
      return true;
    });
  }

  // Styles

  SheetOutcome setBold(CellRange range, {required bool bold}) => _restyle(range, (style) => styleWithBold(style, bold));

  /// Null aligns each cell by its value.
  SheetOutcome setAlignment(CellRange range, SheetAlignment? alignment) =>
      _restyle(range, (style) => styleWithAlignment(style, alignment));

  /// Null is the general format.
  SheetOutcome setFormat(CellRange range, SheetNumberFormat? format) =>
      _restyle(range, (style) => styleWithFormat(style, format));

  /// Whole columns and rows are styled as far as the sheet has cells.
  SheetOutcome _restyle(CellRange range, SheetStyle? Function(SheetStyle? style) change) {
    final sheet = data.sheets[range.sheet];
    final bottom = range.bottom == maxRows - 1 ? math.min(range.bottom, sheet.storedRows - 1) : range.bottom;
    final right = range.right == maxColumns - 1 ? math.min(range.right, sheet.storedColumns - 1) : range.right;
    if ((bottom - range.top + 1) * (right - range.left + 1) > limits.cells) {
      return _refused(SheetRefusalReason.selectionTooLarge);
    }
    // One object for each new style.
    final styles = <SheetStyle?, SheetStyle?>{};
    final cells = <int, SheetCell?>{};
    for (var row = range.top; row <= bottom; row++) {
      final stored = sheet.rowAt(row);
      for (var column = range.left; column <= right; column++) {
        final old = stored?[column];
        final style = styles.putIfAbsent(old?.style, () => change(old?.style));
        if (style == old?.style) continue;
        cells[placeOf(row, column)] = old == null ? SheetCell.of(style: style) : old.withStyle(style);
      }
    }
    return _put(range.sheet, cells);
  }

  // Rows, columns and sheets

  SheetOutcome insertRows(int sheet, int at, int count) {
    final target = data.sheets[sheet];
    if (at + count > maxRows || (target.storedRows > at && target.storedRows + count > maxRows)) {
      return _refused(SheetRefusalReason.outsideSheet);
    }
    return _restructure(
      [SpliceRows(target.id, at, insert: count)],
      RowsInserted(target.name, at, count),
      (from, row, column) => (from == sheet && row >= at ? row + count : row, column),
    );
  }

  SheetOutcome deleteRows(int sheet, int at, int count) {
    final target = data.sheets[sheet];
    return _restructure(
      [SpliceRows(target.id, at, remove: math.min(count, maxRows - at))],
      RowsDeleted(target.name, at, count),
      (from, row, column) =>
          from != sheet || row < at ? (row, column) : (row < at + count ? null : (row - count, column)),
    );
  }

  SheetOutcome insertColumns(int sheet, int at, int count) {
    final target = data.sheets[sheet];
    if (at + count > maxColumns || (target.storedColumns > at && target.storedColumns + count > maxColumns)) {
      return _refused(SheetRefusalReason.outsideSheet);
    }
    return _restructure(
      [SpliceColumns(target.id, at, insert: count)],
      ColumnsInserted(target.name, at, count),
      (from, row, column) => (row, from == sheet && column >= at ? column + count : column),
    );
  }

  SheetOutcome deleteColumns(int sheet, int at, int count) {
    final target = data.sheets[sheet];
    return _restructure(
      [SpliceColumns(target.id, at, remove: math.min(count, maxColumns - at))],
      ColumnsDeleted(target.name, at, count),
      (from, row, column) =>
          from != sheet || column < at ? (row, column) : (column < at + count ? null : (row, column - count)),
    );
  }

  /// Adds a blank sheet at place [at], or last.
  SheetOutcome addSheet({String? name, int? at}) {
    final names = data.sheets.map((sheet) => sheet.name);
    if (name != null) {
      if (_nameProblem(name) case final reason?) return _refused(reason);
    }
    final place = at ?? data.sheets.length;
    return _apply([
      PutSheet(place, Worksheet(id: newId(), name: name ?? nextSheetName(names))),
    ], at: CellAddress(place, 0, 0));
  }

  SheetOutcome deleteSheet(int sheet) {
    if (data.sheets.length == 1) return _refused(SheetRefusalReason.lastSheet);
    final target = data.sheets[sheet];
    return _restructure(
      [TakeSheet(target.id)],
      SheetDeleted(target.name),
      (from, row, column) => from == sheet ? null : (row, column),
    );
  }

  /// Renames a sheet, and it in every formula.
  SheetOutcome renameSheet(int sheet, String name) {
    final target = data.sheets[sheet];
    if (name == target.name) return const SheetUnchanged();
    if (_nameProblem(name, except: sheet) case final reason?) return _refused(reason);
    return _restructure(
      [SetSheet(target.id, name: name)],
      SheetRenamed(target.name, name),
      (from, row, column) => (row, column),
    );
  }

  SheetRefusalReason? _nameProblem(String name, {int? except}) {
    if (!isSheetName(name)) return SheetRefusalReason.badName;
    for (final (i, sheet) in data.sheets.indexed) {
      if (i != except && sameSheetName(sheet.name, name)) return SheetRefusalReason.nameTaken;
    }
    return null;
  }

  /// Moves a sheet to place [to] in the tab order.
  SheetOutcome moveSheet(int sheet, int to) =>
      sheet == to ? const SheetUnchanged() : _apply([MoveSheet(data.sheets[sheet].id, to)]);

  SheetOutcome setHeader(int sheet, {required bool header}) => data.sheets[sheet].header == header
      ? const SheetUnchanged()
      : _apply([SetSheet(data.sheets[sheet].id, header: header)]);

  /// Sets column widths; a null gives a column the default one again.
  SheetOutcome setWidths(int sheet, Map<int, double?> widths) {
    final target = data.sheets[sheet];
    final all = {...target.widths};
    widths.forEach((column, width) => width == null ? all.remove(column) : all[column] = width);
    final same = all.length == target.widths.length && all.entries.every((e) => target.widths[e.key] == e.value);
    return same ? const SheetUnchanged() : _apply([SetSheet(target.id, widths: Map.unmodifiable(all))]);
  }

  /// [steps] and the formulas that follow [edit], in one change. [moved] gives
  /// the new place of a cell, or null for one that goes.
  SheetOutcome _restructure(
    List<SheetStep> steps,
    ReferenceEdit edit,
    (int, int)? Function(int sheet, int row, int column) moved,
  ) {
    var tooLong = false;
    final rewrites = <SheetStep>[];
    for (final (i, sheet) in data.sheets.indexed) {
      final cells = <int, SheetCell?>{};
      sheet.visitStored((row, column, cell) {
        if (cell.content case FormulaContent(:final source)) {
          final place = moved(i, row, column);
          if (place == null) return;
          final rewritten = rewriteFormula(source, edit, home: sheet.name);
          if (rewritten == source) return;
          tooLong |= rewritten.length > FormulaLimits.formulaLength && rewritten.length > source.length;
          cells[placeOf(place.$1, place.$2)] = cell.withRewritten(rewritten);
        }
      });
      if (cells.isNotEmpty) rewrites.add(PutCells(sheet.id, cells));
    }
    return tooLong ? _refused(SheetRefusalReason.formulaTooLong) : _apply([...steps, ...rewrites]);
  }

  // Copies

  /// A copy of [source], [rows] down and [columns] to the right, with its style
  /// and unknown keys. It takes the place of all the target cell holds.
  static SheetCell? _copy(SheetCell source, int rows, int columns) {
    final content = switch (source.content) {
      FormulaContent(:final source) => FormulaContent(offsetFormula(source, rows, columns)),
      final other => other,
    };
    return SheetCell.of(
      content: content,
      style: source.style,
      unknownStyle: source.unknownStyle,
      // Another formula has another value.
      cached: content == source.content ? source.cached : null,
      extra: source.extra,
    );
  }

  /// Copies the first row of [range] into its other rows, formulas offset.
  SheetOutcome fillDown(CellRange range) => _fill(range, down: true);

  /// Copies the first column of [range] into its other columns.
  SheetOutcome fillRight(CellRange range) => _fill(range, down: false);

  SheetOutcome _fill(CellRange range, {required bool down}) {
    final sheet = data.sheets[range.sheet];
    // Whole columns and rows are filled as far as the sheet has cells.
    final bottom = range.bottom == maxRows - 1 ? math.min(range.bottom, sheet.storedRows - 1) : range.bottom;
    final right = range.right == maxColumns - 1 ? math.min(range.right, sheet.storedColumns - 1) : range.right;
    final sources = <int, SheetCell>{};
    _visit(
      down
          ? CellRange(range.sheet, range.top, range.left, range.top, right)
          : CellRange(range.sheet, range.top, range.left, bottom, range.left),
      (row, column, cell) => sources[down ? column : row] = cell,
    );
    final copies = down ? bottom - range.top : right - range.left;
    if (copies <= 0) return const SheetUnchanged();
    if (sources.length * copies > limits.cells) return _refused(SheetRefusalReason.tooManyCells);
    final cells = <int, SheetCell?>{};
    // Blank sources clear what is there.
    _visit(CellRange(range.sheet, range.top, range.left, bottom, right), (row, column, cell) {
      final isSource = down ? row == range.top : column == range.left;
      if (isSource || sources.containsKey(down ? column : row)) return;
      cells[placeOf(row, column)] = null;
    });
    // The copies alone can be over the cap many times: the box they would make
    // is never built.
    var copied = 0;
    late final now = encodedBytes(data);
    for (final MapEntry(key: line, value: source) in sources.entries) {
      for (var by = 1; by <= copies; by++) {
        final row = down ? range.top + by : line, column = down ? line : range.left + by;
        final old = sheet.cellAt(row, column);
        final copy = _copy(source, down ? by : 0, down ? 0 : by);
        if (_overLength(copy?.content, old?.content) case final reason?) return _refused(reason);
        copied += copy?.bytes ?? 0;
        if (copied > limits.encodedBytes && copied > now) return _refused(SheetRefusalReason.tooLarge);
        if (copy != old) cells[placeOf(row, column)] = copy;
      }
    }
    return _put(range.sheet, cells);
  }

  /// Puts copied cells at [at]: values, styles, and formulas offset. Cut cells
  /// are moved instead ([SheetClip.movesIn]).
  SheetOutcome pasteClip(SheetClip clip, CellAddress at) {
    if (at.row + clip.rows > maxRows || at.column + clip.columns > maxColumns) {
      return _refused(SheetRefusalReason.outsideSheet);
    }
    if (clip.movesIn(data)) return _moveClip(clip, at);
    final target = CellRange(at.sheet, at.row, at.column, at.row + clip.rows - 1, at.column + clip.columns - 1);
    final cells = <int, SheetCell?>{};
    _visit(target, (row, column, cell) {
      if (clip.cells.containsKey(placeOf(row - at.row, column - at.column))) return;
      cells[placeOf(row, column)] = null;
    });
    for (final MapEntry(key: place, value: source) in clip.cells.entries) {
      final row = at.row + rowOf(place), column = at.column + columnOf(place);
      final old = data.sheets[at.sheet].cellAt(row, column);
      final copy = _copy(source, at.row - clip.row, at.column - clip.column);
      if (_overLength(copy?.content, old?.content) case final reason?) return _refused(reason);
      if (copy != old) cells[placeOf(row, column)] = copy;
    }
    return _put(at.sheet, cells);
  }

  /// Puts cut cells at [at]. Their formulas stay as they are, and every formula
  /// follows the references to them. Those to the cells they replace stay.
  SheetOutcome _moveClip(SheetClip clip, CellAddress at) {
    // Whole columns and rows move whole, unless they go to another start.
    final cut = clip.range;
    final from = CellRange(
      data.indexOf(clip.sheet),
      cut.top,
      cut.left,
      at.row == cut.top ? cut.bottom : cut.top + clip.rows - 1,
      at.column == cut.left ? cut.right : cut.left + clip.columns - 1,
    );
    final target = CellRange(at.sheet, at.row, at.column, at.row + from.rows - 1, at.column + from.columns - 1);
    final home = data.sheets[from.sheet].name, to = data.sheets[at.sheet].name;
    final edit = CellsMoved(home, from, to, at.row, at.column);
    var tooLong = false;
    SheetCell follow(SheetCell cell, String home, [String? newHome]) {
      if (cell.content case FormulaContent(:final source)) {
        final rewritten = rewriteFormula(source, edit, home: home, newHome: newHome);
        if (rewritten == source) return cell;
        tooLong |= rewritten.length > FormulaLimits.formulaLength && rewritten.length > source.length;
        return cell.withRewritten(rewritten);
      }
      return cell;
    }

    final steps = <SheetStep>[];
    for (final (i, sheet) in data.sheets.indexed) {
      final cells = <int, SheetCell?>{};
      sheet.visitStored((row, column, cell) {
        final replaced =
            i == target.sheet &&
            row >= target.top &&
            row <= target.bottom &&
            column >= target.left &&
            column <= target.right;
        final followed = replaced ? null : follow(cell, sheet.name);
        if (!identical(followed, cell)) cells[placeOf(row, column)] = followed;
      });
      if (i == target.sheet) {
        clip.cells.forEach((place, cell) {
          final row = at.row + rowOf(place), column = at.column + columnOf(place);
          final moved = follow(cell, home, to);
          moved == sheet.cellAt(row, column)
              ? cells.remove(placeOf(row, column))
              : cells[placeOf(row, column)] = moved;
        });
      }
      if (cells.isNotEmpty) steps.add(PutCells(sheet.id, cells));
    }
    if (tooLong) return _refused(SheetRefusalReason.formulaTooLong);
    return steps.isEmpty ? const SheetUnchanged() : _apply(steps);
  }

  /// Pastes tab-separated [text] at [at], each field as [readPasted] takes it.
  /// Styles stay.
  SheetOutcome pasteText(String text, CellAddress at) {
    if (text.isEmpty) return const SheetUnchanged();
    final rows = parseTabbedText(text);
    final cells = <int, SheetCell?>{};
    for (final (down, fields) in rows.indexed) {
      for (final (across, field) in fields.indexed) {
        final row = at.row + down, column = at.column + across;
        if (row >= maxRows || column >= maxColumns) return _refused(SheetRefusalReason.outsideSheet);
        final old = data.sheets[at.sheet].cellAt(row, column);
        if (field.isEmpty && old == null) continue;
        final read = readPasted(field);
        if (_overLength(read.content, old?.content) case final reason?) return _refused(reason);
        final cell = _typed(old, read);
        if (cell != old) cells[placeOf(row, column)] = cell;
      }
    }
    return _put(at.sheet, cells);
  }

  // Sort

  /// The cells a sort takes when only one is selected: everything used, below
  /// the header row if there is one. Null when there is nothing.
  CellRange? sortRange(int sheet) {
    final target = data.sheets[sheet];
    final top = target.header ? 1 : 0;
    if (target.usedRows <= top) return null;
    return CellRange(sheet, top, 0, target.usedRows - 1, target.storedColumns - 1);
  }

  /// Sorts the rows of [range] by the values [column] shows. Only cells inside
  /// [range] move, whole; a moved formula is offset as a copy is, and
  /// references elsewhere don't change. Equal rows keep their order.
  ///
  /// Numbers and dates come first, then text without case, booleans and
  /// errors; descending turns that around. Blanks are always last.
  SheetOutcome sort(CellRange range, int column, ShownValues shown, {bool descending = false}) {
    final sheet = data.sheets[range.sheet];
    final bottom = math.min(range.bottom, sheet.storedRows - 1);
    final keys = <_SortKey>[];
    for (var row = range.top; row <= bottom; row++) {
      final value = shown.valueAt(range.sheet, row, column);
      if (value == null && sheet.cellAt(row, column)?.content is FormulaContent) {
        return _refused(SheetRefusalReason.notCalculated);
      }
      keys.add(_SortKey(row, value));
    }
    keys.sort((a, b) => a.compareTo(b, descending: descending));
    final cells = <int, SheetCell?>{};
    for (final (i, key) in keys.indexed) {
      final row = range.top + i;
      if (key.row == row) continue;
      final old = sheet.rowAt(row)?.part(range.left, range.right);
      final from = sheet.rowAt(key.row)?.part(range.left, range.right);
      for (var c = 0; c < (old?.length ?? 0); c++) {
        cells[placeOf(row, old!.columnAt(c))] = null;
      }
      for (var c = 0; c < (from?.length ?? 0); c++) {
        final source = from!.cells[c];
        final moved = _copy(source, row - key.row, 0);
        if (_overLength(moved?.content, source.content) case final reason?) return _refused(reason);
        cells[placeOf(row, from.columnAt(c))] = moved;
      }
    }
    cells.removeWhere((place, cell) => cell == sheet.cellAt(rowOf(place), columnOf(place)));
    return _put(range.sheet, cells);
  }
}

final class _SortKey {
  _SortKey(this.row, CellValue? value)
    : kind = switch (value) {
        NumberValue() || DateValue() => 0,
        TextValue() => 1,
        BooleanValue() => 2,
        ErrorValue() => 3,
        BlankValue() || null => 4,
      },
      number = switch (value) {
        NumberValue(:final value) => value,
        DateValue(:final serial) => serial,
        BooleanValue(:final value) => value ? 1 : 0,
        _ => 0,
      },
      text = value is TextValue ? foldText(value.value) : '';

  final int row;
  final int kind;
  final double number;
  final String text;

  int compareTo(_SortKey other, {required bool descending}) {
    if (kind == 4 || other.kind == 4) return kind == other.kind ? row - other.row : kind - other.kind;
    var order = kind - other.kind;
    if (order == 0) order = number.compareTo(other.number);
    if (order == 0) order = text.compareTo(other.text);
    return order == 0 ? row - other.row : (descending ? -order : order);
  }
}
