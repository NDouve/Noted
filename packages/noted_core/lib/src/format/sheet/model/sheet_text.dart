// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The text the MCP server shows for a Sheet box (`noted.sheet`), and the texts
// its search looks in. The caller checks the data version and the size first.

import 'dart:math' as math;

import '../../code_box_text.dart' show codeFenceFor;
import '../../note_blocks_build.dart' show cutUtf8;
import '../engine/address.dart';
import '../engine/calculation.dart';
import '../engine/limits.dart';
import '../engine/rewrite.dart';
import '../engine/text.dart';
import '../engine/value.dart';
import 'cell_text.dart';
import 'json_value.dart';
import 'sheet_cell.dart';
import 'sheet_data.dart';
import 'sheet_decode.dart';
import 'sheet_limits.dart';
import 'sheet_rows.dart';

/// The most UTF-8 bytes of cells in one answer.
const int sheetTextBytes = 16 * 1024;

/// The most columns of a sheet in one answer.
const int sheetTextColumns = 40;

/// The most characters of a cell's value, and of its formula.
const int sheetTextCellLength = 500;

/// The most UTF-8 bytes of the value, and of the formula, when one cell is
/// asked for.
const int sheetTextOneCellBytes = 32 * 1024;

/// The most UTF-8 bytes of a header repeated above a part that starts lower; a
/// longer one isn't repeated.
const int sheetTextHeaderBytes = 4 * 1024;

/// The most "Not shown" lines.
const int sheetTextRestLines = 10;

/// The most sheets listed at the top, and in an error.
const int sheetTextSheetLines = 50;

/// The work units one call to the server may take for formulas (see
/// [WorkBudget]): with decoding, a full 2 MiB box takes about a second. The
/// repeated headers have as many again.
const int sheetTextWork = 2000000;

/// The most sheets, stored cells and 256-row blocks with a cell that are read.
/// A box with no more filled cells than the app allows (see [SheetLimits]) is
/// within them.
///
/// A few bytes of data can place a cell a million rows down, so the size of the
/// data doesn't bound what it takes once decoded.
const int sheetTextSheets = 200;
const int sheetTextCells = 480000;
const int sheetTextRowBlocks = 120000;

/// The most characters of values and formulas a search looks at in one box. A
/// formula can show another cell's text again for a few bytes of data. A full
/// 2 MiB box has room for 280 characters in each result of the 50,000 formulas
/// a calculation takes, next to all its own text.
const int sheetSearchCharacters = 16 * 1024 * 1024;

/// A text this long is filtered and cleaned once, however many cells show it.
const int _longText = 64;

/// What follows a value kept from the file a box was made of.
const String sheetImportedMark = '(from the imported file)';

/// The answer for data over one of these limits.
const String sheetTextTooLarge = '[sheet too large to read]';

/// A text for AI. [isError] marks a refused range.
typedef SheetAiText = ({String text, bool isError});

/// The text for AI of a Sheet box's saved data [json]: a line per sheet, then
/// the first cells, or those of [range], and by exact range what was left out.
/// Null when it isn't version 1 data, and [sheetTextTooLarge] when it has too
/// much in it, whatever the range.
///
/// [range] is `Budget!A85:F400`, `'My sheet'!B2`, `A1:C9` (the first sheet) or
/// `'First:Last'!A1:C9` (the sheets from one to the other).
///
/// [filter] is applied to each cell's value and formula before they are cut.
/// The formulas take their work from [budget], which several boxes can share.
SheetAiText? sheetAiText(
  Object? json, {
  String? range,
  WorkBudget? budget,
  DateTime Function() clock = DateTime.now,
  String Function(String text)? filter,
}) {
  if (_isTooLarge(json)) return (text: sheetTextTooLarge, isError: false);
  final data = _decoded(json);
  if (data == null) return null;
  final names = _shownNames(data);
  final asked = range == null ? null : _readRange(range, data, names);
  if (range != null && asked == null) return (text: _refusal(names), isError: true);
  final work = budget ?? WorkBudget(sheetTextWork);
  // One moment for both evaluators, or a header and a cell reading it could differ.
  final now = clock();
  _CellTexts texts(WorkBudget budget) =>
      _CellTexts(CellEvaluator(data, clock: () => now, budget: budget), filter ?? (text) => text);
  // A header has an evaluator of its own: a formula given up in it is still to
  // be tried for a cell asked for.
  return (text: _Answer(data, names, texts(work), texts(work.extra), asked).text, isError: false);
}

