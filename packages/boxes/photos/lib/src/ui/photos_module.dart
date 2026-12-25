// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../photos_model.dart';
import 'active_photos.dart';
import 'photos_adding.dart';
import 'photos_box_view.dart';
import 'photos_session.dart';
import 'photos_tools.dart';

/// The size of a new Photo comparison box, in page units.
const Size newPhotosBoxSize = Size(480, 360);

/// The Photo comparison box module (`noted.photos`): dated photos with marks.
/// The box on the page shows the newest one, read-only; it is worked in in
/// Focus view.
final class PhotosModule extends BoxModule<PhotosData> {
  /// [newUnit] gives the unit a new, empty box starts with; cm without it.
  PhotosModule({PhotosUnit Function()? newUnit, @visibleForTesting this.pencilOnly})
    : codec = PhotosCodec(newUnit: newUnit);

  /// Whether only a pen draws, and a finger pans. Null is no.
  final ValueListenable<bool>? pencilOnly;

  /// The box that is edited in Focus view.
  final PhotosInFocus active = PhotosInFocus();

  /// How the user left the details panel.
  final PhotosDetails details = PhotosDetails();

  final Map<String, PhotosSession> _sessions = {};

  /// What the user looks at in the box with [boxId].
  PhotosSession sessionOf(String boxId) => _sessions[boxId] ??= PhotosSession();

  @override
  final BoxCodec<PhotosData> codec;

  @override
  List<Command> commands(CommandHost host) => photosCommands(this, host);

  @override
  FocusLayout get focusLayout => FocusLayout.fill;

  @override
  Widget buildEditor(BuildContext context, BoxContext<PhotosData> box) => PhotosBoxView(module: this, box: box);

  @override
  Widget buildFocusEditor(BuildContext context, BoxContext<PhotosData> box) =>
      PhotosBoxView(module: this, box: box, isEditing: true);

  @override
  Widget buildView(BuildContext context, BoxContext<PhotosData> box) => PhotosBoxView(module: this, box: box);

  @override
  Future<PhotosData?> convertAttachments(
    PhotosData data,
    AttachmentStorage to,
    AttachmentStore store,
    List<String> overLimit,
  ) => convertPhotos(data, to, store, overLimit);

  static const Size minTemplateSize = Size(320, 240);
  static const Size maxTemplateSize = Size(960, 640);

  /// The proportions of the newest photo, 480 units wide, with room for the
  /// dates and the line below it.
  @override
  Size? templateSize(PhotosData data, Size current) {
    final photo = newestPhoto(data);
    if (photo == null) return null;
    const below = 120.0;
    final high = newPhotosBoxSize.width * photo.height / photo.width + below;
    final share = math.min(1.0, maxTemplateSize.height / high);
    return Size(
      (newPhotosBoxSize.width * share).clamp(minTemplateSize.width, maxTemplateSize.width),
      (high * share).clamp(minTemplateSize.height, maxTemplateSize.height),
    );
  }
}
