// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'map_features.dart';
import 'map_limits.dart';
import 'map_text.dart';

/// How a table's text is written.
enum DbfText { utf8, windows1252, latin1 }

/// One column: where it is in a row, and its type's letter.
typedef DbfColumn = ({int offset, int length, int type});

/// What a `.dbf` says before its rows.
final class DbfHead {
  const DbfHead({
    required this.rows,
    required this.length,
    required this.rowLength,
    required this.columns,
    required this.fields,
    required this.leftOut,
    required this.text,
    required this.asciiPage,
  });

  /// The most bytes a header has: 255 fields, the end mark and FoxPro's link to
  /// its database.
  static const int mostBytes = 32 + 32 * MapLimits.fields + 1 + 263;

  final int rows;

  /// The bytes before the first row, and of each row.
  final int length;
  final int rowLength;

  /// The columns that are read, each the field at the same index.
  final List<DbfColumn> columns;
  final List<MapField> fields;

  /// The names of the columns that hold bytes and not text.
  final List<String> leftOut;

  final DbfText text;

  /// The table's code page when it is one that is only read as far as it is
  /// ASCII; null for one of [text].
  final String? asciiPage;
}

/// How a table's text is read, and [DbfHead.asciiPage].
typedef _Encoding = ({DbfText text, String? asciiPage});

/// The number of rows the header in [bytes] states, checked against [length],
/// the file's whole length.
int readDbfRows(String file, Uint8List bytes, int length) {
  if (bytes.length < 33) throw MapFileException.damaged(file, 'is too short to be a table.');
  final data = ByteData.sublistView(bytes);
  switch (bytes[0]) {
    case 0x03 || 0x83 || 0x8B || 0x43 || 0x63 || 0xCB || 0xF5 || 0x30 || 0x31 || 0x32:
      break;
    case final version when version & 7 == 4:
      throw MapFileException.unsupported(file, 'is a dBASE 7 table, which a map can’t read. Save it as dBASE IV.');
    default:
      throw MapFileException.damaged(file, 'isn’t a dBASE table.');
  }
  final rows = data.getUint32(4, Endian.little);
  final head = data.getUint16(8, Endian.little);
  final row = data.getUint16(10, Endian.little);
  if (head < 33 || head > length || row < 1) throw MapFileException.damaged(file, 'has a header that can’t be right.');
  if (rows > (length - head) ~/ row) {
    throw MapFileException.damaged(file, 'ends before the ${groupedCount(rows)} rows its header states.');
  }
  return rows;
}

/// Reads and checks the header. [bytes] holds at least the first
/// [DbfHead.mostBytes] of the file's [length], or all of it. [cpg] is the text
/// of the `.cpg`, which goes before the table's own language byte.
DbfHead readDbfHead(String file, Uint8List bytes, int length, {String cpgFile = '', Uint8List? cpg}) {
  final rows = readDbfRows(file, bytes, length);
  final data = ByteData.sublistView(bytes);
  final head = data.getUint16(8, Endian.little);
  final rowLength = data.getUint16(10, Endian.little);
  final (:text, :asciiPage) = _cpgEncoding(cpgFile, cpg) ?? _languageEncoding(file, bytes[29]);
  final foxPro = bytes[0] & 0xF0 == 0x30;
  final columns = <DbfColumn>[];
  final fields = <MapField>[];
  final leftOut = <String>[];
  final names = FieldNames();
  var at = 32;
  var offset = 1;
  while (true) {
    if (at >= head || at >= bytes.length) throw MapFileException.damaged(file, 'has a list of fields without an end.');
    if (bytes[at] == 0x0D) break;
    if (at + 32 > head || at + 32 > bytes.length) {
      throw MapFileException.damaged(file, 'has a list of fields without an end.');
    }
    final position = (at - 32) ~/ 32;
    if (position == MapLimits.fields) throw MapFileException.tooManyFields(file);
    final type = bytes[at + 11];
    final fieldLength = bytes[at + 16];
    if (offset + fieldLength > rowLength) {
      throw MapFileException.damaged(file, 'has fields that are longer than its rows.');
    }
    final flags = foxPro ? bytes[at + 18] : 0;
    // FoxPro's own column (`_NullFlags`) isn't the user's, so it isn't named.
    if (flags & _systemColumn == 0) {
      final rawName = Uint8List.sublistView(bytes, at, at + 11);
      if (asciiPage != null && !_isAscii(rawName)) throw _notAscii(file, asciiPage);
      final name = names.unique(_decode(text, rawName), position);
      if (_isBinary(type, fieldLength, foxPro: foxPro, flags: flags)) {
        leftOut.add(name);
      } else {
        columns.add((offset: offset, length: fieldLength, type: type));
        fields.add((name: name, type: _typeOf(type)));
      }
    }
    offset += fieldLength;
    at += 32;
  }
  if (offset != rowLength) throw MapFileException.damaged(file, 'has rows that are longer than its fields.');
  // After the end mark: nothing, a filler byte, or FoxPro's link.
  final rest = head - at - 1;
  if (!(rest == 0 ||
      (rest == 1 && at + 1 < bytes.length && bytes[at + 1] == 0) ||
      (rest == 263 && foxPro))) {
    throw MapFileException.damaged(file, 'has a header that can’t be right.');
  }
  return DbfHead(
    rows: rows,
    length: head,
    rowLength: rowLength,
    columns: columns,
    fields: fields,
    leftOut: leftOut,
    text: text,
    asciiPage: asciiPage,
  );
}

