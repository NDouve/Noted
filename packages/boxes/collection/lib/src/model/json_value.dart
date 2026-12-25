// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// How deep a kept JSON value may nest.
const int _maxDepth = 100;

/// An unmodifiable copy of [value]. Throws a [FormatException] for a number
/// that isn't finite (JSON can't write it back) and for too deep nesting.
Object? freezeJson(Object? value, [int depth = 0]) {
  if (depth > _maxDepth) throw const FormatException('The data is nested too deep.');
  switch (value) {
    case null || String() || bool():
      return value;
    case num():
      if (!value.isFinite) throw const FormatException('A number is out of range.');
      return value;
    case List():
      return List<Object?>.unmodifiable([for (final item in value) freezeJson(item, depth + 1)]);
    case Map():
      return freezeJsonMap(value, const {}, depth);
    default:
      throw const FormatException('Not JSON.');
  }
}

/// The entries of [map] whose keys aren't in [known], frozen.
Map<String, Object?> freezeJsonMap(Map<Object?, Object?> map, [Set<String> known = const {}, int depth = 0]) {
  Map<String, Object?>? kept;
  map.forEach((key, value) {
    if (known.contains(key)) return;
    if (key is! String) throw const FormatException('Not JSON.');
    (kept ??= {})[key] = freezeJson(value, depth + 1);
  });
  return kept == null ? const {} : Map.unmodifiable(kept!);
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

/// The UTF-8 bytes of [value] as `jsonEncode` writes it, counted without
/// writing it.
int jsonBytes(Object? value) {
  switch (value) {
    case null || true:
      return 4;
    case false:
      return 5;
    case String():
      return jsonTextBytes(value);
    case num():
      return value.toString().length;
    case List():
      var bytes = value.isEmpty ? 2 : 1 + value.length;
      for (final item in value) {
        bytes += jsonBytes(item);
      }
      return bytes;
    case Map():
      var bytes = value.isEmpty ? 2 : 1 + 2 * value.length;
      value.forEach((key, item) => bytes += jsonTextBytes(key as String) + jsonBytes(item));
      return bytes;
    default:
      throw ArgumentError.value(value, 'value', 'Not JSON.');
  }
}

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

/// The UTF-8 bytes of [text] as a JSON string, as `jsonEncode` escapes it.
int jsonTextBytes(String text) {
  var bytes = text.length + 2;
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    if (unit < 0x80) {
      if (unit == 0x22 || unit == 0x5c) {
        bytes++;
      } else if (unit < 0x20) {
        bytes += unit == 0x08 || unit == 0x09 || unit == 0x0a || unit == 0x0c || unit == 0x0d ? 1 : 5;
      }
    } else if (unit < 0x800 || _isPaired(text, i)) {
      bytes++;
    } else {
      bytes += unit & 0xf800 == 0xd800 ? 5 : 2;
    }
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
num jsonNumber(num value) =>
    value is double && value == value.truncateToDouble() && value.abs() <= 9007199254740991 ? value.toInt() : value;
