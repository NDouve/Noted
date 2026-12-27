// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert' show latin1;
import 'dart:typed_data';

import 'data_field.dart' show exactNumber, longestNumber;
import 'source_table.dart';
import 'data_value.dart';
import 'file_text.dart';
import 'refusal.dart';
import 'report_limits.dart';
import 'run_token.dart';

/// A JSON file that is a list of flat records. Its columns are the keys, in the
/// order they first appear; a key that a record doesn't have is null.
final class JsonTable implements SourceTable {
  JsonTable._(this.columns, this._rows);

  /// Reads UTF-8 text, with or without a byte order mark.
  ///
  /// `dart:convert` would take the last of two equal keys and nest without a
  /// bound, so the file is read here: both are refused, as is everything else
  /// that isn't a list of flat records. A number that a double can't hold isn't
  /// changed: one written out in full stays text, and one beyond the range is
  /// a [DataFault].
  ///
  /// Throws a [ReportRefusal]. Null when the run was cancelled.
  static Future<JsonTable?> parse(
    Uint8List bytes, {
    RunToken? token,
    ReportLimits limits = const ReportLimits(),
  }) async {
    limits.checkFile(bytes.length);
    final run = token ?? RunToken();
    if (run.isCancelled) return null;
    final reader = _JsonReader(bytes, textStart(bytes));
    final columnOf = <String, int>{};
    // The last row that has each column, to find a repeated key.
    final lastRow = <int>[];
    final rows = <List<Object?>>[];
    var worked = 0;

    bool isDue() => reader.position - worked >= ReportLimits.bytesPerSlice;
    Future<bool> pause() {
      run.work += reader.position - worked;
      worked = reader.position;
      return run.pause();
    }

    if (!reader.take(_Byte.openList)) throw reader.refusal('the file must be a list of records, [{…}, {…}]');
    if (!reader.take(_Byte.closeList)) {
      do {
        if (!reader.take(_Byte.openRecord)) throw reader.refusal('the list must hold records, {…}, and nothing else');
        limits.checkTable(rows.length + 1, columnOf.length);
        final row = List<Object?>.filled(columnOf.length, null, growable: true);
        if (!reader.take(_Byte.closeRecord)) {
          do {
            final keyAt = reader.place();
            final key = reader.readKey();
            final column = columnOf.putIfAbsent(key, () => columnOf.length);
            if (column == lastRow.length) {
              limits.checkTable(rows.length + 1, column + 1);
              lastRow.add(-1);
              row.add(null);
            }
            if (lastRow[column] == rows.length) {
              throw reader.refusal('“${_short(key)}” appears twice in one record', at: keyAt);
            }
            lastRow[column] = rows.length;
            row[column] = reader.readValue(key);
            if (isDue() && !await pause()) return null;
          } while (reader.take(_Byte.comma));
          if (!reader.take(_Byte.closeRecord)) throw reader.refusal('a comma or } is missing');
        }
        rows.add(row);
        if (isDue() && !await pause()) return null;
      } while (reader.take(_Byte.comma));
      if (!reader.take(_Byte.closeList)) throw reader.refusal('a comma or ] is missing');
    }
    if (reader.place() < bytes.length) throw reader.refusal('there is text behind the list');
    run.work += reader.position - worked;
    return JsonTable._(List.unmodifiable(columnsNamed(columnOf.keys)), rows);
  }

  @override
  final List<TableColumn> columns;

  /// The values of each row, up to the last column known when it was read.
  final List<List<Object?>> _rows;

  @override
  int get rowCount => _rows.length;

  @override
  bool get isUntyped => false;

  @override
  Object? valueAt(int row, int column) {
    final values = _rows[row];
    return column < values.length ? values[column] : null;
  }
}

/// The start of a key, for a sentence.
String _short(String key) => key.length <= 40 ? key : '${String.fromCharCodes(key.runes.take(40))}…';

abstract final class _Byte {
  static const int openList = 0x5B, closeList = 0x5D, openRecord = 0x7B, closeRecord = 0x7D;
  static const int comma = 0x2C, colon = 0x3A, quote = 0x22, backslash = 0x5C;
}

/// Reads the tokens of a flat list. Nothing in it calls itself, so no file is
/// nested too deep for it.
final class _JsonReader {
  _JsonReader(this.bytes, this.position);

  final Uint8List bytes;

  /// The first byte that isn't read.
  int position;

