// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The longest coordinate system text read, in characters.
const int maxWktLength = 64 * 1024;

/// How deep its brackets go, the outermost being 1.
const int maxWktDepth = 16;

/// Longer than any number a program writes.
const int _maxNumberLength = 64;

sealed class WktValue {
  const WktValue();
}

final class WktText extends WktValue {
  const WktText(this.text);
  final String text;
}

/// Always finite.
final class WktNumber extends WktValue {
  const WktNumber(this.value);
  final double value;
}

/// A word without brackets or quotes, such as an axis's `EAST`.
final class WktWord extends WktValue {
  const WktWord(this.word);
  final String word;
}

/// `KEYWORD[value, value, …]`, with the keyword in capitals.
final class WktNode extends WktValue {
  const WktNode(this.keyword, this.values);
  final String keyword;
  final List<WktValue> values;
}

/// Text that isn't WKT 1. The [reason] follows a file name.
final class WktException implements Exception {
  const WktException(this.reason);

  final String reason;

  @override
  String toString() => 'WktException: $reason';
}

/// Reads coordinate system text (WKT 1, as ESRI and OGC write it) into its
/// outermost nodes: ESRI writes a height system after the first one. The text
/// is a stranger's, so it is read once from front to back, within fixed limits.
List<WktNode> parseWkt(String text) {
  if (text.length > maxWktLength) throw const WktException('has more than 64 KiB of coordinate system text');
  return _Reader(text).read();
}

final class _Reader {
  _Reader(this._text) : _at = _text.startsWith('\uFEFF') ? 1 : 0;

  final String _text;
  int _at;

  List<WktNode> read() {
    final nodes = <WktNode>[];
    do {
      final value = _value(1);
      if (value is! WktNode) _damaged();
      nodes.add(value);
    } while (_take(_comma));
    if (_next() != -1) _damaged();
    return nodes;
  }

  WktValue _value(int depth) {
    final c = _next();
    if (c == _quote) return WktText(_quoted());
    if (_isLetter(c)) {
      final start = _at;
      while (_at < _text.length && _isWordPart(_text.codeUnitAt(_at))) {
        _at++;
      }
      final word = _text.substring(start, _at).toUpperCase();
      final open = _next();
      if (open != _bracket && open != _paren) return WktWord(word);
      if (depth > maxWktDepth) throw const WktException('has coordinate system text nested more than 16 deep');
      _at++;
      final values = <WktValue>[];
      do {
        values.add(_value(depth + 1));
      } while (_take(_comma));
      if (!_take(open == _bracket ? _bracketEnd : _parenEnd)) _damaged();
      return WktNode(word, values);
    }
    return WktNumber(_number());
  }

  /// A quote inside is written twice.
  String _quoted() {
    final out = StringBuffer();
    while (true) {
      final end = _text.indexOf('"', _at + 1);
      if (end < 0) _damaged();
      out.write(_text.substring(_at + 1, end));
      _at = end + 1;
      if (_at >= _text.length || _text.codeUnitAt(_at) != _quote) return out.toString();
      out.write('"');
    }
  }

  double _number() {
    final start = _at;
    while (_at < _text.length && _isNumberPart(_text.codeUnitAt(_at))) {
      _at++;
    }
    if (_at == start || _at - start > _maxNumberLength) _damaged();
    final value = double.tryParse(_text.substring(start, _at));
    if (value == null || !value.isFinite) _damaged();
    return value;
  }

  /// The next character that isn't space, or -1 at the end.
  int _next() {
    while (_at < _text.length) {
      final c = _text.codeUnitAt(_at);
      if (c != 0x20 && (c < 0x09 || c > 0x0D)) return c;
      _at++;
    }
    return -1;
  }

  bool _take(int character) {
    if (_next() != character) return false;
    _at++;
    return true;
  }

  Never _damaged() => throw WktException('has coordinate system text that is damaged at character ${_at + 1}');

  static const int _quote = 0x22, _comma = 0x2C;
  static const int _bracket = 0x5B, _bracketEnd = 0x5D, _paren = 0x28, _parenEnd = 0x29;

  static bool _isLetter(int c) => (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);
  static bool _isDigit(int c) => c >= 0x30 && c <= 0x39;
  static bool _isWordPart(int c) => _isLetter(c) || _isDigit(c) || c == 0x5F;

  /// Digits, `+`, `-`, `.`, `e` and `E`.
  static bool _isNumberPart(int c) => _isDigit(c) || c == 0x2B || c == 0x2D || c == 0x2E || c == 0x65 || c == 0x45;
}
