// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:typed_data';

import '../../model_model.dart';
import 'model_queue.dart';
import 'model_renderer.dart';
import 'model_work.dart';

/// Does the work on the page's own thread: in the browser, which has no
/// isolates, and in widget tests.
final class InlineModelWorker implements ModelWorker {
  /// With [pauses] the page is drawn, and takes input, between two jobs.
  /// Without, a job is done as soon as what is running ends.
  InlineModelWorker({this.pauses = false});

  final bool pauses;
  ModelWork? _work;
  bool _isStopped = false;
  bool _isDropped = false;
  Future<void> _last = Future.value();

  @override
  Future<ModelDescription> read(Uint8List bytes, ModelFormat format, ModelLimits limits) => _do(
    // So that what says it is being read shows.
    const Duration(milliseconds: 50),
    () => (_work = ModelWork.read(bytes, format, limits)).description,
  );

  @override
  Future<ModelFrame?> draw(ModelDrawRequest request) {
    _isDropped = false;
    return _do(Duration.zero, () => _draw(request));
  }

  @override
  void dropView() => _isDropped = true;

  Future<ModelFrame?> _draw(ModelDrawRequest request) => _loaded.draw(
    request,
    (width, height, rgba, isComplete) => ModelFrame(
      width: width,
      height: height,
      rgba: Uint8List.fromList(rgba),
      camera: request.camera,
      moving: request.moving,
      isComplete: isComplete,
    ),
    turn: pauses ? () => Future.delayed(Duration.zero) : null,
    isDropped: () => _isDropped || _isStopped,
  );

  @override
  Future<ModelFrame?> image(ModelDrawRequest request) async {
    if (pauses) await Future<void>.delayed(Duration.zero);
    if (_isStopped) throw const ModelStopped();
    return _loaded.image(
      request,
      (width, height, rgba, isComplete) => ModelFrame(
        width: width,
        height: height,
        rgba: rgba,
        camera: request.camera,
        moving: false,
        isComplete: isComplete,
      ),
      turn: pauses ? () => Future.delayed(Duration.zero) : null,
      isStopped: () => _isStopped,
    );
  }

  @override
  Future<ModelHit?> pick(ModelPickRequest request) => _do(Duration.zero, () => _loaded.pick(request));

  @override
  Future<ModelPicture?> picture(ModelPictureRequest request) async {
    if (pauses) await Future<void>.delayed(Duration.zero);
    if (_isStopped) throw const ModelStopped();
    return _loaded.picture(
      request,
      turn: pauses ? () => Future.delayed(Duration.zero) : null,
      isStopped: () => _isStopped,
    );
  }

  @override
  Future<void> stop() {
    _isStopped = true;
    _work = null;
    return Future.value();
  }

  ModelWork get _loaded => _work ?? (throw const ModelStopped(hasFailed: true));

  Future<T> _do<T>(Duration pause, FutureOr<T> Function() job) {
    final done = _last.then((_) async {
      if (pauses) await Future<void>.delayed(pause);
      if (_isStopped) throw const ModelStopped();
      return job();
    });
    _last = done.then<void>((_) {}, onError: (_) {});
    return done;
  }
}
