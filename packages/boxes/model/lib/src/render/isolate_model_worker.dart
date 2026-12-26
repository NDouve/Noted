// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:collection';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:noted_core/foreign_files.dart' show ImportException;

import '../../model_model.dart';
import 'model_queue.dart';
import 'model_renderer.dart';
import 'model_work.dart';

/// Does the work in an isolate that lives as long as the model is needed. The
/// triangles never leave it.
final class IsolateModelWorker implements ModelWorker {
  final RawReceivePort _answers = RawReceivePort();
  final Queue<Completer<Object?>> _waiting = Queue();
  // Images and pictures are answered when they are done, each by its number.
  final Map<int, Completer<Object?>> _long = {};
  int _lastLong = 0;
  final Completer<void> _ended = Completer();
  bool _hasStarted = false;
  bool _isStopped = false;
  bool _hasEnded = false;
  SendPort? _jobs;

  /// The isolate, for tests.
  Isolate? isolate;

  @override
  Future<ModelDescription> read(Uint8List bytes, ModelFormat format, ModelLimits limits) async {
    if (_hasStarted) throw StateError('A worker reads one model');
    if (_isStopped) throw const ModelStopped();
    _hasStarted = true;
    _answers.handler = _receive;
    // The file can be refused before the wait below begins.
    final description = _wait<ModelDescription>()..ignore();
    try {
      isolate = await Isolate.spawn(
        _work,
        (_answers.sendPort, TransferableTypedData.fromList([bytes]), format, limits),
        onExit: _answers.sendPort,
        onError: _answers.sendPort,
        debugName: 'model',
      );
      // Stopped while it started.
      if (_isStopped) isolate!.kill(priority: Isolate.immediate);
    } on Object {
      _end();
    }
    try {
      return await description;
    } on ModelStopped {
      if (_isStopped) rethrow;
      // The file is the reason that it ended.
      throw const ImportException(needsMemory);
    }
  }

  @override
  Future<ModelFrame?> draw(ModelDrawRequest request) async {
    final drawn = await _ask<_Drawn?>(request);
    if (drawn == null) return null;
    final (width, height, rgba, isComplete) = drawn;
    return ModelFrame(
      width: width,
      height: height,
      rgba: rgba.materialize().asUint8List(),
      camera: request.camera,
      moving: request.moving,
      isComplete: isComplete,
    );
  }

  @override
  void dropView() => _jobs?.send(const _DropView());

  @override
  Future<ModelFrame?> image(ModelDrawRequest request) async {
    final drawn = await _askLong<_Drawn?>(request);
    if (drawn == null) return null;
    final (width, height, rgba, isComplete) = drawn;
    return ModelFrame(
      width: width,
      height: height,
      rgba: rgba.materialize().asUint8List(),
      camera: request.camera,
      moving: false,
      isComplete: isComplete,
    );
  }

  @override
  Future<ModelHit?> pick(ModelPickRequest request) => _ask(request);

  @override
  Future<ModelPicture?> picture(ModelPictureRequest request) => _askLong(request);

  @override
  Future<void> stop() {
    _isStopped = true;
    if (!_hasStarted) _end();
    isolate?.kill(priority: Isolate.immediate);
    return _ended.future;
  }

  Future<T> _ask<T>(Object request) {
    final jobs = _jobs;
    if (jobs == null || _hasEnded || _isStopped) return Future.error(ModelStopped(hasFailed: !_isStopped));
    jobs.send(request);
    return _wait();
  }

  /// A job that isn't in the line, which the isolate answers by its number.
  Future<T> _askLong<T>(Object request) async {
    final jobs = _jobs;
    if (jobs == null || _hasEnded || _isStopped) throw ModelStopped(hasFailed: !_isStopped);
    final number = ++_lastLong, answer = Completer<Object?>();
    _long[number] = answer;
    jobs.send(_LongJob(number, request));
    return await answer.future as T;
  }

  Future<T> _wait<T>() {
    final answer = Completer<Object?>();
    _waiting.add(answer);
    return answer.future.then((value) => value as T);
  }

  /// The isolate answers in the order it was asked. All it says, and its end,
  /// come through one port, so nothing it said is lost.
  void _receive(Object? message) {
    if (_hasEnded) return;
    switch (message) {
      case _Ready(:final jobs, :final description):
        _jobs = jobs;
        _waiting.removeFirst().complete(description);
      case _Done(:final result):
        _waiting.removeFirst().complete(result);
      case _LongDone(:final number, :final result):
        _long.remove(number)?.complete(result);
      case _Refused(:final error):
        _waiting.removeFirst().completeError(error);
      case null:
        _end();
      default:
      // An error that ends the isolate, which is said next.
    }
  }