/// The texts of a Sheet box's saved data [json] for a search, or null when it
/// isn't version 1 data. [filter] and [budget] are as for [sheetAiText]. Data
/// with too much in it gives no rows, and [SheetSearchTexts.tooLarge]. The rows
/// end where the cells hold more than [characters]: [SheetSearchTexts.stoppedAt].
SheetSearchTexts? sheetSearchPlaces(
  Object? json, {
  WorkBudget? budget,
  int characters = sheetSearchCharacters,
  DateTime Function() clock = DateTime.now,
  String Function(String text)? filter,
}) {
  final tooLarge = _isTooLarge(json);
  final data = tooLarge ? SheetData(const []) : _decoded(json);
  if (data == null) return null;
  final cells = _CellTexts(
    CellEvaluator(data, clock: clock, budget: budget ?? WorkBudget(sheetTextWork)),
    filter ?? (text) => text,
  );
  return SheetSearchTexts._(data, _shownNames(data), cells, characters, tooLarge: tooLarge);
}

/// The texts of a whole Sheet box, row by row.
final class SheetSearchTexts {
  SheetSearchTexts._(this._data, this._names, this._cells, this._most, {required this.tooLarge});

  final SheetData _data;
  final List<String> _names;
  final _CellTexts _cells;
  final int _most;

  /// Whether the data has too much in it to be read, so [rows] is empty and
  /// only the box's snapshot can be searched.
  final bool tooLarge;

  /// Every row with a filled cell, in tab order. Before a sheet's rows comes
  /// one whose only cell is the sheet's name, at the sheet's filled range.
  ///
  /// It is made while it is read, so a search can stop early.
  late final Iterable<SheetSearchRow> rows = _rows();

  /// How many formulas read so far have no result, for want of work, one that
  /// shows its imported value too. All are counted once [rows] has been read to
  /// its end.
  int get unfinished => _unfinished;
  int _unfinished = 0;

  /// How many characters of values and formulas were read so far.
  int get characters => _characters;
  int _characters = 0;

  /// The first cell that was left out because the cells hold too much text, such
  /// as `Budget!B17`. Nothing from there on is in [rows]. Null when nothing is
  /// left out, or [rows] hasn't been read that far.
  String? get stoppedAt => _stoppedAt;
  String? _stoppedAt;

  Iterable<SheetSearchRow> _rows() sync* {
    _unfinished = _characters = 0;
    _stoppedAt = null;
    for (var sheet = 0; sheet < _data.sheets.length; sheet++) {
      final used = _filledIn(_data, CellRange(sheet, 0, 0, maxRows - 1, maxColumns - 1));
      final name = quoteSheetName(_names[sheet]);
      final whole = '$name!${used == null ? 'A1' : _rangeText(used)}';
      yield SheetSearchRow._(whole, [SheetSearchCell._(whole, _names[sheet], null)]);
      if (used == null) continue;
      final chunks = _data.sheets[sheet].chunks;
      for (var row = used.top; row <= used.bottom; row++) {
        final chunk = chunks[row ~/ RowChunk.size];
        if (chunk == null) {
          row += RowChunk.size - 1 - row % RowChunk.size;
          continue;
        }
        final stored = chunk.rows[row % RowChunk.size];
        if (stored == null || stored.filled == 0) continue;
        final cells = <SheetSearchCell>[];
        for (var i = 0; i < stored.length; i++) {
          final cell = stored.cells[i];
          if (!cell.isFilled) continue;
          final column = stored.columnAt(i);
          final (:value, :formula, :imported, :pending) = _cells.read(cell, CellAddress(sheet, row, column));
          final place = '$name!${columnLetters(column)}${row + 1}';
          final length = value.length + (formula?.length ?? 0);
          if (_characters + length > _most) {
            _stoppedAt = place;
            break;
          }
          _characters += length;
          if (pending) _unfinished++;
          cells.add(
            SheetSearchCell._(
              place,
              pending && !imported ? '' : _cells.oneLine(value),
              formula == null ? null : _cells.oneLine(formula),
              imported: imported,
            ),
          );
        }
        if (cells.isEmpty) return;
        final first = cells.first.place;
        yield SheetSearchRow._(
          cells.length == 1 ? first : '$first:${cells.last.place.substring(name.length + 1)}',
          cells,
        );
        if (_stoppedAt != null) return;
      }
    }
  }
}

