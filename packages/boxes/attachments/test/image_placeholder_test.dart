// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
// A picture box has no idle frame, so what stands in for its picture has to be
// seen on the canvas by its own ground.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'fake_store.dart';
import 'image_page.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('a missing, a damaged and an undecodable picture show on the canvas, ${brightness.name}', (t) async {
      final store = FakeStore();
      addTearDown(store.dispose);
      final bytes = Uint8List.fromList([1, 2, 3]);
      AttachmentRef ref(String name, List<int> of) => AttachmentRef(
        name: name,
        size: of.length,
        hash: contentHash(of),
        file: '${contentHash(of)}.png',
      );
      // Not there; there with other bytes; there and no image.
      final missing = ref('a.png', [9]), damaged = ref('b.png', [8]), bad = ref('c.png', bytes);
      await t.runAsync(() async {
        store.arrive(damaged.file!, Uint8List.fromList([7]));
        store.arrive(bad.file!, bytes);
      });
      final c = CanvasController(
        pageOf([
          for (final (i, r) in [missing, damaged, bad].indexed)
            imageRecord(r, id: 'img$i').withBounds(Bounds(40 + i * 320.0, 40, 300, 148)),
        ]),
        attachmentModules(),
      );
      addTearDown(c.dispose);
      t.view.physicalSize = const Size(1200, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          theme: notedThemeData(brightness),
          home: Scaffold(body: PageCanvas(controller: c, attachments: store)),
        ),
      );
      await settleReal(t, until: find.text("This image can't be shown"));
      final canvas = (brightness == Brightness.dark ? DesignColors.dark : DesignColors.light).bgCanvas;
      final grounds = [
        for (final picture in find.byKey(const ValueKey('image-box')).evaluate())
          t.widget<ColoredBox>(
            find.descendant(of: find.byWidget(picture.widget), matching: find.byType(ColoredBox)).first,
          ).color,
      ];
      expect(grounds, hasLength(3));
      for (final ground in grounds) {
        expect(contrastRatio(ground, canvas), greaterThanOrEqualTo(1.2));
      }
      await t.pumpWidget(const SizedBox());
    });
  }
}