  static final RegExp _number = RegExp(r'^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?([eE][+-]?[0-9]+)?$');

  ReportRefusal refusal(String reason, {int? at}) =>
      ReportRefusal.badFile('Line ${lineAt(bytes, at ?? position)}: $reason.');

  /// Where the next token starts.
  int place() {
    while (position < bytes.length) {
      final byte = bytes[position];
      if (byte != 0x20 && byte != 0x0A && byte != 0x0D && byte != 0x09) break;
      position++;
    }
    return position;
  }

  /// Reads [byte] when it comes next.
  bool take(int byte) {
    if (place() >= bytes.length || bytes[position] != byte) return false;
    position++;
    return true;
  }

  /// Reads a key and its colon.
  String readKey() {
    if (!take(_Byte.quote)) throw refusal('a key in quotation marks is missing');
    final key = _readText();
    if (!take(_Byte.colon)) throw refusal('a colon is missing');
    return key;
  }

  Object? readValue(String key) {
    if (take(_Byte.quote)) return _readText();
    if (position < bytes.length && (bytes[position] == _Byte.openList || bytes[position] == _Byte.openRecord)) {
      throw refusal('“${_short(key)}” holds a list or a record. Only flat records can be read');
    }
    final start = position;
    while (position < bytes.length && _isWord(bytes[position])) {
      position++;
    }
    if (position - start > longestNumber) throw refusal('“${_short(key)}” has a number that is too long', at: start);
    final word = latin1.decode(Uint8List.sublistView(bytes, start, position));
    if (word == 'null') return null;
    if (word == 'true') return true;
    if (word == 'false') return false;
    final match = _number.firstMatch(word);
    if (match == null) throw refusal('“${_short(key)}” has no value that JSON knows', at: start);
    final hasExponent = match[1] != null;
    return exactNumber(word, hasExponent: hasExponent) ?? (hasExponent ? const DataFault('range') : word);
  }

  static bool _isWord(int byte) =>
      byte >= 0x30 && byte <= 0x39 ||
      byte >= 0x41 && byte <= 0x5A ||
      byte >= 0x61 && byte <= 0x7A ||
      byte == 0x2B ||
      byte == 0x2D ||
      byte == 0x2E;

  /// Reads text behind its opening quotation mark.
  String _readText() {
    final opened = position - 1;
    StringBuffer? parts;
    var start = position;
    while (true) {
      if (position >= bytes.length) throw refusal('a quotation mark is opened and never closed', at: opened);
      final byte = bytes[position];
      if (byte == _Byte.quote) break;
      if (byte < 0x20) throw refusal('a line break or control character stands inside quotation marks');
      if (byte != _Byte.backslash) {
        position++;
        continue;
      }
      parts ??= StringBuffer();
      parts.write(decodeText(bytes, start, position));
      parts.writeCharCode(_readEscape());
      start = position;
    }
    final rest = decodeText(bytes, start, position++);
    if (parts == null) return rest;
    parts.write(rest);
    final text = '$parts';
    if (_hasLoneSurrogate(text)) throw refusal('the text has half a character (\\uD800 to \\uDFFF)', at: opened);
    return text;
  }

  /// Reads an escape and gives its UTF-16 code unit.
  int _readEscape() {
    final at = position++;
    final kind = position < bytes.length ? bytes[position++] : 0;
    switch (kind) {
      case _Byte.quote || _Byte.backslash || 0x2F:
        return kind;
      case 0x62:
        return 0x08;
      case 0x66:
        return 0x0C;
      case 0x6E:
        return 0x0A;
      case 0x72:
        return 0x0D;
      case 0x74:
        return 0x09;
      case 0x75 when position + 4 <= bytes.length:
        final digits = latin1.decode(Uint8List.sublistView(bytes, position, position + 4));
        if (_hex.hasMatch(digits)) {
          position += 4;
          return int.parse(digits, radix: 16);
        }
    }
    throw refusal('a backslash starts nothing that JSON knows', at: at);
  }

  static final RegExp _hex = RegExp(r'^[0-9A-Fa-f]{4}$');

  static bool _hasLoneSurrogate(String text) {
    for (var i = 0; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (unit < 0xD800 || unit > 0xDFFF) continue;
      if (unit > 0xDBFF || i + 1 == text.length) return true;
      final next = text.codeUnitAt(++i);
      if (next < 0xDC00 || next > 0xDFFF) return true;
    }
    return false;
  }
}
