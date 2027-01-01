// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// A file an import makes a box of: read before the page is changed, then kept
/// once when the box is made.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/foreign_files.dart' show ImportException;

import '../../model_model.dart';
import '../render/model_renderer.dart';
import 'model_control.dart' show modelSummaryOf;
import 'model_module.dart';
import 'model_picture_maker.dart';
import 'model_words_ui.dart';

/// A file that can't be a model, with the reason in words.
final class ModelImportRefused implements Exception {
  const ModelImportRefused(this.message);

  final String message;

  @override
  String toString() => 'ModelImportRefused: $message';
}

/// What was read of a file, until its box is made.
typedef ModelImport = ({ModelFormat format, ModelFileUnit unit, ModelSummary summary, ModelPicture? picture});

/// The format of a file called [name], or null.
ModelFormat? modelFormatOf(String name) => switch (name.toLowerCase().split('.').last) {
  'stl' => ModelFormat.stl,
  '3mf' => ModelFormat.threeMf,
  _ => null,
};

String _called(String name) => shownName(name).isEmpty ? 'The file' : shownName(name);

/// Why the file called [name], [length] bytes long, isn't to be read as a
/// model on this device; null to try.
String? modelImportRefusal(ModelModule module, String name, int length, [Uint8List? head]) {
  final format = modelFormatOf(name);
  if (format == null) return '${_called(name)} isn\'t an STL or 3MF file.';
  if (module.isBrowser && format == ModelFormat.threeMf) return '${ModelText.browser3mf}.';
  try {
    checkFileLength(length, format == ModelFormat.stl ? module.limits.stlBytes : module.limits.threeMfBytes);
    if (format == ModelFormat.stl && head != null) {
      if (stlHeadRefusal(head, length, module.limits) case final refusal?) throw refusal;
    }
  } on ImportException catch (e) {
    return '${_called(name)} ${e.reason}.';
  }
  return null;
}

/// Why a model that was read isn't to be kept on this device; null to keep it.
String? modelHeldRefusal(ModelModule module, ModelDescription description) =>
    description.heldBytes > module.limits.heldBytes ? '${ModelText.tooLarge}.' : null;

/// Reads [bytes] as a model and makes its picture, none for one too dense to
/// draw. [unit] is the user's answer for an STL. When [left] completes, the
/// renderer is ended at once. Throws a [ModelImportRefused].
Future<ModelImport> readModelImport(
  ModelModule module,
  String name,
  Uint8List bytes,
  ModelFileUnit? unit, {
  Future<void>? left,
}) async {
  final refusal = modelImportRefusal(module, name, bytes.length);
  if (refusal != null) throw ModelImportRefused(refusal);
  final format = modelFormatOf(name)!;
  final renderer = module.renderer();
  unawaited(left?.then((_) => renderer.dispose()));
  try {
    final description = await renderer.load(bytes, format, module.limits);
    if (modelHeldRefusal(module, description) case final refusal?) throw ModelImportRefused(refusal);
    return (
      format: format,
      unit: (format == ModelFormat.stl ? unit : description.fileUnit) ?? ModelFileUnit.mm,
      summary: modelSummaryOf(description),
      picture: await makeBoxPicture(
        renderer,
        description,
        ModelData.empty(),
        newModelBoxSize,
        isBrowser: module.isBrowser,
      ),
    );
  } on ImportException catch (e) {
    throw ModelImportRefused('${_called(name)} ${e.reason}.');
  } on ModelStopped {
    throw const ModelImportRefused('${ModelText.stopped}.');
  } finally {
    await renderer.dispose();
  }
}

/// The data of the box of [file], which goes into [store]; null if it can't be
/// kept.
Future<ModelData?> keepModelImport(
  ModelModule module,
  ModelImport read,
  IncomingFile file,
  AttachmentStore store,
) async {
  final ref = await storeIncomingOrNotify(file, store);
  if (ref == null) return null;
  final units = module.newUnits?.call() ?? ModelUnits.mm;
  final outcome = ModelCommands(ModelData.empty(units)).addFile(
    NewModelFile(file: ref.toJson(), format: read.format, unit: read.unit, summary: read.summary),
    picture: read.picture,
  );
  if (outcome is ModelChanged) return outcome.data;
  if (outcome is ModelRefused) store.notify('"${file.name}": ${outcome.message}');
  return null;
}
