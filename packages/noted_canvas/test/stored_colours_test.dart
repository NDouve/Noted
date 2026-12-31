// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Colours that are stored in notebooks, or that show a stored one, never change
// with the look of the app.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  test('ink, binder and brand colours, and the binder palette, are as stored', () {
    List<int> values(DesignColors c) => [
      for (final color in [
        c.inkDefault,
        c.inkBlue,
        c.inkOrange,
        c.inkGreen,
        c.inkPurple,
        c.binderGreen,
        c.binderOrange,
        c.binderBlue,
        c.binderPurple,
        c.binderTeal,
        c.brandBlueStart,
        c.brandBlueEnd,
      ])
        color.toARGB32(),
    ];
    expect(defaultInkValue, 0xFF202124);
    expect(values(DesignColors.light), [
      0xFF202124, 0xFF1F5FD6, 0xFFC2410C, 0xFF2E8B57, 0xFF7C3AED, //
      0xFF2E8B57, 0xFFC2410C, 0xFF2563EB, 0xFF7C3AED, 0xFF0F766E, //
      0xFF2F86C8, 0xFF0D4A78,
    ]);
    expect(values(DesignColors.dark), [
      0xFFF2F3F5, 0xFF1F5FD6, 0xFFC2410C, 0xFF2E8B57, 0xFF7C3AED, //
      0xFF5CC28C, 0xFFF08A5D, 0xFF7AA7FF, 0xFFB79CFF, 0xFF3CC8B4, //
      0xFF2F86C8, 0xFF0D4A78,
    ]);
    expect(binderPalette, ['#FF2E8B57', '#FFC2410C', '#FF2563EB', '#FF7C3AED', '#FF0F766E']);
  });
}