/// Reads a whole table: its header, and that each row is one.
DbfValues readDbf(String file, Uint8List bytes, {String cpgFile = '', Uint8List? cpg, MapReadMeter? meter}) {
  final head = readDbfHead(file, bytes, bytes.length, cpgFile: cpgFile, cpg: cpg);
  final end = head.length + head.rows * head.rowLength;
  if (end < bytes.length && bytes[end] != 0x1A) {
    throw MapFileException.damaged(file, 'has more in it than the ${groupedCount(head.rows)} rows its header states.');
  }
  var deleted = 0;
  for (var at = head.length; at < end; at += head.rowLength) {
    switch (bytes[at]) {
      case _live:
        break;
      case _deleted:
        deleted++;
      default:
        throw MapFileException.damaged(file, 'has a row that doesn’t start as one.');
    }
  }
  meter?.steps += head.rows;
  if (head.asciiPage case final page?) _checkAscii(file, bytes, head, page, meter);
  // A part of a zip is a view of the whole zip, which would be held with it.
  final own = bytes.lengthInBytes == bytes.buffer.lengthInBytes ? bytes : Uint8List.fromList(bytes);
  return DbfValues._(head, own, deleted);
}

const int _live = 0x20;
const int _deleted = 0x2A;

/// Refuses a table of [page] with text that isn't ASCII. What is never shown as
/// text doesn't count: deleted rows, and numbers and times written as bytes.
void _checkAscii(String file, Uint8List bytes, DbfHead head, String page, MapReadMeter? meter) {
  final written = [
    for (final column in head.columns)
      if (column.length > 0 && !const {_integer, _double, _time}.contains(column.type)) column,
  ];
  for (var row = 0; row < head.rows; row++) {
    final start = head.length + row * head.rowLength;
    if (bytes[start] == _deleted) continue;
    for (final column in written) {
      final from = start + column.offset;
      if (!_isAscii(Uint8List.sublistView(bytes, from, from + column.length))) throw _notAscii(file, page);
    }
    meter?.steps += head.rowLength;
  }
}

/// Whether [raw] is ASCII up to its first zero byte, where its text ends.
bool _isAscii(Uint8List raw) {
  for (final byte in raw) {
    if (byte == 0) return true;
    if (byte >= 0x80) return false;
  }
  return true;
}

MapFileException _notAscii(String file, String page) => MapFileException.unsupported(
  file,
  'has text in $page that isn’t plain ASCII, which a map can’t read. Save it as UTF-8.',
);

/// A table's values: its bytes, and each value decoded when it is asked for.
final class DbfValues implements MapFieldValues {
  const DbfValues._(this.head, this._bytes, this.deletedRows);

  final DbfHead head;
  final Uint8List _bytes;
  final int deletedRows;

  bool isDeleted(int row) => _bytes[head.length + row * head.rowLength] == _deleted;

  @override
  int get heldBytes => _bytes.length;

  /// The value as text; empty also for a deleted row, and for a row or a field
  /// there isn't.
  @override
  String valueOf(int feature, int field) {
    if (feature < 0 || feature >= head.rows || field < 0 || field >= head.columns.length) return '';
    if (isDeleted(feature)) return '';
    final column = head.columns[field];
    final start = head.length + feature * head.rowLength + column.offset;
    final raw = Uint8List.sublistView(_bytes, start, start + column.length);
    final data = ByteData.sublistView(raw);
    final text = switch (column.type) {
      _yesNo => _yesOrNo(raw),
      _date => _dateText(raw),
      _integer => '${data.getInt32(0, Endian.little)}',
      _double => _doubleText(data.getFloat64(0, Endian.little)),
      _time => _timeText(data.getInt32(0, Endian.little), data.getInt32(4, Endian.little)),
      _number || _float => _numberText(raw),
      _ => _decode(head.text, raw).trimRight(),
    };
    return cutText(text, MapLimits.valueLength);
  }
}