  void _end() {
    _hasEnded = true;
    _answers.close();
    isolate = null;
    _jobs = null;
    for (final answer in _waiting) {
      answer.completeError(ModelStopped(hasFailed: !_isStopped));
    }
    _waiting.clear();
    for (final answer in _long.values) {
      answer.completeError(ModelStopped(hasFailed: !_isStopped));
    }
    _long.clear();
    if (!_ended.isCompleted) _ended.complete();
  }
}

typedef _Start = (SendPort answers, TransferableTypedData bytes, ModelFormat format, ModelLimits limits);
typedef _Drawn = (int width, int height, TransferableTypedData rgba, bool isComplete);

/// A [ModelDrawRequest] for an image, or a [ModelPictureRequest].
final class _LongJob {
  const _LongJob(this.number, this.request);

  final int number;
  final Object request;
}

final class _LongDone {
  const _LongDone(this.number, this.result);

  final int number;
  final Object? result;
}

final class _DropView {
  const _DropView();
}

final class _Ready {
  const _Ready(this.jobs, this.description);

  final SendPort jobs;
  final ModelDescription description;
}

final class _Done {
  const _Done(this.result);

  final Object? result;
}

final class _Refused {
  const _Refused(this.error);

  final Exception error;
}

/// The isolate. An error that isn't a refusal ends it.
void _work(_Start start) {
  final (answers, bytes, format, limits) = start;
  final ModelWork work;
  try {
    work = _read(bytes, format, limits);
  } on ImportException catch (error) {
    answers.send(_Refused(error));
    return;
  }
  final jobs = RawReceivePort();
  jobs.handler = _Jobs(answers, work).add;
  answers.send(_Ready(jobs.sendPort, work.description));
}

/// Does the isolate's jobs in the order they come, one at a time. While a view
/// at rest is drawn, others can come. Images and pictures aren't in the line:
/// they take their turns between the jobs that are.
final class _Jobs {
  _Jobs(this._answers, this._work);

  final SendPort _answers;
  final ModelWork _work;
  final Queue<Object> _next = Queue();
  bool _isAtWork = false;

  /// Whether a view was asked for that has no answer yet, and was dropped.
  bool _hasView = false;
  bool _isDropped = false;

  void add(Object? job) {
    if (job is _DropView) {
      // It can come after the view's answer went out.
      _isDropped = _hasView;
      return;
    }
    if (job is _LongJob) {
      final request = job.request;
      unawaited(request is ModelDrawRequest ? _image(job.number, request) : _picture(job.number, request as ModelPictureRequest));
      return;
    }
    if (job is ModelDrawRequest) _hasView = true;
    _next.add(job!);
    if (!_isAtWork) unawaited(_run());
  }

  /// An error here isn't caught by anyone, and ends the isolate.
  Future<void> _run() async {
    _isAtWork = true;
    while (_next.isNotEmpty) {
      final job = _next.removeFirst();
      final result = job is ModelDrawRequest ? await _draw(job) : _work.pick(job as ModelPickRequest);
      _answers.send(_Done(result));
    }
    _isAtWork = false;
  }

  // Without memory for it the model stays for its views.
  Future<void> _image(int number, ModelDrawRequest request) async {
    _Drawn? drawn;
    try {
      drawn = await _work.image<_Drawn>(
        request,
        (width, height, rgba, isComplete) => (width, height, TransferableTypedData.fromList([rgba]), isComplete),
        turn: () => Future.delayed(Duration.zero),
      );
    } on Object {
      drawn = null;
    }
    _answers.send(_LongDone(number, drawn));
  }

  // As for the line's jobs, an error ends the isolate.
  Future<void> _picture(int number, ModelPictureRequest request) async {
    final picture = await _work.picture(request, turn: () => Future.delayed(Duration.zero));
    _answers.send(_LongDone(number, picture));
  }

  Future<_Drawn?> _draw(ModelDrawRequest view) async {
    final drawn = await _work.draw<_Drawn>(
      view,
      (width, height, rgba, isComplete) => (width, height, TransferableTypedData.fromList([rgba]), isComplete),
      turn: () => Future.delayed(Duration.zero),
      isDropped: () => _isDropped,
    );
    _hasView = _isDropped = false;
    return drawn;
  }
}

/// On its own, so that the file's bytes aren't held any longer.
ModelWork _read(TransferableTypedData bytes, ModelFormat format, ModelLimits limits) =>
    ModelWork.read(bytes.materialize().asUint8List(), format, limits);
