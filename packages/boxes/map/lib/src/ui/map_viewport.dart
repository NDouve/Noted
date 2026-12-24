// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../map_model.dart';

/// Where the user left a map in Focus view.
typedef MapPlaceInView = ({double longitude, double latitude, double zoom});

/// The camera of a map on the screen. Until the user moves it, it fits what
/// [layout] is told: the page's view, or everything after [fitAll]. Panning and
/// zooming are never written to the map.
final class MapViewController extends ChangeNotifier {
  MapViewController({this.onMoved});

  /// Told where the user is; null when the view fits again.
  final ValueChanged<MapPlaceInView?>? onMoved;

  MapCamera get camera => _camera;
  MapCamera _camera = MapCamera();

  MapPlaceInView? _place;
  bool _fitsAll = false;
  bool _isMoved = false;
  MapBounds? _all;
  ({double longitude, double latitude})? _sought;

  /// How far inside the view a pin that was outside it is brought.
  static const double _pinMargin = 8;

  /// Forgets what the user did, and begins at [place] if there is one.
  void restart([MapPlaceInView? place]) {
    _place = place;
    _isMoved = place != null;
    _fitsAll = false;
    _sought = null;
    _camera = MapCamera();
  }

  /// Takes the view's [size], the area the page shows ([view], or null) and
  /// the area of everything. Tells nobody: it is called while a widget builds.
  void layout(Size size, {required MapBounds? view, required MapBounds? all}) {
    _all = all;
    if (_place case final place? when !size.isEmpty) {
      _camera = MapCamera(
        longitude: place.longitude,
        latitude: place.latitude,
        zoom: place.zoom,
        width: size.width,
        height: size.height,
      );
      _place = null;
    } else if (_isMoved) {
      _camera = _camera.resized(size.width, size.height);
    } else {
      _camera = MapCamera.fit(_fitsAll ? all : view ?? all, width: size.width, height: size.height);
    }
    _bringIn();
  }

  /// Until the view is moved or [letPinGo], a layout that leaves the mark of a
  /// pin at this place partly outside pans just enough to show it: the panel or
  /// a keyboard can take the room it was in.
  void keepPinInSight(double longitude, double latitude) => _sought = (longitude: longitude, latitude: latitude);

  void letPinGo() => _sought = null;

  void _bringIn() {
    final at = _sought;
    if (at == null || _camera.isEmpty) return;
    final tip = _camera.toScreen(at.longitude, at.latitude);
    const side = mapPinRingRadius, top = mapPinHeadRise + mapPinRingRadius;
    final width = _camera.width, height = _camera.height;
    if (tip.x >= side && tip.x <= width - side && tip.y >= top && tip.y <= height) return;
    // The middle where the view is too small for both margins.
    double into(double value, double low, double high) => low > high ? (low + high) / 2 : value.clamp(low, high);
    _camera = _camera.panned(
      into(tip.x, side + _pinMargin, width - side - _pinMargin) - tip.x,
      into(tip.y, top + _pinMargin, height - _pinMargin) - tip.y,
    );
    _isMoved = true;
    onMoved?.call((longitude: _camera.longitude, latitude: _camera.latitude, zoom: _camera.zoom));
  }

  void panBy(Offset by) => _move(_camera.panned(by.dx, by.dy));

  /// Zooms by [factor] with what is at [at] staying there.
  void zoomBy(double factor, Offset at) {
    if (!(factor > 0 && factor.isFinite)) return;
    zoomTo(_camera.zoom + math.log(factor) / math.ln2, at);
  }

  void zoomTo(double zoom, Offset at) => _move(_camera.zoomedTo(zoom, at.dx, at.dy));

  /// One step about the middle.
  void zoomStep(int levels) => zoomTo(_camera.zoom + levels * 0.5, Offset(_camera.width / 2, _camera.height / 2));

  /// Shows everything, and goes on doing so as the view changes size.
  void fitAll() {
    _fitsAll = true;
    _isMoved = false;
    _place = null;
    _sought = null;
    _camera = MapCamera.fit(_all, width: _camera.width, height: _camera.height);
    onMoved?.call(null);
    notifyListeners();
  }

  /// Keeps the view as it is, so that a change of what the map holds doesn't
  /// move what the user is working on.
  void hold() {
    if (_isMoved || _camera.isEmpty) return;
    _isMoved = true;
    _place = null;
    onMoved?.call((longitude: _camera.longitude, latitude: _camera.latitude, zoom: _camera.zoom));
  }

  /// Shows [bounds].
  void show(MapBounds bounds) => _move(MapCamera.fit(bounds, width: _camera.width, height: _camera.height));

  void _move(MapCamera next) {
    // What the user looks at is theirs now.
    _sought = null;
    if (next == _camera) return;
    _camera = next;
    _isMoved = true;
    onMoved?.call((longitude: next.longitude, latitude: next.latitude, zoom: next.zoom));
    notifyListeners();
  }

  /// The part of the world that is on the view, to make the page's view.
  MapBounds? get shownBounds {
    if (_camera.isEmpty) return null;
    final low = _camera.toLonLat(0, _camera.height), high = _camera.toLonLat(_camera.width, 0);
    return MapBounds.tryOf(low.longitude, low.latitude, high.longitude, high.latitude);
  }
}
