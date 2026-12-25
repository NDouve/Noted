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
/// item's `id` is a changed form of it, and so is the one item without an `id`
/// that differs when all others are the same; everything else is encoded.
///
/// Stored items can decode alike and still differ as written, in a number that
/// can't be decoded exactly. When some of them went, the items before and after
/// say which one is left; when they don't, it is encoded from its value, so that
/// it never gets a number of an item that went. A number too large for a double
/// can't be encoded: it takes the text of a stored one in its place, whichever
/// that is, else a number that reads the same ([_fresh]).
///
/// For a write into a box's content (invariant 2): what the write isn't about
/// keeps its bytes. Call it only for data the caller may decode.
RawJson encodeKeepingStored(Object? value, RawJson stored) => RawJson.trusted(_encode(value, stored.text, stored.decode()));

String _encode(Object? value, String stored, Object? decoded) {
  if (jsonValuesEqual(value, decoded)) return stored;
  if (value is Map && decoded is Map) return _encodeObject(value, stored, decoded);
  if (value is List && decoded is List) return _encodeList(value, stored, decoded);
  return _fresh(value);
}

// [value] encoded. Never fails for a number JSON can't write: infinity, which
// is what a number too large for a double decodes to, takes the text it has at
// the same place in [stored] ([decoded]), else one that decodes to it; NaN, which
// no JSON decodes to, is null.
String _fresh(Object? value, [String? stored, Object? decoded]) {
  if (value is num && !value.isFinite) {
    if (stored != null && value == decoded) return stored;
    return value.isNaN ? 'null' : (value.isNegative ? '-1e999' : '1e999');
  }
  try {
    return jsonEncode(value);
  } on JsonUnsupportedObjectError {
    if (value is Map) {
      final members = {
        if (stored != null && decoded is Map)
          for (final (key, from, to) in JsonSpanReader.objectEntrySpans(stored)) key: stored.substring(from, to),
      };
      return '{${[for (final e in value.entries) '${jsonEncode('${e.key}')}:${_fresh(e.value, members['${e.key}'], decoded is Map ? decoded[e.key] : null)}'].join(',')}}';
    }
    if (value is List) {
      final items = stored != null && decoded is List ? JsonSpanReader.readArray(stored) : const <RawJson>[];
      return '[${[for (var i = 0; i < value.length; i++) i < items.length ? _fresh(value[i], items[i].text, (decoded! as List)[i]) : _fresh(value[i])].join(',')}]';
    }
    rethrow;
  }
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
    if (!last.containsKey(e.key)) out.add('${jsonEncode('${e.key}')}:${_fresh(e.value)}');
  }
  return '{${out.join(',')}}';
}

String _encodeList(List<Object?> value, String stored, List<Object?> decoded) {
  final texts = JsonSpanReader.readArray(stored);
  // The stored items by their value, in order, and by their id.
  final equal = <_Value, List<int>>{};
  final byId = <Object, List<int>>{};
  for (var i = 0; i < decoded.length; i++) {
    (equal[_Value(decoded[i])] ??= []).add(i);
    final id = _idOf(decoded[i]);
    if (id != null) (byId[id] ??= []).add(i);
  }
  final alike = _AlikeItems(value, decoded, texts, equal);
  final taken = <_Value, int>{};
  final out = <String>[];
  for (var k = 0; k < value.length; k++) {
    final item = value[k];
    final key = _Value(item);
    final at = equal[key];
    if (at != null && alike.unclear(key, at)) {
      final i = alike.storedAt(k);
      out.add(i == null ? _fresh(item, texts[at.first].text, decoded[at.first]) : texts[i].text);
      continue;
    }
    final n = taken[key] ?? 0;
    if (at != null && n < at.length) {
      taken[key] = n + 1;
      out.add(texts[at[n]].text);
      continue;
    }
    if (at == null && k == alike.onlyChanged && _idOf(item) == null && _idOf(decoded[k]) == null) {
      out.add(_encode(item, texts[k].text, decoded[k]));
      continue;
    }
    final ids = byId[_idOf(item)];
    // An id written twice names no one item: no inexact number is taken by it.
    final unknown = ids == null || ids.length > 1 && ids.any((i) => !_decodesExactly(texts[i].text));
    if (unknown) {
      final like = ids?.first ?? at?.first;
      out.add(like == null ? _fresh(item) : _fresh(item, texts[like].text, decoded[like]));
    } else {
      out.add(_encode(item, texts[ids.first].text, decoded[ids.first]));
    }
  }
  return '[${out.join(',')}]';
}

