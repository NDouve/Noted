// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
// The page pattern stays inside the canvas: nothing of it shows above, on the
// toolbar.

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  const strip = Color(0xFFFF0000);

  for (final background in [PageBackground.dots, PageBackground.graph, PageBackground.ruled]) {
    testWidgets('a ${background.name} page leaves what is above it untouched', (t) async {
      const boundary = ValueKey('b');
      await t.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            child: RepaintBoundary(
              key: boundary,
              child: SizedBox(
                width: 200,
                height: 120,
                child: Column(
                  children: [
                    const SizedBox(width: 200, height: 40, child: ColoredBox(color: strip)),
                    Expanded(
                      child: CustomPaint(
                        size: Size.infinite,
                        // Panned so that a row and a line fall just above the top edge.
                        painter: PageBackgroundPainter(
                          background: background,
                          view: const CanvasView(1, Offset(0, -0.5)),
                          pitch: 20,
                          lineColor: const Color(0xFF0000FF),
                          dotColor: const Color(0xFF0000FF),
                          marginColor: const Color(0xFF00FF00),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      final render = t.renderObject<RenderRepaintBoundary>(find.byKey(boundary));
      final bytes = (await t.runAsync(() async {
        final image = await render.toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();
        return data;
      }))!;
      var touched = 0;
      for (var y = 0; y < 40; y++) {
        for (var x = 0; x < 200; x++) {
          if (bytes.getUint32((y * 200 + x) * 4) != 0xFF0000FF) touched++;
        }
      }
      expect(touched, 0);
    });
  }
}
