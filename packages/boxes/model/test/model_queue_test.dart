// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/src/render/model_queue.dart';
import 'package:noted_box_model/src/render/model_renderer.dart';
import 'package:noted_core/foreign_files.dart' show ImportException;

/// Ends a job when the test says so.
final class _Worker implements ModelWorker {
  final List<(Object, Completer<Object?>)> jobs = [];
  int stops = 0;
  int drops = 0;
  final Completer<void> stopped = Completer();

  Future<T> _add<T>(Object job) {
    final done = Completer<Object?>();
    jobs.add((job, done));
    return done.future.then((value) => value as T);
  }

  @override
  Future<ModelDescription> read(Uint8List bytes, ModelFormat format, ModelLimits limits) => _add(format);
  @override
  Future<ModelFrame?> draw(ModelDrawRequest request) => _add(request);
  @override
  void dropView() => drops++;
  @override
  Future<ModelFrame?> image(ModelDrawRequest request) => _add(request);
  @override
  Future<ModelHit?> pick(ModelPickRequest request) => _add(request);
  @override
  Future<ModelPicture> picture(ModelPictureRequest request) => _add(request);

  @override
  Future<void> stop() {
    stops++;
    return stopped.future;
  }

  List<Object> get asked => [for (final (job, _) in jobs) job];
}

final ModelCamera _camera = ModelCamera(
  turn: ModelTurn.front,
  center: (x: 0, y: 0, z: 0),
  span: 1,
  width: 10,
  height: 10,
);

ModelDrawRequest _view() => ModelDrawRequest(camera: _camera, pixelRatio: 1);

ModelFrame _frame() =>
    ModelFrame(width: 1, height: 1, rgba: Uint8List(4), camera: _camera, moving: false, isComplete: true);

const ModelDescription _description = ModelDescription(
  format: ModelFormat.stl,
  fileUnit: null,
  bounds: ModelBounds((x: 0, y: 0, z: 0), (x: 1, y: 1, z: 1)),
  parts: [],
  triangles: 1,
  skipped: 0,
  notes: [],
  heldBytes: 1,
);

Future<void> _settle() => Future.delayed(Duration.zero);

final Matcher _wasDisposed = throwsA(isA<ModelStopped>().having((e) => e.hasFailed, 'hasFailed', isFalse));
final Matcher _hasFailed = throwsA(isA<ModelStopped>().having((e) => e.hasFailed, 'hasFailed', isTrue));

