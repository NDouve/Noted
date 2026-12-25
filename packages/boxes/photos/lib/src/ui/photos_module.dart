// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert' show utf8;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../photos_model.dart';
import 'active_photos.dart';
import 'photos_adding.dart';
import 'photo_pictures.dart';
import 'photos_box_view.dart';
import 'photos_picture.dart';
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
  Widget buildView(BuildContext context, BoxContext<PhotosData> box) {
    if (!box.offscreen) return PhotosBoxView(module: this, box: box);
    final session = _sessions[box.boxId];
    final subject =
        (session == null ? null : PhotosSubject.comparisonOf(session, box.data)) ?? PhotosSubject.ofPage(box.data);
    exported.draws(box.data, subject);
    return PhotosPicture(
      data: box.data,
      subject: subject,
      size: box.bounds.size,
      pictureOf: (photo) => exported[photo],
    );
  }

  /// The pictures of the exports under way.
  @visibleForTesting
  final ExportedPhotos exported = ExportedPhotos();

  /// The table is there when a name is followed.
  @override
  List<ExportFormat> exportFormats(PhotosData data) => [
    ExportFormat.png,
    if (data.shown.tracks.isNotEmpty) ExportFormat.csv,
  ];

  /// The host's picture of the comparison the user has now, or else of what the
  /// page shows; or the table of the followed marks.
  @override
  Future<ExportedFile?> export(PhotosData data, ExportFormat format, ExportContext context) => switch (format.id) {
    'png' => _exportPicture(data, context),
    'csv' => Future.value(ExportedFile('', utf8.encode(photosCsv(data)))),
    _ => Future.value(),
  };

  Future<ExportedFile?> _exportPicture(PhotosData data, ExportContext context) async {
    // Only the view is told which box it is, so what each session has of these
    // photos is there for it.
    final compared = [for (final session in _sessions.values) ?PhotosSubject.comparisonOf(session, data)];
    final page = PhotosSubject.ofPage(data);
    final photos = {
      for (final subject in [...compared, page])
        for (final photo in subject.photos) photo.id: photo,
    };
    final longSide = (context.size.longestSide * context.pixelRatio).ceil();
    final held = <Photo>[], missing = <String, PhotoPictureState>{};
    PhotosSubject? drawn;
    final Uint8List? png;
    try {
      for (final photo in photos.values) {
        final state = await exported.hold(photo, context.attachments, longSide: longSide);
        state == PhotoPictureState.shown ? held.add(photo) : missing[photo.id] = state;
      }
      png = await context.renderView();
    } finally {
      drawn = exported.takeDrawn(data);
      for (final photo in held) {
        exported.release(photo, longSide: longSide);
      }
    }
    if (png == null) return null;
    final subject = drawn ?? compared.firstOrNull ?? page;
    return ExportedFile('', png, notice: photosPictureNotice(data, subject, context.size, missing));
  }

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
