// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

/// How deep a kept JSON value may nest.
const int _maxDepth = 100;

/// An unmodifiable copy of [value]. Throws a [FormatException] for too deep
/// nesting.
Object? freezeJson(Object? value, [int depth = 0]) {
  if (depth > _maxDepth) throw const FormatException('The data is nested too deep.');
  switch (value) {
    case null || String() || bool() || num():
      return value;
    case List():
      return List<Object?>.unmodifiable([for (final item in value) freezeJson(item, depth + 1)]);
    case Map():
      final kept = <String, Object?>{};
      value.forEach((key, item) {
        if (key is! String) throw const FormatException('Not JSON.');
        kept[key] = freezeJson(item, depth + 1);
      });
      return Map<String, Object?>.unmodifiable(kept);
    default:
      throw const FormatException('Not JSON.');
  }
}

/// Whether two JSON values are equal in depth, whatever the order of keys.
bool jsonEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    return a.length == b.length && a.entries.every((e) => b.containsKey(e.key) && jsonEquals(e.value, b[e.key]));
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!jsonEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// A hash that agrees with [jsonEquals].
int jsonHash(Object? value) => switch (value) {
  Map() => Object.hashAllUnordered(value.entries.map((e) => Object.hash(e.key, jsonHash(e.value)))),
  List() => Object.hashAll(value.map(jsonHash)),
  _ => value.hashCode,
};

/// How many bytes were encoded only to count them, for the tests that count
/// work.
int debugJsonEncoded = 0;

/// The UTF-8 bytes of [value] as JSON. Throws a [JsonUnsupportedObjectError]
/// for a number JSON can't write.
int jsonBytes(Object? value) {
  final bytes = utf8Bytes(jsonEncode(value));
  debugJsonEncoded += bytes;
  return bytes;
}

/// Whether JSON can write every number in [value].
bool isJsonWritable(Object? value) => switch (value) {
  num() => value.isFinite,
  List() => value.every(isJsonWritable),
  Map() => value.values.every(isJsonWritable),
  _ => true,
};

/// The UTF-8 bytes of [text].
int utf8Bytes(String text) {
  var bytes = text.length;
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    if (unit < 0x80) continue;
    // Each half of a pair is two of its four bytes; a lone half is written as
    // the three of U+FFFD.
    bytes += unit < 0x800 || _isPaired(text, i) ? 1 : 2;
  }
  return bytes;
}

bool _isPaired(String text, int i) {
  final unit = text.codeUnitAt(i);
  if (unit & 0xfc00 == 0xd800) return i + 1 < text.length && text.codeUnitAt(i + 1) & 0xfc00 == 0xdc00;
  return unit & 0xfc00 == 0xdc00 && i > 0 && text.codeUnitAt(i - 1) & 0xfc00 == 0xd800;
}

/// [text] cut to [length] code units, without half a character at its end.
String cutText(String text, int length) {
  if (text.length <= length) return text;
  return text.substring(0, length > 0 && text.codeUnitAt(length - 1) & 0xfc00 == 0xd800 ? length - 1 : length);
}

/// [value] as JSON writes it: a whole number without a decimal point.
num jsonNumber(double value) =>
    value == value.truncateToDouble() && value.abs() <= 9007199254740991 ? value.toInt() : value;
