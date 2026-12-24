// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

/// A system of `fixtures/reference/projections.json` or `other_systems.json`.
typedef ReferenceSystem = ({String id, String name, String wkt, List<List<double>> points});

Map<String, dynamic> readReference(String name) =>
    jsonDecode(File('test/fixtures/reference/$name').readAsStringSync()) as Map<String, dynamic>;

List<double> doubles(Object? list) => [for (final value in list! as List<dynamic>) (value as num).toDouble()];

List<ReferenceSystem> referenceSystems(String name) => [
  for (final system in (readReference(name)['systems'] as List<dynamic>).cast<Map<String, dynamic>>())
    (
      id: system['id'] as String,
      name: system['name'] as String,
      wkt: system['wkt'] as String,
      points: [for (final point in (system['points'] as List<dynamic>?) ?? const <dynamic>[]) doubles(point)],
    ),
];

String wktOf(String id) => [
  ...referenceSystems('projections.json'),
  ...referenceSystems('other_systems.json'),
].firstWhere((s) => s.id == id).wkt;

MapCrs readCrs(String wkt) => switch (readMapCrs(wkt)) {
  MapCrsRead(:final crs) => crs,
  MapCrsRefused(:final reason) => fail('refused: $reason'),
};

String refusal(String wkt) => switch (readMapCrs(wkt)) {
  MapCrsRead(:final crs) => fail('read as ${crs.name}'),
  MapCrsRefused(:final reason) => reason,
};

void expectPlace((double, double) place, double longitude, double latitude, {double within = 1e-7, String? reason}) {
  expect(place.$1, closeTo(longitude, within), reason: reason);
  expect(place.$2, closeTo(latitude, within), reason: reason);
}

/// One coordinate, converted.
(double, double) convert(MapCrs crs, double x, double y) {
  final xy = Float64List.fromList([x, y]);
  crs.projector().toWgs84(xy);
  return (xy[0], xy[1]);
}
