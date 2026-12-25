// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

/// A single JSON value held as the exact text it was read from or written as.
///
/// The core keeps every value it doesn't need to change as [RawJson] and
/// writes it back unchanged. This is how data from box types the core doesn't
/// support passes through load and save byte-for-byte (invariant 2).
final class RawJson {
  /// Wraps [text] without checking it. Only for text that [JsonSpanReader]
  /// produced or that was just encoded.
  const RawJson.trusted(this.text);

  /// Wraps [text] after checking that it is exactly one JSON value.
  factory RawJson.parse(String text) {
    JsonSpanReader._validate(text);
    return RawJson.trusted(text);
  }

  /// Encodes [value] with `jsonEncode`.
  factory RawJson.encode(Object? value) => RawJson.trusted(jsonEncode(value));

  static const RawJson nullValue = RawJson.trusted('null');

  final String text;

  /// The length of [text] in UTF-16 code units, to check a size before
  /// decoding.
  int get length => text.length;

  /// Decodes the value. Each call returns a fresh object.
  Object? decode() => jsonDecode(text);

  bool get isObject => text.startsWith('{');
  bool get isArray => text.startsWith('[');

  @override
  bool operator ==(Object other) => other is RawJson && other.text == text;

  @override
  int get hashCode => text.hashCode;

  @override
  String toString() => text;
}

/// A JSON object as an ordered list of keys and raw values.
///
/// Changing one value leaves every other value's text untouched.
final class RawObject {
  const RawObject(this.entries);

  static const RawObject empty = RawObject([]);

  /// Parses [text], which must be a JSON object.
  factory RawObject.parse(String text) => JsonSpanReader.readObject(text);

  final List<(String, RawJson)> entries;

  RawJson? operator [](String key) {
    for (final (k, v) in entries) {
      if (k == key) return v;
    }
    return null;
  }

  bool containsKey(String key) => this[key] != null;

  /// Returns a copy with [key] set to [value]. An existing key keeps its
  /// position; a new key is appended.
  RawObject set(String key, RawJson value) {
    var found = false;
    final next = <(String, RawJson)>[];
    for (final (k, v) in entries) {
      if (!found && k == key) {
        next.add((k, value));
        found = true;
      } else {
        next.add((k, v));
      }
    }
    if (!found) next.add((key, value));
    return RawObject(List.unmodifiable(next));
  }

  /// Returns a copy without [key].
  RawObject remove(String key) =>
      RawObject(List.unmodifiable(entries.where((e) => e.$1 != key)));

  String? string(String key) {
    final v = this[key]?.decode();
    return v is String ? v : null;
  }

  num? number(String key) {
    final v = this[key]?.decode();
    return v is num ? v : null;
  }

  int? integer(String key) {
    final v = this[key]?.decode();
    return v is int ? v : null;
  }

  /// Writes the object on one line. Values are emitted verbatim.
  RawJson toRaw() {
    final b = StringBuffer('{');
    var first = true;
    for (final (k, v) in entries) {
      if (!first) b.write(',');
      first = false;
      b
        ..write(jsonEncode(k))
        ..write(':')
        ..write(v.text);
    }
    b.write('}');
    return RawJson.trusted(b.toString());
  }
}

/// Reads JSON while keeping the source text of each value.
///
/// Only the levels the caller asks for are split into entries. Everything
/// below them stays as one verbatim span.
final class JsonSpanReader {
  JsonSpanReader._(this._s);

  static const int _maxDepth = 512;

  /// The message of the [FormatException] for a value nested deeper than this
  /// reader goes.
  static const String tooDeep = 'Nesting too deep';

  final String _s;
  int _i = 0;

  /// Parses [source], which must be a single JSON object.
  static RawObject readObject(String source) {
    final r = JsonSpanReader._(source);
    r._ws();
    if (r._peek() != 0x7B) r._fail('Expected an object');
    final obj = r._object();
    r._end();
    return obj;
  }

  /// Parses [source], which must be a single JSON array, into its items.
  static List<RawJson> readArray(String source) {
    final r = JsonSpanReader._(source);
    r._ws();
    if (r._peek() != 0x5B) r._fail('Expected an array');
    r._i++;
    final items = <RawJson>[];
    r._ws();
    if (r._peek() == 0x5D) {
      r._i++;
    } else {
      while (true) {
        r._ws();
        final start = r._i;
        r._skipValue(1);
        items.add(RawJson.trusted(source.substring(start, r._i)));
        r._ws();
        if (r._take(0x2C)) continue;
        if (r._take(0x5D)) break;
        r._fail("Expected ',' or ']'");
      }
    }
    r._end();
    return items;
  }

