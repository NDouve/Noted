// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import '../engine/limits.dart';
import '../engine/value.dart';
import 'encoded_size.dart';
import 'sheet_codec.dart';
import 'sheet_data.dart';
import 'sheet_limits.dart';

// The `.noted-sheet.json` file: `{"format": "noted-sheet", "v": 1, "data":
// <the box's data>}`. An import makes it in memory for the module to read.

/// The name ending of a sheet file.
const String sheetFileSuffix = '.noted-sheet.json';

/// The `format` value of a sheet file.
const String sheetFileFormat = 'noted-sheet';

/// What the file has around its data, at most.
const int _envelopeBytes = 256;

/// Whether [name] is a sheet file's name (any case).
bool isSheetFileName(String name) => name.toLowerCase().endsWith(sheetFileSuffix);

/// The sheet file of [data], ids and unknown keys included.
Uint8List encodeSheetFile(SheetData data) => utf8.encode(
  jsonEncode({'format': sheetFileFormat, 'v': const SheetCodec().dataVersion, 'data': const SheetCodec().encode(data)}),
);

/// What [decodeSheetFile] read.
sealed class SheetFileRead {
  const SheetFileRead();
}

final class SheetFileOk extends SheetFileRead {
  const SheetFileOk(this.data);

  final SheetData data;
}

/// The file was refused; [reason] follows the file's name.
final class SheetFileRefused extends SheetFileRead {
  const SheetFileRefused(this.reason);

  final String reason;
}

/// Reads a sheet file as saved data is read. Refused: not a sheet file, a
/// newer version, data that can't be read, and data over a cap. The size is
/// checked before anything is read.
SheetFileRead decodeSheetFile(List<int> bytes, {SheetLimits limits = const SheetLimits()}) {
  SheetFileRefused over(SheetRefusalReason reason) =>
      SheetFileRefused('is over a limit. ${refusalMessage(reason, limits)}');
  if (bytes.length > limits.encodedBytes + _envelopeBytes) return over(SheetRefusalReason.tooLarge);
  const codec = SheetCodec();
  final Object? json;
  try {
    json = jsonDecode(utf8.decode(bytes));
  } on FormatException {
    return const SheetFileRefused('is not a sheet file');
  }
  if (json is! Map || json['format'] != sheetFileFormat) return const SheetFileRefused('is not a sheet file');
  final version = json['v'];
  if (version is! int || version < 1) return const SheetFileRefused('is not a sheet file');
  if (version > codec.dataVersion) return const SheetFileRefused('was made by a newer version of Noted');
  final SheetData data;
  try {
    data = codec.decode(json['data'], version);
  } on FormatException {
    return const SheetFileRefused('holds a sheet that can\'t be read');
  }
  final reason = firstCapOver(data, limits);
  return reason == null ? SheetFileOk(data) : over(reason);
}

/// The first cap [data] is over, or null.
SheetRefusalReason? firstCapOver(SheetData data, SheetLimits limits) {
  if (data.sheets.length > limits.sheets) return SheetRefusalReason.tooManySheets;
  if (data.filled > limits.cells) return SheetRefusalReason.tooManyCells;
  if (data.styles.length > limits.styles) return SheetRefusalReason.tooManyStyles;
  SheetRefusalReason? long;
  for (final sheet in data.sheets) {
    sheet.visitStored((_, _, cell) {
      final content = cell.content;
      if (content is TextValue && content.value.length > limits.textLength) long ??= SheetRefusalReason.textTooLong;
      if (content is FormulaContent && content.source.length > FormulaLimits.formulaLength) {
        long ??= SheetRefusalReason.formulaTooLong;
      }
    });
  }
  if (long != null) return long;
  return data.estimatedBytes > limits.encodedBytes && encodedBytes(data) > limits.encodedBytes
      ? SheetRefusalReason.tooLarge
      : null;
}
