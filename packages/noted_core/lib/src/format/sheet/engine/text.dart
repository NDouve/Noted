// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'limits.dart';

/// [text] without the ASCII spaces around it.
String trimSpaces(String text) {
  var start = 0;
  var end = text.length;
  while (start < end && text.codeUnitAt(start) == 0x20) {
    start++;
  }
  while (end > start && text.codeUnitAt(end - 1) == 0x20) {
    end--;
  }
  return text.substring(start, end);
}

final Map<int, int> _folded = {};

/// The Unicode simple case folding of a scalar value, from Dart's own case
/// mappings. It ignores the device's locale and never changes the length.
int foldScalar(int scalar) {
  if (scalar < 0x80) return scalar >= 0x41 && scalar <= 0x5a ? scalar + 0x20 : scalar;
  // Dotted capital I and dotless i have no simple folding.
  if (scalar == 0x130 || scalar == 0x131) return scalar;
  return _folded[scalar] ??= _single(_single(scalar, (s) => s.toUpperCase()), (s) => s.toLowerCase());
}

int _single(int scalar, String Function(String) map) {
  final mapped = map(String.fromCharCode(scalar)).runes;
  return mapped.length == 1 ? mapped.first : scalar;
}

/// [text] with each scalar value folded, for comparing without case.
String foldText(String text) {
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    if (unit >= 0x80 || (unit >= 0x41 && unit <= 0x5a)) {
      return String.fromCharCodes([for (final scalar in text.runes) foldScalar(scalar)]);
    }
  }
  return text;
}

bool _hasSurrogates(String text) {
  for (var i = 0; i < text.length; i++) {
    if (text.codeUnitAt(i) & 0xf800 == 0xd800) return true;
  }
  return false;
}

/// How many Unicode scalar values [text] has.
int scalarLength(String text) => _hasSurrogates(text) ? text.runes.length : text.length;

/// [count] scalar values of [text] from [start], both cut to what is there.
String scalarSlice(String text, int start, int count) {
  if (!_hasSurrogates(text)) {
    final from = start.clamp(0, text.length);
    return text.substring(from, (from + count).clamp(from, text.length));
  }
  return String.fromCharCodes(text.runes.skip(start).take(count));
}

/// A text folded once, to compare with many others without case.
final class FoldedText {
  FoldedText(String text, WorkMeter meter) {
    meter.charge(text.length);
    _length = text.length;
    _scalars = [for (final scalar in text.runes) foldScalar(scalar)];
  }

  FoldedText._(this._scalars, this._length);

  late final List<int> _scalars;
  late final int _length;

  /// Orders this text and [other] by their folded scalar values. Only the
  /// scalars it compares are folded, and each is a unit of work.
  int compareTo(String other, WorkMeter meter) {
    var i = 0;
    for (final scalar in other.runes) {
      if (i == _scalars.length) return -1;
      meter.charge();
      final difference = _scalars[i++] - foldScalar(scalar);
      if (difference != 0) return difference;
    }
    return i < _scalars.length ? 1 : 0;
  }

  /// Folding never changes the length, so texts of other lengths differ.
  bool equals(String other, WorkMeter meter) => other.length == _length && compareTo(other, meter) == 0;
}

/// A text to find by its exact characters, in work that grows with the lengths
/// alone (Knuth, Morris and Pratt).
final class LiteralPattern {
  LiteralPattern(this._text, WorkMeter meter) : _back = List.filled(_text.length, 0) {
    meter.charge(_text.length);
    var matched = 0;
    for (var i = 1; i < _text.length; i++) {
      matched = _extend(matched, _text.codeUnitAt(i));
      _back[i] = matched;
    }
  }

  final String _text;

  /// For each prefix of the text, how long its longest proper prefix is that
  /// also ends it.
  final List<int> _back;

  int _extend(int matched, int unit) {
    var length = matched;
    while (length > 0 && _text.codeUnitAt(length) != unit) {
      length = _back[length - 1];
    }
    return _text.codeUnitAt(length) == unit ? length + 1 : length;
  }