  /// The top-level entries of the JSON object [source] as `(key, start, end)`:
  /// the range of each value in [source], end exclusive. Throws
  /// [FormatException] if [source] isn't one JSON object.
  static List<(String, int, int)> objectEntrySpans(String source) {
    final r = JsonSpanReader._(source);
    r._ws();
    if (r._peek() != 0x7B) r._fail('Expected an object');
    r._i++;
    final spans = <(String, int, int)>[];
    r._ws();
    if (!r._take(0x7D)) {
      while (true) {
        r._ws();
        if (r._peek() != 0x22) r._fail('Expected a string key');
        final key = r._string();
        r._ws();
        if (!r._take(0x3A)) r._fail("Expected ':'");
        r._ws();
        final start = r._i;
        r._skipValue(1);
        spans.add((key, start, r._i));
        r._ws();
        if (r._take(0x2C)) continue;
        if (r._take(0x7D)) break;
        r._fail("Expected ',' or '}'");
      }
    }
    r._end();
    return spans;
  }

  /// The top-level members of the JSON object [source] as `(key, start,
  /// end)`: the range from the key's opening quote to the end of its value,
  /// end exclusive, with the key decoded. Throws [FormatException] if
  /// [source] isn't one JSON object.
  static List<(String, int, int)> objectMemberSpans(String source) {
    final r = JsonSpanReader._(source);
    r._ws();
    if (r._peek() != 0x7B) r._fail('Expected an object');
    r._i++;
    final spans = <(String, int, int)>[];
    r._ws();
    if (!r._take(0x7D)) {
      while (true) {
        r._ws();
        if (r._peek() != 0x22) r._fail('Expected a string key');
        final start = r._i;
        final key = r._string();
        r._ws();
        if (!r._take(0x3A)) r._fail("Expected ':'");
        r._ws();
        r._skipValue(1);
        spans.add((key, start, r._i));
        r._ws();
        if (r._take(0x2C)) continue;
        if (r._take(0x7D)) break;
        r._fail("Expected ',' or '}'");
      }
    }
    r._end();
    return spans;
  }

  /// The items of the JSON array [source] as `(start, end)` ranges in
  /// [source], end exclusive. Throws [FormatException] if [source] isn't one
  /// JSON array.
  static List<(int, int)> arrayItemSpans(String source) {
    final r = JsonSpanReader._(source);
    r._ws();
    if (r._peek() != 0x5B) r._fail('Expected an array');
    r._i++;
    final spans = <(int, int)>[];
    r._ws();
    if (!r._take(0x5D)) {
      while (true) {
        r._ws();
        final start = r._i;
        r._skipValue(1);
        spans.add((start, r._i));
        r._ws();
        if (r._take(0x2C)) continue;
        if (r._take(0x5D)) break;
        r._fail("Expected ',' or ']'");
      }
    }
    r._end();
    return spans;
  }

  static void _validate(String source) {
    final r = JsonSpanReader._(source);
    r._ws();
    r._skipValue(0);
    r._end();
  }

  RawObject _object() {
    _i++; // '{'
    final entries = <(String, RawJson)>[];
    _ws();
    if (_take(0x7D)) return RawObject(List.unmodifiable(entries));
    while (true) {
      _ws();
      if (_peek() != 0x22) _fail('Expected a string key');
      final key = _string();
      _ws();
      if (!_take(0x3A)) _fail("Expected ':'");
      _ws();
      final start = _i;
      _skipValue(1);
      entries.add((key, RawJson.trusted(_s.substring(start, _i))));
      _ws();
      if (_take(0x2C)) continue;
      if (_take(0x7D)) break;
      _fail("Expected ',' or '}'");
    }
    return RawObject(List.unmodifiable(entries));
  }

  void _skipValue(int depth) {
    if (depth > _maxDepth) _fail(tooDeep);
    switch (_peek()) {
      case 0x7B: // {
        _i++;
        _ws();
        if (_take(0x7D)) return;
        while (true) {
          _ws();
          if (_peek() != 0x22) _fail('Expected a string key');
          _string();
          _ws();
          if (!_take(0x3A)) _fail("Expected ':'");
          _ws();
          _skipValue(depth + 1);
          _ws();
          if (_take(0x2C)) continue;
          if (_take(0x7D)) return;
          _fail("Expected ',' or '}'");
        }
      case 0x5B: // [
        _i++;
        _ws();
        if (_take(0x5D)) return;
        while (true) {
          _ws();
          _skipValue(depth + 1);
          _ws();
          if (_take(0x2C)) continue;
          if (_take(0x5D)) return;
          _fail("Expected ',' or ']'");
        }
      case 0x22:
        _string();
      case 0x74:
        _literal('true');
      case 0x66:
        _literal('false');
      case 0x6E:
        _literal('null');
      default:
        _number();
    }
  }

