// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' show Rect;

import '../../photos_model.dart';
import 'photo_viewport.dart';

/// What the user looks at in one box, for as long as the app runs. It is never
/// saved.
final class PhotosSession {
  /// The photo that shows, or showed last; null until one did.
  String? photoId;

  /// The photos that were added on the page and not looked at since.
  List<String> added = const [];

  /// Where the user left each photo, by its id.
  final Map<String, PhotoPlaceInView> places = {};
}

/// The parts of the details panel.
enum PhotosDetailsTab {
  photo('Photo'),
  marks('Marks'),
  followed('Followed');

  const PhotosDetailsTab(this.label);

  final String label;
}

/// How the user left the details panel, whichever box was edited. For this
/// session only.
final class PhotosDetails {
  /// Null until the user opens or closes it.
  bool? isOpen;

  PhotosDetailsTab tab = PhotosDetailsTab.photo;
}

/// The latest photo with a date, or else the last one added.
Photo? newestPhoto(PhotosData data) {
  final shown = data.shown.photos;
  return shown.where((photo) => photo.date != null).lastOrNull ?? shown.lastOrNull;
}

/// The photo in sight, and its view.
final class PhotoSight {
  PhotoSight(this.session);

  final PhotosSession session;

  late final PhotoViewController view = PhotoViewController(
    onMoved: (place) {
      final id = _photo?.id;
      if (id == null) return;
      place == null ? session.places.remove(id) : session.places[id] = place;
    },
  );

  Photo? _photo;
  int _index = 0;

  /// Null in a box without photos.
  Photo? get photo => _photo;

  /// Takes the box's data: the photo in sight stays, or the one in its
  /// place comes. True when it is another photo.
  bool sync(PhotosData data) {
    final shown = data.shown.photos, old = _photo;
    final next = shown.isEmpty
        ? null
        : _shownPhoto(data, session.photoId) ??
              (old == null ? newestPhoto(data)! : shown[math.min(_index, shown.length - 1)]);
    _photo = next;
    session.photoId = next?.id;
    if (next == null) return old != null;
    _index = shown.indexOf(next);
    if (old?.id == next.id && old?.width == next.width && old?.height == next.height) return false;
    view.show(Rect.fromLTWH(0, 0, next.width.toDouble(), next.height.toDouble()), session.places[next.id]);
    return true;
  }

  /// Goes to the photo with [id].
  void choose(String id, PhotosData data) {
    session.photoId = id;
    sync(data);
  }

  static Photo? _shownPhoto(PhotosData data, String? id) =>
      id == null ? null : data.shown.photos.where((photo) => photo.id == id).firstOrNull;
}
