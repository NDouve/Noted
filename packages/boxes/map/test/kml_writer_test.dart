// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The KML writer, read back with the package's own reader. The places are
// invented, in open sea.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_core/foreign_files.dart';
import 'package:noted_core/noted_core.dart' show contentHash;

import 'reader_support.dart';

/// Values by feature, then field.
final class _Values implements MapFieldValues {
  _Values(this.rows);
  final List<List<String>> rows;

  @override
  String valueOf(int feature, int field) => rows[feature][field];

  @override
  int get heldBytes => 0;
}

/// A feature: its kind, its parts and its values.
typedef _Feature = (MapFeatureKind, List<List<(double, double)>>, List<String>);

MapFeatures _features(
  List<String> fields,
  List<_Feature> all, {
  List<MapFeatureStyle> styles = const [],
  List<int>? styleOf,
  List<String?>? descriptions,
}) {
  final featureParts = [0], partStarts = [0], coordinates = <double>[];
  for (final (_, parts, _) in all) {
    for (final part in parts) {
      for (final (x, y) in part) {
        coordinates
          ..add(x)
          ..add(y);
      }
      partStarts.add(coordinates.length ~/ 2);
    }
    featureParts.add(partStarts.length - 1);
  }
  return MapFeatures(
    kinds: Uint8List.fromList([for (final (kind, _, _) in all) kind.index]),
    featureParts: Int32List.fromList(featureParts),
    partStarts: Int32List.fromList(partStarts),
    coordinates: Float64List.fromList(coordinates),
    fields: [for (final name in fields) (name: name, type: MapFieldType.text)],
    values: _Values([for (final (_, _, row) in all) row]),
    styles: styles,
    styleOf: styleOf == null ? null : Int32List.fromList(styleOf),
    descriptions: descriptions,
  );
}

KmlLayer _layer(
  String name,
  MapFeatures features, {
  MapLayerFormat format = MapLayerFormat.shapefile,
  int? color,
  double? width,
  String? label,
}) => (
  name: name,
  id: name,
  format: format,
  color: color,
  width: width,
  label: label,
  features: features,
);

KmlDone _write(
  List<KmlLayer> layers, {
  String title = 'Chart',
  List<KmlPin> pins = const [],
  int max = 1 << 26,
}) =>
    writeKml(title: title, layers: layers, pins: pins, maxBytes: max)
        as KmlDone;

MapFeatures _read(Uint8List bytes) =>
    readKml('written.kml', bytes, MapLimits.desktop);

/// The vertices of each part of feature [f].
List<List<(double, double)>> _partsOf(MapFeatures features, int f) => [
  for (var p = features.featureParts[f]; p < features.featureParts[f + 1]; p++)
    [
      for (var v = features.partStarts[p]; v < features.partStarts[p + 1]; v++)
        (features.coordinates[2 * v], features.coordinates[2 * v + 1]),
    ],
];

Map<String, String> _valuesOf(MapFeatures features, int f) => {
  for (var field = 0; field < features.fields.length; field++)
    if (features.values.valueOf(f, field).isNotEmpty)
      features.fields[field].name: features.values.valueOf(f, field),
};

/// The names of the children of every element, in order, by the element's path.
final class _Shape implements XmlHandler {
  final List<String> _open = [];
  final List<List<String>> _children = [[]];
  final Map<String, List<List<String>>> of = {};
  final List<String> coordinates = [];

  @override
  void start(String name, Map<String, String> attributes) {
    _children.last.add(name);
    _open.add(name);
    _children.add([]);
  }

  @override
  void text(String text) {
    if (_open.lastOrNull == 'coordinates') coordinates.add(text);
  }

  @override
  void end(String name) {
    of.putIfAbsent(_open.removeLast(), () => []).add(_children.removeLast());
  }
}

_Shape _shapeOf(Uint8List bytes) {
  final shape = _Shape();
  parseXml(utf8.decode(bytes), shape);
  return shape;
}

const double _lon = -40, _lat = 40;

List<(double, double)> _square(double x, double y, double side) => [
  (x, y),
  (x + side, y),
  (x + side, y + side),
  (x, y + side),
  (x, y),
];

/// Two outlines with a hole each, the holes listed after both outlines and
/// wound as the outlines are.
final _holed = [
  _square(_lon, _lat, 0.01),
  _square(_lon + 0.02, _lat, 0.01),
  _square(_lon + 0.022, _lat + 0.002, 0.003),
  _square(_lon + 0.002, _lat + 0.002, 0.003),
];

