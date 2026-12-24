// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Layers made in code, and a sink that keeps what it is given.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:noted_box_map/map_model.dart';

typedef Shape = ({MapFeatureKind kind, List<List<(double, double)>> parts});

Shape point(double lon, double lat) => (
  kind: MapFeatureKind.point,
  parts: [
    [(lon, lat)],
  ],
);

Shape line(List<(double, double)> vertices) => (kind: MapFeatureKind.line, parts: [vertices]);

Shape polygon(List<List<(double, double)>> rings) => (kind: MapFeatureKind.polygon, parts: rings);

const Shape nothing = (kind: MapFeatureKind.empty, parts: []);

/// A square ring with its lower left corner at [lon], [lat].
List<(double, double)> square(double lon, double lat, double side) => [
  (lon, lat),
  (lon + side, lat),
  (lon + side, lat + side),
  (lon, lat + side),
  (lon, lat),
];

final class Names implements MapFieldValues {
  Names([this.name = _numbered]);

  final String Function(int feature) name;
  static String _numbered(int feature) => 'F$feature';

  int read = 0;

  @override
  String valueOf(int feature, int field) {
    read++;
    return name(feature);
  }

  @override
  int get heldBytes => 0;
}

MapFeatures featuresOf(
  List<Shape> shapes, {
  Names? values,
  List<MapFeatureStyle> styles = const [],
  List<int>? styleOf,
}) {
  final featureParts = <int>[0], partStarts = <int>[0];
  final coordinates = <double>[];
  for (final shape in shapes) {
    for (final part in shape.parts) {
      for (final (lon, lat) in part) {
        coordinates
          ..add(lon)
          ..add(lat);
      }
      partStarts.add(coordinates.length ~/ 2);
    }
    featureParts.add(partStarts.length - 1);
  }
  return MapFeatures(
    kinds: Uint8List.fromList([for (final shape in shapes) shape.kind.index]),
    featureParts: Int32List.fromList(featureParts),
    partStarts: Int32List.fromList(partStarts),
    coordinates: Float64List.fromList(coordinates),
    fields: const [(name: 'Name', type: MapFieldType.text)],
    values: values ?? Names(),
    styles: styles,
    styleOf: styleOf == null ? null : Int32List.fromList(styleOf),
  );
}

MapSceneLayer layerOf(
  List<Shape> shapes, {
  String id = 'a',
  int? color,
  double? width,
  int place = 0,
  int labelField = -1,
  Names? values,
}) => MapSceneLayer(
  id,
  MapPreparedLayer(featuresOf(shapes, values: values)),
  color: color,
  width: width,
  place: place,
  labelField: labelField,
);

/// [columns] by [rows] parcels of [vertices] vertices each, about 20 m wide,
/// east and north of 77° west, 40° north.
MapFeatures parcels({int columns = 500, int rows = 400, int vertices = 15}) {
  final count = columns * rows;
  final coordinates = Float64List(count * vertices * 2);
  var at = 0;
  for (var f = 0; f < count; f++) {
    final lon = -77 + (f % columns) * 0.0003, lat = 40 + (f ~/ columns) * 0.00025;
    for (var v = 0; v < vertices; v++) {
      final angle = 2 * math.pi * (v % (vertices - 1)) / (vertices - 1);
      coordinates[at++] = lon + 0.0001 * math.cos(angle);
      coordinates[at++] = lat + 0.00008 * math.sin(angle);
    }
  }
  return MapFeatures(
    kinds: Uint8List(count)..fillRange(0, count, MapFeatureKind.polygon.index),
    featureParts: Int32List.fromList(List.generate(count + 1, (i) => i)),
    partStarts: Int32List.fromList(List.generate(count + 1, (i) => i * vertices)),
    coordinates: coordinates,
    fields: const [(name: 'Name', type: MapFieldType.text)],
    values: Names(),
  );
}

/// A camera over the middle of [parcels] that shows all of them.
MapCamera overParcels(MapPreparedLayer layer, {double width = 800, double height = 600}) =>
    MapCamera.fit(layer.bounds, width: width, height: height);

/// One drawn line or area: its rings or runs.
final class Drawn {
  Drawn(this.style, this.kind, {this.fillOnly = false});
  final bool fillOnly;
  final MapStyle style;
  final MapFeatureKind kind;
  final List<List<(double, double)>> paths = [];
  int closed = 0;
}

final class Recording implements MapDrawSink {
  final List<Drawn> shapes = [];
  final List<(double, double)> dots = [];
  final List<double> numbers = [];

  @override
  void begin(MapStyle style, MapFeatureKind kind, {bool fillOnly = false, bool byWinding = false}) =>
      shapes.add(Drawn(style, kind, fillOnly: fillOnly));

  @override
  void moveTo(double x, double y) {
    numbers.addAll([x, y]);
    shapes.last.paths.add([(x, y)]);
  }

  @override
  void lineTo(double x, double y) {
    numbers.addAll([x, y]);
    shapes.last.paths.last.add((x, y));
  }

  @override
  void close() => shapes.last.closed++;

  @override
  void end() {}

  @override
  void dot(double x, double y, MapStyle style, MapFeatureKind kind) {
    numbers.addAll([x, y]);
    dots.add((x, y));
  }
}

Recording drawAll(MapCamera camera, List<MapSceneLayer> layers, {double margin = 0}) {
  final recording = Recording();
  final job = MapDrawJob(camera, layers, marginX: margin, marginY: margin);
  while (!job.step(1000, recording)) {}
  return recording;
}
