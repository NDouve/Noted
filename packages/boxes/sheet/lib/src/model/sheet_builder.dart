// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' show newId;

import '../engine/address.dart';
import '../engine/calculation.dart';
import '../engine/decimal.dart';
import '../engine/formula.dart';
import '../engine/limits.dart';
import '../engine/rewrite.dart';
import '../engine/text.dart';
import '../engine/value.dart';
import 'excel_formula.dart';
import 'json_value.dart';
import 'sheet_cell.dart';
import 'sheet_codec.dart';
import 'sheet_data.dart';
import 'sheet_file.dart';
import 'sheet_limits.dart';
import 'sheet_names.dart';
import 'sheet_rows.dart';
import 'sheet_style.dart';
import 'shown_result.dart';

/// What an imported file has that the box doesn't.
enum SheetLoss {
  mergedCells('Merged cells (the first value is kept)'),
  charts('Charts'),
  images('Images'),
  comments('Comments'),
  links('Links'),
  conditionalFormats('Conditional formats'),
  validation('Data validation'),
  pivotTables('Pivot tables'),
  macros('Macros'),
  hiddenSheets('Hidden sheets, shown now'),
  hiddenRows('Hidden rows, shown now'),
  hiddenColumns('Hidden columns, shown now'),
  cellStyles('Other cell styles'),
  richText('Text with several styles'),
  definedNames('Defined names'),
  unsupportedFormulas('Formulas Noted doesn\'t calculate'),
  otherResults('Formulas with another result in Excel'),
  notCompared('Formula results not compared with Excel\'s, too much to calculate'),
  unsupportedFormats('Number formats Noted doesn\'t show'),
  unknownErrors('Error values Noted doesn\'t have, kept as text'),
  renamedSheets('Renamed sheets'),
  other('Other');

  const SheetLoss(this.label);

  final String label;
}

/// One line of a [SheetReport].
final class SheetLossEntry {
  SheetLossEntry._(this.kind, this.name);

  final SheetLoss kind;

  /// What the file calls it, for [SheetLoss.other].
  final String? name;

  int get count => _count;
  int _count = 0;

  /// The first places it was met, at most [SheetReport.places].
  List<String> get places => List.unmodifiable(_places);
  final List<String> _places = [];

  /// `Merged cells (the first value is kept): 3 (Main!A1, Main!B4, …)`.
  String get text {
    final where = _places.isEmpty ? '' : ' (${_places.join(', ')}${_count > _places.length ? ', …' : ''})';
    return '${name ?? kind.label}: ${groupedCount(_count)}$where';
  }
}

/// What didn't come over in an import.
final class SheetReport {
  /// The most places one entry names, and the most names of unknown parts.
  static const int places = 5;
  static const int names = 50;

  final Map<(SheetLoss, String?), SheetLossEntry> _entries = {};

  bool get isEmpty => _entries.isEmpty;

  /// By kind, in the order of [SheetLoss].
  List<SheetLossEntry> get entries => _entries.values.toList()..sort((a, b) => a.kind.index - b.kind.index);

  /// One line for each entry, for "Copy list".
  String get text => entries.map((entry) => entry.text).join('\n');

  void _add(SheetLoss kind, String? place, String? name, int count) {
    var key = (kind, name == null ? null : cutText(name, 100));
    if (!_entries.containsKey(key) && _entries.length >= SheetLoss.values.length + names) key = (kind, null);
    final entry = _entries[key] ??= SheetLossEntry._(kind, key.$2);
    entry._count += count;
    if (place != null && entry._places.length < places) entry._places.add(place);
  }
}

/// What a [SheetBuilder] made.
sealed class SheetBuild {
  const SheetBuild();
}

final class SheetBuilt extends SheetBuild {
  const SheetBuilt(this.data, this.report);

  final SheetData data;
  final SheetReport report;
}

/// The file is over a cap, so there is no box; [message] follows the file's
/// name.
final class SheetBuildRefused extends SheetBuild {
  const SheetBuildRefused(this.reason, this.message);

  final SheetRefusalReason reason;
  final String message;
}

/// Makes a box from the cells of a file.
///
/// Call [startSheet], then [addCell] and the others for that sheet. As soon as
/// one gives false the file is over a cap: stop reading, and [finish] says
/// which. What the box can't hold goes in the report through [lose].
final class SheetBuilder {
  SheetBuilder({this.limits = const SheetLimits(), this.dateOffset = 0});

  final SheetLimits limits;