MapFeatures _everyKind() => _features(
  ['Name', 'Note'],
  [
    (
      MapFeatureKind.point,
      [
        [(_lon + 0.123456789, _lat + 0.000000001)],
      ],
      ['Buoy', 'one'],
    ),
    (
      MapFeatureKind.point,
      [
        [(_lon, _lat)],
        [(_lon + 1, _lat + 1)],
      ],
      ['Pair', ''],
    ),
    (
      MapFeatureKind.line,
      [
        [(_lon, _lat), (_lon + 0.1, _lat + 0.1)],
        [(-179.999999999, -85.000000123), (179.999999999, 85)],
      ],
      ['Track', 'two'],
    ),
    (MapFeatureKind.polygon, _holed, ['Reef', 'three']),
    (MapFeatureKind.empty, [], ['Nowhere', 'four']),
  ],
);

void main() {
  test('every kind of feature reads back in full, within half of the ninth decimal', () {
    final written = _write([
      _layer('Marks', _everyKind(), format: MapLayerFormat.kml),
    ]);
    final back = _read(written.bytes);
    final source = _everyKind();
    expect(
      [for (var f = 0; f < back.length; f++) back.kindOf(f)],
      [for (var f = 0; f < source.length; f++) source.kindOf(f)],
    );
    for (var f = 0; f < source.length; f++) {
      final expected = _partsOf(source, f);
      var actual = _partsOf(back, f);
      // Outlines are each followed by their holes.
      if (source.kindOf(f) == MapFeatureKind.polygon) {
        actual = [actual[0], actual[2], actual[3], actual[1]];
      }
      expect(actual.length, expected.length, reason: 'parts of $f');
      for (var p = 0; p < expected.length; p++) {
        expect(actual[p].length, expected[p].length);
        for (var v = 0; v < expected[p].length; v++) {
          expect(actual[p][v].$1, closeTo(expected[p][v].$1, 5e-10));
          expect(actual[p][v].$2, closeTo(expected[p][v].$2, 5e-10));
        }
      }
      expect(_valuesOf(back, f), {
        'Name': source.values.valueOf(f, 0),
        'Folder': 'Chart / Marks',
        if (source.values.valueOf(f, 1).isNotEmpty)
          'Note': source.values.valueOf(f, 1),
      });
    }
  });

  test('a hole is written in the outline it lies in, however the rings are wound and ordered', () {
    final shape = _shapeOf(_write([_layer('Marks', _everyKind())]).bytes);
    expect(shape.of['Polygon'], [
      ['tessellate', 'outerBoundaryIs', 'innerBoundaryIs'],
      ['tessellate', 'outerBoundaryIs', 'innerBoundaryIs'],
    ]);
    final rings = shape.coordinates
        .where((text) => text.split(' ').length == 5)
        .toList();
    // The first polygon's two rings, then the second's.
    expect(
      [for (final ring in rings) ring.split(',').first],
      ['-40', '-39.998', '-39.98', '-39.978'],
    );
  });

  test('elements are in the order KML 2.2 asks for', () {
    final written = _write(
      [
        _layer('Marks', _everyKind(), format: MapLayerFormat.kml),
        _layer(
          'Told',
          _features(
            ['Note'],
            [
              (
                MapFeatureKind.point,
                [
                  [(_lon, _lat)],
                ],
                ['x'],
              ),
            ],
            descriptions: ['words'],
          ),
        ),
      ],
      pins: [(name: 'Mooring', longitude: _lon, latitude: _lat)],
    );
    final shape = _shapeOf(written.bytes);
    expect(shape.of['kml'], [
      ['Document'],
    ]);
    final document = shape.of['Document']!.single;
    expect(document.first, 'name');
    expect(
      document.skip(1).join(' '),
      matches(RegExp(r'^(Style )+Folder Folder Folder$')),
    );
    for (final folder in shape.of['Folder']!) {
      expect(folder.first, 'name');
      expect(folder.skip(1), everyElement('Placemark'));
    }
    const order = ['name', 'description', 'styleUrl', 'ExtendedData'];
    const geometry = ['Point', 'LineString', 'Polygon', 'MultiGeometry'];
    for (final placemark in shape.of['Placemark']!) {
      final places = [
        for (final child in placemark)
          geometry.contains(child) ? order.length : order.indexOf(child),
      ];
      expect(
        places,
        everyElement(greaterThanOrEqualTo(0)),
        reason: '$placemark',
      );
      expect(places, [...places]..sort(), reason: '$placemark');
    }
    expect(shape.of['LineString']!.first, ['tessellate', 'coordinates']);
    expect(shape.of['Style']!.first, ['IconStyle', 'LineStyle', 'PolyStyle']);
  });

  test('names and values from a file are escaped, and what XML can\'t hold is left out', () {
    const nasty = 'a<b>&"c\'d]]>é Å 漢 🌊';
    const broken = 'x\u0000y\u0001z\u000B\uFFFE\uFFFFq\uD800r\uDC00s';
    const spaced = 'one\ttwo\nthree\r\nfour';
    final written = _write(
      [
        _layer(
          nasty,
          _features(
            [nasty, 'B $broken', 'C'],
            [
              (
                MapFeatureKind.point,
                [
                  [(_lon, _lat)],
                ],
                [nasty, broken, spaced],
              ),
            ],
          ),
          label: nasty,
        ),
      ],
      title: nasty,
      pins: [(name: '$nasty $broken', longitude: _lon, latitude: _lat)],
    );
    final back = _read(written.bytes);
    expect(_valuesOf(back, 0), {
      'Name': nasty,
      'Folder': '$nasty / $nasty',
      nasty: nasty,
      'B xyzqrs': 'xyzqrs',
      'C': spaced,
    });
    expect(_valuesOf(back, 1)['Name'], '$nasty xyzqrs');
    // Valid UTF-8 with no control characters but the three XML allows.
    expect(
      utf8.decode(written.bytes),
      isNot(matches(RegExp('[\u0000-\u0008\u000B\u000C\u000E-\u001F\uFFFE]'))),
    );
  });

  test('a description reads back as the text it was', () {
    const text = 'Depth < 4 m & falling\n<script>alert(1)</script> &amp;';
    final written = _write([
      _layer(
        'Told',
        _features(
          [],
          [
            (
              MapFeatureKind.point,
              [
                [(_lon, _lat)],
              ],
              [],
            ),
          ],
          descriptions: [text],
        ),
      ),
    ]);
    expect(utf8.decode(written.bytes), isNot(contains('&lt;script')));
    expect(_read(written.bytes).descriptions, [text]);
  });

  test(
    'the layer\'s color and width, and the file\'s own styles, are written',
    () {
      final features = _features(
        [],
        [
          (MapFeatureKind.polygon, [_square(_lon, _lat, 0.01)], []),
          (MapFeatureKind.polygon, [_square(_lon, _lat, 0.02)], []),
          (
            MapFeatureKind.line,
            [
              [(_lon, _lat), (_lon + 1, _lat)],
            ],
            [],
          ),
        ],
        styles: [
          (line: 0, width: null, fill: 0x80112233),
          (line: 0xFFABCDEF, width: 5.5, fill: 0),
        ],
        styleOf: [0, 1, -1],
      );
      final own = _write([_layer('Own', features)]);
      final back = _read(own.bytes);
      final styles = [
        for (var f = 0; f < 3; f++) back.styles[back.styleOf![f]],
      ];
      expect(
        [for (var f = 0; f < 3; f++) mapFeatureStyle(back, f, id: 'other')],
        [for (var f = 0; f < 3; f++) mapFeatureStyle(features, f, id: 'Own')],
      );
      expect(styles[0].line, 0);
      expect(utf8.decode(own.bytes), contains('<color>80332211</color>'));

      final chosen = _write([
        _layer('Chosen', features, color: 0x102030, width: 3),
      ]);
      final line = _read(chosen.bytes);
      expect(mapFeatureStyle(line, 2, id: 'other'), (
        line: 0xFF102030,
        width: 3.0,
        fill: 0x40102030,
      ));
      expect(
        utf8.decode(chosen.bytes),
        contains('<color>ff302010</color><width>3.0</width>'),
      );
    },
  );

  test('a shapefile layer\'s placemarks are named by its label, else its first text', () {
    final features = _features(
      ['Plot', 'Owner'],
      [
        (
          MapFeatureKind.point,
          [
            [(_lon, _lat)],
          ],
          ['12', 'A. Keeper'],
        ),
        (
          MapFeatureKind.point,
          [
            [(_lon, _lat)],
          ],
          ['13', ''],
        ),
      ],
    );
    List<String?> names(String? label) {
      final back = _read(_write([_layer('L', features, label: label)]).bytes);
      return [for (var f = 0; f < back.length; f++) back.values.valueOf(f, 0)];
    }

    expect(names('Owner'), ['A. Keeper', '13']);
    expect(names(null), ['12', '13']);
  });

  test(
    'the prepared shapefiles read back with their holes, lines and fields',
    () {
      for (final name in [
        'polygons-state-plane',
        'lines-utm',
        'points-wgs84',
      ]) {
        final request = <String, MapPartData>{};
        for (final part in ['shp', 'shx', 'dbf', 'prj', 'cpg']) {
          final bytes = fixture('$name.$part');
          request[part] = (
            name: '$name.$part',
            hash: contentHash(bytes),
            bytes: bytes,
            data: null,
          );
        }
        final read = readMapLayer((
          format: MapLayerFormat.shapefile,
          member: null,
          system: const MapLayerSystem.prj('from the file'),
          parts: request,
          limits: MapLimits.desktop,
        ));
        final source = (read as MapLayerReadDone).layer.features;
        final written = _write([_layer(name, source)]).bytes;
        // As many holes as the source's rings nest to.
        final groups = Int32List(source.partStarts.length - 1);
        var holes = 0;
        for (var f = 0; f < source.length; f++) {
          if (source.kindOf(f) != MapFeatureKind.polygon) continue;
          final first = source.featureParts[f], end = source.featureParts[f + 1];
          ringGroups(source.coordinates, source.partStarts, first, end, groups, MapReadMeter());
          for (var p = first; p < end; p++) {
            if (groups[p] != p) holes++;
          }
        }
        if (name.startsWith('polygons')) expect(holes, greaterThan(0));
        expect('<innerBoundaryIs>'.allMatches(utf8.decode(written)), hasLength(holes), reason: name);
        final back = _read(written);
        expect(back.length, source.length, reason: name);
        expect(back.vertexCount, source.vertexCount, reason: name);
        for (var f = 0; f < source.length; f++) {
          expect(back.kindOf(f), source.kindOf(f));
          final want = [for (final part in _partsOf(source, f)) ...part]
            ..sort(
              (a, b) =>
                  a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2),
            );
          final got = [for (final part in _partsOf(back, f)) ...part]
            ..sort(
              (a, b) =>
                  a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2),
            );
          for (var v = 0; v < want.length; v++) {
            expect(got[v].$1, closeTo(want[v].$1, 5e-10), reason: name);
            expect(got[v].$2, closeTo(want[v].$2, 5e-10), reason: name);
          }
          final values = _valuesOf(back, f);
          for (var field = 0; field < source.fields.length; field++) {
            final value = source.values.valueOf(f, field).trim();
            if (value.isNotEmpty) {
              expect(
                values.values,
                contains(value),
                reason: '$name ${source.fields[field].name}',
              );
            }
          }
        }
      }
    },
  );

  test('a ring that isn\'t closed is closed', () {
    final written = _write([
      _layer(
        'Open',
        _features([], [
          (
            MapFeatureKind.polygon,
            [
              [(_lon, _lat), (_lon + 1, _lat), (_lon + 1, _lat + 1)],
            ],
            [],
          ),
        ]),
      ),
    ]);
    expect(_shapeOf(written.bytes).coordinates, [
      '-40,40 -39,40 -39,41 -40,40',
    ]);
  });

  test(
    'the cap counts the bytes of the file, and over it nothing is written',
    () {
      final layers = [
        _layer(
          'Ålborg ÅÅÅÅ',
          _features(
            ['n'],
            [
              for (var i = 0; i < 3000; i++)
                (
                  MapFeatureKind.point,
                  [
                    [(_lon + i * 1e-5, _lat)],
                  ],
                  ['é' * 20],
                ),
            ],
          ),
        ),
      ];
      final whole = _write(layers).bytes.length;
      expect(whole, greaterThan(1 << 17));
      KmlWritten capped(int max) =>
          writeKml(title: '', layers: layers, pins: const [], maxBytes: max);
      final exact = _write(layers, title: '', max: whole).bytes.length;
      expect(capped(exact), isA<KmlDone>());
      expect(capped(exact - 1), isA<KmlTooLarge>());
      expect(capped(100), isA<KmlTooLarge>());
    },
  );
}
