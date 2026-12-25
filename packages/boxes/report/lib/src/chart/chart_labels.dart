// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/painting.dart';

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
}
