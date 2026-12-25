// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/src/render/create_model_renderer.dart';
import 'package:noted_box_model/src/render/inline_model_worker.dart';
import 'package:noted_box_model/src/render/isolate_model_worker.dart';
import 'package:noted_box_model/src/render/model_queue.dart';
import 'package:noted_box_model/src/render/model_renderer.dart';
import 'package:noted_box_model/src/render/model_work.dart';

import 'model_files.dart';
import 'raster_support.dart';

final Uint8List _rackStl = binaryStl([for (final (_, solid) in rack) ...solid]);
final Uint8List _rack3mf = plainThreeMf(rack);

ModelDrawRequest _view(ModelDescription model, {bool moving = false, Set<String> hidden = const {}}) =>
    ModelDrawRequest(
      camera: ModelCamera.fit(model.bounds, width: 200, height: 150),
      pixelRatio: 2,
      moving: moving,
      hidden: hidden,
    );

/// Sheets that each fill the view: drawing them takes seconds.
Uint8List _slowStl() => binaryStl([
  for (var i = 0; i < 4000; i++) ...[0, i / 10, 0, 1000, i / 10, 0, 500, i / 10, 1000],
]);

ModelDrawRequest _slowView(ModelDescription model) => ModelDrawRequest(
  camera: ModelCamera(turn: ModelTurn.front, center: model.bounds.center, span: 100, width: 1500, height: 1500),
  pixelRatio: 1,
);

final Matcher _wasDisposed = throwsA(isA<ModelStopped>().having((e) => e.hasFailed, 'hasFailed', isFalse));
final Matcher _hasFailed = throwsA(isA<ModelStopped>().having((e) => e.hasFailed, 'hasFailed', isTrue));

/// Completes when [isolate] is gone.
Future<void> _endOf(Isolate isolate) {
  final port = ReceivePort();
  isolate.addOnExitListener(port.sendPort);
  return port.first;
}

