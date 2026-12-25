// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:typed_data';

import '../../model_model.dart';
import 'model_renderer.dart';

/// Does one job after the other, in the order they are given. Every job ends:
/// with its result, or with a [ModelStopped] when the worker is gone.
abstract interface class ModelWorker {
  /// The first job. Refuses a file with an `ImportException`.
  Future<ModelDescription> read(Uint8List bytes, ModelFormat format, ModelLimits limits);

  /// One is asked for at a time. Gives null after [dropView].
  Future<ModelFrame?> draw(ModelDrawRequest request);

  /// Leaves off the view that was asked for, unless it is one that moves: a
  /// newer one waits.
  void dropView();

  /// A view with every pixel, done between the other jobs. [dropView] doesn't
  /// touch it. Null when there is no memory for it.
  Future<ModelFrame?> image(ModelDrawRequest request);
  Future<ModelHit?> pick(ModelPickRequest request);
  Future<ModelPicture> picture(ModelPictureRequest request);

  /// Ends it, and the job it is at. Completes when its memory is free.
  Future<void> stop();
}

/// Gives a [ModelWorker] one view to draw at a time. Picks and pictures are
/// never left out.
final class QueuedModelRenderer implements ModelRenderer {
  QueuedModelRenderer(this._worker);

  final ModelWorker _worker;
  bool _hasLoaded = false;
  Future<void>? _stopped;

  bool _isDrawing = false;
  ({ModelDrawRequest request, Completer<ModelFrame?> frame})? _waiting;

  /// What ends with the renderer: each stops one caller from waiting.
  final Set<void Function()> _open = {};

  @override
  Future<ModelDescription> load(Uint8List bytes, ModelFormat format, ModelLimits limits) async {
    if (_hasLoaded) throw StateError('A renderer loads one model');
    _hasLoaded = true;
    try {
      return await _until(() => _worker.read(bytes, format, limits), _throwStopped);
    } on Object {
      unawaited(dispose());
      rethrow;
    }
  }

  @override
  Future<ModelFrame?> draw(ModelDrawRequest request) {
    final frame = Completer<ModelFrame?>();
    if (_isDrawing) {
      _waiting?.frame.complete();
      _waiting = (request: request, frame: frame);
      _worker.dropView();
    } else {
      unawaited(_draw(request, frame));
    }
    return frame.future;
  }

  Future<void> _draw(ModelDrawRequest request, Completer<ModelFrame?> frame) async {
    _isDrawing = true;
    try {
      frame.complete(await _until<ModelFrame?>(() => _worker.draw(request), () => null));
    } on Object catch (error, stack) {
      frame.completeError(error, stack);
    }
    _isDrawing = false;
    final next = _waiting;
    _waiting = null;
    if (next != null) unawaited(_draw(next.request, next.frame));
  }

  @override
  Future<ModelFrame?> image(ModelDrawRequest request) => _until(() => _worker.image(request), _throwStopped);

  @override
  Future<ModelHit?> pick(ModelPickRequest request) => _until(() => _worker.pick(request), _throwStopped);

  @override
  Future<ModelPicture> picture(ModelPictureRequest request) => _until(() => _worker.picture(request), _throwStopped);

  @override
  Future<void> dispose() {
    if (_stopped case final stopped?) return stopped;
    final stopped = _stopped = _worker.stop();
    for (final end in _open.toList()) {
      end();
    }
    return stopped;
  }

  static Never _throwStopped() => throw const ModelStopped();

  /// The result of [job], or of [ended] as soon as the renderer is disposed of,
  /// whatever becomes of the job.
  Future<T> _until<T>(Future<T> Function() job, T Function() ended) {
    if (_stopped != null) return Future.sync(ended);
    final result = Completer<T>();
    late final void Function() end;
    end = () {
      _open.remove(end);
      result.complete(Future.sync(ended));
    };
    _open.add(end);
    job().then(
      (value) {
        if (_open.remove(end)) result.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        if (_open.remove(end)) result.completeError(error, stack);
      },
    );
    return result.future;
  }
}