/// A row of a sheet, or a sheet's name.
final class SheetSearchRow {
  SheetSearchRow._(this.place, this.cells);

  /// Its filled part as a range [sheetAiText] takes, such as `Budget!A17:F17`.
  final String place;

  /// Its filled cells, from left to right.
  final List<SheetSearchCell> cells;
}

final class SheetSearchCell {
  SheetSearchCell._(this.place, this.value, this.formula, {this.imported = false});

  /// Such as `Budget!B17`.
  final String place;

  /// What the cell shows, on one line; empty for a formula without a result or an
  /// imported value.
  final String value;

  /// The formula's source, on one line; null for any other cell.
  final String? formula;

  /// Whether [value] is from the file the box was made of, so it can be out of
  /// date: it is shown with [sheetImportedMark].
  final bool imported;

  /// The value, and the formula on a line of its own.
  String get text => formula == null ? value : '$value\n$formula';
}

/// Whether version 1 data is over a limit of a read. It looks at the stored
/// rows only, so it costs little; what isn't as it should be is the decoder's
/// to refuse.
bool _isTooLarge(Object? json) {
  if (json is! Map || json['v'] != 1) return false;
  final sheets = json['sheets'];
  if (sheets is! List) return false;
  if (sheets.length > sheetTextSheets) return true;
  var cells = 0, blocks = 0;
  for (final sheet in sheets) {
    final rows = sheet is Map ? sheet['rows'] : null;
    if (rows is! List) continue;
    var at = 0, block = -1;
    for (final entry in rows) {
      if (entry is num) {
        // Not a count: the decoder refuses it.
        if (!(entry >= 1 && entry <= maxRows)) break;
        at += entry.toInt();
      } else if (entry is List) {
        cells += entry.length;
        if (entry.isNotEmpty && at ~/ RowChunk.size != block) {
          block = at ~/ RowChunk.size;
          blocks++;
        }
        if (cells > sheetTextCells || blocks > sheetTextRowBlocks) return true;
        at++;
      }
    }
  }
  return false;
}

SheetData? _decoded(Object? json) {
  try {
    return decodeSheet(json);
  } on FormatException {
    return null;
  }
}

/// Characters that break a line, are control or bidirectional characters or
/// aren't seen, and halves of a character. A joiner inside a word or an emoji
/// stays.
final RegExp _unsafe = RegExp(
  '\r\n|[\\x00-\\x1f\\x7f-\\x9f\\u061c\\u200b\\u200e\\u200f\\u2028\\u2029\\u202a-\\u202e\\u2060-\\u2069\\ufeff]'
  r'|[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]',
);

String _oneLine(String text) => text.replaceAll(_unsafe, ' ');

final RegExp _formulaMarks = RegExp('[⟦⟧]');

/// The sheets' names as shown: on one line, and each the name of one sheet
/// only. A changed name that another sheet has gets a number.
List<String> _shownNames(SheetData data) {
  final taken = {for (final sheet in data.sheets) foldText(sheet.name)};
  final next = <String, int>{};
  return [
    for (final sheet in data.sheets)
      switch (_oneLine(sheet.name)) {
        final clean when clean == sheet.name => clean,
        final clean => () {
          final folded = foldText(clean);
          var name = clean;
          var n = next[folded] ?? 2;
          while (!taken.add(foldText(name))) {
            name = '$clean ${n++}';
          }
          next[folded] = n;
          return name;
        }(),
      },
  ];
}

final RegExp _cellRange = RegExp(r'^\$?([A-Za-z]{1,3})\$?(\d{1,7})(?::\$?([A-Za-z]{1,3})\$?(\d{1,7}))?$');