void main() {
  late IsolateModelWorker worker;
  late ModelRenderer renderer;
  setUp(() {
    worker = IsolateModelWorker();
    renderer = QueuedModelRenderer(worker);
  });
  tearDown(() => renderer.dispose());

  Future<ModelDescription> load(ModelRenderer renderer, [Uint8List? bytes]) =>
      renderer.load(bytes ?? _rack3mf, ModelFormat.threeMf, ModelLimits.desktop);

  test('says what is in a file', () async {
    final model = await load(renderer);
    expect(model.format, ModelFormat.threeMf);
    expect(model.fileUnit, ModelFileUnit.mm);
    expect(model.bounds, const ModelBounds((x: 0, y: 0, z: 0), (x: 450, y: 600, z: 180)));
    expect((model.triangles, model.skipped), (84, 0));
    expect(model.notes, isEmpty);
    expect([for (final part in model.parts) part.name], [for (final (name, _) in rack) name]);
    expect([for (final part in model.parts) part.triangles], everyElement(12));
    expect(model.parts[1].bounds, const ModelBounds((x: 0, y: 0, z: 6), (x: 20, y: 20, z: 174)));
    expect(model.boundsWithout({'5.9'}), model.bounds);
    expect(model.boundsWithout({'0', '5', '6'}), const ModelBounds((x: 0, y: 0, z: 6), (x: 450, y: 600, z: 174)));
    expect(model.boundsWithout({for (final part in model.parts) part.key}), isNull);
    final other = QueuedModelRenderer(IsolateModelWorker());
    final stl = await other.load(_rackStl, ModelFormat.stl, ModelLimits.desktop);
    expect((stl.fileUnit, stl.bounds, stl.parts.single.name), (null, model.bounds, 'Part 1'));
    await other.dispose();
  });

  test('draws, picks and makes the picture; the page’s own thread does the same', () async {
    final inline = QueuedModelRenderer(InlineModelWorker());
    final model = await load(renderer);
    expect((await load(inline)).bounds, model.bounds);
    final mesh = readThreeMf(_rack3mf, ModelLimits.desktop), shape = shapeOf(mesh);
    for (final (request, width, height) in [
      (_view(model), 400, 300),
      (_view(model, moving: true), 200, 150),
      (_view(model, hidden: {'0'}), 400, 300),
    ]) {
      final frame = (await renderer.draw(request))!;
      expect((frame.width, frame.height, frame.moving, frame.isComplete), (width, height, request.moving, true));
      expect(frame.camera, request.camera);
      final raster = drawn(shape, request.camera, hidden: request.hidden, width: width, height: height);
      final pixels = Uint32List(width * height);
      raster.writeRgba(pixels);
      expect(frame.rgba, Uint8List.sublistView(pixels));
      expect((await inline.draw(request))!.rgba, frame.rgba);
    }

    final camera = ModelCamera.fit(model.bounds, turn: ModelTurn.front, width: 400, height: 300);
    final corner = camera.toScreen((x: 0, y: 0, z: 180));
    for (final one in [renderer, inline]) {
      Future<ModelHit?> pick(double dx, double dy, {double? within = 12, Set<String> hidden = const {}}) => one.pick(
        ModelPickRequest(camera: camera, x: corner.x + dx, y: corner.y + dy, snapWithin: within, hidden: hidden),
      );
      final snapped = (await pick(3, 1))!;
      expect((snapped.point, snapped.part, snapped.vertex != null), ((x: 0.0, y: 0.0, z: 180.0), 5, true));
      final free = (await pick(3, 1, within: null))!;
      expect((free.vertex, free.point.x > 0, free.point.z < 180), (null, true, true));
      expect(await pick(-30, 0), isNull);
      expect(await pick(3, 1, within: null, hidden: {'5'}), isNull);

      final picture = await one.picture(ModelPictureRequest(camera: camera));
      expect((picture.width, picture.height), (480, 360));
      final raster = drawn(shape, camera, width: 480, height: 360);
      expect(picture.bytes, encodeShades(raster.shades, 480, 360));
      final without = await one.picture(ModelPictureRequest(camera: camera, hidden: {'0'}));
      expect(without.bytes, isNot(picture.bytes));
    }
    await inline.dispose();
  });

  test('a refused file is refused with its reason, and the isolate ends', () async {
    for (final one in [renderer, QueuedModelRenderer(InlineModelWorker())]) {
      await expectLater(one.load(bytesOf('solid x\n'), ModelFormat.stl, ModelLimits.desktop), refuses('cut off'));
      expect(await one.draw(ModelDrawRequest(camera: _anyCamera, pixelRatio: 1)), isNull);
      // Completes only when the isolate is gone.
      await one.dispose();
    }
    expect(worker.isolate, isNull);
  });

  test('disposing in the middle of a file, a view, a pick and a picture', () async {
    // While the isolate starts, and a little later while it reads.
    final large = binaryStl(ellipsoid(500, 300, 10, 10, 10));
    for (final wait in [0, 1, 30]) {
      final worker = IsolateModelWorker(), one = QueuedModelRenderer(worker);
      final loading = expectLater(one.load(large, ModelFormat.stl, ModelLimits.desktop), _wasDisposed);
      if (wait > 0) await Future<void>.delayed(Duration(milliseconds: wait));
      await one.dispose();
      expect(worker.isolate, isNull);
      await loading;
    }
    for (var i = 0; i < 3; i++) {
      final worker = IsolateModelWorker(), one = QueuedModelRenderer(worker);
      final model = await one.load(_slowStl(), ModelFormat.stl, ModelLimits.desktop);
      final view = _slowView(model), end = _endOf(worker.isolate!);
      final drawing = i == 2 ? null : one.draw(view);
      final waiting = i == 0 ? one.draw(view) : null;
      final others = Future.wait([
        if (i > 0) expectLater(one.pick(ModelPickRequest(camera: view.camera, x: 5, y: 5)), _wasDisposed),
        if (i > 0) expectLater(one.picture(ModelPictureRequest(camera: view.camera)), _wasDisposed),
      ]);
      // The third has no view that takes long.
      if (i < 2) await Future<void>.delayed(const Duration(milliseconds: 20));
      final free = one.dispose();
      expect([await drawing, await waiting], [null, null]);
      await others;
      await free;
      await end;
    }
  });

  test('disposing before anything, and twice', () async {
    await renderer.dispose();
    await renderer.dispose();
    await expectLater(load(renderer), _wasDisposed);
    expect(worker.isolate, isNull);
    // The worker itself keeps to it too.
    await expectLater(worker.read(_rackStl, ModelFormat.stl, ModelLimits.desktop), _wasDisposed);
  });

  test('an isolate that dies in the middle of a view ends all that waits, and what comes later', () async {
    final model = await renderer.load(_slowStl(), ModelFormat.stl, ModelLimits.desktop);
    final view = _slowView(model);
    final all = Future.wait([
      expectLater(renderer.draw(view), _hasFailed),
      expectLater(renderer.draw(view), _hasFailed),
      expectLater(renderer.pick(ModelPickRequest(camera: view.camera, x: 5, y: 5)), _hasFailed),
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    worker.isolate!.kill(priority: Isolate.immediate);
    await all;
    await expectLater(renderer.draw(view), _hasFailed);
    await expectLater(renderer.picture(ModelPictureRequest(camera: view.camera)), _hasFailed);
    await renderer.dispose();
  });

  test('an isolate that dies while it reads refuses the file', () async {
    final loading = expectLater(
      renderer.load(binaryStl(ellipsoid(500, 300, 10, 10, 10)), ModelFormat.stl, ModelLimits.desktop),
      refuses('the memory this device has'),
    );
    while (worker.isolate == null) {
      await Future<void>.delayed(Duration.zero);
    }
    worker.isolate!.kill(priority: Isolate.immediate);
    await loading;
  });

  test('an error in the isolate ends it, and doesn’t leave anyone waiting', () async {
    await load(renderer);
    // A picture of nothing by nothing can't be made.
    final camera = ModelCamera(turn: ModelTurn.front, center: (x: 0, y: 0, z: 0), span: 1, width: 0, height: 0);
    await expectLater(renderer.picture(ModelPictureRequest(camera: camera)), _hasFailed);
    await expectLater(renderer.draw(ModelDrawRequest(camera: _anyCamera, pixelRatio: 1)), _hasFailed);
  });

  test('on the page’s thread, jobs asked for before it was disposed of end too', () async {
    final worker = InlineModelWorker(pauses: true), one = QueuedModelRenderer(worker);
    final model = await one.load(_rackStl, ModelFormat.stl, ModelLimits.desktop);
    var others = 0;
    Timer.run(() => others++);
    expect(await one.draw(_view(model)), isNotNull);
    // Between two jobs the page has its turn.
    expect(others, 1);
    final late = expectLater(worker.pick(ModelPickRequest(camera: _anyCamera, x: 0, y: 0)), _wasDisposed);
    await one.dispose();
    await late;
  });

  testWidgets('without pauses it works in a widget test', (tester) async {
    final one = QueuedModelRenderer(InlineModelWorker());
    ModelFrame? frame;
    unawaited(load(one).then((model) => one.draw(_view(model))).then((drawn) => frame = drawn));
    await tester.pump();
    expect(frame?.width, 400);
    unawaited(one.dispose());
  });

  test('the size of a frame: the screen’s pixels, half while it moves, under a cap', () {
    (int, int) size(double width, double height, double ratio, {bool moving = false}) => framePixels(
      ModelCamera(turn: ModelTurn.front, center: (x: 0, y: 0, z: 0), span: 1, width: width, height: height),
      ratio,
      moving: moving,
    );
    expect(size(400, 300, 1.5), (600, 450));
    expect(size(400, 300, 1.5, moving: true), (300, 225));
    expect(size(1600, 1200, 1, moving: true), (800, 600));
    for (final (width, height) in [(4000.0, 3000.0), (3000.0, 4000.0), (30000.0, 20.0), (1e8, 1.0)]) {
      for (final moving in [false, true]) {
        final (across, down) = size(width, height, 1.25, moving: moving);
        expect(across * down, lessThanOrEqualTo(moving ? mostMovingPixels : mostPixels));
        expect(math.max(across, down), lessThanOrEqualTo(ModelRaster.mostSide));
        if (width < 5000) {
          expect(across * down, greaterThan((moving ? mostMovingPixels : mostPixels) * 0.99));
          expect(across / down, closeTo(width / height, 0.01));
        }
      }
    }
    for (final bad in [0.0, -1.0, double.nan, double.infinity, 1e-9]) {
      expect(size(bad, bad, 1), (1, 1));
    }
  });

  test('what it holds stays within what it says, and that within the cap of a phone', () {
    // As many triangles and corners as a phone takes, all with sharp edges.
    const limits = ModelLimits.phone;
    final random = math.Random(10);
    final mesh = ModelMesh(
      format: ModelFormat.stl,
      unit: null,
      positions: Float64List.fromList([for (var i = 0; i < 3 * limits.vertices; i++) random.nextDouble()]),
      corners: Uint32List.fromList([
        for (var i = 0; i < limits.triangles; i++)
          for (var j = 0; j < 3; j++) (i + j * 200003) % limits.vertices,
      ]),
      parts: [ModelPart(key: '0', name: 'x', firstTriangle: 0, triangles: limits.triangles)],
      skipped: 0,
      notes: const [],
    );
    final work = ModelWork(mesh), camera = ModelCamera.fit(boundsOf(mesh)!, width: 1900, height: 1300);
    final says = work.description.heldBytes;
    expect(says, lessThan(limits.heldBytes));
    for (final moving in [false, true, false]) {
      work.draw(ModelDrawRequest(camera: camera, pixelRatio: 1, moving: moving), (width, height, rgba, isComplete) {});
    }
    work.picture(ModelPictureRequest(camera: camera));
    expect(work.heldBytes, inInclusiveRange(says * 0.8, says));
  });

  test('the app’s own renderer reads away from the page’s thread', () async {
    final one = createModelRenderer();
    var pageHadItsTurn = false;
    Timer.run(() => pageHadItsTurn = true);
    expect((await load(one)).triangles, 84);
    expect(pageHadItsTurn, isTrue);
    await one.dispose();
  });
}

final ModelCamera _anyCamera = ModelCamera(
  turn: ModelTurn.front,
  center: (x: 0, y: 0, z: 0),
  span: 1,
  width: 10,
  height: 10,
);
