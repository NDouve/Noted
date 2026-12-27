// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_core/noted_core.dart';

import 'reader_support.dart';

MapPartData data(String name, Uint8List bytes) => (name: name, hash: contentHash(bytes), bytes: bytes, data: null);

MapLayerRead read(
  Map<String, MapPartData> parts, {
  MapLayerFormat format = MapLayerFormat.shapefile,
  MapLayerSystem system = const MapLayerSystem.prj('x'),
}) => readMapLayer((format: format, member: null, system: system, parts: parts, limits: MapLimits.desktop));

Matcher failed(MapReadProblem problem, String text) => isA<MapLayerReadFailed>()
    .having((read) => read.problem, 'problem', problem)
    .having((read) => read.reason, 'reason', contains(text));

Map<String, MapPartData> points({String? prj}) => {
  for (final part in ['shp', 'shx', 'dbf']) part: data('points.$part', fixture('points-wgs84.$part')),
  'prj': data('points.prj', prj == null ? fixture('points-wgs84.prj') : utf8.encode(prj)),
};

void main() {
  test('a .prj this can\'t convert refuses the layer with its reason', () {
    final nad27 =
        'GEOGCS["GCS_North_American_1927",DATUM["D_North_American_1927",'
        'SPHEROID["Clarke_1866",6378206.4,294.9786982]],PRIMEM["Greenwich",0],UNIT["Degree",0.0174532925199433]]';
    expect(read(points(prj: nad27)), failed(MapReadProblem.damaged, 'points.prj uses the datum NAD27'));
  });

  test('base64 that isn\'t, and bytes a reader didn\'t foresee, are damaged and never thrown', () {
    expect(
      read({'kml': (name: 'a.kml', hash: 'h', bytes: null, data: '!')}, format: MapLayerFormat.kml),
      failed(MapReadProblem.damaged, 'a.kml is damaged in the page'),
    );
    final Map<String, MapPartData> parts = {'kml': data('a.kml', utf8.encode('<kml'))};
    expect(read(parts, format: MapLayerFormat.kml), failed(MapReadProblem.damaged, 'a.kml'));
    expect(read(const {}, format: MapLayerFormat.kml), failed(MapReadProblem.damaged, 'has no .kml file'));
  });

  test('over a cap is too large', () {
    final limits = smallLimits(features: 1);
    final result = readMapLayer((
      format: MapLayerFormat.shapefile,
      member: null,
      system: const MapLayerSystem.prj('x'),
      parts: points(),
      limits: limits,
    ));
    expect(result, failed(MapReadProblem.tooLarge, 'features'));
  });

  test('a layer read is ready to draw', () {
    final result = read(points());
    expect((result as MapLayerReadDone).layer.bounds, isNotNull);
  });
}
