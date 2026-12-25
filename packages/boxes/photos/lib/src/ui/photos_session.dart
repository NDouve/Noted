// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' show Rect, Size, VoidCallback;

import 'package:flutter/foundation.dart';

import '../../photos_model.dart';
import 'photo_viewport.dart';

/// How two photos are shown.
enum CompareMode {
  /// One photo, no comparison.
  single('Single'),
  sideBySide('Side by side'),

  /// One over the other, with a divider between what shows of each.
  slider('Slider'),

  /// One through the other.
  overlay('Overlay');

  const CompareMode(this.label);

  final String label;

  /// Whether marks are made and changed in it: a press is on one photo then.
  bool get takesMarks => this == single || this == sideBySide;
}

/// The two photos of a comparison, whatever their dates are.
enum PhotoSide {
  before('Before'),
  after('After');

  const PhotoSide(this.label);

  final String label;

  PhotoSide get other => this == before ? after : before;
}

/// What the user looks at in one box, for as long as the app runs. It is never
/// saved.
final class PhotosSession {
  /// The photo that shows, or showed last; null until one did. In a comparison
  /// it is the one that is worked on.
  String? photoId;

  /// The photos that were added on the page and not looked at since.
  List<String> added = const [];

  /// Where the user left each photo, by its id.
  final Map<String, PhotoPlaceInView> places = {};

  CompareMode mode = CompareMode.single;

  /// The ids of the photos to compare; null until there was a comparison.
  final Map<PhotoSide, String?> sides = {};

  /// Where the user left the comparison; null for all of it. It is of the frame
  /// when [isShareOfFrame], else of each photo.
  PhotoShareInView? share;
  bool isShareOfFrame = false;

  /// Where the divider is, from the left.
  final ValueNotifier<double> divider = ValueNotifier(0.5);

  /// How much of After there is over Before.
  final ValueNotifier<double> strength = ValueNotifier(0.5);

  /// The photos that are compared, of those in [data]; null for no comparison.
  /// One that was never chosen, or is gone, is the first one or the newest.
  PhotosPair? pairOf(PhotosData data) {
    final shown = data.shown.photos;
    if (mode == CompareMode.single || shown.length < 2) return null;
    Photo? find(PhotoSide side) => switch (sides[side]) {
      null => null,
      final id => shown.where((photo) => photo.id == id).firstOrNull,
    };
    var before = find(PhotoSide.before), after = find(PhotoSide.after);
    if (before != null && before.id == after?.id) after = null;
    before ??= shown.firstWhere((photo) => photo.id != after?.id);
    final newest = newestPhoto(data)!;
    after ??= newest.id != before.id ? newest : shown.lastWhere((photo) => photo.id != before!.id);
    return PhotosPair(before, after);
  }
}

/// The two photos of a comparison.
@immutable
final class PhotosPair {
  const PhotosPair(this.before, this.after);

  final Photo before;
  final Photo after;

  Photo operator [](PhotoSide side) => side == PhotoSide.before ? before : after;

  /// Whether they share a frame, so the same place is at the same place.
  bool get isLinedUp => before.align != null && after.align != null;

  /// Where [side] is on the surface that is shown: the frame, or the photo
  /// itself.
  PhotoTransform placeOf(PhotoSide side) => isLinedUp ? this[side].align!.transform : PhotoTransform.identity;

  /// What there is to show of [side]: with the other one, when they are lined
  /// up.
  Rect contentOf(PhotoSide side) =>
      isLinedUp ? _bounds(PhotoSide.before).expandToInclude(_bounds(PhotoSide.after)) : _bounds(side);

  /// The largest scale of the surface: as large as each photo can be alone.
  double get largest =>
      largestPhotoScale / math.min(1.0, math.min(placeOf(PhotoSide.before).scale, placeOf(PhotoSide.after).scale));

  Rect _bounds(PhotoSide side) {
    final photo = this[side], place = placeOf(side);
    final width = photo.width.toDouble(), height = photo.height.toDouble();
    final corners = [
      for (final (x, y) in [(0.0, 0.0), (width, 0.0), (0.0, height), (width, height)]) place.apply(PhotoPoint(x, y)),
    ];
    return Rect.fromLTRB(
      corners.map((corner) => corner.x).reduce(math.min),
      corners.map((corner) => corner.y).reduce(math.min),
      corners.map((corner) => corner.x).reduce(math.max),
      corners.map((corner) => corner.y).reduce(math.max),
    );
  }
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

/// What a view shows of a surface: when it isn't this any more, the view begins
/// anew.
typedef _Shown = (String id, Rect content, double largest, bool isCompared);

/// The photo in sight, and its view; in a comparison the other one too, whose
/// view goes with the first.
final class PhotoSight {
  PhotoSight(this.session);

  final PhotosSession session;

  late final List<PhotoViewController> _views = [for (var i = 0; i < 2; i++) _viewAt(i)];
  final List<_Shown?> _shown = [null, null];

  // The view of the photo in sight.
  int _at = 0;

  PhotoViewController get view => _views[_at];

  /// The view of the other photo of a comparison.
  PhotoViewController get otherView => _views[1 - _at];