  String _string() {
    _i++; // opening quote
    final b = StringBuffer();
    var runStart = _i;
    while (true) {
      if (_i >= _s.length) _fail('Unterminated string');
      final c = _s.codeUnitAt(_i);
      if (c == 0x22) {
        b.write(_s.substring(runStart, _i));
        _i++;
        return b.toString();
      }
      if (c < 0x20) _fail('Control character in string');
      if (c != 0x5C) {
        _i++;
        continue;
      }
      b.write(_s.substring(runStart, _i));
      _i++;
      if (_i >= _s.length) _fail('Unterminated escape');
      final e = _s.codeUnitAt(_i++);
      switch (e) {
        case 0x22:
          b.writeCharCode(0x22);
        case 0x5C:
          b.writeCharCode(0x5C);
        case 0x2F:
          b.writeCharCode(0x2F);
        case 0x62:
          b.writeCharCode(0x08);
        case 0x66:
          b.writeCharCode(0x0C);
        case 0x6E:
          b.writeCharCode(0x0A);
        case 0x72:
          b.writeCharCode(0x0D);
        case 0x74:
          b.writeCharCode(0x09);
        case 0x75:
          if (_i + 4 > _s.length) _fail('Bad unicode escape');
          final hex = int.tryParse(_s.substring(_i, _i + 4), radix: 16);
          if (hex == null) _fail('Bad unicode escape');
          b.writeCharCode(hex);
          _i += 4;
        default:
          _i--;
          _fail('Bad escape');
      }
      runStart = _i;
    }
  }

  void _number() {
    final start = _i;
    _take(0x2D);
    if (_take(0x30)) {
      // a leading zero stands alone
    } else if (_digit()) {
      while (_digit()) {}
    } else {
      _i = start;
      _fail('Unexpected character');
    }
    if (_take(0x2E)) {
      if (!_digit()) _fail('Expected a digit');
      while (_digit()) {}
    }
    if (_peek() == 0x65 || _peek() == 0x45) {
      _i++;
      if (!_take(0x2B)) _take(0x2D);
      if (!_digit()) _fail('Expected a digit');
      while (_digit()) {}
    }
  }

  bool _digit() {
    final c = _peek();
    if (c >= 0x30 && c <= 0x39) {
      _i++;
      return true;
    }
    return false;
  }

  void _literal(String word) {
    if (!_s.startsWith(word, _i)) _fail('Unexpected character');
    _i += word.length;
  }

  void _ws() {
    while (_i < _s.length) {
      final c = _s.codeUnitAt(_i);
      if (c != 0x20 && c != 0x09 && c != 0x0A && c != 0x0D) return;
      _i++;
    }
  }

  void _end() {
    _ws();
    if (_i != _s.length) _fail('Unexpected text after the JSON value');
  }

  int _peek() => _i < _s.length ? _s.codeUnitAt(_i) : -1;

  bool _take(int c) {
    if (_peek() == c) {
      _i++;
      return true;
    }
    return false;
  }

  Never _fail(String message) => throw FormatException(message, _s, _i);
}

/// The JSON object [bytes] without its top-level members named in [keys], and
/// no other byte changed: BOM, indentation, line endings and the final newline
/// stay (design R-6).
///
/// Keys are matched decoded, so an escaped spelling counts, and every
/// duplicate goes. Removed members that are consecutive in source order form
/// one run. A run cuts its members' spans (key, colon, value and what lies
/// between them) plus one separating comma: the one before the run, or the
/// one after it when the run starts the object. When every member goes, no
/// comma is cut. [bytes] themselves come back when no member is named.
///
/// Throws [FormatException] when [bytes] aren't one UTF-8 JSON object.
Uint8List removeTopLevelMembers(List<int> bytes, Iterable<String> keys) {
  final bom = bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF;
  final text = utf8.decode(bom ? bytes.sublist(3) : bytes);
  final members = JsonSpanReader.objectMemberSpans(text);
  final names = keys.toSet();
  final gone = [for (final m in members) names.contains(m.$1)];
  if (!gone.contains(true)) return Uint8List.fromList(bytes);
  final cuts = <(int, int)>[];
  var i = 0;
  while (i < members.length) {
    if (!gone[i]) {
      i++;
      continue;
    }
    var j = i;
    while (j + 1 < members.length && gone[j + 1]) {
      j++;
    }
    final all = i == 0 && j == members.length - 1;
    if (all) {
      cuts.add((members[i].$2, members[j].$3));
    } else if (i > 0) {
      cuts.add((members[i - 1].$3, members[j].$3));
    } else {
      cuts.add((members[i].$2, members[j + 1].$2));
    }
    i = j + 1;
  }
  final out = StringBuffer();
  var at = 0;
  for (final (from, to) in cuts) {
    out.write(text.substring(at, from));
    at = to;
  }
  out.write(text.substring(at));
  return Uint8List.fromList([if (bom) ...[0xEF, 0xBB, 0xBF], ...utf8.encode(out.toString())]);
}