/// The cells asked for, on the sheets from [CellRange.sheet] to `lastSheet`.
typedef _Asked = ({CellRange range, int lastSheet});

/// The sheet names [range], without space around it, gives before its cells:
/// none, one or two. Null when they have another form.
List<String>? _sheetPart(String range) {
  // A cell never holds a `!`; a sheet's name can.
  final bang = range.lastIndexOf('!');
  if (bang < 0) return const [];
  final written = range.substring(0, bang).trim();
  final quoted = written.length > 1 && written.startsWith("'") && written.endsWith("'");
  final name = quoted ? written.substring(1, written.length - 1).replaceAll("''", "'") : written;
  // A name is never empty and never holds a colon.
  final names = name.split(':');
  return names.length > 2 || names.any((n) => n.isEmpty) ? null : names;
}

/// Null when [text] isn't a range or names no sheet.
_Asked? _readRange(String text, SheetData data, List<String> names) {
  final trimmed = text.trim();
  final sheets = _sheetPart(trimmed);
  if (sheets == null) return null;
  var first = 0, last = 0;
  if (sheets.isNotEmpty) {
    final from = _sheetNamed(sheets.first, data, names);
    final to = sheets.length < 2 ? from : _sheetNamed(sheets.last, data, names);
    if (from < 0 || to < 0) return null;
    first = math.min(from, to);
    last = math.max(from, to);
  }
  final range = _readCells(trimmed, first);
  return range == null ? null : (range: range, lastSheet: last);
}

/// The cells [text], a range without space around it, names behind its sheet, on
/// the sheet [sheet]. Null when they have another form or aren't on any sheet.
CellRange? _readCells(String text, int sheet) {
  final match = _cellRange.firstMatch(text.substring(text.lastIndexOf('!') + 1).trim());
  if (match == null) return null;
  final (left, top) = (_columnOf(match[1]!), int.parse(match[2]!) - 1);
  final (right, bottom) = match[3] == null ? (left, top) : (_columnOf(match[3]!), int.parse(match[4]!) - 1);
  if (math.min(top, bottom) < 0 || math.max(top, bottom) >= maxRows || math.max(left, right) >= maxColumns) return null;
  return CellRange(sheet, math.min(top, bottom), math.min(left, right), math.max(top, bottom), math.max(left, right));
}

/// Whether [range] has the form [sheetAiText] takes. Whether a box has its sheet
/// only the box's data can tell.
bool isSheetRange(String range) {
  final trimmed = range.trim();
  return _sheetPart(trimmed) != null && _readCells(trimmed, 0) != null;
}

const String _rangeForm = "Give the range as 'Sheet name'!A1:F40 or 'Sheet name'!B2";

/// The refusal of a range that isn't an [isSheetRange].
const String sheetRangeFormText = '$_rangeForm.';

int _columnOf(String letters) =>
    letters.toUpperCase().codeUnits.fold(0, (column, unit) => column * 26 + unit - 0x40) - 1;

/// The place of the sheet [name] names, first as stored, then as shown; -1 if
/// none.
int _sheetNamed(String name, SheetData data, List<String> names) {
  final folded = foldText(name);
  final stored = data.sheets.indexWhere((sheet) => foldText(sheet.name) == folded);
  return stored >= 0 ? stored : names.indexWhere((shown) => foldText(shown) == folded);
}

String _refusal(List<String> names) {
  final listed = names.take(sheetTextSheetLines).map(_quoted).join(', ');
  final more = names.length > sheetTextSheetLines ? ' and ${names.length - sheetTextSheetLines} more' : '';
  final fence = codeFenceFor(listed);
  return '$_rangeForm, with one of these sheets: '
      '$fence $listed $fence$more.';
}

String _quoted(String name) => "'${name.replaceAll("'", "''")}'";

/// `A1:F84`, or `B2` for one cell.
String _rangeText(CellRange range) {
  final first = '${columnLetters(range.left)}${range.top + 1}';
  return range.cells == 1 ? first : '$first:${columnLetters(range.right)}${range.bottom + 1}';
}