  /// The first place at or after [start] where [text] has this text, or -1.
  int find(String text, int start) {
    if (_text.isEmpty) return start;
    var matched = 0;
    for (var i = start; i < text.length; i++) {
      matched = _extend(matched, text.codeUnitAt(i));
      if (matched == _text.length) return i + 1 - matched;
    }
    return -1;
  }
}

/// A search text without case, where `*` is any sequence, `?` one scalar value
/// and `~` makes a following `*`, `?` or `~` literal.
///
/// Matching takes each part between two `*` at the first place it fits, so it
/// never goes back over an earlier part. Each compared scalar counts as work.
/// A match can pause: the same call then goes on from where it was.
final class WildcardPattern {
  WildcardPattern(String pattern, WorkMeter meter) {
    meter.charge(pattern.length);
    final scalars = pattern.runes.toList();
    for (var i = 0; i < scalars.length; i++) {
      final scalar = scalars[i];
      if (scalar == _star) {
        hasWildcards = true;
        _parts.add([]);
      } else if (scalar == _question) {
        hasWildcards = true;
        _parts.last.add(_any);
      } else if (scalar == _tilde && i + 1 < scalars.length && _special(scalars[i + 1])) {
        _parts.last.add(foldScalar(scalars[++i]));
      } else {
        _parts.last.add(foldScalar(scalar));
      }
    }
  }

  static const int _star = 0x2a;
  static const int _question = 0x3f;
  static const int _tilde = 0x7e;
  static const int _any = -1;

  static bool _special(int scalar) => scalar == _star || scalar == _question || scalar == _tilde;

  /// The folded parts between the `*`s; one part means no `*`.
  final List<List<int>> _parts = [[]];

  bool hasWildcards = false;

  /// The text of a pattern without wildcards.
  late final FoldedText _literal = FoldedText._(
    _parts.single,
    _parts.single.fold(0, (length, scalar) => length + (scalar > 0xffff ? 2 : 1)),
  );

  /// The folded text of the match under way; null between matches.
  List<int>? _scalars;
  int _part = 0;
  int _at = 0;
  int _first = 0;

  /// Whether a match has paused, so the next call goes on with it.
  bool get isPaused => _scalars != null;

  /// Whether the whole of [text] matches.
  bool matches(String text, WorkMeter meter) {
    if (!hasWildcards) return _literal.equals(text, meter);
    final first = _parts.first;
    final last = _parts.last;
    if (_scalars == null) {
      final scalars = _fold(text, meter);
      if (_parts.length == 1) return scalars.length == first.length && _fits(first, scalars, 0, meter);
      final end = scalars.length - last.length;
      if (first.length > end || !_fits(first, scalars, 0, meter) || !_fits(last, scalars, end, meter)) return false;
      _begin(scalars, 1, first.length);
    }
    final placed = _place(_parts.length - 1, _scalars!.length - last.length, meter);
    _scalars = null;
    return placed;
  }

  /// The first scalar position at or after [start] where a match begins, or
  /// null.
  int? find(String text, int start, WorkMeter meter) {
    if (_scalars == null) _begin(_fold(text, meter), 0, start);
    // A later begin leaves less text for the other parts, so the first decides.
    final placed = _place(_parts.length, _scalars!.length, meter);
    _scalars = null;
    return placed ? _first : null;
  }

  static List<int> _fold(String text, WorkMeter meter) {
    meter.charge(text.length);
    return [for (final scalar in text.runes) foldScalar(scalar)];
  }

  void _begin(List<int> scalars, int part, int at) {
    _scalars = scalars;
    _part = part;
    _at = at;
  }

  /// Places the parts up to [end], each at the first place it fits after the
  /// one before it, and none past [limit].
  bool _place(int end, int limit, WorkMeter meter) {
    while (_part < end) {
      final part = _parts[_part];
      if (_at + part.length > limit) return false;
      if (_fits(part, _scalars!, _at, meter)) {
        if (_part == 0) _first = _at;
        _at += part.length;
        _part++;
      } else {
        _at++;
      }
      meter.pause();
    }
    return true;
  }

  static bool _fits(List<int> part, List<int> scalars, int at, WorkMeter meter) {
    for (var i = 0; i < part.length; i++) {
      meter.charge();
      if (part[i] != _any && part[i] != scalars[at + i]) return false;
    }
    meter.charge();
    return true;
  }
}