  Photo? _photo;
  int _index = 0;
  PhotosPair? _pair;
  PhotoSide _side = PhotoSide.after;

  /// Null in a box without photos.
  Photo? get photo => _photo;

  /// The photos that are compared; null for one alone.
  PhotosPair? get pair => _pair;

  /// Which one of [pair] the photo in sight is.
  PhotoSide get side => _side;

  /// What shows: a box with one photo has no comparison, whatever the user
  /// picked.
  CompareMode get mode => _pair == null ? CompareMode.single : session.mode;

  /// The view of [side], one of a comparison.
  PhotoViewController viewOf(PhotoSide side) => side == _side ? view : otherView;

  PhotoViewController _viewAt(int index) {
    late final PhotoViewController view;
    return view = PhotoViewController(
      onMoved: (place) {
        if (_pair != null) {
          session.share = view.share;
          final other = _views[1 - index];
          if (other.isLaidOut) other.follow(view.share, other.viewport.size);
        } else if (_photo?.id case final id?) {
          place == null ? session.places.remove(id) : session.places[id] = place;
        }
      },
    );
  }

  void addListener(VoidCallback listener) {
    for (final view in _views) {
      view.addListener(listener);
    }
  }

  void dispose() {
    for (final view in _views) {
      view.dispose();
    }
  }

  /// Takes the size of the view, or of each of the two. It tells no listener.
  void layout(Size size) {
    view.layout(size);
    if (_pair != null) otherView.follow(view.share, size);
  }

  /// Takes the box's data: the photo in sight stays, or the one in its
  /// place comes. True when another photo shows.
  bool sync(PhotosData data) {
    final shown = data.shown.photos, old = _photo, oldPair = _pair;
    final pair = _pair = session.pairOf(data);
    if (pair != null) {
      // What was worked on stays in sight, in the side it is on.
      if (pair.before.id == session.photoId) _side = PhotoSide.before;
      if (pair.after.id == session.photoId) _side = PhotoSide.after;
      session.sides[PhotoSide.before] = pair.before.id;
      session.sides[PhotoSide.after] = pair.after.id;
    }
    final next = pair != null
        ? pair[_side]
        : shown.isEmpty
        ? null
        : _shownPhoto(data, session.photoId) ??
              (old == null ? newestPhoto(data)! : shown[math.min(_index, shown.length - 1)]);
    _photo = next;
    session.photoId = next?.id;
    if (next == null) {
      _shown.fillRange(0, 2, null);
      return old != null;
    }
    _index = shown.indexOf(next);
    if (pair == null) {
      _show(_at, (next.id, _sizeOf(next), largestPhotoScale, false));
    } else {
      if (pair.isLinedUp != session.isShareOfFrame) {
        session
          ..share = null
          ..isShareOfFrame = pair.isLinedUp;
        _shown.fillRange(0, 2, null);
      }
      // Each photo keeps its view when the other one is worked on.
      final other = pair[_side.other];
      if (oldPair != null && other.id == old?.id && next.id != old?.id) _at = 1 - _at;
      _show(_at, (next.id, pair.contentOf(_side), pair.largest, true));
      _show(1 - _at, (other.id, pair.contentOf(_side.other), pair.largest, true));
    }
    bool isOther(Photo? a, Photo? b) => a?.id != b?.id || a?.width != b?.width || a?.height != b?.height;
    return isOther(old, next) || isOther(oldPair?.before, pair?.before) || isOther(oldPair?.after, pair?.after);
  }

  static Rect _sizeOf(Photo photo) => Rect.fromLTWH(0, 0, photo.width.toDouble(), photo.height.toDouble());

  void _show(int index, _Shown what) {
    if (_shown[index] == what) return;
    _shown[index] = what;
    final (id, content, largest, isCompared) = what;
    _views[index].show(
      content,
      isCompared ? null : session.places[id],
      share: isCompared ? session.share : null,
      largest: largest,
    );
  }

  /// Goes to the photo with [id]. In a comparison it takes the place of the one
  /// in sight, unless it is there already.
  void choose(String id, PhotosData data) {
    if (_pair case final pair? when pair[_side.other].id != id) session.sides[_side] = id;
    session.photoId = id;
    sync(data);
  }

  /// The photo [by] places on by date, but for the other one of a comparison.
  Photo? stepped(int by, PhotosData data) {
    final shown = data.shown.photos, other = _pair?[_side.other].id;
    var at = shown.indexWhere((photo) => photo.id == _photo?.id) + by;
    if (at >= 0 && at < shown.length && shown[at].id == other) at += by;
    return at < 0 || at >= shown.length ? null : shown[at];
  }

  void setMode(CompareMode mode, PhotosData data) {
    session.mode = mode;
    sync(data);
  }

  /// Has Before and After change places. The photo in sight stays.
  void swap(PhotosData data) {
    final pair = _pair;
    if (pair == null) return;
    session.sides[PhotoSide.before] = pair.after.id;
    session.sides[PhotoSide.after] = pair.before.id;
    sync(data);
  }

  static Photo? _shownPhoto(PhotosData data, String? id) =>
      id == null ? null : data.shown.photos.where((photo) => photo.id == id).firstOrNull;
}
