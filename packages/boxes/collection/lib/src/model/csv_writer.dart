// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_core/noted_core.dart' show flowCsvGuard;

import 'collection_cell.dart';
import 'collection_data.dart';
import 'collection_limits.dart';
import 'collection_table.dart';

/// A file made from a box.
final class CollectionExport {
  const CollectionExport(this.bytes, this.notice);

  final Uint8List bytes;

  /// What the file doesn't have, or null.
  final String? notice;
}

/// What a file or the clipboard gets of a value: its text, with the guard
/// apostrophe before one that a spreadsheet would run.
String guardedText(CollectionCell cell) => switch (cell) {
  NumberCell() || DateCell() || CheckboxCell() => cell.text,
  UnreadableCell() => '',
  _ => flowCsvGuard(cell.plainText),
};

/// Every record and field of [data] in saved order as CSV (RFC 4180, CRLF,
/// UTF-8 with a byte order mark).
CollectionExport collectionToCsv(CollectionData data) {
  final table = readTable(data)!;
  final text = StringBuffer('\ufeff');
  void line(Iterable<String> values) => text
    ..write(values.map(_quoted).join(','))
    ..write('\r\n');

  line(table.columns.map((column) => flowCsvGuard(column.field.heading)));
  var unreadable = 0;
  for (var row = 0; row < table.length; row++) {
    line([
      for (final value in table.rowAt(row))
        () {
          if (value.isUnreadable) unreadable++;
          return guardedText(value.cell);
        }(),
    ]);
  }
  return CollectionExport(
    utf8.encode(text.toString()),
    unreadable == 0
        ? null
        : '${groupedCount(unreadable)} ${unreadable == 1 ? 'value' : 'values'} from a newer version of Noted left blank.',
  );
}

// Some programs split a file at `;` or tab, whatever its name says.
String _quoted(String text) => text.contains(RegExp('[,;"\t\r\n]')) ? '"${text.replaceAll('"', '""')}"' : text;