  /// How many days the serial numbers of the file's dates are behind the 1900
  /// system's.
  final int dateOffset;
  final SheetReport _report = SheetReport();
  final List<_SheetParts> _sheets = [];
  final Map<SheetStyle, SheetStyle> _styles = {};
  int _filled = 0;

  /// No more than the bytes of the encoded cells.
  int _bytes = 0;

  /// The bytes of cells that a later one replaced, and the characters of what
  /// the file showed for formulas. Neither has to be in the box, but both take
  /// work, and a small file can name one long text any number of times.
  int _replaced = 0;
  int _shown = 0;

  /// How many times the size of a box the shown values may have.
  static const int _shownBoxes = 16;
  SheetBuildRefused? _refused;

  bool _refuse(SheetRefusalReason reason, String has) {
    _refused ??= SheetBuildRefused(reason, 'has $has. ${refusalMessage(reason, limits)}');
    return false;
  }

  /// Starts the next sheet. A name no sheet can have is changed, and reported.
  bool startSheet(String name, {bool header = false}) {
    if (_refused != null) return false;
    if (_sheets.length == limits.sheets) {
      return _refuse(SheetRefusalReason.tooManySheets, 'more than ${limits.sheets} sheets');
    }
    final free = freeSheetName(isSheetName(name) ? name : cleanSheetName(name), _sheets.map((sheet) => sheet.name));
    if (free != name) _report._add(SheetLoss.renamedSheets, free, null, 1);
    _sheets.add(_SheetParts(free, header));
    return true;
  }

  /// Adds a cell to the sheet; a later one at the same place replaces it.
  ///
  /// [cached] is what the file showed for a formula: a [CellValue], or the
  /// code of an error as an [importedError] gives it. It is kept only if Noted
  /// can't calculate the formula; else [finish] compares it with the result.
  bool addCell(int row, int column, CellContent? content, {SheetStyle? style, Object? cached}) {
    if (_refused != null) return false;
    if (row < 0 || row >= maxRows || column < 0 || column >= maxColumns) {
      return _refuse(SheetRefusalReason.outsideSheet, 'a cell outside a sheet');
    }
    if (content is TextValue && content.value.length > limits.textLength) {
      return _refuse(SheetRefusalReason.textTooLong, 'a longer text in ${_place(row, column)}');
    }
    if (content is FormulaContent && content.source.length > FormulaLimits.formulaLength) {
      return _refuse(SheetRefusalReason.formulaTooLong, 'a longer formula in ${_place(row, column)}');
    }
    if (style != null && !_styles.containsKey(style)) {
      if (_styles.length == limits.styles) {
        return _refuse(SheetRefusalReason.tooManyStyles, 'more than ${groupedCount(limits.styles)} cell styles');
      }
      _styles[style] = style;
    }
    final cell = SheetCell.of(
      content: content,
      style: style == null ? null : _styles[style],
      cached: content is FormulaContent ? _cachedJson(cached) : null,
    );
    if (cell == null) return true;
    if (cell.cached case final String shown) {
      _shown += shown.length;
      if (_shown > limits.encodedBytes * _shownBoxes) return _refuse(SheetRefusalReason.tooLarge, 'too much data');
    }
    final cells = _sheets.last.rows[row] ??= {};
    final old = cells[column];
    cells[column] = cell;
    final shown = _sheets.last.shown, key = cellKey(0, row, column);
    if (cell.content is FormulaContent && cached != null && cached is! BlankValue) {
      shown[key] = cached;
    } else {
      shown.remove(key);
    }
    _filled += (cell.isFilled ? 1 : 0) - (old != null && old.isFilled ? 1 : 0);
    // What the file showed for a formula may still go.
    int least(SheetCell? cell) =>
        cell == null ? 0 : (cell.cached == null ? cell : cell.withValue(cell.content)!).bytes;
    _bytes += least(cell) - least(old);
    _replaced += least(old);
    if (_filled > limits.cells) {
      return _refuse(SheetRefusalReason.tooManyCells, 'more than ${groupedCount(limits.cells)} filled cells');
    }
    if (_bytes > limits.encodedBytes || _replaced > limits.encodedBytes) {
      return _refuse(SheetRefusalReason.tooLarge, 'too much data');
    }
    return true;
  }

  static Object? _cachedJson(Object? cached) => switch (cached) {
    null || BlankValue() => null,
    NumberValue(:final value) => value.isFinite ? jsonNumber(value) : '$value',
    BooleanValue(:final value) => value,
    TextValue(:final value) => value,
    ErrorValue(:final error) => {'e': error.code},
    final CellValue value => value.text,
    final other => {'e': '$other'},
  };

