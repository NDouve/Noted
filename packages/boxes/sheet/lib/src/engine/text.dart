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

/// A search text without case, where `*` is any sequence, `?` one scalar value
/// and `~` makes a following `*`, `?` or `~` literal.
///
/// Matching takes each part between two `*` at the first place it fits, so it
/// never goes back over an earlier part. Each compared scalar counts as work.
final class WildcardPattern {
  WildcardPattern(String pattern) {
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

  /// The folded text of a pattern without wildcards.
  late final String _literal = String.fromCharCodes(_parts.single);

  /// Whether the whole of [text] matches.
  bool matches(String text, WorkMeter meter) {
    if (!hasWildcards) {
      // Folding never changes the length.
      if (text.length != _literal.length) {
        meter.charge();
        return false;
      }
      meter.charge(text.length);
      return foldText(text) == _literal;
    }
    final scalars = _fold(text, meter);
    final first = _parts.first;
    if (_parts.length == 1) return scalars.length == first.length && _fits(first, scalars, 0, meter);
    final last = _parts.last;
    final end = scalars.length - last.length;
    if (first.length > end || !_fits(first, scalars, 0, meter)) return false;
    final position = _follow(scalars, first.length, _parts.length - 1, meter);
    return position != null && position <= end && _fits(last, scalars, end, meter);
  }

  /// The first scalar position at or after [start] where a match begins, or
  /// null.
  int? find(String text, int start, WorkMeter meter) {
    final scalars = _fold(text, meter);
    final first = _place(_parts.first, scalars, start, meter);
    // A later begin leaves less text for the other parts, so the first decides.
    if (first == null || _follow(scalars, first + _parts.first.length, _parts.length, meter) == null) return null;
    return first;
  }

  static List<int> _fold(String text, WorkMeter meter) {
    meter.charge(text.length);
    return [for (final scalar in text.runes) foldScalar(scalar)];
  }

  /// Places the parts from the second up to [end], each after the one before.
  int? _follow(List<int> scalars, int position, int end, WorkMeter meter) {
    var at = position;
    for (var i = 1; i < end; i++) {
      final place = _place(_parts[i], scalars, at, meter);
      if (place == null) return null;
      at = place + _parts[i].length;
    }
    return at;
  }

  static int? _place(List<int> part, List<int> scalars, int start, WorkMeter meter) {
    for (var at = start; at + part.length <= scalars.length; at++) {
      if (_fits(part, scalars, at, meter)) return at;
    }
    return null;
  }

  static bool _fits(List<int> part, List<int> scalars, int at, WorkMeter meter) {
    var i = 0;
    while (i < part.length && (part[i] == _any || part[i] == scalars[at + i])) {
      i++;
    }
    meter.charge(i + 1);
    return i == part.length;
  }
}