void main() {
  test('disposing ends an image whose worker says nothing', () async {
    final worker = _Worker(), renderer = QueuedModelRenderer(worker);
    final ended = expectLater(renderer.image(_view()), throwsA(isA<ModelStopped>()));
    unawaited(renderer.dispose());
    await ended;
  });

  late _Worker worker;
  late QueuedModelRenderer renderer;
  setUp(() {
    worker = _Worker();
    renderer = QueuedModelRenderer(worker);
  });

  test('one view is drawn at a time, then the newest; those between are left out', () async {
    final views = [for (var i = 0; i < 5; i++) _view()];
    final ended = <int, ModelFrame?>{};
    for (final (i, view) in views.indexed) {
      unawaited(renderer.draw(view).then((frame) => ended[i] = frame));
    }
    await _settle();
    expect(worker.asked, [views[0]]);
    expect(ended, {1: null, 2: null, 3: null});
    final first = _frame(), last = _frame();
    worker.jobs[0].$2.complete(first);
    await _settle();
    expect(worker.asked, [views[0], views[4]]);
    expect(ended[0], same(first));
    expect(ended, hasLength(4));
    worker.jobs[1].$2.complete(last);
    await _settle();
    expect(ended[4], same(last));
    // Nothing waits any more: the next is drawn at once.
    final again = _view();
    unawaited(renderer.draw(again));
    expect(worker.asked.last, same(again));
  });

  test('the worker is told that a newer view waits, and may leave one off', () async {
    final first = renderer.draw(_view());
    expect(worker.drops, 0);
    final second = renderer.draw(_view());
    expect(worker.drops, 1);
    worker.jobs[0].$2.complete(null);
    expect(await first, isNull);
    expect(worker.jobs, hasLength(2));
    final frame = _frame();
    worker.jobs[1].$2.complete(frame);
    expect(await second, same(frame));
    expect(worker.drops, 1);
  });

  test('picks and pictures all go to the worker, whatever is being drawn', () async {
    unawaited(renderer.draw(_view()));
    unawaited(renderer.draw(_view()));
    final picks = [for (var i = 0; i < 3; i++) ModelPickRequest(camera: _camera, x: 0, y: 0)];
    final picture = ModelPictureRequest(camera: _camera);
    final hits = [for (final pick in picks) renderer.pick(pick)];
    final made = renderer.picture(picture);
    expect(worker.asked.sublist(1), [...picks, picture]);
    const hit = ModelHit(point: (x: 1, y: 2, z: 3), part: 0);
    worker.jobs[1].$2.complete(null);
    worker.jobs[2].$2.complete(hit);
    worker.jobs[3].$2.complete(null);
    final png = ModelPicture.tryOf(encodeShades(Uint8List(1), 1, 1))!;
    worker.jobs[4].$2.complete(png);
    expect(await Future.wait(hits), [null, hit, null]);
    expect(await made, same(png));
  });

  test('disposing ends everything at once, before the worker has', () async {
    final load = renderer.load(Uint8List(0), ModelFormat.stl, ModelLimits.desktop);
    final drawing = renderer.draw(_view()), waiting = renderer.draw(_view());
    final pick = renderer.pick(ModelPickRequest(camera: _camera, x: 0, y: 0));
    final picture = renderer.picture(ModelPictureRequest(camera: _camera));
    final all = Future.wait([
      expectLater(load, _wasDisposed),
      expectLater(drawing, completion(isNull)),
      expectLater(waiting, completion(isNull)),
      expectLater(pick, _wasDisposed),
      expectLater(picture, _wasDisposed),
    ]);
    var isFree = false;
    unawaited(renderer.dispose().then((_) => isFree = true));
    unawaited(renderer.dispose());
    await all;
    expect(isFree, isFalse);
    expect(worker.stops, 1);
    // What the worker says afterwards changes nothing, and nothing more is asked.
    worker.jobs[0].$2.complete(_description);
    worker.jobs[1].$2.completeError(const ModelStopped());
    worker.jobs[2].$2.complete(null);
    worker.jobs[3].$2.completeError(StateError('late'));
    await _settle();
    expect(worker.jobs, hasLength(4));
    worker.stopped.complete();
    await _settle();
    expect(isFree, isTrue);
  });

  test('after it was disposed of nothing is asked, and everything ends', () async {
    unawaited(renderer.dispose());
    expect(await renderer.draw(_view()), isNull);
    await expectLater(renderer.pick(ModelPickRequest(camera: _camera, x: 0, y: 0)), _wasDisposed);
    await expectLater(renderer.picture(ModelPictureRequest(camera: _camera)), _wasDisposed);
    await expectLater(renderer.load(Uint8List(0), ModelFormat.stl, ModelLimits.desktop), _wasDisposed);
    expect(worker.jobs, isEmpty);
  });

  test('a refused file lets go of the worker', () async {
    final load = renderer.load(Uint8List(0), ModelFormat.stl, ModelLimits.desktop);
    worker.jobs.single.$2.completeError(const ImportException('is empty'));
    await expectLater(load, throwsA(isA<ImportException>().having((e) => e.reason, 'reason', 'is empty')));
    expect(worker.stops, 1);
    expect(await renderer.draw(_view()), isNull);
  });

  test('a worker that fails is told to all who wait, and the waiting view is still asked for', () async {
    final drawing = renderer.draw(_view()), waiting = renderer.draw(_view());
    final both = Future.wait([expectLater(drawing, _hasFailed), expectLater(waiting, _hasFailed)]);
    worker.jobs[0].$2.completeError(const ModelStopped(hasFailed: true));
    await _settle();
    expect(worker.jobs, hasLength(2));
    worker.jobs[1].$2.completeError(const ModelStopped(hasFailed: true));
    await both;
  });

  test('one renderer loads one model', () async {
    unawaited(renderer.load(Uint8List(0), ModelFormat.stl, ModelLimits.desktop));
    await expectLater(renderer.load(Uint8List(0), ModelFormat.stl, ModelLimits.desktop), throwsStateError);
    expect(worker.jobs, hasLength(1));
    expect(worker.stops, 0);
  });
}
