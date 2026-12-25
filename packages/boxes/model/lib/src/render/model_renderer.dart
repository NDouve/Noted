// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Reads, draws and picks a model away from the page: the one way the Model
/// box gets at a file's triangles. Another renderer can take the place of the
/// one here without a change to the box or its data.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import '../../model_model.dart';

/// One model, read once and drawn as often as asked.
abstract interface class ModelRenderer {
  /// Reads a file; the first call, and only once. Throws an `ImportException`,
  /// whose reason follows the file's name, for one that is refused or needs
  /// more memory than there is, and a [ModelStopped] after [dispose]. The
  /// renderer has nothing more to do then.
  Future<ModelDescription> load(Uint8List bytes, ModelFormat format, ModelLimits limits);

  /// Draws a view. One is drawn at a time; of those asked for meanwhile only
  /// the newest is, and the others give null, as all do after [dispose]. A view
  /// at rest that is being drawn is left off for a newer one, and gives null.
  Future<ModelFrame?> draw(ModelDrawRequest request);

  /// Draws a view with every pixel and all of the model, for a file: apart from
  /// the views of [draw], which go on meanwhile and neither drop it nor give it
  /// their frames. A model that takes more than the request's work gives a frame
  /// that isn't complete. Only [dispose] ends it early. Null when it couldn't be
  /// drawn.
  Future<ModelFrame?> image(ModelDrawRequest request);

  /// What is at a place on a view, or null when nothing is.
  Future<ModelHit?> pick(ModelPickRequest request);

  /// The picture that is saved in the box, with all of the model, drawn apart
  /// from the views as an [image] is. Null when that takes more than the
  /// request's work. The browser can't make one: there it throws an
  /// [UnsupportedError].
  Future<ModelPicture?> picture(ModelPictureRequest request);

  /// Lets go of the model, at any time. What is being waited for ends with a
  /// [ModelStopped], but for [draw]. Completes when the memory is free.
  Future<void> dispose();
}

/// The renderer has no model: it was disposed of, or [hasFailed], when the
/// system or a lack of memory ended it.
final class ModelStopped implements Exception {
  const ModelStopped({this.hasFailed = false});

  final bool hasFailed;

  @override
  String toString() => hasFailed ? 'ModelStopped: it failed' : 'ModelStopped: it was disposed of';
}

/// What there is to know about a model without its triangles.
final class ModelDescription {
  const ModelDescription({
    required this.format,
    required this.fileUnit,
    required this.bounds,
    required this.parts,
    required this.triangles,
    required this.skipped,
    required this.notes,
    required this.heldBytes,
  });

  final ModelFormat format;

  /// Null for an STL.
  final ModelFileUnit? fileUnit;

  /// Of all parts.
  final ModelBounds bounds;
  final List<ModelPartDescription> parts;
  final int triangles;
  final int skipped;

  /// `ModelNote` codes.
  final List<String> notes;

  /// The most memory the renderer holds until it is disposed of.
  final int heldBytes;

  /// The bounds of the parts whose keys aren't in [hidden]; null without any.
  ModelBounds? boundsWithout(Set<String> hidden) {
    ModelBounds? all;
    for (final part in parts) {
      if (hidden.contains(part.key)) continue;
      final ModelBounds(:min, :max) = part.bounds;
      final low = all?.min ?? min, high = all?.max ?? max;
      all = ModelBounds(
        (x: math.min(low.x, min.x), y: math.min(low.y, min.y), z: math.min(low.z, min.z)),
        (x: math.max(high.x, max.x), y: math.max(high.y, max.y), z: math.max(high.z, max.z)),
      );
    }
    return all;
  }
}

final class ModelPartDescription {
  const ModelPartDescription({required this.key, required this.name, required this.triangles, required this.bounds});

  final String key;
  final String name;
  final int triangles;
  final ModelBounds bounds;
}

/// A view to draw without the parts whose keys are in [hidden]. While the user
/// is [moving] it, it is drawn with fewer triangles and pixels.
final class ModelDrawRequest {
  const ModelDrawRequest({
    required this.camera,
    required this.pixelRatio,
    this.moving = false,
    this.hidden = const {},
    this.mostWork = ModelRaster.exportWork,
  });

  final ModelCamera camera;

  /// The screen's pixels in a logical one.
  final double pixelRatio;
  final bool moving;
  final Set<String> hidden;

  /// The most work of an image, as [ModelRaster.pixelsTested] counts it. A view
  /// has its own cap.
  final int mostWork;
}

/// A drawn view, to be stretched over all of it.
final class ModelFrame {
  const ModelFrame({
    required this.width,
    required this.height,
    required this.rgba,
    required this.camera,
    required this.moving,
    required this.isComplete,
  });

  /// In pixels.
  final int width;
  final int height;

  /// Four bytes for each pixel, row by row from the top, each opaque or all 0.
  final Uint8List rgba;

  /// As they were asked for.
  final ModelCamera camera;
  final bool moving;

  /// False when the model has so many surfaces behind each other that drawing
  /// stopped before the last.
  final bool isComplete;
}

/// A place on a view, in logical pixels.
final class ModelPickRequest {
  const ModelPickRequest({
    required this.camera,
    required this.x,
    required this.y,
    this.snapWithin,
    this.hidden = const {},
  });

  final ModelCamera camera;
  final double x;
  final double y;

  /// Takes the nearest corner this close, if there is one: its `vertex` is set
  /// then. Null looks for none.
  final double? snapWithin;
  final Set<String> hidden;
}

/// A view to make the saved picture of.
final class ModelPictureRequest {
  const ModelPictureRequest({required this.camera, this.hidden = const {}, this.mostWork = ModelRaster.pictureWork});

  final ModelCamera camera;
  final Set<String> hidden;

  /// As [ModelRaster.pixelsTested] counts it.
  final int mostWork;
}
