// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What was seen when a view was kept is wholly in the box's picture, whatever
// shape the picture is made in.

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/src/ui/model_viewport.dart';
import 'package:noted_core/noted_core.dart';

import 'model_ui_support.dart';

/// A rail of 1000, and a piece on it that can be hidden.
final _rail = bytesOf(textStl([('Rail', box(1000, 10, 10)), ('Piece', box(10, 10, 10, 500, 0, 10))]));

Future<ModelWorld> _selected(WidgetTester t) async {
  final folder = ModelFolder();
  final w = ModelWorld(t, folder: folder, data: modelData(folder, _rail), isReal: true);
  await w.pump(window: const Size(1100, 900));
  await w.select();
  return w;
}

/// Looks from above with the rail's ends 4 inside the drawing, keeps that, and
/// gives what was seen.
Future<ModelCamera> _keep(ModelWorld w) async {
  final viewport = w.control.viewport;
  viewport.fit(ModelTurn.top);
  final left = viewport.camera!.toScreen((x: 0, y: 5, z: 5)).x;
  viewport.zoomBy((viewport.camera!.width - 8) / (viewport.camera!.width - 2 * left));
  await w.settle();
  final seen = viewport.camera!;
  expect(seen.toScreen((x: 0, y: 5, z: 5)).x, closeTo(4, 0.1));
  w.control.keepView();
  await w.settle();
  expect(w.saved.view, isNotNull);
  expect(viewport.isKept(w.saved), isTrue);
  return seen;
}

/// Expects all that [seen] showed to be in a picture of [shape].
void _holds(ModelWorld w, ModelCamera seen, Size shape) {
  final kept = modelCamera(w.control.loader.description!, w.saved, shape);
  for (final (x, y) in [(0.0, 0.0), (seen.width, seen.height)]) {
    final at = kept.toScreen(seen.toModel(x, y));
    expect(at.x, inInclusiveRange(-0.01, shape.width + 0.01), reason: '$shape');
    expect(at.y, inInclusiveRange(-0.01, shape.height + 0.01), reason: '$shape');
  }
}

/// Expects both ends of the rail inside the saved picture, not cut at its sides.
Future<void> _pictured(ModelWorld w) async {
  final png = w.saved.picture!.bytes;
  await w.t.runAsync(() async {
    final codec = await ui.instantiateImageCodec(png);
    final image = (await codec.getNextFrame()).image;
    final rgba = (await image.toByteData())!.buffer.asUint8List();
    final columns = [
      for (var i = 3; i < rgba.length; i += 4)
        if (rgba[i] != 0) (i ~/ 4) % image.width,
    ]..sort();
    expect(columns.first, greaterThan(0));
    expect(columns.last, lessThan(image.width - 1));
  });
}

void main() {
  testWidgets('kept on the page: the picture and a later one have all that was seen', (t) async {
    final w = await _selected(t);
    final seen = await _keep(w);
    expect(seen.width / seen.height, isNot(closeTo(480 / 360, 0.01)), reason: 'the drawing is not the box');
    _holds(w, seen, const Size(480, 360));
    await _pictured(w);
    final view = w.saved.view!;
    for (final hidden in [true, false]) {
      w.control.setHidden(['1'], hidden: hidden);
      await w.settle();
      expect(w.saved.hidden, hidden ? {'1'} : isEmpty);
      await _pictured(w);
    }
    expect(w.saved.view, view);
    // Kept again as it is, it is no wider.
    w.control.viewport.forget();
    await w.settle();
    w.control.keepView();
    await w.settle();
    expect(w.saved.view!.span, view.span);
  });

  testWidgets('after the box is given another shape', (t) async {
    final w = await _selected(t);
    final seen = await _keep(w);
    for (final shape in const [Size(360, 480), Size(800, 200)]) {
      w.c.requestBounds(w.id, Bounds(40, 40, shape.width, shape.height));
      await w.settle();
      w.control.setHidden(['1'], hidden: w.saved.hidden.isEmpty);
      await w.settle();
      final size = ui.Size(w.saved.picture!.width.toDouble(), w.saved.picture!.height.toDouble());
      expect(size.width / size.height, closeTo(shape.width / shape.height, 0.02), reason: 'made in this shape');
      _holds(w, seen, shape);
      await _pictured(w);
    }
  });

  for (final (shape, box, isFocus) in const [
    ('the page\'s', Size(480, 360), false),
    ('a tall', Size(300, 640), false),
    ('a wide', Size(480, 360), true),
  ]) {
    testWidgets('a view kept in $shape drawing comes back as it was there', (t) async {
      final w = await _selected(t);
      w.c.requestBounds(w.id, Bounds(40, 40, box.width, box.height));
      await w.settle();
      if (isFocus) await w.enter();
      final seen = await _keep(w);
      w.control.viewport.forget();
      await w.settle();
      final back = w.control.viewport.camera!;
      expect((back.width, back.height), (seen.width, seen.height));
      expect(back.turn, seen.turn);
      expect(back.center, seen.center);
      expect(back.span, closeTo(seen.span, 1e-9));
    });
  }

  testWidgets('in a drawing of another shape the kept view is another one until it is followed', (t) async {
    final w = await _selected(t);
    await _keep(w);
    final view = w.saved.view!;
    w.c.requestBounds(w.id, const Bounds(40, 40, 300, 640));
    await w.settle();
    expect(w.control.viewport.isKept(w.saved), isFalse, reason: 'the ends are out of this drawing');
    w.control.viewport.forget();
    await w.settle();
    expect(w.control.viewport.isKept(w.saved), isTrue);
    // Kept again here, it is the view it was.
    w.control.keepView();
    await w.settle();
    expect(w.saved.view, view);
  });

  testWidgets('kept from Focus view', (t) async {
    final w = await _selected(t);
    await w.enter();
    final seen = await _keep(w);
    expect(seen.width / seen.height, isNot(closeTo(480 / 360, 0.1)), reason: 'another shape again');
    _holds(w, seen, const Size(480, 360));
    await w.leave();
    await _pictured(w);
  });
}
