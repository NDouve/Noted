// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An export is a picture that leaves the app: its ground is white, as paper is,
// whatever the app's surfaces are.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_theme.dart';
import 'package:noted/src/export/export_render.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  final plan = <String, Object?>{
    'v': 1,
    'units': 'metric',
    'scaled': true,
    'walls': [
      {'id': 's', 'a': [0, 0], 'b': [4, 0]},
      {'id': 'e', 'a': [4, 0], 'b': [4, 3]},
    ],
  };

  Future<ExportRgba> render(WidgetTester t, String typeId, Object? Function(BoxCodec<Object?>) data) async {
    late BuildContext context;
    await t.pumpWidget(
      MaterialApp(
        theme: buildNotedTheme(Brightness.dark),
        home: Scaffold(
          body: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    final module = buildModules().moduleFor(typeId)!;
    BoxPicture? made;
    var done = false;
    renderBoxPng(
      context: context,
      module: module,
      data: data(module.codec),
      boxId: 'b',
      size: const Size(800, 500),
      attachments: null,
      pixelRatio: 1,
    ).then((picture) {
      made = picture;
      done = true;
    });
    for (var i = 0; i < 200 && !done; i++) {
      await t.pump(const Duration(milliseconds: 50));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    return (await t.runAsync(() => decodeToRgba(made!.png, 'x')))!;
  }

  // Pixels of a colour, as RGB, from column [fromX] on.
  int count(ExportRgba picture, int rgb, {int fromX = 0}) {
    var n = 0;
    for (var i = 0; i < picture.rgba.length; i += 4) {
      if (i ~/ 4 % picture.width < fromX) continue;
      if ((picture.rgba[i] << 16 | picture.rgba[i + 1] << 8 | picture.rgba[i + 2]) == rgb) n++;
    }
    return n;
  }

  testWidgets("an export's picture has no box frame or shadow", (t) async {
    final picture = await render(t, 'noted.plan', (codec) => codec.decode(plan, 1));
    // The plan keeps clear of the edges: all four are paper.
    final (w, h) = (picture.width, picture.height);
    final edges = [
      for (var x = 0; x < w; x++) ...[x, (h - 1) * w + x],
      for (var y = 0; y < h; y++) ...[y * w, y * w + w - 1],
    ];
    final marked = [
      for (final i in edges)
        if (picture.rgba.sublist(i * 4, i * 4 + 3).any((v) => v != 255)) i,
    ];
    expect(marked, isEmpty);
  });

  for (final (name, typeId, data) in <(String, String, Object? Function(BoxCodec<Object?>))>[
    ("a plan's picture", 'noted.plan', (codec) => codec.decode(plan, 1)),
    ('a flow box', 'noted.flow', (codec) => codec.create()),
  ]) {
    testWidgets('the ground of $name is white', (t) async {
      final picture = await render(t, typeId, data);
      final all = picture.width * picture.height;
      expect(count(picture, 0xFFFFFF), greaterThan(all ~/ 2));
      expect(count(picture, DesignColors.light.surface.toARGB32() & 0xFFFFFF), 0);
      if (typeId == 'noted.flow') {
        // The axis runs along the top to the right edge; the list, whose headings
        // have the same fill, is at the left.
        final fill = DesignColors.light.surfaceHover.toARGB32() & 0xFFFFFF;
        expect(count(picture, fill, fromX: picture.width - 20), greaterThan(0), reason: 'the axis keeps its fill');
      }
      expect(t.takeException(), isNull);
    });
  }
}
