// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'raw_json.dart';

/// Encodes [value], a changed form of what [stored] decodes to, with every part
/// that didn't change copied from [stored] as it is written there: its escapes,
/// spacing, key order and numbers (one too large to decode exactly too). The
/// result decodes to [value].
///
/// An object keeps the members whose value is unchanged and is encoded member
/// by member where it isn't. In a list, an item equal to a stored one is that
/// one, in the stored order for equal items; another object with a stored
/// item's `id` is a changed form of it; everything else is encoded.
///
/// For a write into a box's content (invariant 2): what the write isn't about
/// keeps its bytes. Call it only for data the caller may decode.
RawJson encodeKeepingStored(Object? value, RawJson stored) => RawJson.trusted(_encode(value, stored.text, stored.decode()));

String _encode(Object? value, String stored, Object? decoded) {
  if (jsonValuesEqual(value, decoded)) return stored;
  if (value is Map && decoded is Map) return _encodeObject(value, stored, decoded);
  if (value is List && decoded is List) return _encodeList(value, stored, decoded);
  return jsonEncode(value);
}

String _encodeObject(Map<Object?, Object?> value, String stored, Map<Object?, Object?> decoded) {
  final members = JsonSpanReader.objectMemberSpans(stored);
  final values = JsonSpanReader.objectEntrySpans(stored);
  // Of a key written twice, a reader takes the last one. When its value changes
  // the earlier ones go, so that no reader finds an old value there.
  final last = {for (var i = 0; i < members.length; i++) members[i].$1: i};
  final out = <String>[];
  for (var i = 0; i < members.length; i++) {
    final (key, from, to) = members[i];
    if (!value.containsKey(key)) continue;
    if (last[key] != i) {
      if (jsonValuesEqual(value[key], decoded[key])) out.add(stored.substring(from, to));
      continue;
    }
    final (_, start, end) = values[i];
    out.add('${stored.substring(from, start)}${_encode(value[key], stored.substring(start, end), decoded[key])}');
  }
  for (final e in value.entries) {
    if (!last.containsKey(e.key)) out.add('${jsonEncode('${e.key}')}:${jsonEncode(e.value)}');
  }
  return '{${out.join(',')}}';
}

String _encodeList(List<Object?> value, String stored, List<Object?> decoded) {
  final texts = JsonSpanReader.readArray(stored);
  // The stored items by their value, in order, and by their id.
  final equal = <_Value, List<int>>{};
  final byId = <Object, int>{};
  for (var i = 0; i < decoded.length; i++) {
    (equal[_Value(decoded[i])] ??= []).add(i);
    final id = _idOf(decoded[i]);
    if (id != null) byId.putIfAbsent(id, () => i);
  }
  final taken = <_Value, int>{};
  final out = <String>[];
  for (final item in value) {
    final key = _Value(item);
    final at = equal[key];
    final n = taken[key] ?? 0;
    if (at != null && n < at.length) {
      taken[key] = n + 1;
      out.add(texts[at[n]].text);
      continue;
    }
    final i = byId[_idOf(item)];
    out.add(i == null ? jsonEncode(item) : _encode(item, texts[i].text, decoded[i]));
  }
  return '[${out.join(',')}]';
}

Object? _idOf(Object? item) => item is Map && item['id'] is String ? item['id'] : null;

// A decoded JSON value as a map key, by [jsonValuesEqual].
final class _Value {
  _Value(this.value) : hashCode = _hash(value);

  final Object? value;

  @override
  final int hashCode;

  @override
  bool operator ==(Object other) => other is _Value && other.hashCode == hashCode && jsonValuesEqual(other.value, value);

  static int _hash(Object? v) => switch (v) {
    Map() => Object.hashAllUnordered([for (final e in v.entries) Object.hash(e.key, _hash(e.value))]),
    List() => Object.hashAll([for (final x in v) _hash(x)]),
    _ => v.hashCode,
  };
}

/// Whether two decoded JSON values are equal: numbers by value, objects
/// whatever the order of their keys.
bool jsonValuesEqual(Object? a, Object? b) {
  if (a is Map && b is Map) {
    return a.length == b.length &&
        a.entries.every((e) => b.containsKey(e.key) && jsonValuesEqual(e.value, b[e.key]));
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!jsonValuesEqual(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}
