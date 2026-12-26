// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The frame for a file, drawn between the views of the renderers that are used.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/src/render/inline_model_worker.dart';
import 'package:noted_box_model/src/render/isolate_model_worker.dart';
import 'package:noted_box_model/src/render/model_queue.dart';
import 'package:noted_box_model/src/render/model_renderer.dart';

import 'model_files.dart';

ModelCamera _camera(ModelDescription model, double width) =>
    ModelCamera.fit(model.bounds, turn: ModelTurn.top, width: width, height: width * 3 / 4);

void main() {
  // Plates on top of each other: many times the work of one step.
  final plates = binaryStl([for (var i = 0; i < 40; i++) ...box(100, 75, 1, 0, 0, i.toDouble())]);

  test('a stopped isolate ends the image it draws', () async {
    final worker = IsolateModelWorker();
    final model = await worker.read(plates, ModelFormat.stl, ModelLimits.desktop);
    final image = worker.image(ModelDrawRequest(camera: _camera(model, 1024), pixelRatio: 4));
    final ended = expectLater(image, throwsA(isA<ModelStopped>()));
    await worker.stop();
    await ended;
  });

  for (final (kind, worker) in <(String, ModelWorker Function())>[
    ('in an isolate', IsolateModelWorker.new),
    ('on the page\'s thread', () => InlineModelWorker(pauses: true)),
  ]) {
    test('$kind, views and picks are answered while the image is drawn, which none of them drops', () async {
      final renderer = QueuedModelRenderer(worker());
      addTearDown(renderer.dispose);
      final model = await renderer.load(plates, ModelFormat.stl, ModelLimits.desktop);
      final ended = <String>[];
      final image = renderer
          .image(ModelDrawRequest(camera: _camera(model, 1024), pixelRatio: 4))
          .whenComplete(() => ended.add('image'));
      final moving = renderer
          .draw(ModelDrawRequest(camera: _camera(model, 100), pixelRatio: 1, moving: true))
          .whenComplete(() => ended.add('view'));
      final pick = renderer
          .pick(ModelPickRequest(camera: _camera(model, 100), x: 50, y: 37))
          .whenComplete(() => ended.add('pick'));
      final frame = await moving;
      expect(frame!.width, lessThan(200), reason: 'its own frame');
      expect(await pick, isNotNull);
      final drawn = (await image)!;
      expect(ended.last, 'image');
      expect((drawn.width, drawn.height, drawn.rgba.length), (4096, 3072, 4096 * 3072 * 4));
      expect(drawn.rgba[4 * (4096 * 1536 + 2048) + 3], 255, reason: 'all of it is drawn');
    });

    test('$kind, a disposed renderer ends its image', () async {
      final renderer = QueuedModelRenderer(worker());
      final model = await renderer.load(plates, ModelFormat.stl, ModelLimits.desktop);
      final image = renderer.image(ModelDrawRequest(camera: _camera(model, 1024), pixelRatio: 4));
      final ended = expectLater(image, throwsA(isA<ModelStopped>()));
      await renderer.dispose();
      await ended;
    });
  }
}
