// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

MapBounds bounds(double w, double s, double e, double n) => MapBounds.tryOf(w, s, e, n)!;

void main() {
  final camera = MapCamera(longitude: -77, latitude: 40, zoom: 12, width: 800, height: 600);

  test('the middle of the view is the center, and a point goes there and back', () {
    final at = camera.toScreen(-77, 40);
    expect(at.x, closeTo(400, 1e-6));
    expect(at.y, closeTo(300, 1e-6));
    final earth = camera.toLonLat(123, 456);
    final back = camera.toScreen(earth.longitude, earth.latitude);
    expect(back.x, closeTo(123, 1e-6));
    expect(back.y, closeTo(456, 1e-6));
  });

  test('Web Mercator has the pixels it should', () {
    // At zoom 0 the world is one tile; latitude 66.51326 is a quarter from the top.
    final world = MapCamera(width: 256, height: 256);
    expect(world.toScreen(180, 0).x, closeTo(256, 1e-9));
    expect(world.toScreen(-180, 66.51326044311186).y, closeTo(64, 1e-9));
  });

  test('latitude is clamped at 85.05, and zoom at both ends', () {
    expect(MapCamera(latitude: 90, width: 10, height: 10).latitude, closeTo(85.05, 1e-9));
    expect(MapCamera(latitude: -90, width: 10, height: 10).latitude, closeTo(-85.05, 1e-9));
    expect(MapCamera().toScreen(0, 90).y, MapCamera().toScreen(0, 85.05).y);
    expect(MapCamera(zoom: 99).zoom, mapMaxZoom);
    expect(MapCamera(zoom: -3).zoom, mapMinZoom);
    expect(camera.panned(0, 1e12).latitude, closeTo(85.05, 1e-9));
    expect(camera.panned(1e12, 0).longitude, -180);
  });

  test('a pan moves the map by its pixels', () {
    final moved = camera.panned(50, -20);
    final at = moved.toScreen(-77, 40);
    expect(at.x, closeTo(450, 1e-6));
    expect(at.y, closeTo(280, 1e-6));
  });

  test('a zoom keeps what is under the point', () {
    final before = camera.toLonLat(100, 500);
    final zoomed = camera.zoomedTo(17.5, 100, 500);
    expect(zoomed.zoom, 17.5);
    final at = zoomed.toScreen(before.longitude, before.latitude);
    expect(at.x, closeTo(100, 1e-5));
    expect(at.y, closeTo(500, 1e-5));
  });

  test('numbers that are no numbers change nothing, and none comes out', () {
    for (final bad in [double.nan, double.infinity, -double.infinity]) {
      final made = MapCamera(longitude: bad, latitude: bad, zoom: bad, width: bad, height: bad);
      expect([made.centerX, made.centerY, made.zoom, made.width, made.height], everyElement(predicate(_isFinite)));
      for (final next in [camera.panned(bad, bad), camera.zoomedTo(bad, bad, bad), camera.zoomedTo(13, bad, bad)]) {
        expect([next.centerX, next.centerY, next.zoom, next.scale], everyElement(predicate(_isFinite)));
      }
      final earth = camera.toLonLat(bad, bad);
      expect([earth.longitude, earth.latitude], everyElement(predicate(_isFinite)));
    }
  });

  test('a fit shows all of the bounds with its margin', () {
    final area = bounds(-77.01, 40, -76.99, 40.005);
    final fitted = MapCamera.fit(area, width: 800, height: 600, margin: 40);
    final topLeft = fitted.toScreen(area.west, area.north), bottomRight = fitted.toScreen(area.east, area.south);
    expect(topLeft.x, closeTo(40, 1e-6));
    expect(bottomRight.x, closeTo(760, 1e-6));
    expect(topLeft.y, greaterThanOrEqualTo(40 - 1e-6));
    expect(bottomRight.y, lessThanOrEqualTo(560 + 1e-6));
  });

  test('a fit of nothing, a point, the world and no view is defined', () {
    final empty = MapCamera.fit(null, width: 800, height: 600);
    expect(empty.longitude, closeTo(0, 1e-9));
    expect(empty.latitude, closeTo(0, 1e-9));
    expect(empty.zoom, closeTo(1.1, 0.2));

    final one = MapCamera.fit(bounds(-77, 40, -77, 40), width: 800, height: 600);
    expect(one.zoom, mapPointZoom);
    expect(one.latitude, closeTo(40, 1e-9));

    final world = MapCamera.fit(bounds(-180, -90, 180, 90), width: 100, height: 80);
    expect(world.zoom, mapMinZoom);

    final flat = MapCamera.fit(bounds(-77, 40, -76, 40), width: 800, height: 600);
    expect(flat.zoom, inInclusiveRange(9, 11));

    final none = MapCamera.fit(bounds(-77, 40, -76, 41), width: 0, height: 0);
    expect(none.zoom, mapMinZoom);
    expect(none.longitude, closeTo(-76.5, 1e-9));
    expect(none.isEmpty, isTrue);

    final tiny = MapCamera.fit(bounds(-77, 40, -76.9999999, 40.0000001), width: 800, height: 600);
    expect(tiny.zoom, mapFitZoom);
  });

  test('the scale bar is a round length at the center latitude', () {
    // Zoom 16 at 60° north: 1.194 m to a pixel.
    final north = MapCamera(latitude: 60, zoom: 16, width: 800, height: 600);
    expect(north.metersPerPixel, closeTo(1.1943, 1e-3));
    final bar = north.scaleBar(MapUnits.metric, 100)!;
    expect(bar.label, '100 m');
    expect(bar.pixels, closeTo(100 / north.metersPerPixel, 1e-9));
    expect(north.scaleBar(MapUnits.imperial, 100)!.label, '200 ft');
  });
}

bool _isFinite(Object? value) => (value! as double).isFinite;
