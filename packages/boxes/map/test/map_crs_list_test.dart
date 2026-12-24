// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

import 'map_reference.dart';

void main() {
  List<String> found(String text) => [for (final entry in searchMapCrs(text)) entry.name];

  test('has every system, each id once', () {
    final expected = {
      4326, 4269, 3857, //
      for (var zone = 1; zone <= 60; zone++) ...[32600 + zone, 32700 + zone],
      for (var zone = 1; zone <= 23; zone++) 26900 + zone,
    };
    final statePlane = {
      for (final system in referenceSystems('projections.json'))
        if (system.wkt.contains('StatePlane')) system.id,
    };
    expect(statePlane, hasLength(231));
    expect(mapCrsList.map((e) => e.id).toSet(), {for (final code in expected) 'EPSG:$code', ...statePlane});
    expect(mapCrsList, hasLength(377));
    expect(mapCrsList.map((e) => e.name).toSet(), hasLength(377));
  });

  test('names are EPSG\'s, but for Web Mercator', () {
    for (final system in referenceSystems('projections.json')) {
      final entry = findMapCrs(system.id);
      if (entry != null) expect(entry.name, system.id == 'EPSG:3857' ? 'WGS 84 / Web Mercator' : system.name);
    }
  });

  test('is found by id only as it is saved', () {
    expect(findMapCrs('EPSG:2272')!.name, 'NAD83 / Pennsylvania South (ftUS)');
    for (final id in ['', '2272', 'epsg:2272', 'EPSG:02272', 'EPSG:26729']) {
      expect(findMapCrs(id), isNull, reason: id);
    }
  });

  test('is searched by the words of a name', () {
    expect(found(''), hasLength(377));
    expect(found('pennsylvania SOUTH'), ['NAD83 / Pennsylvania South', 'NAD83 / Pennsylvania South (ftUS)']);
    expect(found('utah north'), ['NAD83 / Utah North', 'NAD83 / Utah North (ftUS)', 'NAD83 / Utah North (ft)']);
    expect(found('utah international'), hasLength(3));
    expect(found('wgs84 utm 18 south'), ['WGS 84 / UTM zone 18S']);
    expect(found('18n'), ['WGS 84 / UTM zone 18N', 'NAD83 / UTM zone 18N']);
    expect(found('2272'), ['NAD83 / Pennsylvania South (ftUS)']);
    expect(found('state plane'), hasLength(231));
    expect(found('web'), ['WGS 84 / Web Mercator']);
    expect(found('NAD27'), isEmpty);
  });

  test('only another datum is treated as WGS84', () {
    expect(findMapCrs('EPSG:32618')!.crs.treatedAsWgs84, isFalse);
    expect(findMapCrs('EPSG:26918')!.crs.treatedAsWgs84, isTrue);
  });

  test('units are exact', () {
    expect(findMapCrs('EPSG:2272')!.crs.unit, 1200 / 3937);
    expect(findMapCrs('EPSG:2222')!.crs.unit, 0.3048);
    expect(findMapCrs('EPSG:32129')!.crs.unit, 1);
  });
}
