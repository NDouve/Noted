// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'import_limits.dart';

/// The text of the file [bytes] called [name], without its byte order mark,
/// and what to say about its encoding (null for nothing).
///
/// UTF-16 with a byte order mark is read as that, valid UTF-8 as UTF-8.
/// Anything else is read as Windows-1252, except the valid UTF-8 characters of
/// a file that has more of those than of other bytes: that one is UTF-8 with
/// some damage, as is one with UTF-8's own mark.
///
/// Throws an [ImportException] for a file that isn't text: it isn't UTF-8 and
/// has a NUL character.
({String text, String? notice}) decodeImportText(String name, Uint8List bytes) {
  final (:text, :encoding) = _decode(bytes);
  if (encoding != _Encoding.utf8 && text.contains('\x00')) throw const ImportException('is not a text file');
  return (
    text: text,
    notice: switch (encoding) {
      _Encoding.utf8 || _Encoding.utf16 => null,
      _Encoding.damagedUtf16 => '"$name": characters that can\'t be read are shown as \ufffd.',
      _Encoding.western => '"$name" isn\'t UTF-8: read as Western European. Check the accents.',
    },
  );
}

/// The text of the first [length] of [bytes], or a little less, read as
/// [decodeImportText] does. It never throws.
String decodeImportHead(Uint8List bytes, int length) {
  if (bytes.length <= length) return _decode(bytes).text;
  var end = length;
  if (_utf16Endian(bytes) != null) {
    end -= end % 2;
  } else {
    // Not through the middle of a UTF-8 character.
    while (end > length - 3 && end > 0 && bytes[end] & 0xC0 == 0x80) {
      end--;
    }
  }
  return _decode(Uint8List.sublistView(bytes, 0, end)).text;
}

enum _Encoding { utf8, utf16, damagedUtf16, western }

({String text, _Encoding encoding}) _decode(Uint8List bytes) {
  if (_utf16Endian(bytes) case final endian?) return _utf16(bytes, endian);
  try {
    return (text: utf8.decode(bytes), encoding: _Encoding.utf8);
  } on FormatException {
    return (text: _western(bytes), encoding: _Encoding.western);
  }
}

/// The byte order that the mark at the start of [bytes] says, or null.
Endian? _utf16Endian(Uint8List bytes) => switch (bytes) {
  [0xFF, 0xFE, ...] => Endian.little,
  [0xFE, 0xFF, ...] => Endian.big,
  _ => null,
};

({String text, _Encoding encoding}) _utf16(Uint8List bytes, Endian endian) {
  final data = ByteData.sublistView(bytes);
  final odd = bytes.length.isOdd;
  final units = Uint16List(bytes.length ~/ 2 - 1 + (odd ? 1 : 0));
  for (var i = 0, at = 2; at + 1 < bytes.length; i++, at += 2) {
    units[i] = data.getUint16(at, endian);
  }
  // Half a character at the end, and half a surrogate pair.
  var isDamaged = odd;
  if (odd) units[units.length - 1] = 0xFFFD;
  for (var i = 0; i < units.length; i++) {
    if (units[i] & 0xF800 != 0xD800) continue;
    if (units[i] < 0xDC00 && i + 1 < units.length && units[i + 1] & 0xFC00 == 0xDC00) {
      i++;
    } else {
      units[i] = 0xFFFD;
      isDamaged = true;
    }
  }
  return (text: String.fromCharCodes(units), encoding: isDamaged ? _Encoding.damagedUtf16 : _Encoding.utf16);
}

/// [bytes] that aren't valid UTF-8 as Windows-1252: see [decodeImportText].
String _western(Uint8List bytes) {
  final hasMark = bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF;
  final start = hasMark ? 3 : 0;
  var characters = 0, others = 0;
  for (var i = start; i < bytes.length;) {
    final n = _utf8Length(bytes, i);
    if (n == 0) others++;
    if (n > 1) characters++;
    i += n == 0 ? 1 : n;
  }
  final keepsUtf8 = hasMark || characters > others;

  final out = StringBuffer();
  // What was read since the last UTF-8 character.
  final units = Uint16List(bytes.length);
  var count = 0;
  for (var i = start; i < bytes.length;) {
    final b = bytes[i];
    final n = keepsUtf8 ? _utf8Length(bytes, i) : 0;
    if (n > 1) {
      out
        ..write(String.fromCharCodes(units, 0, count))
        ..write(utf8.decode(Uint8List.sublistView(bytes, i, i + n)));
      count = 0;
      i += n;
      continue;
    }
    units[count++] = b >= 0x80 && b < 0xA0 ? _windows1252[b - 0x80] : b;
    i++;
  }
  out.write(String.fromCharCodes(units, 0, count));
  return out.toString();
}

/// The length of the valid UTF-8 character at [i] of [bytes], 0 if there is
/// none.
int _utf8Length(Uint8List bytes, int i) {
  final b = bytes[i];
  if (b < 0x80) return 1;
  final n = switch (b) {
    >= 0xC2 && <= 0xDF => 2,
    >= 0xE0 && <= 0xEF => 3,
    >= 0xF0 && <= 0xF4 => 4,
    _ => 0,
  };
  if (n == 0 || i + n > bytes.length) return 0;
  for (var k = 1; k < n; k++) {
    if (bytes[i + k] & 0xC0 != 0x80) return 0;
  }
  final second = bytes[i + 1];
  final isValid = switch (b) {
    0xE0 => second >= 0xA0, // overlong
    0xED => second < 0xA0, // a surrogate
    0xF0 => second >= 0x90, // overlong
    0xF4 => second < 0x90, // past U+10FFFF
    _ => true,
  };
  return isValid ? n : 0;
}

/// Windows-1252 from 0x80 to 0x9F; the rest is as in Unicode. The five bytes it
/// doesn't use stay control characters, as in a browser.
const List<int> _windows1252 = [
  0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, //
  0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
  0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
  0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178,
];