const int _number = 0x4E; // N
const int _float = 0x46; // F
const int _yesNo = 0x4C; // L
const int _date = 0x44; // D
const int _integer = 0x49; // I
const int _double = 0x4F; // O
const int _time = 0x40; // @

/// FoxPro's flags of a column.
const int _systemColumn = 1;
const int _markedAsBytes = 4;

MapFieldType _typeOf(int type) => switch (type) {
  _number || _float || _integer || _double => MapFieldType.number,
  _yesNo => MapFieldType.yesNo,
  _date || _time => MapFieldType.date,
  _ => MapFieldType.text,
};

/// Whether a column holds bytes that aren't text and that this can't read. A
/// letter this doesn't know is text, but not in FoxPro's tables, whose other
/// types are all bytes. [flags] are FoxPro's, and 0 in another table.
bool _isBinary(int type, int length, {required bool foxPro, required int flags}) => switch (type) {
  0x43 => flags & _markedAsBytes != 0, // C
  _number || _float || _yesNo || _date => false,
  _integer => length != 4,
  _double || _time => length != 8,
  // B, G and M: dBASE writes the number of a memo block in ten digits.
  0x42 || 0x47 || 0x4D => foxPro || length != 10,
  // Y a sum of money, T a time, W a blob, P a picture, Q and V text of varying
  // length with its length in bytes, + a counter, 0 which values are absent.
  0x59 || 0x54 || 0x57 || 0x50 || 0x51 || 0x56 || 0x2B || 0x30 => true,
  _ => foxPro,
};

/// A number as it was written. Stars are how a table writes none.
String _numberText(Uint8List raw) {
  final text = _decode(DbfText.latin1, raw).trim();
  return text.startsWith('*') ? '' : text;
}

String _doubleText(double value) => value.isFinite ? '$value' : '';

String _yesOrNo(Uint8List raw) => switch (raw.isEmpty ? 0 : raw[0]) {
  0x54 || 0x74 || 0x59 || 0x79 => 'Yes', // T t Y y
  0x46 || 0x66 || 0x4E || 0x6E => 'No', // F f N n
  _ => '',
};

/// `YYYYMMDD` with its dashes; anything else as it is.
String _dateText(Uint8List raw) {
  final text = _decode(DbfText.latin1, raw).trim();
  if (text.isEmpty || text == '00000000') return '';
  if (text.length != 8 || !text.codeUnits.every((unit) => unit >= 0x30 && unit <= 0x39)) return text;
  return '${text.substring(0, 4)}-${text.substring(4, 6)}-${text.substring(6)}';
}

/// A Julian day number and the milliseconds since midnight.
String _timeText(int day, int milliseconds) {
  const unixEpoch = 2440588;
  const firstDay = 1721426; // 0001-01-01
  const lastDay = 5373484; // 9999-12-31
  if (day < firstDay || day > lastDay || milliseconds < 0 || milliseconds >= Duration.millisecondsPerDay) return '';
  final at = DateTime.fromMillisecondsSinceEpoch(
    (day - unixEpoch) * Duration.millisecondsPerDay + milliseconds,
    isUtc: true,
  );
  return at.toIso8601String().substring(0, 19).replaceFirst('T', ' ');
}

/// [raw] up to its first zero byte. A field is cut to its width by bytes, so
/// text can end in half a character; what can't be read is shown as U+FFFD.
String _decode(DbfText text, Uint8List raw) {
  final zero = raw.indexOf(0);
  final bytes = zero < 0 ? raw : Uint8List.sublistView(raw, 0, zero);
  final decoded = switch (text) {
    DbfText.utf8 => utf8.decode(bytes, allowMalformed: true),
    DbfText.latin1 => String.fromCharCodes(bytes),
    DbfText.windows1252 => String.fromCharCodes([
      for (final byte in bytes) byte >= 0x80 && byte < 0xA0 ? _windows1252[byte - 0x80] : byte,
    ]),
  };
  return decoded.replaceAll(_controls, ' ');
}

final RegExp _controls = RegExp('[\u0001-\u0008\u000B\u000C\u000E-\u001F\u007F-\u009F]');

/// 0x80 to 0x9F, where Windows-1252 differs from ISO 8859-1.
const List<int> _windows1252 = [
  0x20AC, 0xFFFD, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, //
  0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0xFFFD, 0x017D, 0xFFFD,
  0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
  0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0xFFFD, 0x017E, 0x0178,
];