/// The smallest range around the filled cells of [range]; null when it has
/// none.
CellRange? _filledIn(SheetData data, CellRange range) {
  if (range.top > range.bottom || range.left > range.right) return null;
  int? top;
  var bottom = 0, left = maxColumns, right = -1;
  data.sheets[range.sheet].visitRows(range.top, range.bottom, (row, cells) {
    var first = cells.firstAt(range.left), last = cells.firstAt(range.right + 1) - 1;
    while (first <= last && !cells.cells[first].isFilled) {
      first++;
    }
    while (last > first && !cells.cells[last].isFilled) {
      last--;
    }
    if (first > last) return true;
    top ??= row;
    bottom = row;
    left = math.min(left, cells.columnAt(first));
    right = math.max(right, cells.columnAt(last));
    return true;
  });
  return top == null ? null : CellRange(range.sheet, top!, left, bottom, right);
}

/// What the cells hold, as text.
final class _CellTexts {
  _CellTexts(this._evaluator, this._filterOf);

  final CellEvaluator _evaluator;
  final String Function(String text) _filterOf;

  /// The long texts done so far. Many cells can show one text.
  final Map<String, String> _filtered = {}, _onOneLine = {};

  String _filter(String text) => text.length < _longText ? _filterOf(text) : _filtered[text] ??= _filterOf(text);

  String oneLine(String text) => text.length < _longText ? _oneLine(text) : _onOneLine[text] ??= _oneLine(text);

  /// The whole text [cell] shows and its formula, filtered. `imported` is a
  /// value from the file the box was made of, and `pending` a formula without
  /// a result, for want of work. One can be both.
  ({String value, String? formula, bool imported, bool pending}) read(SheetCell cell, CellAddress at) {
    if (cell.isOpaque) return (value: opaqueText, formula: null, imported: false, pending: false);
    final content = cell.content;
    if (content is! FormulaContent) {
      final value = content is CellValue ? formatValue(content, cell.style?.format) : '';
      return (value: _filter(value), formula: null, imported: false, pending: false);
    }
    final formula = _filter(content.source);
    final result = _evaluator.valueOf(at);
    // A file's value is kept for a formula Noted doesn't have, which gives an
    // error, and shown for one that ran out of work, which is unfinished.
    if (cell.cachedText case final cached? when result == null || result is ErrorValue) {
      return (value: _filter(cached), formula: formula, imported: true, pending: result == null);
    }
    return (
      value: result == null ? pendingText : _filter(formatValue(result, cell.style?.format)),
      formula: formula,
      imported: false,
      pending: result == null,
    );
  }

  /// [cell] as an answer shows it. [whole] is for the only cell of a range.
  /// [formula] gives the formula too.
  ({String text, bool pending, bool imported}) show(SheetCell cell, CellAddress at, {bool whole = false, bool formula = true}) {
    final (:value, formula: source, :imported, :pending) = read(cell, at);
    final text = StringBuffer(_cut(value, whole: whole));
    if (imported) text.write(' $sheetImportedMark');
    if (formula && source != null) text.write(' ⟦${_cut(source, whole: whole)}⟧');
    return (text: text.toString(), pending: pending, imported: imported);
  }

  static String _cut(String text, {required bool whole}) {
    final cut = whole ? cutUtf8(text, sheetTextOneCellBytes) : cutText(text, sheetTextCellLength);
    final shown = _oneLine(cut).replaceAllMapped(_formulaMarks, (match) => '\\${match[0]}');
    return cut.length == text.length ? shown : '$shown…(${text.length} characters)';
  }
}

/// One row of an answer, up to and including the column `last`. `pending` formulas
/// have no result, and `kept` of them show the imported file's value.
typedef _Line = ({String text, int last, int pending, int kept});

