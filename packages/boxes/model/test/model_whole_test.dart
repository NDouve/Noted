// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What is kept has all of the model, or isn't made; a view that doesn't says so.

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/src/ui/model_picture_maker.dart';
import 'package:noted_box_model/src/ui/model_words_ui.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'model_ui_support.dart';

/// Plates on top of each other, and after them in the file a block beside them:
/// from above, the last of what a drawing with a limit on its work gets to.
Uint8List _stack(int plates) => binaryStl([
  for (var i = 0; i < plates; i++) ...box(100, 75, 1, 0, 0, i.toDouble()),
  ...box(20, 75, 1, 110, 0, 0),
]);

final Map<String, Object?> _fromAbove = {
  'view': ModelView.tryOf(turn: ModelTurn.top, center: (x: 65, y: 37.5, z: 0), span: 140)!.toJson(),
};

/// How many separate stretches of the middle row of [png] have something: two
/// with the block, one without it.
Future<int> _stretches(WidgetTester t, Uint8List png) async => (await t.runAsync(() async {
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  final rgba = (await image.toByteData())!.buffer.asUint8List();
  var found = 0, isIn = false;
  for (var x = 0; x < image.width; x++) {
    final has = rgba[4 * (image.width * (image.height ~/ 2) + x) + 3] != 0;
    if (has && !isIn) found++;
    isIn = has;
  }
  return found;
}))!;

typedef _Export = ({ExportedFile? file, Object? error, bool isDone});

/// Starts an export; what it gives says how far it is.
Future<_Export Function()> _start(ModelWorld w) async {
  ExportedFile? file;
  Object? error;
  var isDone = false;
  unawaited(
    w.module
        .export(w.saved, ExportFormat.png, ExportContext(attachments: w.folder, size: const Size(480, 360)))
        .then<void>(
          (made) => file = made,
          onError: (Object e) {
            error = e;
          },
        )
        .whenComplete(() => isDone = true),
  );
  await w.settle();
  return () => (file: file, error: error, isDone: isDone);
}

Future<void> _until(ModelWorld w, bool Function() isThere) async {
  for (var i = 0; i < 100 && !isThere(); i++) {
    await w.settle();
  }
  expect(isThere(), isTrue);
}

/// A box shown and not selected, whose export reads the model itself.
Future<(ModelWorld, FakeRenderers)> _unread(WidgetTester t) async {
  final folder = ModelFolder(), fake = FakeRenderers()..holdsImages = true;
  final w = ModelWorld(t, folder: folder, fake: fake, data: modelData(folder, rackStl()));
  await w.pump();
  w.module.exports.setSide(1024);
  return (w, fake);
}

const String _notDrawn = 'The picture couldn\'t be drawn. Nothing was exported.';

void main() {
  testWidgets('an export has the whole of a model that is more work than a view gets', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, isReal: true, data: modelData(folder, _stack(300), more: _fromAbove));
    await w.pump();
    w.module.exports
      ..setSide(4096)
      ..setTransparent(true);
    final state = await _start(w);
    await _until(w, () => state().isDone);
    expect(state().error, isNull);
    expect(await _stretches(t, state().file!.bytes), 2);
  });

  for (final (kind, isBrowser) in [('the renderer\'s', false), ('the browser\'s', true)]) {
    testWidgets('$kind picture for the box has the whole of such a model', (t) async {
      final renderer = inlineRenderer();
      addTearDown(renderer.dispose);
      final folder = ModelFolder(), bytes = _stack(5000);
      final picture = await t.runAsync(() async {
        final model = await renderer.load(bytes, ModelFormat.stl, ModelLimits.desktop);
        final data = modelData(folder, bytes, more: _fromAbove);
        return makeBoxPicture(renderer, model, data, const Size(480, 360), isBrowser: isBrowser);
      });
      expect(await _stretches(t, picture!.bytes), 2);
    });
  }

  testWidgets('a view at rest that leaves some of such a model out says so', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, isReal: true, data: modelData(folder, _stack(15000), more: _fromAbove));
    await w.pump();
    await w.select();
    await _until(w, () => w.control.viewport.image != null);
    expect(find.text(ModelText.incomplete), findsOneWidget);
  });

  testWidgets('a box deleted while the export draws from its own reading ends both', (t) async {
    final (w, fake) = await _unread(t);
    final state = await _start(w);
    expect(fake.made.single.images, hasLength(1));
    w.c.delete(w.id);
    await w.settle();
    expect(state(), (file: null, error: null, isDone: true));
    expect(fake.made.single.isStopped, isTrue);
    expect(w.module.budget.heldBytes, 0);
  });

  testWidgets('a file replaced while the export draws from its own reading ends both', (t) async {
    final (w, fake) = await _unread(t);
    final state = await _start(w);
    expect(fake.made.single.images, hasLength(1));
    w.c.editBox(w.id, modelData(w.folder, partsStl(), name: 'other.stl'));
    await w.settle();
    expect(state().isDone, isTrue);
    expect((state().error! as ExportRefused).message, ModelText.replacedWhileExporting);
    expect(fake.made.single.isStopped, isTrue);
  });

  for (final (how, end) in <(String, void Function(FakeWorker))>[
    ('gives none', (worker) => worker.images.single.complete()),
    ('fails', (worker) => worker.images.single.completeError(StateError('drawing'))),
    (
      'leaves some of the model out',
      (worker) {
        worker.all.isComplete = false;
        worker.images.single.complete(worker.imageFor(worker.imaged.single));
      },
    ),
  ]) {
    testWidgets('a drawing that $how is refused in its own words', (t) async {
      final (w, fake) = await _unread(t);
      final state = await _start(w);
      end(fake.made.single);
      await _until(w, () => state().isDone);
      expect(state().file, isNull);
      final dense = how == 'leaves some of the model out';
      expect((state().error! as ExportRefused).message, dense ? ModelText.tooDense : _notDrawn);
      expect(w.module.budget.heldBytes, 0);
    });
  }
}
