// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A kept drawing has a most work, counted: what takes more has no picture.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/noted_box_model.dart';
import 'package:noted_box_model/src/render/create_model_renderer.dart';
import 'package:noted_box_model/src/render/model_work.dart';
import 'package:noted_box_model/src/ui/model_import.dart';
import 'package:noted_box_model/src/ui/model_picture_maker.dart';
import 'package:noted_box_model/src/ui/model_words_ui.dart';

import 'model_ui_support.dart';

/// Plates on top of each other: seen from above, each is drawn over the last.
Solid _plates(int count) => [for (var i = 0; i < count; i++) ...box(100, 75, 1, 0, 0, i.toDouble())];

ModelCamera _above(ModelMesh mesh, int width, int height) =>
    ModelCamera.fit(boundsOf(mesh)!, turn: ModelTurn.top, width: width * 1.0, height: height * 1.0);

ModelMesh _read(Uint8List bytes, [ModelFormat format = ModelFormat.stl]) =>
    readModel(bytes, format, ModelLimits.desktop);

/// Has no picture with the picture's work, which the count of pixels stops at.
Future<void> _isTooDense(ModelMesh mesh) async {
  final camera = _above(mesh, 480, 360);
  expect(await ModelWork(mesh).picture(ModelPictureRequest(camera: camera)), isNull);
  final raster = ModelRaster()
    ..draw(ModelShape(mesh, sharpEdgesOf(mesh)), camera, 480, 360, mostWork: ModelRaster.pictureWork);
  expect(raster.isComplete, isFalse);
  // Past the most by one triangle at most.
  expect(raster.pixelsTested, lessThan(ModelRaster.pictureWork + 480 * 360));
}