/// Builds an answer: takes the filled range of each sheet in tab order, shows
/// its first rows and columns until [sheetTextBytes] are used, and lists the
/// ranges that hold the rest.
final class _Answer {
  _Answer(this._data, this._names, this._texts, this._headerTexts, this._asked) {
    final asked = _asked?.range ?? const CellRange(0, 0, 0, maxRows - 1, maxColumns - 1);
    final last = _asked?.lastSheet ?? _data.sheets.length - 1;
    _overview(asked.sheet, last);
    final parts = [
      for (var sheet = asked.sheet; sheet <= last; sheet++)
        ?_filledIn(_data, CellRange(sheet, asked.top, asked.left, asked.bottom, asked.right)),
    ];
    if (parts.isEmpty && _asked != null) _lines.addAll(['', 'No filled cells in that range.']);
    var next = 0;
    while (next < parts.length && _hasRoom(more: next + 1 < parts.length)) {
      final ended = _show(parts[next], first: next == 0);
      if (ended == _Shown.nothing) break;
      next++;
      if (ended == _Shown.some) break;
    }
    if (_pending > 0) {
      // An imported value looks finished, so it is named.
      final shown = _kept == 0
          ? pendingText
          : _kept == _pending
          ? 'the imported file\'s value'
          : '$pendingText or the imported file\'s value';
      _lines.addAll([
        '',
        _pending == 1
            ? '1 formula shows $shown: it takes more work than one read allows.'
            : '$_pending formulas show $shown: they take more work than one read allows.',
      ]);
    }
    _listRest(parts.sublist(next));
  }

  final SheetData _data;
  final List<String> _names;
  final _CellTexts _texts, _headerTexts;
  final _Asked? _asked;

  final List<String> _lines = [];

  /// What the shown sheets have left.
  final List<CellRange> _rest = [];
  int _bytes = 0;
  int _pending = 0, _kept = 0;

  String get text {
    final whole = _lines.join('\n');
    final fence = codeFenceFor(whole);
    return '$fence\n$whole\n$fence';
  }

  void _overview(int first, int last) {
    final count = _data.sheets.length;
    _lines.add('Sheet box, $count ${count == 1 ? 'sheet' : 'sheets'}');
    final end = math.min(last, first + sheetTextSheetLines - 1);
    for (var sheet = first; sheet <= end; sheet++) {
      final used = _filledIn(_data, CellRange(sheet, 0, 0, maxRows - 1, maxColumns - 1));
      final header = _data.sheets[sheet].header ? ', first row is a header' : '';
      _lines.add('"${_names[sheet]}": ${used == null ? 'empty' : '${_rangeText(used)}$header'}');
    }
    if (end < last) _lines.add('… and ${last - end} more sheets');
  }

  /// Whether another sheet can be opened: it can leave two ranges, and the
  /// sheets after it need a line.
  bool _hasRoom({required bool more}) => _rest.length + 2 + (more ? 1 : 0) <= sheetTextRestLines;

  bool _take(String line) {
    final bytes = utf8Bytes(line) + 1;
    if (_bytes + bytes > sheetTextBytes) return false;
    _bytes += bytes;
    return true;
  }

  /// Shows the start of [part], whose edges have filled cells.
  _Shown _show(CellRange part, {required bool first}) {
    final sheet = _data.sheets[part.sheet];
    final whole = _asked != null && _asked.range.cells == 1 && _asked.lastSheet == _asked.range.sheet;
    final startBytes = _bytes;
    var right = math.min(part.right, part.left + sheetTextColumns - 1);

    // The empty line above, a heading as long as any the part can have, and the
    // columns: the part is begun only when all three fit.
    if (!_take('\n${_heading(part)}\n${_columns(part.left, right)}')) return _Shown.nothing;
    String? header;
    if (sheet.header && part.top > 0) {
      if (sheet.rowAt(0) case final row?) {
        // It ends at the first cell that doesn't fit; the next are not worked out.
        final room = math.min(sheetTextHeaderBytes, sheetTextBytes - _bytes - 1);
        final line = _line(row, part.sheet, 0, part.left, right, header: true, room: room);
        if (line.last == right && line.text.contains('\t') && _take(line.text)) header = line.text;
      }
    }

    final rows = <String>[];
    var bottom = part.top - 1, full = false;
    sheet.visitRows(part.top, part.bottom, (row, cells) {
      if (cells.filled == 0) return true;
      final room = first && rows.isEmpty ? sheetTextBytes - _bytes : null;
      final line = _line(cells, part.sheet, row, part.left, right, whole: whole, room: whole ? null : room);
      // A row with filled cells further right only.
      if (!line.text.contains('\t')) {
        bottom = row;
        return true;
      }
      if (!whole && !_take(line.text)) {
        full = true;
        return false;
      }
      right = math.min(right, line.last);
      rows.add(line.text);
      _pending += line.pending;
      _kept += line.kept;
      bottom = row;
      return true;
    });
    if (rows.isEmpty) {
      _bytes = startBytes;
      return _Shown.nothing;
    }
    if (!full) bottom = part.bottom;

    final shown = CellRange(part.sheet, part.top, part.left, bottom, right);
    _lines.addAll(['', _heading(shown), _columns(part.left, right)]);
    if (header != null) {
      final line = _line(sheet.rowAt(0)!, part.sheet, 0, part.left, right, header: true);
      _lines.add(line.text);
      _pending += line.pending;
      _kept += line.kept;
    }
    _lines.addAll(rows);
    for (final left in [
      CellRange(part.sheet, part.top, right + 1, bottom, part.right),
      CellRange(part.sheet, bottom + 1, part.left, part.bottom, part.right),
    ]) {
      if (_filledIn(_data, left) case final filled?) _rest.add(filled);
    }
    return full ? _Shown.some : _Shown.all;
  }

