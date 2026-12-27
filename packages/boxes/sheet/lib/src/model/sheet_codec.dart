// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' hide foldText;

import '../engine/address.dart';
import '../engine/text.dart';
import '../engine/value.dart';
import 'json_value.dart';
import 'sheet_cell.dart';
import 'sheet_data.dart';
import 'sheet_names.dart';
import 'sheet_rows.dart';
import 'sheet_snapshot.dart';
import 'sheet_style.dart';

/// The name of a new box's sheet.
const String firstSheetName = 'Sheet 1';

/// The data side of the Sheet box (`noted.sheet`).
final class SheetCodec extends BoxCodec<SheetData> {
  const SheetCodec();

  static const String id = 'noted.sheet';

  @override
  String get typeId => id;

  @override
  int get dataVersion => 1;

  @override
  BoxApiVersion get apiVersion => boxApiVersion;

  /// The box keeps the size the user gives it and scrolls inside (0005).
  @override
  BoxSizing get sizing => BoxSizing.fixed;

  @override
  SheetData create() => SheetData([Worksheet(id: newId(), name: firstSheetName)]);

  /// Throws a [FormatException] for data this version can't write back as it
  /// was, so the box shows its snapshot and its data isn't touched.
  @override
  SheetData decode(Object? json, int storedVersion) => _Decoder().box(json);

  @override
  Object? encode(SheetData data) => _encode(data);

  @override
  String snapshotText(SheetData data) => sheetSnapshot(data);

  /// Only a box as [create] gives it.
  @override
  bool isEmpty(SheetData data) {
    final sheet = data.sheets.first;
    return data.sheets.length == 1 &&
        data.extra.isEmpty &&
        data.keptStyles.isEmpty &&
        sheet.name == firstSheetName &&
        !sheet.header &&
        sheet.widths.isEmpty &&
        sheet.chunks.isEmpty &&
        sheet.extra.isEmpty;
  }

  /// No values: reading a sheet over MCP is a later step.
  @override
  AiExposure aiExposure(SheetData data) => const AiPlaceholder('Sheet box');
}

Never _bad(String message) => throw FormatException(message);

final class _Decoder {
  List<SheetStyle?> _styles = const [];

  SheetData box(Object? json) {
    if (json is! Map) _bad('A Sheet box holds an object.');
    if (json['v'] != 1) _bad('Not a version 1 sheet.');
    final sheets = json['sheets'];
    if (sheets is! List || sheets.isEmpty) _bad('A Sheet box needs a sheet.');
    // Equal styles become one object.
    final shared = <SheetStyle, SheetStyle>{};
    _styles = [
      for (final style in _list(json['styles'] ?? const <Object?>[]))
        if (style is Map)
          switch (SheetStyle.fromJson(style)) {
            null => null,
            final read => shared[read] ??= read,
          }
        else
          _bad('A style is an object.'),
    ];
    final read = [for (final sheet in sheets) _sheet(sheet)];
    final ids = <String>{}, names = <String>{};
    for (final sheet in read) {
      if (!ids.add(sheet.id) || !names.add(foldText(sheet.name))) _bad('Two sheets are the same.');
    }
    return SheetData(
      List.unmodifiable(read),
      extra: freezeJsonMap(json, const {'v', 'styles', 'sheets'}),
      keptStyles: List.unmodifiable(shared.keys.where((style) => style.hasUnknown)),
    );
  }

  Worksheet _sheet(Object? json) {
    if (json is! Map) _bad('A sheet is an object.');
    final id = json['id'], name = json['name'], header = json['header'] ?? false;
    if (id is! String || id.isEmpty) _bad('A sheet needs its id.');
    if (name is! String || !isSheetName(name)) _bad('A sheet needs a name.');
    if (header is! bool) _bad('A header is there or not.');
    final widths = <int, double>{};
    final cols = json['cols'] ?? const <String, Object?>{};
    if (cols is! Map) _bad('Column widths are an object.');
    cols.forEach((key, width) {
      final column = key is String ? int.tryParse(key) : null;
      if (column == null || '$column' != key || column < 0 || column >= maxColumns) _bad('No such column.');
      if (width is! num || !width.isFinite || width < 0) _bad('Not a column width.');
      widths[column] = width.toDouble();
    });
    return Worksheet(
      id: id,
      name: name,
      header: header,
      widths: Map.unmodifiable(widths),
      chunks: _rows(_list(json['rows'])),
      extra: freezeJsonMap(json, const {'id', 'name', 'header', 'cols', 'rows'}),
    );
  }

  List<RowChunk?> _rows(List<Object?> json) {
    final rows = ChunkBuilder();
    var at = 0;
    for (final entry in json) {
      if (entry is List) {
        if (at >= maxRows) _bad('Too many rows.');
        final row = _row(entry);
        if (row != null) rows.add(at, row);
        at++;
      } else {
        at += _count(entry, maxRows - at);
      }
    }
    return rows.finish();
  }

