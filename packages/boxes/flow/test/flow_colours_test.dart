// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The colours a flow box draws with: a swatch ink is seen on the box in dark,
// and a done item is the success colour.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';

void main() {
  Future<FlowPalette> paletteOf(WidgetTester t, Brightness brightness) async {
    late FlowPalette palette;
    await t.pumpWidget(
      MaterialApp(
        key: ValueKey(brightness),
        theme: notedThemeData(brightness),
        home: Builder(
          builder: (context) {
            palette = FlowPalette.of(context);
            return const SizedBox();
          },
        ),
      ),
    );
    return palette;
  }

  final data = sampleFlow();
  final swatches = [
    DesignColors.light.inkBlue,
    DesignColors.light.inkOrange,
    DesignColors.light.inkGreen,
    DesignColors.light.inkPurple,
  ];
  const custom = 0xFF102030;

  FlowStatus status(int color) => FlowStatus({
    'id': 's',
    'name': 'S',
    'color': '#${color.toRadixString(16).toUpperCase()}',
  });

  testWidgets('in dark every swatch ink shown has 3:1 on the box', (t) async {
    final palette = await paletteOf(t, Brightness.dark);
    final shown = {
      'doing': palette.defaults['doing']!,
      'today': palette.today,
      for (final swatch in swatches) ...{
        'status ${swatch.toARGB32()}': palette.statusColor(data, status(swatch.toARGB32())),
        'item ${swatch.toARGB32()}': palette.itemColor(data, FlowItem({
          'id': 'i',
          'title': 'I',
          'color': '#${swatch.toARGB32().toRadixString(16).toUpperCase()}',
        })),
      },
    };
    for (final MapEntry(:key, :value) in shown.entries) {
      expect(contrastRatio(value, DesignColors.dark.surface), greaterThanOrEqualTo(3), reason: key);
    }
    expect(palette.defaults['done'], DesignColors.dark.success);
    // A colour that is no swatch is drawn as stored.
    expect(palette.statusColor(data, status(custom)), const Color(custom));
  });

  testWidgets('in light the inks are as stored, and done is success', (t) async {
    final palette = await paletteOf(t, Brightness.light);
    expect(palette.defaults['doing'], DesignColors.light.inkBlue);
    expect(palette.today, DesignColors.light.inkOrange);
    expect(palette.defaults['done'], DesignColors.light.success);
    for (final swatch in swatches) {
      expect(palette.statusColor(data, status(swatch.toARGB32())), swatch);
    }
  });
}