void main() {
  test('an STL whose triangles all lie over each other has no picture', () async {
    await _isTooDense(_read(binaryStl(_plates(8000))));
  });

  test('a small 3MF whose components repeat one mesh has no picture', () async {
    final bytes = threeMf(
      modelXml(
        resources:
            objectXml(1, meshXml(_plates(40))) + objectXml(2, components([for (var i = 0; i < 200; i++) component(1)])),
        build: item(2),
      ),
    );
    expect(bytes.length, lessThan(100000));
    await _isTooDense(_read(bytes, ModelFormat.threeMf));
  });

  test('a million triangles in separate blocks, and a stack of 100 plates, have their picture', () async {
    final blocks = [
      for (var i = 0; i < 83334; i++)
        ...box(0.7, 0.7, 0.7, (i % 44).toDouble(), (i ~/ 44 % 44).toDouble(), (i ~/ 1936).toDouble()),
    ];
    for (final solid in [blocks, _plates(100)]) {
      final mesh = _read(binaryStl(solid));
      expect(await ModelWork(mesh).picture(ModelPictureRequest(camera: _above(mesh, 480, 360))), isNotNull);
    }
  });

  test('the stack of 100 plates is exported whole at 4,096 pixels', () async {
    final mesh = _read(binaryStl(_plates(100)));
    final request = ModelDrawRequest(camera: _above(mesh, 4096, 3072), pixelRatio: 1);
    expect(await ModelWork(mesh).image(request, (width, height, rgba, isComplete) => isComplete), isTrue);
  });

  test('a picture is drawn in steps, and is left off between two', () async {
    final mesh = _read(binaryStl(_plates(200)));
    final work = ModelWork(mesh), request = ModelPictureRequest(camera: _above(mesh, 480, 360));
    var turns = 0;
    expect(await work.picture(request, turn: () async => turns++), isNotNull);
    expect(turns, greaterThan(1));
    var stopped = 0;
    await expectLater(
      work.picture(request, turn: () async => stopped++, isStopped: () => true),
      throwsA(isA<ModelStopped>()),
    );
    expect(stopped, 1);
  });

  test('a view asked for while a picture is drawn comes before it', () async {
    final renderer = createModelRenderer();
    addTearDown(renderer.dispose);
    final bytes = binaryStl(_plates(3000));
    final mesh = _read(bytes);
    await renderer.load(bytes, ModelFormat.stl, ModelLimits.desktop);
    final done = <String>[];
    final picture = renderer
        .picture(ModelPictureRequest(camera: _above(mesh, 480, 360)))
        .then((_) => done.add('picture'));
    final view = renderer
        .draw(ModelDrawRequest(camera: _above(mesh, 48, 36), pixelRatio: 1, moving: true))
        .then((_) => done.add('view'));
    await Future.wait([picture, view]);
    expect(done, ['view', 'picture']);
  });

  test('a page that is left ends the renderer of its import at once', () async {
    final fake = FakeRenderers()..holdsPictures = true;
    final module = ModelModule(renderer: fake.call, isBrowser: false);
    final left = Completer<void>();
    final read = readModelImport(module, 'rack.stl', rackStl(), ModelFileUnit.mm, left: left.future);
    await pumpEventQueue();
    expect(fake.made.single.isStopped, isFalse);
    left.complete();
    await pumpEventQueue();
    expect(fake.made.single.isStopped, isTrue);
    expect((await read).picture, isNull);
  });

  test('an import of a model too dense to draw goes through without a picture', () async {
    final fake = FakeRenderers()..isTooDense = true;
    final module = ModelModule(renderer: fake.call, isBrowser: false);
    final read = await readModelImport(module, 'rack.stl', rackStl(), ModelFileUnit.mm);
    expect(read.picture, isNull);
    expect(fake.made.single.imaged, isEmpty);
  });

  test('the browser\'s picture has the picture\'s most work, not the export\'s', () async {
    final fake = FakeRenderers()..isComplete = false;
    final renderer = fake();
    addTearDown(renderer.dispose);
    final description = await renderer.load(rackStl(), ModelFormat.stl, ModelLimits.desktop);
    final picture = await makeBoxPicture(renderer, description, ModelData.empty(), newModelBoxSize, isBrowser: true);
    expect(picture, isNull);
    expect(fake.made.single.imaged.single.mostWork, ModelRaster.pictureWork);
  });

  testWidgets('a view of a model too dense for a picture is kept, and said so once', (t) async {
    final folder = ModelFolder(), fake = FakeRenderers()..isTooDense = true;
    final w = ModelWorld(t, folder: folder, fake: fake, data: modelData(folder, rackStl()));
    await w.pump();
    await w.select();
    w.control.keepView();
    await w.settle();
    expect(w.saved.view, isNotNull);
    expect(w.saved.picture, isNull);
    expect(find.text(ModelText.keepView), findsNothing);
    expect(find.text(ModelText.tooDenseForPicture), findsOneWidget);
    w.control.closeNotice();
    w.control.setHidden(['none'], hidden: true);
    await w.settle();
    expect(find.text(ModelText.tooDenseForPicture), findsNothing);
  });

  testWidgets('a view kept without waiting for its picture is offered again', (t) async {
    final folder = ModelFolder(), fake = FakeRenderers()..holdsPictures = true;
    final w = ModelWorld(t, folder: folder, fake: fake, data: modelData(folder, rackStl()));
    await w.pump();
    await w.select();
    w.control.keepView();
    await w.settle();
    w.control.edits!.flush();
    await w.settle();
    expect(w.saved.view, isNotNull);
    expect(find.text(ModelText.keepView), findsOneWidget);
  });

  testWidgets('leaving the page while a file is added ends its reading', (t) async {
    final fake = FakeRenderers()..holdsReading = true;
    final w = ModelWorld(t, fake: fake, pick: () async => offered('rack.stl', rackStl()));
    await w.pump();
    await w.select();
    unawaited(w.control.addFile());
    await w.settle();
    expect(fake.made.single.isStopped, isFalse);
    await t.pumpWidget(const SizedBox());
    await w.settle();
    expect(fake.made.single.isStopped, isTrue);
  });

  test('what a model is said to hold has the places of its picture too', () {
    final work = ModelWork(_read(binaryStl(_plates(10))));
    final vertices = _read(binaryStl(_plates(10))).vertexCount;
    // A light model: 12 bytes for each vertex for the views, and 12 for the picture.
    expect(work.description.heldBytes - work.heldBytes, 24 * vertices + 9 * mostPixels);
  });
}
