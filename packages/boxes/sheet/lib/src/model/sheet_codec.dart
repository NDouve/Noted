// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' hide foldText;
import 'package:noted_core/sheet.dart';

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
  SheetData decode(Object? json, int storedVersion) => decodeSheet(json);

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

  /// No values: the MCP server makes its own text for AI (`sheetAiText`).
  @override
  AiExposure aiExposure(SheetData data) => const AiPlaceholder('Sheet box');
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
