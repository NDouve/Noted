// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'map_items.dart';
import 'map_units.dart';

/// Web Mercator stops here: the pole has no place in it.
const double mapLatitudeLimit = 85.05;

const double mapMinZoom = 0;

/// About 1 cm to a pixel at the equator, enough for a parcel's corner.
const double mapMaxZoom = 24;

/// The closest a fit goes, so that a small thing keeps something around it.
const double mapFitZoom = 20;

/// The zoom a fit of one point gives.
const double mapPointZoom = 17;

/// The pixels of the world at zoom 0.
const double mapTileSize = 256;

const double _earthCircumference = 2 * math.pi * 6378137;

/// Longitude as Web Mercator's x, from 0 to 1 eastward.
double mercatorX(double longitude) => (longitude + 180) / 360;

/// Latitude as Web Mercator's y, from 0 to 1 southward, clamped at
/// [mapLatitudeLimit]. NaN stays NaN.
double mercatorY(double latitude) {
  final sine = math.sin(latitude.clamp(-mapLatitudeLimit, mapLatitudeLimit) * math.pi / 180);
  return 0.5 - math.log((1 + sine) / (1 - sine)) / (4 * math.pi);
}

double longitudeOfMercator(double x) => x * 360 - 180;

double latitudeOfMercator(double y) {
  final a = math.pi * (1 - 2 * y);
  return math.atan((math.exp(a) - math.exp(-a)) / 2) * 180 / math.pi;
}

/// A point of the view, in logical pixels from its top left.
typedef MapXY = ({double x, double y});

/// What part of the earth a view shows: the point in its middle, a zoom, and
/// its size in logical pixels. The world is one copy; it doesn't wrap. Whatever
/// numbers it is made from, its own are finite.
final class MapCamera {
  const MapCamera._(this.centerX, this.centerY, this.zoom, this.width, this.height);

  factory MapCamera({
    double longitude = 0,
    double latitude = 0,
    double zoom = mapMinZoom,
    double width = 0,
    double height = 0,
  }) => MapCamera._world(mercatorX(_finite(longitude)), mercatorY(_finite(latitude)), zoom, width, height);

  factory MapCamera._world(double x, double y, double zoom, double width, double height) => MapCamera._(
    _finite(x, 0.5).clamp(0.0, 1.0),
    _finite(y, 0.5).clamp(mercatorY(mapLatitudeLimit), mercatorY(-mapLatitudeLimit)),
    _finite(zoom).clamp(mapMinZoom, mapMaxZoom),
    math.max(0, _finite(width)),
    math.max(0, _finite(height)),
  );

  /// Shows all of [bounds] with [margin] around it, or the world without any.
  factory MapCamera.fit(MapBounds? bounds, {required double width, required double height, double margin = 24}) {
    final west = bounds?.west ?? -180, east = bounds?.east ?? 180;
    final left = mercatorX(west), right = mercatorX(east);
    final top = mercatorY(bounds?.north ?? mapLatitudeLimit), bottom = mercatorY(bounds?.south ?? -mapLatitudeLimit);
    final x = (left + right) / 2, y = (top + bottom) / 2;
    final w = math.max(0.0, _finite(width)), h = math.max(0.0, _finite(height));
    if (w == 0 || h == 0) return MapCamera._world(x, y, mapMinZoom, w, h);
    final space = _finite(margin).clamp(0.0, math.min(w, h) / 4);
    double zoomFor(double room, double span) =>
        span > 0 ? math.log(math.max(1, room) / (mapTileSize * span)) / math.ln2 : double.infinity;
    final zoom = math.min(zoomFor(w - 2 * space, right - left), zoomFor(h - 2 * space, bottom - top));
    return MapCamera._world(x, y, zoom.isFinite ? math.min(zoom, mapFitZoom) : mapPointZoom, w, h);
  }

  /// The middle, as Web Mercator's x and y.
  final double centerX;
  final double centerY;

  final double zoom;
  final double width;
  final double height;

  double get longitude => longitudeOfMercator(centerX);
  double get latitude => latitudeOfMercator(centerY);
  bool get isEmpty => width == 0 || height == 0;

  /// The logical pixels the whole world is wide.
  double get scale => mapTileSize * math.pow(2, zoom);

  /// Where the Web Mercator point is on the view.
  MapXY screenOfWorld(double x, double y) =>
      (x: (x - centerX) * scale + width / 2, y: (y - centerY) * scale + height / 2);

  MapXY toScreen(double longitude, double latitude) => screenOfWorld(mercatorX(longitude), mercatorY(latitude));

  double worldX(double screenX) => centerX + (_finite(screenX) - width / 2) / scale;
  double worldY(double screenY) => centerY + (_finite(screenY) - height / 2) / scale;

  /// What is under a point of the view, within the world.
  ({double longitude, double latitude}) toLonLat(double x, double y) => (
    longitude: longitudeOfMercator(worldX(x).clamp(0.0, 1.0)),
    latitude: latitudeOfMercator(worldY(y).clamp(mercatorY(mapLatitudeLimit), mercatorY(-mapLatitudeLimit))),
  );

  /// The view with the map moved by [dx], [dy] on it.
  MapCamera panned(double dx, double dy) =>
      MapCamera._world(centerX - _finite(dx) / scale, centerY - _finite(dy) / scale, zoom, width, height);

  /// The view at [zoom] with what is under [x], [y] still there.
  MapCamera zoomedTo(double zoom, double x, double y) {
    if (!zoom.isFinite) return this;
    final next = zoom.clamp(mapMinZoom, mapMaxZoom), scale = mapTileSize * math.pow(2, next);
    final keptX = worldX(x), keptY = worldY(y);
    return MapCamera._world(
      keptX - (_finite(x) - width / 2) / scale,
      keptY - (_finite(y) - height / 2) / scale,
      next,
      width,
      height,
    );
  }

  MapCamera resized(double width, double height) => MapCamera._world(centerX, centerY, zoom, width, height);

  /// Meters on the earth to a logical pixel, at the middle's latitude.
  double get metersPerPixel => _earthCircumference * math.cos(latitude * math.pi / 180) / scale;

  MapScaleBar? scaleBar(MapUnits units, double maxWidth) => units.scaleBar(metersPerPixel, maxWidth);

  @override
  bool operator ==(Object other) =>
      other is MapCamera &&
      other.centerX == centerX &&
      other.centerY == centerY &&
      other.zoom == zoom &&
      other.width == width &&
      other.height == height;

  @override
  int get hashCode => Object.hash(centerX, centerY, zoom, width, height);

  @override
  String toString() => 'MapCamera($longitude, $latitude, $zoom, $width x $height)';
}

double _finite(double value, [double otherwise = 0]) => value.isFinite ? value : otherwise;
