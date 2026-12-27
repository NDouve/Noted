// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What an import reads of each fixture, and what it says about it.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

import 'reader_support.dart';

final Map<String, Object?> expected =
    (jsonDecode(utf8.decode(fixture('expected-bounds.json'))) as Map<String, Object?>)['fixtures']!
        as Map<String, Object?>;

MapReadLayer readFixture(String name, {bool prj = true}) =>
    readShapefileImport(fixtureParts(name), prj ? fixture('$name.prj') : null, MapLimits.desktop);

void expectBounds(MapBounds? bounds, Object? stated) {
  final [west, south, east, north] = (stated! as List<Object?>).cast<num>();
  expect(bounds!.west, closeTo(west, 1e-7));
  expect(bounds.south, closeTo(south, 1e-7));
  expect(bounds.east, closeTo(east, 1e-7));
  expect(bounds.north, closeTo(north, 1e-7));
}

void main() {
  test('a shapefile with a .prj is placed, its features counted by kind', () {
    for (final (name, points, lines, areas) in [
      ('points-wgs84', 2, 0, 0),
      ('lines-utm', 0, 2, 0),
      ('polygons-state-plane', 0, 0, 2),
    ]) {
      final layer = readFixture(name), summary = layer.summary;
      expect((layer.name, layer.file, layer.format), (name, '$name.shp', MapLayerFormat.shapefile));
      expect(layer.system!.from, MapSystemSource.prj);
      expect(
        (summary.features, summary.points, summary.lines, summary.polygons, summary.empty),
        (3, points, lines, areas, 1),
      );
      expectBounds(summary.bounds, (expected[name]! as Map)['boundsWGS84']);
      expect(summary.fields, isNotEmpty);
      expect(layer.unplaced, isNull);
    }
    expect(readFixture('polygons-state-plane').treatedAsWgs84, isTrue);
    expect(readFixture('points-wgs84').treatedAsWgs84, isFalse);
  });

  test('one without keeps the file\'s coordinates, and has no bounds until it is placed', () {
    final layer = readFixture('missing-prj', prj: false);
    expect(layer.system, isNull);
    expect(layer.summary.bounds, isNull);
    final xy = layer.unplaced!;
    final before = Float64List.fromList(xy);
    final degrees = findMapCrs('EPSG:4326')!.crs;
    expectBounds(placedBounds(layer.file, xy, degrees), (expected['missing-prj']! as Map)['ifExplicitEPSG4326']);
    expect(xy, before, reason: 'another system can be tried');
    expect(
      () => placedBounds(layer.file, Float64List.fromList([500, 40]), degrees),
      refuses(MapFileProblem.damaged, 'missing-prj.shp has a coordinate'),
    );
  });

  test('KML and KMZ: the name, the counts and the bounds', () {
    for (final isKmz in [false, true]) {
      final file = isKmz ? 'survey.kmz' : 'survey.kml';
      final layer = readKmlImport(file, fixture(file), MapLimits.desktop, isKmz: isKmz);
      expect((layer.name, layer.file), ('survey', file));
      expect(layer.format, isKmz ? MapLayerFormat.kmz : MapLayerFormat.kml);
      expect(layer.system!.from, MapSystemSource.file);
      expectBounds(layer.summary.bounds, [-30, 0, -28, 2]);
      // Three points, two of them one feature.
      expect((layer.summary.points, layer.summary.lines, layer.summary.polygons), (2, 1, 1));
      expect(layer.summary.notes, contains('networkLinks'));
    }
  });

  test('a KMZ with only an overlay is a layer without features that says so', () {
    final layer = readKmlImport('overlay.kmz', fixture('overlay.kmz'), MapLimits.desktop, isKmz: true);
    final report = MapImportText.report(layer);
    expect(report.lines.first, 'No features.');
    expect(report.lines, contains('1 ground overlay is not shown.'));
    expect(layer.summary.bounds, isNull);
  });

  test('a .prj with a byte order mark is read', () {
    final prj = Uint8List.fromList([0xEF, 0xBB, 0xBF, ...fixture('points-wgs84.prj')]);
    expect(readPrj('a.prj', prj).datum, MapDatum.wgs84);
  });

  test('a .prj over its cap isn\'t parsed', () {
    expect(() => readPrj('a.prj', Uint8List(MapLimits.prjBytes + 1)), refuses(MapFileProblem.tooLarge, 'a.prj is '));
  });

  test('a zip gives each of its shapefiles, and names what is left over by its own name', () {
    final zip = buildZip([
      for (final part in ['shp', 'shx', 'dbf', 'prj']) ('data/roads.$part', fixture('lines-utm.$part')),
      ('data/extra.dbf', fixture('lines-utm.dbf')),
    ]);
    final (:layers, :leftOut) = readZipImport('d.zip', zip, MapLimits.desktop);
    expect((layers.single.name, layers.single.member), ('roads', 'data/roads'));
    expect(leftOut, ['extra.dbf']);
  });

  test('a left-over part’s own name is cut, not the folders before it', () {
    final folder = 'a' * 120;
    final zip = buildZip([
      for (final part in ['shp', 'shx', 'dbf']) ('roads.$part', fixture('lines-utm.$part')),
      ('$folder/extra.dbf', fixture('lines-utm.dbf')),
    ]);
    expect(readZipImport('d.zip', zip, MapLimits.desktop).leftOut, ['extra.dbf']);
  });

  group('the report', () {
    MapReadLayer layer({
      MapSummary? summary,
      MapLayerSystem? system = const MapLayerSystem.file(),
      List<MapNoteCount> notes = const [],
    }) => MapReadLayer(
      name: 'Parcels',
      file: 'Parcels.shp',
      format: MapLayerFormat.shapefile,
      system: system,
      summary: summary ?? MapSummary(features: 1, points: 1),
      notes: notes,
    );

    test('a layer: kinds, fields, system and bounds', () {
      final report = MapImportText.report(
        layer(
          system: const MapLayerSystem.prj('NAD83 / Zone'),
          summary: MapSummary(
            features: 1006,
            points: 1,
            lines: 2,
            polygons: 1000,
            empty: 3,
            bounds: MapBounds.tryOf(-77, 40, -76.5, 41),
            fields: [for (var i = 1; i <= 10; i++) (name: 'F$i', type: MapFieldType.text)],
          ),
        ),
      );
      expect(report.name, 'Parcels');
      expect(report.lines, [
        '1,006 features: 1 point, 2 lines, 1,000 areas, 3 without a shape.',
        'Fields: F1, F2, F3, F4, F5, F6, F7, F8, and 2 more.',
        'Coordinates: NAD83 / Zone, from the .prj file.',
        'Longitude -77.00000 to -76.50000, latitude 40.00000 to 41.00000.',
      ]);
    });

    test('every note has words, with the count and what it names', () {
      const said = {
        MapNote.zValues: 'Heights (Z values) are left out.',
        MapNote.mValues: 'Measures (M values) are left out.',
        MapNote.noIndex: 'There is no .shx index, so the .shp was read in order.',
        MapNote.noFields: 'There is no .dbf table, so the features have no fields.',
        MapNote.deletedRows: '2 features are marked as deleted and left out.',
        MapNote.groundOverlays: '2 ground overlays are not shown.',
        MapNote.otherOverlays: '2 screen or photo overlays are not shown.',
        MapNote.networkLinks: '2 network links are not fetched: x.',
        MapNote.icons: 'Icons aren’t loaded: points are drawn as dots.',
        MapNote.models: '2 3D models are not shown.',
        MapNote.tracks: '2 tracks are not shown.',
        MapNote.tours: '2 tours are not shown.',
        MapNote.regions: 'Regions are ignored: everything is shown at every zoom.',
        MapNote.binaryFields: '2 fields are left out, holding data that isn’t text: x.',
      };
      expect(said.keys, unorderedEquals(MapNote.values));
      for (final note in MapNote.values) {
        final names = note == MapNote.networkLinks || note == MapNote.binaryFields ? ['x'] : const <String>[];
        expect(MapImportText.leftOut((note: note, count: 2, names: names)), said[note]);
      }
      expect(MapImportText.leftOut((note: MapNote.tracks, count: 1, names: const [])), '1 track is not shown.');
    });

    test('a name from a file is cut, and can\'t reorder or break a line', () {
      final line = MapImportText.leftOut((note: MapNote.networkLinks, count: 1, names: ['a\u202Eb\nc', 'x' * 500]));
      expect(line, contains('a\uFFFDb\uFFFDc, '));
      expect(line.length, lessThan(200));
    });
  });
}
