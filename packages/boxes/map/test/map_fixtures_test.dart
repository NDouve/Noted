// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Every prepared fixture against its README.md and expected-bounds.json.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

import 'reader_support.dart';

/// The projector for the text of a `.prj`: null until the projector is merged.
/// Return it here and the skipped tests run.
MapProjector? projectorFor(String prj) => null;

typedef Expected = ({
  int records,
  int nullShapes,
  List<int> parts,
  List<String> labels,
  List<num?> reading,
  List<num> bounds,
});

List<double> boundsOf(MapFeatures features) {
  final xy = features.coordinates;
  final bounds = [double.infinity, double.infinity, double.negativeInfinity, double.negativeInfinity];
  for (var i = 0; i < xy.length; i++) {
    final axis = i % 2;
    if (xy[i] < bounds[axis]) bounds[axis] = xy[i];
    if (xy[i] > bounds[axis + 2]) bounds[axis + 2] = xy[i];
  }
  return bounds;
}

void main() {
  final json = jsonDecode(utf8.decode(fixture('expected-bounds.json'))) as Map<String, Object?>;
  final tolerance = (json['toleranceDegrees']! as num).toDouble();
  final sets = {
    for (final MapEntry(:key, :value) in (json['fixtures']! as Map<String, Object?>).entries)
      if (value case {
        'records': final int records,
        'nullShapes': final int nullShapes,
        'geometryParts': final List<Object?> parts,
        'labels': final List<Object?> labels,
        'reading': final List<Object?> reading,
        'boundsWGS84': final List<Object?>? bounds,
        'ifExplicitEPSG4326': final List<Object?>? ifExplicit,
      })
        key: (
          records: records,
          nullShapes: nullShapes,
          parts: parts.cast<int>(),
          labels: labels.cast<String>(),
          reading: reading.cast<num?>(),
          bounds: (bounds ?? ifExplicit)!.cast<num>(),
        ),
  };
  const projected = {'lines-utm', 'polygons-state-plane'};

  test('all four sets are expected', () {
    expect(sets.keys, unorderedEquals(['points-wgs84', 'lines-utm', 'polygons-state-plane', 'missing-prj']));
  });

  for (final MapEntry(key: name, value: expected) in sets.entries) {
    test('$name: counts, parts and values', () {
      final projector = projected.contains(name) ? FakeProjector() : null;
      final features = readShapefile(fixtureParts(name), MapLimits.desktop, projector: projector);
      expectWhole(features);
      expect(features.length, expected.records);
      expect(features.kinds.where((kind) => kind == MapFeatureKind.empty.index), hasLength(expected.nullShapes));
      expect([
        for (var f = 0; f < features.length; f++) features.featureParts[f + 1] - features.featureParts[f],
      ], expected.parts);
      expect(features.fields, [(name: 'label', type: MapFieldType.text), (name: 'reading', type: MapFieldType.number)]);
      expect([for (var f = 0; f < features.length; f++) features.values.valueOf(f, 0)], expected.labels);
      expect([for (var f = 0; f < features.length; f++) num.tryParse(features.values.valueOf(f, 1))], expected.reading);
      expect(features.notes, isEmpty);
      final head = readShapefileHead(fixtureParts(name), MapLimits.desktop);
      expect(head.features, features.length);
      expect(head.fields, features.fields);
    });

    final MapProjector? projector = projected.contains(name) ? projectorFor(utf8.decode(fixture('$name.prj'))) : null;
    test('$name: bounds', () {
      final bounds = boundsOf(readShapefile(fixtureParts(name), MapLimits.desktop, projector: projector));
      for (var i = 0; i < 4; i++) {
        expect(bounds[i], closeTo(expected.bounds[i], tolerance));
      }
    }, skip: projected.contains(name) && projector == null ? 'needs the projector: see projectorFor' : null);
  }

  test('the projected sets give the projector what the files hold', () {
    final lines = FakeProjector(), areas = FakeProjector();
    readShapefile(fixtureParts('lines-utm'), MapLimits.desktop, projector: lines);
    expect(lines.raw, hasLength(12));
    expect(lines.raw.take(4), [388719.34910859977, 0.0, 399848.53843212157, 11054.377663747462]);
    readShapefile(fixtureParts('polygons-state-plane'), MapLimits.desktop, projector: areas);
    expect(areas.raw, hasLength(40));
    expect(areas.raw.take(2), [2178617.6836047038, 243749.73469683167]);
  });

  for (final name in ['survey.kml', 'survey.kmz']) {
    test(name, () {
      final features = name.endsWith('z')
          ? readKmz(name, fixture(name), MapLimits.desktop)
          : readKml(name, fixture(name), MapLimits.desktop);
      expectWhole(features);
      List<String> values(int field) => [for (var f = 0; f < features.length; f++) features.values.valueOf(f, field)];
      expect([for (final field in features.fields) field.name], ['Name', 'Folder', 'reading']);
      expect(values(0), ['Marker', 'Transect', 'Zone', 'Two markers']);
      expect(values(1), [
        for (final layer in ['A', 'A', 'B', 'B']) 'Synthetic ocean survey / Layer $layer',
      ]);
      expect(values(2), ['12', '', '', '']);
      expect(
        [for (var f = 0; f < 4; f++) features.kindOf(f)],
        [MapFeatureKind.point, MapFeatureKind.line, MapFeatureKind.polygon, MapFeatureKind.point],
      );
      expect(features.featureParts, [0, 1, 2, 4, 6]);
      expect(boundsOf(features), [-30, 0, -28, 2]);
      expect(features.styles, [(line: 0xFF448822, width: 3.0, fill: 0x66448822)]);
      expect(features.styleOf, [0, 0, 0, -1]);
      final note = features.notes.single;
      expect((note.note, note.count, note.names.single), (MapNote.networkLinks, 1, 'example.invalid'));
    });
  }

  test('overlay.kmz: no features, and the overlay noted', () {
    final features = readKmz('overlay.kmz', fixture('overlay.kmz'), MapLimits.desktop);
    expect(features.length, 0);
    expect([for (final note in features.notes) (note.note, note.count)], [(MapNote.groundOverlays, 1)]);
  });

  test('malformed.kml is refused whole', () {
    expect(
      () => readKml('malformed.kml', fixture('malformed.kml'), MapLimits.desktop),
      refuses(MapFileProblem.damaged, 'malformed.kml has XML that can’t be read.'),
    );
  });
}
