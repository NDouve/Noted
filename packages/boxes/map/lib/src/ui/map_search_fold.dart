// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

/// The most characters kept, of values and their folded forms: about 16 MB.
const int mapMostFoldedCharacters = 8000000;

/// Values folded as [foldString] does, for the filter of features.
///
/// Folding costs several times as much as lower-casing, and the filter reads
/// every value again at each key: plain ASCII, which lower-casing folds, takes
/// that way, and any other value is folded once and remembered.
final class MapFoldedValues {
  MapFoldedValues({this.most = mapMostFoldedCharacters});

  /// The most characters kept; past that a value is folded each time.
  final int most;
  final Map<String, String> _kept = {};

  /// The characters kept.
  int characters = 0;

  /// Values folded, for the tests that count work.
  int folded = 0;

  String of(String value) {
    for (var i = 0; i < value.length; i++) {
      final c = value.codeUnitAt(i);
      // A tab or a line's end folds too.
      if (c >= 0x80 || (c >= 0x09 && c <= 0x0D)) return _fold(value);
    }
    return value.toLowerCase();
  }

  String _fold(String value) {
    final kept = _kept[value];
    if (kept != null) return kept;
    folded++;
    final text = foldString(value);
    final size = value.length + text.length;
    if (characters + size <= most) {
      _kept[value] = text;
      characters += size;
    }
    return text;
  }

  void clear() {
    _kept.clear();
    characters = 0;
  }
}
