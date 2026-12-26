// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Focus view as it looks: a drawing at a wide window and at phone width.
//
// The goldens are made on Linux with `flutter test --update-goldens`; the
// package's flutter_test_config.dart lets 0.5 % of the pixels differ.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

Future<void> _loadFonts() async {
  final loader = FontLoader('Inter');
  for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    loader.addFont(
      Future.value(
        ByteData.sublistView(
          File('../../../app/assets/fonts/Inter/Inter-$w.ttf')
              .readAsBytesSync(),
        ),
      ),
    );
  }
  await loader.load();
}

Stroke _wave(String id, double y) => Stroke(
  id: id,
  points: Float64List.fromList([
    for (var x = 20.0; x <= 280; x += 10) ...[
      x,
      y + ((x ~/ 20).isEven ? 14 : -14),
      0.5,
      x,
    ],
  ]),
  t0: 0,
);

void main() {
  setUpAll(_loadFonts);

  for (final b in Brightness.values) {
    for (final (name, size) in [
      ('wide', const Size(1000, 520)),
      ('phone', const Size(390, 520)),
    ]) {
      testWidgets('a drawing, ${b.name}, $name', (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        BoxRecord drawing(String id, Bounds at) => commitBox(
          createBox(const DrawingCodec(), at).withId(id),
          const DrawingCodec(),
          DrawingData(
            strokes: [_wave('a', 50), _wave('b', 100), _wave('c', 150)],
          ),
        );
        final c = CanvasController(
          NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0))
              .insertNode(drawing('d', const Bounds(80, 60, 300, 200)))
              .insertNode(drawing('hidden', const Bounds(200, 120, 300, 200))),
          ModuleRegistry()..register(DrawingModule()),
        );
        await t.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: notedThemeData(b),
            home: Scaffold(
              body: PageCanvas(controller: c, boxTypeName: (_) => 'Drawing'),
            ),
          ),
        );
        await t.pump();
        c.enterFocusView('d');
        await t.pumpAndSettle();
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/focus_view_drawing_${b.name}_$name.png'),
        );
      }, skip: !Platform.isLinux);
    }
  }
}
