// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_core/noted_core.dart' show flowCsvGuard;

import '../data/data_value.dart';
import '../data/query_result.dart';
import 'shown_value.dart';
import 'visual_data.dart';

/// Every row of [result] as CSV (RFC 4180, CRLF, UTF-8 with a byte order mark),
/// also those a drawing leaves out: a header with the units, dates as ISO,
/// numbers in full and without grouping, nothing for no value. A text a
/// spreadsheet would run gets the guard apostrophe the flow export writes.
Uint8List resultToCsv(VisualData data, QueryResult result) {
  final text = StringBuffer('\ufeff');
  void line(Iterable<Object?> cells) {
    text
      ..writeAll(cells.map(_field), ',')
      ..write('\r\n');
  }

  line(resultColumns(data, result).map((column) => column.header));
  result.rows.forEach(line);
  return utf8.encode('$text');
}

String _field(Object? value) {
  if (value is DataFault) return '';
  final text = value is String ? flowCsvGuard(value) : valueText(value);
  // Some programs split a file at `;` or tab, whatever its name says.
  return text.contains(_special) ? '"${text.replaceAll('"', '""')}"' : text;
}

final RegExp _special = RegExp('[,;"\t\r\n]');