/// The encoding a `.cpg` names; null without one.
_Encoding? _cpgEncoding(String file, Uint8List? cpg) {
  if (cpg == null) return null;
  checkFileLength(file, cpg.length, MapLimits.cpgBytes);
  final name = utf8.decode(cpg, allowMalformed: true).replaceAll(RegExp('[\u0000\uFEFF]'), '').trim();
  if (name.isEmpty) return null;
  final plain = name.toUpperCase().replaceAll(RegExp('[^A-Z0-9]'), '');
  final page = plain.replaceFirst(RegExp(r'^(ANSI|OEM|IBM|CP|WINDOWS)(?=\d)'), '');
  switch (page) {
    case 'UTF8' || '65001':
      return (text: DbfText.utf8, asciiPage: null);
    case '1252' || 'ASCII' || 'USASCII' || '20127':
      return (text: DbfText.windows1252, asciiPage: null);
    case 'ISO88591' || '88591' || 'LATIN1' || '28591':
      return (text: DbfText.latin1, asciiPage: null);
  }
  if (_asciiPages.contains(page)) return (text: DbfText.latin1, asciiPage: 'code page $page');
  // ISO-8859-2, 88592, or Windows' number for it, 28592.
  final part = int.tryParse(RegExp(r'^(?:ISO)?8859(\d{1,2})$').firstMatch(page)?[1] ?? '') ?? _isoPart(page);
  if (_asciiIsoParts.contains(part)) return (text: DbfText.latin1, asciiPage: 'ISO 8859-$part');
  throw MapFileException.unsupported(
    file,
    'names the text encoding “${cutText(name, 40).replaceAll(_controls, ' ')}”, which a map can’t read.',
  );
}

/// The part of ISO 8859 that Windows numbers 28590 and up.
int? _isoPart(String page) => switch (int.tryParse(page)) {
  final number? when number > 28590 && number <= 28606 => number - 28590,
  _ => null,
};

_Encoding _languageEncoding(String file, int language) {
  if (const {0x00, 0x03, 0x57, 0x58, 0x59}.contains(language)) return (text: DbfText.windows1252, asciiPage: null);
  for (final MapEntry(key: page, value: languages) in _codePages.entries) {
    if (!languages.contains(language)) continue;
    if (_asciiPages.contains(page)) return (text: DbfText.latin1, asciiPage: 'code page $page');
    throw MapFileException.unsupported(file, 'has text in code page $page, which a map can’t read.');
  }
  throw MapFileException.unsupported(file, 'has text in an encoding a map doesn’t know (language code $language).');
}

/// The DOS and Windows code pages of one byte whose first half is ASCII. Not
/// 864, where `%` is another sign, nor those with characters of two bytes.
const Set<String> _asciiPages = {
  '437', '720', '737', '775', '850', '852', '855', '857', '858', '860', '861', '862', '863', '865', '866', '869', //
  '874', '1250', '1251', '1253', '1254', '1255', '1256', '1257', '1258',
};

/// The parts of ISO 8859 but the first, which is read whole. There is no 12.
const Set<int> _asciiIsoParts = {2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 14, 15, 16};

/// The code pages the language byte stands for, by their names.
const Map<String, List<int>> _codePages = {
  '437': [0x01, 0x09, 0x0B, 0x0D, 0x0F, 0x11, 0x15, 0x18, 0x19, 0x1B],
  '620': [0x69],
  '737': [0x6A, 0x86],
  '850': [0x02, 0x0A, 0x0E, 0x10, 0x12, 0x14, 0x16, 0x1A, 0x1D, 0x25, 0x37],
  '852': [0x1F, 0x22, 0x23, 0x40, 0x64, 0x87],
  '857': [0x6B, 0x88],
  '860': [0x24],
  '861': [0x67],
  '863': [0x1C, 0x6C],
  '865': [0x08, 0x17, 0x66],
  '866': [0x26, 0x65],
  '874': [0x50, 0x7C],
  '895': [0x68],
  '932': [0x13, 0x7B],
  '936': [0x4D, 0x7A],
  '949': [0x4E, 0x79],
  '950': [0x4F, 0x78],
  '1250': [0xC8],
  '1251': [0xC9],
  '1253': [0xCB],
  '1254': [0xCA],
  '1255': [0x7D],
  '1256': [0x7E],
  '1257': [0xCC],
  'Macintosh': [0x04, 0x96, 0x97, 0x98],
};
