// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:noted_core/foreign_files.dart' show ImportException;

import '../../model_model.dart';
import 'model_renderer.dart';

/// The most pixels of a view, while it moves and at rest.
const int mostMovingPixels = 480000;
const int mostPixels = 2500000;

/// `ModelRaster.mostWork` while a view moves: about a tenth of a second.
const int _mostMovingWork = 100000000;

/// The reason, after a file's name, when the reader ran out of memory.
const String needsMemory = 'can’t be opened with the memory this device has';

/// The model and all that is done with it, on whichever thread this is.
final class ModelWork {
  factory ModelWork(ModelMesh mesh) {
    final edges = sharpEdgesOf(mesh);
    return ModelWork._(ModelShape(mesh, edges), snapCornersOf(mesh, edges));
  }

  /// Reads a file, and makes the lighter mesh, so that the first view that moves
  /// needn't wait for it. Throws only an [ImportException], whatever goes wrong.
  /// [reader] is for tests.
  factory ModelWork.read(
    Uint8List bytes,
    ModelFormat format,
    ModelLimits limits, {
    ModelMesh Function(Uint8List bytes, ModelFormat format, ModelLimits limits) reader = readModel,
  }) {
    try {
      return ModelWork(reader(bytes, format, limits)).._lighter;
    } on ImportException {
      rethrow;
    } on OutOfMemoryError {
      throw const ImportException(needsMemory);
    } on Object {
      throw const ImportException('can’t be read');
    }
  }

  ModelWork._(this._shape, this._corners);

  final ModelShape _shape;
  final SnapCorners _corners;
  final ModelRaster _raster = ModelRaster();
  late final ModelShape _lighter = () {
    isPrepared = true;
    return lighterShape(_shape);
  }();

  /// Whether the lighter mesh is made, for tests.
  bool isPrepared = false;
  Uint32List _pixels = Uint32List(0);

  ModelMesh get _mesh => _shape.mesh;

  late final ModelDescription description = ModelDescription(
    format: _mesh.format,
    fileUnit: _mesh.unit,
    bounds: boundsOf(_mesh)!,
    parts: [
      for (final part in _mesh.parts)
        ModelPartDescription(
          key: part.key,
          name: part.name,
          triangles: part.triangles,
          bounds: boundsOf(_mesh, shown: {part.key})!,
        ),
    ],
    triangles: _mesh.triangleCount,
    skipped: _mesh.skipped,
    notes: _mesh.notes,
    heldBytes: _mostHeld,
  );

  /// The model, the lighter one, 12 bytes for the place on the screen of each
  /// vertex of either and again of the model for its picture, and for each pixel
  /// its depth, shade and color.
  int get _mostHeld {
    final isLight = _mesh.triangleCount <= mostMovingTriangles && _shape.edges.length <= mostMovingEdges;
    final lighterVertices = isLight ? 0 : mostMovingVertices;
    return _shape.bytes +
        _corners.vertices.lengthInBytes +
        _corners.parts.lengthInBytes +
        12 * math.max<int>(_mesh.vertexCount, lighterVertices) +
        // The picture's own places, beside the views'.
        12 * _mesh.vertexCount +
        24 * lighterVertices +
        (isLight ? 0 : 12 * mostMovingTriangles + 12 * mostMovingEdges) +
        9 * mostPixels;
  }

  /// What is held now, for tests.
  int get heldBytes =>
      _shape.bytes +
      _corners.vertices.lengthInBytes +
      _corners.parts.lengthInBytes +
      _raster.bytes +
      _pixels.lengthInBytes +
      (identical(_lighter.mesh, _mesh) ? 0 : _lighter.bytes);

