// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../../model_model.dart';
import '../render/model_renderer.dart';
import 'model_viewport.dart';

/// The saved picture of [data] in a box of [size], or null when none can be
/// made or the model is too dense to draw whole. Where the renderer makes none
/// (the browser) or fails at it, an image is drawn and made a PNG, smaller until
/// the box takes it. [onTooDense] is told when there is none because the model
/// takes more than a picture's work.
Future<ModelPicture?> makeBoxPicture(
  ModelRenderer renderer,
  ModelDescription description,
  ModelData data,
  ui.Size size, {
  bool isBrowser = kIsWeb,
  VoidCallback? onTooDense,
}) async {
  if (size.isEmpty) return null;
  final camera = modelCamera(description, data, size);
  try {
    if (!isBrowser) {
      final made = await renderer.picture(ModelPictureRequest(camera: camera, hidden: data.hidden));
      if (made == null) onTooDense?.call();
      return made;
    }
  } on ModelStopped {
    return null;
  } on Object catch (e) {
    debugPrint('Noted: making a model\'s picture failed: ${e.runtimeType}');
  }
  try {
    final view = ModelDrawRequest(camera: camera, pixelRatio: 1, hidden: data.hidden);
    return await _fromFrames(renderer, view, onTooDense);
  } on Object catch (e) {
    debugPrint('Noted: drawing a model\'s picture failed: ${e.runtimeType}');
    return null;
  }
}

Future<ModelPicture?> _fromFrames(ModelRenderer renderer, ModelDrawRequest view, VoidCallback? onTooDense) async {
  final longer = math.max(view.camera.width, view.camera.height);
  for (var side = 480.0; side >= 16; side *= 0.7) {
    // Not `draw`, whose frames can leave surfaces out.
    final frame = await renderer.image(
      ModelDrawRequest(
        camera: view.camera,
        pixelRatio: side / longer,
        hidden: view.hidden,
        mostWork: ModelRaster.pictureWork,
      ),
    );
    if (frame == null) return null;
    if (!frame.isComplete) {
      onTooDense?.call();
      return null;
    }
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(frame.rgba, frame.width, frame.height, ui.PixelFormat.rgba8888, done.complete);
    final image = await done.future;
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (png == null) return null;
    final picture = ModelPicture.tryOf(png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes));
    if (picture != null) return picture;
  }
  return null;
}