  String _heading(CellRange range) => '${quoteSheetName(_names[range.sheet])}!${_rangeText(range)}';

  static String _columns(int left, int right) =>
      [for (var column = left; column <= right; column++) '\t${columnLetters(column)}'].join();

  /// The cells of a row from [left] to [right], or as many as fit in [room]
  /// bytes. A [header] is a repeated one: it leaves formulas out.
  _Line _line(
    SheetRow row,
    int sheet,
    int at,
    int left,
    int right, {
    bool whole = false,
    bool header = false,
    int? room,
  }) {
    final line = StringBuffer('${at + 1}');
    // A header is row 1. Another row has up to 7 digits and its line end.
    var bytes = header ? 1 : 8, column = left - 1, pending = 0, kept = 0;
    for (var i = row.firstAt(left); i < row.length && row.columnAt(i) <= right; i++) {
      final cell = row.cells[i];
      if (!cell.isFilled) continue;
      final address = CellAddress(sheet, at, row.columnAt(i));
      _Line ended() => (text: line.toString(), last: address.column - 1, pending: pending, kept: kept);
      bytes += address.column - column;
      if (room != null && bytes > room) return ended();
      final shown = (header ? _headerTexts : _texts).show(cell, address, whole: whole, formula: !header);
      bytes += utf8Bytes(shown.text);
      if (room != null && bytes > room) return ended();
      line
        ..write('\t' * (address.column - column))
        ..write(shown.text);
      column = address.column;
      if (shown.pending) pending++;
      if (shown.pending && shown.imported) kept++;
    }
    return (text: line.toString(), last: right, pending: pending, kept: kept);
  }

  /// Lists what the shown sheets left and [sheets], the parts not begun. Those
  /// that don't fit are one range over their sheets.
  void _listRest(List<CellRange> sheets) {
    if (_rest.isEmpty && sheets.isEmpty) return;
    final room = sheetTextRestLines - _rest.length;
    final single = sheets.length <= room ? sheets.length : room - 1;
    final ranges = [
      for (final range in [..._rest, ...sheets.take(single)]) '${_quoted(_names[range.sheet])}!${_rangeText(range)}',
    ];
    final joined = sheets.sublist(single);
    if (joined.isNotEmpty) {
      final around = joined.reduce(
        (a, b) => CellRange(
          a.sheet,
          math.min(a.top, b.top),
          math.min(a.left, b.left),
          math.max(a.bottom, b.bottom),
          math.max(a.right, b.right),
        ),
      );
      final names = _quoted('${_names[joined.first.sheet]}:${_names[joined.last.sheet]}');
      ranges.add('$names!${_rangeText(around)}');
    }
    _lines
      ..add('')
      ..addAll([
        for (final (i, range) in ranges.indexed)
          'Not shown: $range${i == ranges.length - 1 && joined.isNotEmpty ? ' (${joined.length} sheets)' : ''}',
      ])
      ..add('Read more with read_box and range, for example ${ranges.first}');
  }
}

/// How much of a part was shown.
enum _Shown { all, some, nothing }