  /// Draws a view; [send] gets the frame's bytes, which the next drawing
  /// overwrites. One at rest is drawn in steps with a [turn] for others after
  /// each, and left off, with null, when [isDropped] says so. One that moves is
  /// drawn at once, as all are without a [turn].
  Future<T?> draw<T>(
    ModelDrawRequest request,
    T Function(int width, int height, Uint8List rgba, bool isComplete) send, {
    Future<void> Function()? turn,
    bool Function()? isDropped,
  }) async {
    bool isLeftOff() => !request.moving && (isDropped?.call() ?? false);
    if (isLeftOff()) return null;
    final (width, height) = framePixels(request.camera, request.pixelRatio, moving: request.moving);
    _raster.start(
      request.moving ? _lighter : _shape,
      request.camera,
      width,
      height,
      hidden: request.hidden,
      mostWork: request.moving ? _mostMovingWork : ModelRaster.mostWork,
    );
    while (!_raster.step()) {
      if (request.moving || turn == null) continue;
      await turn();
      if (isLeftOff()) return null;
    }
    if (_pixels.length < width * height) _pixels = Uint32List(width * height);
    _raster.writeRgba(_pixels);
    return send(width, height, Uint8List.sublistView(_pixels, 0, width * height), _raster.isComplete);
  }

  /// Draws a view with every pixel, apart from [draw]: with its own raster, and
  /// in steps with a [turn] for the other jobs after each. Ends with a
  /// [ModelStopped] when [isStopped] says so.
  Future<T> image<T>(
    ModelDrawRequest request,
    T Function(int width, int height, Uint8List rgba, bool isComplete) send, {
    Future<void> Function()? turn,
    bool Function()? isStopped,
  }) async {
    final (width, height) = framePixels(request.camera, request.pixelRatio, moving: false, isFullSize: true);
    final raster = ModelRaster()..start(_shape, request.camera, width, height, hidden: request.hidden, mostWork: request.mostWork);
    while (!raster.step()) {
      if (turn == null) continue;
      await turn();
      if (isStopped?.call() ?? false) throw const ModelStopped();
    }
    final pixels = Uint32List(width * height);
    raster.writeRgba(pixels);
    return send(width, height, Uint8List.sublistView(pixels), raster.isComplete);
  }

  ModelHit? pick(ModelPickRequest request) {
    final ModelPickRequest(:camera, :x, :y, :snapWithin, :hidden) = request;
    final shown = hidden.isEmpty
        ? null
        : {
            for (final part in _mesh.parts)
              if (!hidden.contains(part.key)) part.key,
          };
    if (snapWithin != null) {
      final corner = snapToCorner(_mesh, _corners, camera, x, y, radius: snapWithin, shown: shown);
      if (corner != null) return corner;
    }
    return pickPoint(_mesh, camera, x, y, shown: shown);
  }

  /// The saved picture, drawn apart from the views and in steps as [image] is.
  /// Null when a size takes more than the request's work.
  Future<ModelPicture?> picture(
    ModelPictureRequest request, {
    Future<void> Function()? turn,
    bool Function()? isStopped,
  }) {
    final camera = request.camera;
    final raster = ModelRaster();
    Future<Uint8List?> shades(int width, int height) async {
      raster.start(_shape, camera, width, height, hidden: request.hidden, mostWork: request.mostWork);
      while (!raster.step()) {
        if (turn == null) continue;
        await turn();
        if (isStopped?.call() ?? false) throw const ModelStopped();
      }
      return raster.isComplete ? raster.shades : null;
    }

    return makeModelPicture(camera.width, camera.height, shades);
  }
}

/// The size of a frame: the screen's pixels, half of them each way while it
/// moves, and fewer for a view with more than the cap.
(int, int) framePixels(ModelCamera camera, double pixelRatio, {required bool moving, bool isFullSize = false}) {
  final ratio = moving ? pixelRatio / 2 : pixelRatio;
  final width = camera.width * ratio, height = camera.height * ratio;
  // Also false for what isn't a number.
  if (!(width > 0 && height > 0 && width < 1e9 && height < 1e9)) return (1, 1);
  final longest = math.max(width, height);
  final most = isFullSize
      ? double.infinity
      : moving
      ? mostMovingPixels
      : mostPixels;
  final fit = math.min(1.0, math.min(math.sqrt(most / (width * height)), ModelRaster.mostSide / longest));
  if (isFullSize) return (math.max(1, (width * fit).round()), math.max(1, (height * fit).round()));
  return (math.max(1, (width * fit).floor()), math.max(1, (height * fit).floor()));
}
