// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../photos_model.dart';

/// The largest scale, in logical pixels to a pixel of the photo.
const double largestPhotoScale = 16;

/// The part of a surface that shows in a [size]: the point at its middle, and
/// how large a pixel of it is. The surface is a photo, or the frame that
/// lined-up photos are in.
@immutable
final class PhotoViewport {
  const PhotoViewport({required this.size, required this.center, required this.scale});

  /// Shows all of [content], with [space] around it.
  factory PhotoViewport.fitted(Size size, Rect content, {double space = 0}) => PhotoViewport(
    size: size,
    center: PhotoPoint(content.center.dx, content.center.dy),
    scale: math.min(
      largestPhotoScale,
      math.min(
        math.max(1, size.width - 2 * space) / math.max(1, content.width),
        math.max(1, size.height - 2 * space) / math.max(1, content.height),
      ),
    ),
  );

  final Size size;
  final PhotoPoint center;

  /// Logical pixels to a pixel of the surface.
  final double scale;

  Offset toScreen(PhotoPoint point) =>
      Offset(size.width / 2 + (point.x - center.x) * scale, size.height / 2 + (point.y - center.y) * scale);

  PhotoPoint toSurface(Offset at) =>
      PhotoPoint(center.x + (at.dx - size.width / 2) / scale, center.y + (at.dy - size.height / 2) / scale);

  @override
  bool operator ==(Object other) =>
      other is PhotoViewport && other.size == size && other.center == center && other.scale == scale;

  @override
  int get hashCode => Object.hash(size, center, scale);
}

/// Where the user left a surface, whatever the size of its view.
typedef PhotoPlaceInView = ({PhotoPoint center, double scale});

/// Where a view is on its surface, whatever the size of either: the middle of
/// the view as a share of the width and the height, and how many times as large
/// as fitted it is.
typedef PhotoShareInView = ({double x, double y, double zoom});

/// The pan and zoom of one surface. It is fitted until the user moves it, and
/// an edit never moves it.
final class PhotoViewController extends ChangeNotifier {
  PhotoViewController({this.onMoved});

  /// Hears where the user moved the surface to, and null when it is fitted
  /// again.
  final void Function(PhotoPlaceInView? place)? onMoved;

  /// The room around a fitted surface: what is at its edge can be taken.
  static const double space = 12;

  PhotoViewport? _viewport;
  Rect _content = const Rect.fromLTWH(0, 0, 1, 1);
  double _largest = largestPhotoScale;
  PhotoPlaceInView? _start;
  PhotoShareInView? _startShare;
  bool _isMoved = false;

  /// The view. It is there once [layout] was called.
  PhotoViewport get viewport => _viewport!;
  bool get isLaidOut => _viewport != null;

  /// Shows another surface, whose bounds are [content], at [place] or [share], or
  /// fitted. It tells no listener.
  void show(
    Rect content,
    PhotoPlaceInView? place, {
    PhotoShareInView? share,
    double largest = largestPhotoScale,
  }) {
    _content = content;
    _largest = largest;
    _start = place;
    _startShare = share;
    _isMoved = place != null || share != null;
    final size = _viewport?.size;
    _viewport = null;
    if (size != null) layout(size);
  }

  /// Takes the [size] of the view. It tells no listener: it is called while
  /// they are built.
  void layout(Size size) {
    final now = _viewport;
    if (now != null && now.size == size) return;
    // A share is of the size the view gets, not of the one it had for another
    // photo.
    final place = _placeAt(_startShare, size) ?? (now == null ? _start : (center: now.center, scale: now.scale));
    _viewport = _isMoved && place != null
        ? PhotoViewport(size: size, center: place.center, scale: place.scale)
        : _fitted(size);
  }

  PhotoViewport _fitted(Size size) => PhotoViewport.fitted(size, _content, space: space);

  PhotoPlaceInView? _placeAt(PhotoShareInView? share, Size size) => share == null
      ? null
      : (
          center: PhotoPoint(_content.left + share.x * _content.width, _content.top + share.y * _content.height),
          scale: share.zoom * _fitted(size).scale,
        );

  /// Where the view is; null while it is fitted.
  PhotoShareInView? get share => !_isMoved
      ? null
      : (
          x: (viewport.center.x - _content.left) / _content.width,
          y: (viewport.center.y - _content.top) / _content.height,
          zoom: viewport.scale / _fittedScale,
        );

  /// Goes with another view to its [share], in a view of [size]. It tells
  /// nobody.
  void follow(PhotoShareInView? share, Size size) {
    final place = _placeAt(share, size);
    _startShare = null;
    _isMoved = place != null;
    _viewport = place == null ? _fitted(size) : PhotoViewport(size: size, center: place.center, scale: place.scale);
  }

  double get _fittedScale => _fitted(viewport.size).scale;

  void panBy(Offset delta) {
    final now = viewport;
    _move(PhotoPoint(now.center.x - delta.dx / now.scale, now.center.y - delta.dy / now.scale), now.scale);
  }

  /// Zooms to [scale] about [focal], or about the middle. All of the surface
  /// shows at the least.
  void scaleTo(double scale, [Offset? focal]) {
    if (!scale.isFinite) return;
    if (scale <= _fittedScale) return fit();
    final now = viewport, to = math.min(scale, math.max(_largest, now.scale));
    final at = focal ?? now.size.center(Offset.zero), kept = now.toSurface(at);
    _move(PhotoPoint(kept.x - (at.dx - now.size.width / 2) / to, kept.y - (at.dy - now.size.height / 2) / to), to);
  }

  void zoomBy(double factor, [Offset? focal]) => scaleTo(viewport.scale * factor, focal);

  /// Shows the whole surface.
  void fit() {
    _startShare = null;
    _isMoved = false;
    final next = _fitted(viewport.size);
    if (next == _viewport) return;
    _viewport = next;
    onMoved?.call(null);
    notifyListeners();
  }

  /// Pans as little as shows [area] of the screen.
  void reveal(Rect area) {
    final size = viewport.size, edge = math.min(24.0, size.shortestSide / 8);
    double shift(double low, double high, double room) {
      if (high - low > room - 2 * edge) return high < edge || low > room - edge ? room / 2 - (low + high) / 2 : 0;
      return low < edge ? edge - low : math.min(0, room - edge - high);
    }

    final by = Offset(shift(area.left, area.right, size.width), shift(area.top, area.bottom, size.height));
    if (by.distance > 0.5) panBy(by);
  }

  void _move(PhotoPoint center, double scale) {
    // The middle of the view stays on the surface, so it can't get lost.
    final next = PhotoViewport(
      size: viewport.size,
      center: PhotoPoint(
        center.x.clamp(_content.left, _content.right).toDouble(),
        center.y.clamp(_content.top, _content.bottom).toDouble(),
      ),
      scale: scale,
    );
    if (next == _viewport) return;
    _startShare = null;
    _isMoved = true;
    _viewport = next;
    onMoved?.call((center: next.center, scale: next.scale));
    notifyListeners();
  }
}
