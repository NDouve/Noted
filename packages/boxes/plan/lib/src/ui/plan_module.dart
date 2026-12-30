// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert' show base64Encode;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart' show convertAttachment;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../plan_model.dart';
import 'plan_box_view.dart';
import 'plan_details_state.dart';
import 'plan_image_loader.dart';
import 'plan_in_focus.dart';
import 'plan_picture.dart';
import 'plan_scene.dart';
import 'plan_tools.dart';
import 'plan_viewport.dart' show PlanPlaceInView;

/// The size of a new Plan box, in page units.
const Size newPlanBoxSize = Size(480, 360);

/// Asks the user for one of [host]'s pages; null when none is picked.
typedef PickPlanPage = Future<LinkablePage?> Function(BuildContext context, NotedLinkHost host);

/// The Plan box module (`noted.plan`): floor plans. The box on the page is the
/// plan fitted and read-only; it is worked in in Focus view.
final class PlanModule extends BoxModule<PlanData> {
  /// [newUnits] gives the units a new, empty plan starts with; metric without
  /// it.
  PlanModule({
    @visibleForTesting BoxCodec<PlanData>? codec,
    PlanUnits Function()? newUnits,
    this.pencilOnly,
    this.pickPage,
  }) : codec = codec ?? PlanCodec(newUnits: newUnits);

  /// Whether only a pen draws, and a finger pans. Null is no.
  final ValueListenable<bool>? pencilOnly;

  /// What asks for the page of a pin. Without it there is no Pin tool, and a pin
  /// keeps its page.
  final PickPlanPage? pickPage;

  /// The plan that is edited in Focus view.
  final PlanInFocus active = PlanInFocus();

  /// How the user left the details panel.
  final PlanDetails details = PlanDetails();

  @override
  final BoxCodec<PlanData> codec;

  // Where the user left each plan in Focus view, by box id. For this session
  // only.
  final Map<String, PlanPlaceInView> _places = {};

  /// Null for a plan that shows whole.
  PlanPlaceInView? placeOf(String boxId) => _places[boxId];

  void keepPlace(String boxId, PlanPlaceInView? place) {
    if (place == null) {
      _places.remove(boxId);
    } else {
      _places[boxId] = place;
    }
  }

  @override
  List<Command> commands(CommandHost host) => planCommands(this, host);

  @override
  FocusLayout get focusLayout => FocusLayout.fill;

  @override
  Widget buildEditor(BuildContext context, BoxContext<PlanData> box) => PlanBoxView(module: this, box: box);

  @override
  Widget buildFocusEditor(BuildContext context, BoxContext<PlanData> box) =>
      PlanBoxView(module: this, box: box, editing: true);

  @override
  Widget buildView(BuildContext context, BoxContext<PlanData> box) => box.offscreen
      ? PlanPicture(data: box.data, size: box.bounds.size, picture: _pictureOf(box.data))
      : PlanBoxView(module: this, box: box);

  /// The tracing images of the exports under way.
  @visibleForTesting
  final ExportedPlanImages exported = ExportedPlanImages();

  ui.Image? _pictureOf(PlanData data) => switch (data.image) {
    null => null,
    final image => exported[image],
  };

  @override
  List<ExportFormat> exportFormats(PlanData data) => const [ExportFormat.png];

  /// The host's picture of what is saved, whatever the plan on the screen is at.
  @override
  Future<ExportedFile?> export(PlanData data, ExportFormat format, ExportContext context) async {
    if (format != ExportFormat.png) return null;
    final image = data.image, shown = image != null && image.isVisible ? image : null;
    final hasPicture = shown != null && await exported.hold(shown, context.attachments);
    final Uint8List? png;
    try {
      png = await context.renderView();
    } finally {
      if (hasPicture) exported.release(shown);
    }
    if (png == null) return null;
    final notice = planPictureNotice(data, context.size, isImageMissing: shown != null && !hasPicture);
    return ExportedFile('', png, notice: notice);
  }

  /// Whether the image is locked doesn't matter: it stays as it looks.
  @override
  Future<PlanData?> convertAttachments(
    PlanData data,
    AttachmentStorage to,
    AttachmentStore store,
    List<String> overLimit,
  ) async {
    final image = data.image;
    // What can't be saved can't be written another way.
    final ref = image == null || !data.isWritable ? null : imageRefOf(image);
    if (ref == null) return null;
    final other = await convertAttachment(ref, to, store, overLimit);
    if (other == null) return null;
    final bytes = other.bytes;
    return data.withImageFile(file: other.file, data: bytes == null ? null : base64Encode(bytes));
  }

  static const Size minTemplateSize = Size(320, 240);
  static const Size maxTemplateSize = Size(960, 640);

  /// The proportions of what the plan shows, at 50 units to a meter where that
  /// fits.
  @override
  Size? templateSize(PlanData data, Size current) {
    final content = PlanScene(data).content;
    if (content == null) return null;
    // The labels and the status line around it.
    const around = Size(112, 112);
    final wide = content.width * 50 + around.width, high = content.height * 50 + around.height;
    final share = math.min(1.0, math.min(maxTemplateSize.width / wide, maxTemplateSize.height / high));
    return Size(
      (wide * share).clamp(minTemplateSize.width, maxTemplateSize.width),
      (high * share).clamp(minTemplateSize.height, maxTemplateSize.height),
    );
  }
}
