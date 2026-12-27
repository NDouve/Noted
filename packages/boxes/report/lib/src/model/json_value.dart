// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

/// How deep the data of a box may nest.
const int _maxDepth = 100;

/// The UTF-8 bytes of a box's data as JSON writes it, without those of an
/// embedded file (`source.file.data`). It stops as soon as it is past [most],
/// so data over a cap costs no more than the cap.
///
/// Throws a [FormatException] for what JSON can't write and for too deep
/// nesting.
int boxBytes(Object? json, int most) {
  final counter = _ByteCounter(most);
  counter.add(json, 0, true);
  return counter.bytes;
}

final class _ByteCounter {
  _ByteCounter(this.most);

  static const List<String> _embedded = ['source', 'file', 'data'];

  final int most;
  int bytes = 0;

  /// [isOnPath] is whether [value] is on the way to the embedded file.
  void add(Object? value, int depth, bool isOnPath) {
    if (bytes > most) return;
    if (depth > _maxDepth) throw const FormatException('The data is nested too deep.');
    switch (value) {
      case null:
        bytes += 4;
      case bool():
        bytes += value ? 4 : 5;
      case num():
        if (!value.isFinite) throw const FormatException('A number is out of range.');
        bytes += '$value'.length;
      case String():
        // Every character is a byte at least.
        bytes += value.length > most ? value.length : jsonTextBytes(value);
      case List():
        bytes += value.isEmpty ? 2 : 1 + value.length;
        for (final item in value) {
          add(item, depth + 1, false);
          if (bytes > most) return;
        }
      case Map():
        bytes += value.isEmpty ? 2 : 1 + 2 * value.length;
        for (final MapEntry(:key, value: item) in value.entries) {
          if (key is! String) throw const FormatException('Not JSON.');
          add(key, depth + 1, false);
          final isNext = isOnPath && depth < _embedded.length && key == _embedded[depth];
          if (isNext && depth == _embedded.length - 1 && item is String) {
            bytes += 2;
          } else {
            add(item, depth + 1, isNext);
          }
          if (bytes > most) return;
        }
      default:
        throw const FormatException('Not JSON.');
    }
  }
}

/// An unmodifiable copy of [value], which [boxBytes] has gone through.
Object? freezeJson(Object? value) => switch (value) {
  List() => List<Object?>.unmodifiable(value.map(freezeJson)),
  Map() => freezeJsonMap(value),
  _ => value,
};

Map<String, Object?> freezeJsonMap(Map<Object?, Object?> value) =>
    Map.unmodifiable({for (final MapEntry(:key, value: item) in value.entries) key! as String: freezeJson(item)});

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

/// [json] with [changes], a null taking a key away: known keys keep their
/// place, new ones come last.
Map<String, Object?> changedJson(Map<String, Object?> json, Map<String, Object?> changes) => Map.unmodifiable({
  for (final MapEntry(:key, :value) in json.entries)
    if (!changes.containsKey(key)) key: value else if (changes[key] != null) key: changes[key],
  for (final MapEntry(:key, :value) in changes.entries)
    if (value != null && !json.containsKey(key)) key: value,
});

/// [value] as JSON writes it: a whole number without a decimal point.
num jsonNumber(double value) =>
    value == value.truncateToDouble() && value.abs() <= 9007199254740991 ? value.toInt() : value;

/// The UTF-8 bytes of [text] as a JSON string, as `jsonEncode` escapes it.
int jsonTextBytes(String text) {
  var bytes = text.length + 2;
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    if (unit < 0x80) {
      if (unit == 0x22 || unit == 0x5c) {
        bytes++;
      } else if (unit < 0x20) {
        bytes += unit >= 0x08 && unit <= 0x0d && unit != 0x0b ? 1 : 5;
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

/// The UTF-8 bytes of [text].
int utf8Bytes(String text) => utf8.encode(text).length;

/// [text] on one line and in one cell, cut to [length] characters.
String oneLine(String text, int length) {
  var cut = text;
  if (text.length > length) {
    final end = text.codeUnitAt(length - 1) & 0xfc00 == 0xd800 ? length - 1 : length;
    cut = '${text.substring(0, end)}…';
  }
  return cut.replaceAll(_breaks, ' ');
}

/// Tabs and everything a reader could take for the end of a line.
final RegExp _breaks = RegExp('[\t\n\x0b\x0c\r\x85\u2028\u2029]+');

// Reading: a key that isn't there or holds null gives null, and a value of
// another shape makes the data unreadable.

Never badData(String message) => throw FormatException(message);

String? textAt(Map<String, Object?> json, String key) => switch (json[key]) {
  null => null,
  final String text => text,
  _ => badData('"$key" isn\'t text.'),
};

/// A text that names something, so it can't be empty.
String? idAt(Map<String, Object?> json, String key) => switch (textAt(json, key)) {
  '' => badData('"$key" is empty.'),
  final id => id,
};

bool? flagAt(Map<String, Object?> json, String key) => switch (json[key]) {
  null => null,
  final bool flag => flag,
  _ => badData('"$key" is neither true nor false.'),
};

int? countAt(Map<String, Object?> json, String key, {int least = 0, int most = 9007199254740991}) =>
    switch (json[key]) {
      null => null,
      final num count when count >= least && count <= most && count == count.truncate() => count.toInt(),
      _ => badData('"$key" isn\'t a count.'),
    };

Map<String, Object?>? mapAt(Map<String, Object?> json, String key) => switch (json[key]) {
  null => null,
  final Map<String, Object?> map => map,
  _ => badData('"$key" isn\'t an object.'),
};

List<T>? listAt<T extends Object>(Map<String, Object?> json, String key) => switch (json[key]) {
  null => null,
  final List<Object?> list => [for (final item in list) item is T ? item : badData('"$key" has a wrong entry.')],
  _ => badData('"$key" isn\'t a list.'),
};