// The stored items of a list that decode alike but differ as written, when the
// changed list has fewer of them.
final class _AlikeItems {
  _AlikeItems(this.value, this.decoded, this.texts, this.equal);

  final List<Object?> value;
  final List<Object?> decoded;
  final List<RawJson> texts;
  final Map<_Value, List<int>> equal;

  final Map<_Value, bool> _unclear = {};
  late final Map<_Value, int> _count = () {
    final m = <_Value, int>{};
    for (final v in value) {
      final k = _Value(v);
      m[k] = (m[k] ?? 0) + 1;
    }
    return m;
  }();

  // How many items at the start, and at the end, are the same in both lists.
  late final int _start = _same((i) => i, (i) => i);
  late final int _end = _same((i) => value.length - 1 - i, (i) => decoded.length - 1 - i);

  /// The place of the only item that differs between two lists of one length.
  late final int? onlyChanged =
      value.length == decoded.length && _start + _end + 1 == value.length ? _start : null;

  int _same(int Function(int) v, int Function(int) d) {
    var n = 0;
    while (n < value.length && n < decoded.length && jsonValuesEqual(value[v(n)], decoded[d(n)])) {
      n++;
    }
    return n;
  }

  /// Whether it isn't clear which of the stored items [at] those equal to [key]
  /// are.
  bool unclear(_Value key, List<int> at) =>
      at.length > 1 &&
      (_unclear[key] ??=
          at.any((i) => texts[i].text != texts[at.first].text) &&
          _count[key]! < at.length &&
          at.any((i) => !jsonTextsEqual(texts[i].text, texts[at.first].text)));

  /// The stored item that item [k] of the changed list is by the items before it
  /// or after it, or null when neither says so or they disagree.
  int? storedAt(int k) {
    final a = k < _start ? k : null;
    final fromEnd = value.length - 1 - k;
    final b = fromEnd < _end ? decoded.length - 1 - fromEnd : null;
    if (a == null || b == null) return a ?? b;
    return jsonTextsEqual(texts[a].text, texts[b].text) ? a : null;
  }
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

/// Whether two JSON texts hold the same value, numbers as they are written: two
/// that decode to the same double can still differ. Throws a [FormatException]
/// for a text that is no JSON.
bool jsonTextsEqual(String a, String b) => a == b || _exact(a) == _exact(b);

bool _decodesExactly(String text) => _exact(text) == _exact(_fresh(jsonDecode(text)));

// [text] with one spelling for each value: object keys sorted (the last of a key
// written twice), strings decoded and encoded, numbers as digits and exponent.
String _exact(String text) {
  final t = text.trim();
  if (t.startsWith('{')) {
    final members = {for (final (key, from, to) in JsonSpanReader.objectEntrySpans(t)) key: t.substring(from, to)};
    return '{${[for (final k in members.keys.toList()..sort()) '${jsonEncode(k)}:${_exact(members[k]!)}'].join(',')}}';
  }
  if (t.startsWith('[')) return '[${[for (final x in JsonSpanReader.readArray(t)) _exact(x.text)].join(',')}]';
  final n = _number.firstMatch(t);
  if (n == null) return jsonEncode(jsonDecode(t));
  final fraction = n[3] ?? '';
  final digits = '${n[2]}$fraction'.replaceFirst(RegExp('^0+'), '');
  final kept = digits.replaceFirst(RegExp(r'0+$'), '');
  if (kept.isEmpty) return '0';
  final exponent = BigInt.parse(n[4] ?? '0') + BigInt.from(digits.length - kept.length - fraction.length);
  return '${n[1]}${kept}e$exponent';
}

final RegExp _number = RegExp(r'^(-?)(\d+)(?:\.(\d+))?(?:[eE]([+-]?\d+))?$');