  SheetRow? _row(List<Object?> json) {
    final columns = <int>[];
    final cells = <SheetCell>[];
    var at = 0;
    for (final entry in json) {
      if (entry is Map && entry.containsKey('gap')) {
        if (entry.length > 1) _bad('A gap has nothing else.');
        at += _count(entry['gap'], maxColumns - at);
        continue;
      }
      if (at >= maxColumns) _bad('Too many columns.');
      final cell = _cell(entry);
      if (cell != null) {
        columns.add(at);
        cells.add(cell);
      }
      at++;
    }
    return SheetRow.of(columns, cells);
  }

  SheetCell? _cell(Object? json) {
    if (json == null) return null;
    if (json is! Map) return SheetCell.of(content: _scalar(json));
    CellContent? content;
    void hold(CellContent? read) {
      if (read == null || content != null) _bad('A cell holds one value.');
      content = read;
    }

    if (json.containsKey('v')) hold(_scalar(json['v']));
    if (json.containsKey('d')) {
      final date = json['d'];
      final read = date is String ? DateValue.tryParse(date) : null;
      hold(read?.text == date ? read : null);
    }
    if (json.containsKey('e')) {
      final code = json['e'];
      final error = code is String ? FormulaError.tryParse(code) : null;
      hold(error == null ? null : ErrorValue(error));
    }
    if (json.containsKey('f')) {
      final source = json['f'];
      hold(source is String && source.startsWith('=') ? FormulaContent(source) : null);
    }
    SheetStyle? style;
    int? unknownStyle;
    if (json.containsKey('s')) {
      final index = json['s'];
      if (index is! num || !index.isFinite || index != index.truncate()) _bad('Not a style index.');
      if (index >= 0 && index < _styles.length) style = _styles[index.toInt()];
      // An empty style may be the place kept for such an index, so the index
      // stays with the cell.
      if (style == null) unknownStyle = index.toInt();
    }
    final cached = json['c'];
    if (json.containsKey('c') &&
        !(cached is String || cached is num || cached is bool || (cached is Map && cached['e'] is String))) {
      _bad('Not a shown value.');
    }
    return SheetCell.of(
      content: content,
      style: style,
      unknownStyle: unknownStyle,
      cached: freezeJson(cached),
      extra: freezeJsonMap(json, const {'v', 'd', 'e', 'f', 's', 'c'}),
    );
  }

  static CellContent _scalar(Object? json) => switch (json) {
    final String text => TextValue(text),
    final num number when number.isFinite => NumberValue(number.toDouble()),
    final bool flag => BooleanValue(flag),
    _ => _bad('Not a value.'),
  };

  static List<Object?> _list(Object? json) => json is List ? json : _bad('Not a list.');

  static int _count(Object? json, int most) {
    if (json is! num || !(json >= 1 && json <= most) || json != json.truncate()) _bad('Not a count of blanks.');
    return json.toInt();
  }
}

Map<String, Object?> _encode(SheetData data) {
  // An index stored without a style must not get one, so its place in the
  // list stays empty.
  final reserved = <int>{};
  for (final sheet in data.sheets) {
    for (final chunk in sheet.chunks) {
      if (chunk == null || chunk.unknownStyled == 0) continue;
      for (final row in chunk.rows.nonNulls) {
        reserved.addAll(row.cells.map((cell) => cell.unknownStyle).nonNulls);
      }
    }
  }
  final styles = <Object?>[];
  final indexes = <SheetStyle, int>{};
  int indexOf(SheetStyle style) => indexes[style] ??= () {
    while (reserved.contains(styles.length)) {
      styles.add(const <String, Object?>{});
    }
    styles.add(style.json);
    return styles.length - 1;
  }();

  final sheets = [
    for (final sheet in data.sheets)
      {
        'id': sheet.id,
        'name': sheet.name,
        if (sheet.header) 'header': true,
        if (sheet.widths.isNotEmpty)
          'cols': {for (final MapEntry(:key, :value) in sheet.widths.entries) '$key': jsonNumber(value)},
        'rows': _encodeRows(sheet, indexOf),
        ...sheet.extra,
      },
  ];
  data.keptStyles.forEach(indexOf);
  return {'v': 1, if (styles.isNotEmpty) 'styles': styles, 'sheets': sheets, ...data.extra};
}

List<Object?> _encodeRows(Worksheet sheet, int Function(SheetStyle style) styleIndex) {
  final rows = <Object?>[];
  var next = 0;
  sheet.visitRows(0, maxRows - 1, (row, cells) {
    if (row > next) rows.add(row - next);
    next = row + 1;
    final entries = <Object?>[];
    var column = 0;
    for (var i = 0; i < cells.length; i++) {
      final gap = cells.columnAt(i) - column;
      if (gap == 1) entries.add(null);
      if (gap > 1) entries.add({'gap': gap});
      entries.add(cells.cells[i].toJson(styleIndex));
      column = cells.columnAt(i) + 1;
    }
    rows.add(entries);
    return true;
  });
  return rows;
}
