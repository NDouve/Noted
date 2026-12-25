// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// A model's export: its view as a PNG, and the file it was made from.
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../model_model.dart';
import '../render/model_renderer.dart';
import 'model_loader.dart';
import 'model_measure_painter.dart';
import 'model_module.dart';
import 'model_viewport.dart';
import 'model_words_ui.dart';

/// The longest sides a picture can be exported with, in pixels.
const List<int> modelExportSides = [1024, 2048, 4096];

/// What a pixel of an export takes while it is made: its depth and shade, the
/// frame, its copy and the two images.
const int _pixelBytes = 20;

/// How the next pictures are exported, chosen in the panel. For this session
/// only.
final class ModelExportSettings extends ChangeNotifier {
  int side = 2048;
  bool isTransparent = false;

  void setSide(int pixels) {
    side = pixels;
    notifyListeners();
  }

  void setTransparent(bool value) {
    isTransparent = value;
    notifyListeners();
  }
}

/// The formats of [data]: none without a file.
List<ExportFormat> modelExportFormats(ModelData data) => [
  if (data.file != null) ...[ExportFormat.png, ExportFormat.original],
];

/// The file of [format]; null when nothing can be made, or the box went away
/// meanwhile. Refuses with the reason.
Future<ExportedFile?> exportModel(ModelModule module, ModelData data, ExportFormat format, ExportContext context) async {
  if (!modelExportFormats(data).contains(format)) return null;
  return format == ExportFormat.original ? _original(data, context.attachments) : _picture(module, data, context);
}

// The exact bytes, whether or not they can be read as a model.
Future<ExportedFile> _original(ModelData data, AttachmentStore? store) async {
  final ref = AttachmentRef.fromJson(data.file);
  if (ref == null) throw const ExportRefused('${ModelText.unavailable}. Nothing was exported.');
  final read = await readAttachment(ref, store);
  final bytes = read.bytes;
  if (read.state != AttachmentState.ok || bytes == null) {
    // Also when it was set aside before.
    final file = ref.file;
    final isSetAside =
        file != null && store is SetAsideAttachmentStore && !store.exists(file) && await store.damagedCopy(file) != null;
    final why = read.state == AttachmentState.damaged || isSetAside ? ModelText.damaged : ModelText.syncing;
    throw ExportRefused('$why. Nothing was exported.');
  }
  return ExportedFile(ref.name, bytes);
}