  /// The value of a number as a file spells it: text when it isn't a finite
  /// number.
  static CellValue importedNumber(String text) {
    final number = parseDecimal(text);
    return number != null && number.isFinite ? NumberValue(number) : TextValue(text);
  }

  /// The value of an error as a file spells it. One Noted doesn't have is
  /// text, and reported.
  CellValue importedError(String code, int row, int column) {
    final error = FormulaError.tryParse(code);
    if (error != null) return ErrorValue(error);
    lose(SheetLoss.unknownErrors, row: row, column: column);
    return TextValue(code);
  }

  /// Sets a column's width, in page units.
  void setWidth(int column, double units) {
    if (column >= 0 && column < maxColumns && units.isFinite && units >= 0) _sheets.last.widths[column] = units;
  }

  void setHeader({required bool header}) => _sheets.last.header = header;

  /// Reports something of the file that the box doesn't have: in a cell of the
  /// sheet, on the sheet, or in the whole file before any sheet.
  void lose(SheetLoss kind, {int? row, int? column, String? name, int count = 1}) =>
      _report._add(kind, row != null && column != null ? _place(row, column) : _sheets.lastOrNull?.name, name, count);

  String _place(int row, int column) => _cellName(_sheets.last.name, row, column);

  /// The box, or why there is none. With shown values of formulas Noted
  /// calculates, it calculates the whole box in one go, which can take
  /// seconds: call it away from the UI isolate.
  SheetBuild finish() {
    if (_refused case final refused?) return refused;
    if (_sheets.isEmpty) startSheet(firstSheetName);
    final names = {for (final sheet in _sheets) foldText(sheet.name)};
    final data = SheetData(List.unmodifiable([for (final sheet in _sheets) _finished(sheet, names)]));
    final reason = firstCapOver(data, limits);
    if (reason == null) {
      _compareResults(data);
      return SheetBuilt(data, _report);
    }
    _refuse(reason, 'too much data');
    return _refused!;
  }

  /// Reports the formulas whose result isn't what the file showed, but for
  /// the unsteady ones: theirs was of another time.
  void _compareResults(SheetData data) {
    final count = _sheets.fold(0, (sum, sheet) => sum + sheet.shown.length);
    if (count == 0) return;
    final calculation = SheetCalculation(data, clock: DateTime.now)..run();
    final results = calculation.result;
    if (results == null) {
      _report._add(SheetLoss.notCompared, null, null, count);
      return;
    }
    for (final (i, sheet) in _sheets.indexed) {
      if (sheet.shown.isEmpty) continue;
      data.sheets[i].visitStored((row, column, _) {
        final shown = sheet.shown[cellKey(0, row, column)];
        if (shown == null || results.isUnsteady(i, row, column)) return;
        if (isShownResult(results.valueAt(i, row, column)!, shown, dateOffset: dateOffset)) return;
        _report._add(
          SheetLoss.otherResults,
          '${_cellName(sheet.name, row, column)} = ${shownText(shown)}',
          null,
          1,
        );
      });
    }
  }

  Worksheet _finished(_SheetParts parts, Set<String> names) {
    final rows = ChunkBuilder();
    for (final row in parts.rows.keys.toList()..sort()) {
      final cells = parts.rows[row]!;
      final columns = cells.keys.toList()..sort();
      for (final column in columns) {
        final cell = cells[column]!;
        final content = cell.content;
        if (content is! FormulaContent) continue;
        if (isSupportedFormula(Formula.of(content), names)) {
          if (cell.cached != null) cells[column] = cell.withValue(content)!;
        } else {
          parts.shown.remove(cellKey(0, row, column));
          _report._add(SheetLoss.unsupportedFormulas, _cellName(parts.name, row, column), null, 1);
        }
      }
      rows.add(row, SheetRow.of(columns, [for (final column in columns) cells[column]!])!);
    }
    return Worksheet(
      id: newId(),
      name: parts.name,
      header: parts.header,
      widths: Map.unmodifiable(parts.widths),
      chunks: rows.finish(),
    );
  }
}

final class _SheetParts {
  _SheetParts(this.name, this.header);

  final String name;
  bool header;
  final Map<int, double> widths = {};
  final Map<int, Map<int, SheetCell>> rows = {};

  /// What the file showed for formulas, by the [cellKey] on the first sheet.
  final Map<int, Object> shown = {};
}

/// `Main!B4`.
String _cellName(String sheet, int row, int column) => '${quoteSheetName(sheet)}!${columnLetters(column)}${row + 1}';
