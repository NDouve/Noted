// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/painting.dart';
import 'package:flutter/widgets.dart' show CharacterRange;

import 'chart_format.dart';
import 'chart_look.dart';

/// The laid-out texts of one arrangement of a chart. The next arrangement
/// takes over the ones it shows too, and the rest are disposed.
final class ChartLabels {
  /// How many texts were laid out, in all charts together, for the tests that
  /// count.
  static int layouts = 0;

  Map<(String, TextStyle, TextScaler, double), TextPainter> _kept = {};
  Map<(String, TextStyle, TextScaler, double), TextPainter> _before = {};

  void begin() {
    _before = _kept;
    _kept = {};
  }

  void end() {
    for (final painter in _before.values) {
      painter.dispose();
    }
    _before = {};
  }

  void dispose() {
    begin();
    end();
  }

  /// [text] on one line, with an ellipsis when it is wider than [maxWidth].
  TextPainter of(String text, ChartLook look, {double maxWidth = double.infinity, TextStyle? style}) {
    final key = (text, style ?? look.small, look.scaler, maxWidth.isFinite ? maxWidth.floorToDouble() : maxWidth);
    final before = _kept[key] ?? _before.remove(key);
    if (before != null) return _kept[key] = before;
    layouts++;
    // Hardly a character is under 2 units wide.
    final most = maxWidth.isFinite ? maxWidth ~/ 2 + 8 : 400;
    return _kept[key] = TextPainter(
      text: TextSpan(text: prefixOf(shortened(text), most), style: key.$2),
      textDirection: directionOf(text),
      textScaler: look.scaler,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: maxWidth);
  }

  /// [names] with the room of each, as [of] lays them out. Names that would be
  /// cut to the same text drop the start they share: `…north`, `…south`.
  List<TextPainter> apart(List<(String, double)> names, ChartLook look) {
    var texts = [for (final (name, _) in names) prefixOf(name, longestText)];
    final different = texts.toSet().length;
    List<TextPainter> laidOut(List<String> texts) => [
      for (final (i, text) in texts.indexed) of(text, look, maxWidth: names[i].$2),
    ];
    var painters = laidOut(texts);
    // What is left can be cut to the same text again.
    for (var pass = 0; pass < 3; pass++) {
      final cut = {
        for (final (i, painter) in painters.indexed)
          if (painter.didExceedMaxLines) texts[i],
      };
      if (cut.length < 2) break;
      final next = [
        for (final (i, painter) in painters.indexed)
          painter.didExceedMaxLines ? _withoutShared(texts[i], _shownOf(painter), cut) : texts[i],
      ];
      // Never two names as one.
      if (next.toSet().length < different || listEquals(next, texts)) break;
      painters = laidOut(texts = next);
    }
    return painters;
  }

  /// How many characters of a name that is cut show for sure.
  static int _shownOf(TextPainter painter) {
    final isRtl = painter.textDirection == TextDirection.rtl;
    final end = painter.getPositionForOffset(Offset(isRtl ? 0 : painter.width, painter.height / 2));
    return math.max(1, end.offset - 2);
  }

  /// [text] without the start it shares with all of [names] that show the same
  /// first [shown] characters.
  static String _withoutShared(String text, int shown, Set<String> names) {
    final start = prefixOf(text, shown);
    final alike = [
      for (final name in names)
        if (name != text && name.startsWith(start)) name,
    ];
    if (alike.isEmpty) return text;
    var shared = text.length;
    for (final name in alike) {
      var i = start.length;
      while (i < shared && i < name.length && name.codeUnitAt(i) == text.codeUnitAt(i)) {
        i++;
      }
      shared = i;
    }
    // From the first word that has room before the end, or the one with the
    // difference in it if that begins near.
    var from = math.min(shared, text.length - 1);
    from -= math.max(0, shown - 2 - (text.length - from)).clamp(0, from);
    final next = text.indexOf(' ', math.max(0, from - 1)) + 1, last = text.lastIndexOf(' ', from) + 1;
    if (next > 0 && next <= shared && next < text.length) {
      from = next;
    } else if (last > 0 && shared - last <= 8) {
      from = last;
    }
    // Not in the middle of a character.
    from = CharacterRange.at(text, from).stringBeforeLength;
    return from <= 1 ? text : '…${text.substring(from)}';
  }
}