Future<ExportedFile?> _picture(ModelModule module, ModelData data, ExportContext context) async {
  // The views that show this box now, the one in Focus view first. The host
  // decodes the box anew, so they are known by what it holds. When the last of
  // them goes, so does what asked for the export: a page was left, or the box
  // deleted.
  final views = [
    for (final control in [?module.active.value, ...module.live])
      if (_isSame(control.data.json, data.json)) control,
  ];
  bool isStopped() => views.isNotEmpty && !views.any(module.live.contains);
  bool isReplaced() =>
      !isStopped() && views.isNotEmpty && views.where(module.live.contains).every((c) => c.data.fileHash != data.fileHash);
  final live = views.where((control) => control.viewport.camera != null).firstOrNull;
  final shown = live?.viewport.camera;
  final look = live?.look;
  final side = module.exports.side, isTransparent = module.exports.isTransparent;

  // The box's own model, if it has one or is getting it: the file isn't held
  // twice. Without one, the loader and the budget of a view, with the same
  // caps and words.
  final own = views
      .where((c) => c.loader.hash == data.fileHash && (c.loader.isReady || c.loader.state == ModelLoad.loading))
      .firstOrNull;
  final made = own != null
      ? null
      : ModelLoader(
          budget: module.budget,
          limits: module.limits,
          maker: module.renderer,
          isBrowser: module.isBrowser,
        );
  final loader = own?.loader ?? made!;
  // The pixels, held beside the model, which stays while they are drawn.
  final pixels = module.budget.share(onEvicted: () {})..isWaiting = () => true;
  final done = Completer<void>();
  void check() {
    final isOver = isStopped() || isReplaced();
    // A box ends its own renderer. The one made here is ended now, with what it
    // draws.
    if (isOver) unawaited(made?.renderer?.dispose());
    if (!done.isCompleted && (isOver || loader.state != ModelLoad.loading)) done.complete();
  }

  own?.beginExport();
  // A box that goes, or gets another file, is heard of from the module: nothing
  // else may come.
  module.liveChanges.addListener(check);
  loader.addListener(check);
  made?.share.isWaiting = () => true;
  made?.update(data, context.attachments, wanted: true);
  check();
  try {
    await done.future;
    if (isStopped()) return null;
    if (isReplaced()) throw const ExportRefused(ModelText.replacedWhileExporting);
    final renderer = loader.renderer, description = loader.description;
    if (renderer == null || description == null) {
      throw ExportRefused(_sentence(loader.message ?? ModelText.unavailable));
    }
    final camera = shown ?? modelCamera(description, data, context.size);
    final ratio = side / (camera.width > camera.height ? camera.width : camera.height);
    final width = (camera.width * ratio).round().clamp(1, side), height = (camera.height * ratio).round().clamp(1, side);
    final bytes = _pixelBytes * width * height;
    if (description.heldBytes + bytes > module.limits.heldBytes) {
      throw const ExportRefused('${ModelText.tooLarge}. Choose a smaller size.');
    }
    if (!pixels.take(bytes)) throw const ExportRefused(ModelText.noMemoryToExport);
    final frame = await renderer.image(ModelDrawRequest(camera: camera, pixelRatio: ratio, hidden: data.hidden));
    if (isStopped()) return null;
    if (isReplaced()) throw const ExportRefused(ModelText.replacedWhileExporting);
    // A file has all of the model or isn't written.
    if (frame == null) throw const ExportRefused(ModelText.notDrawn);
    if (!frame.isComplete) throw const ExportRefused(ModelText.tooDense);
    final png = await _compose(
      frame,
      camera,
      data,
      back: isTransparent ? null : look?.back ?? _colorsOf(data).surface,
      ink: look?.ink ?? _inkOf(data),
    );
    return isStopped() || png == null ? null : ExportedFile('', png);
  } on ModelStopped {
    if (isStopped()) return null;
    throw ExportRefused(isReplaced() ? ModelText.replacedWhileExporting : '${ModelText.stopped}. Nothing was exported.');
  } on ExportRefused {
    rethrow;
  } on Object catch (e) {
    debugPrint('Noted: drawing a model for a file failed: ${e.runtimeType}');
    throw const ExportRefused(ModelText.notDrawn);
  } finally {
    module.liveChanges.removeListener(check);
    loader.removeListener(check);
    pixels.dispose();
    made?.dispose();
    own?.endExport();
  }
}

bool _isSame(Object? a, Object? b) => switch ((a, b)) {
  (final Map<Object?, Object?> a, final Map<Object?, Object?> b) =>
    a.length == b.length && a.keys.every((key) => b.containsKey(key) && _isSame(a[key], b[key])),
  (final List<Object?> a, final List<Object?> b) =>
    a.length == b.length && Iterable<int>.generate(a.length).every((i) => _isSame(a[i], b[i])),
  _ => a == b,
};

String _sentence(String words) => words.endsWith('.') ? '$words Nothing was exported.' : '$words. Nothing was exported.';

// The host draws in the light theme.
DesignColors _colorsOf(ModelData data) =>
    data.background == ModelBackground.dark ? DesignColors.dark : DesignColors.light;

ModelInk _inkOf(ModelData data) {
  final colors = _colorsOf(data);
  return (
    line: colors.accent,
    around: colors.surface,
    words: colors.text,
    text: const TextStyle(fontFamily: 'Inter', fontSize: 12),
  );
}

// The frame, on its background if it has one, with the measurements over it as
// large against the model as on the screen. The engine encodes away from the
// page's thread.
Future<Uint8List?> _compose(
  ModelFrame frame,
  ModelCamera camera,
  ModelData data, {
  required Color? back,
  required ModelInk ink,
}) async {
  final pixels = Completer<ui.Image>();
  ui.decodeImageFromPixels(frame.rgba, frame.width, frame.height, ui.PixelFormat.rgba8888, pixels.complete);
  final drawn = await pixels.future;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  if (back != null) canvas.drawColor(back, BlendMode.src);
  canvas
    ..drawImage(drawn, Offset.zero, Paint())
    ..scale(frame.width / camera.width, frame.height / camera.height);
  paintModelMeasurements(canvas, camera, data, ink);
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(frame.width, frame.height);
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      return png?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
    drawn.dispose();
  }
}
