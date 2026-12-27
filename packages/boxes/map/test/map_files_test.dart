// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

import 'reader_support.dart';

List<MapFileInfo> named(List<String> names, [int length = 100]) => [
  for (final name in names) (name: name, length: length),
];

void main() {
  group('what was picked', () {
    List<MapFileGroup> group(List<String> names) => groupMapFiles(named(names), MapLimits.desktop);

    test('parts with one name, compared without case, are one shapefile', () {
      final groups = group(['a.kml', 'Roads.SHP', 'parcels.v2.dbf', 'roads.dbf', 'b.KMZ', 'Parcels.V2.shp', 'c.zip']);
      expect(
        [
          for (final g in groups)
            if (g is SingleMapFile) (g.kind, g.index),
        ],
        [(SingleMapFileKind.kml, 0), (SingleMapFileKind.kmz, 4), (SingleMapFileKind.zip, 6)],
      );
      final sets = groups.whereType<ShapefileGroup>().toList();
      expect([for (final set in sets) (set.name, set.member)], [('Roads', 'Roads'), ('Parcels.V2', 'Parcels.V2')]);
      expect(sets.first.parts, {ShapefilePart.shp: 1, ShapefilePart.dbf: 3});
      expect(sets.last.parts, {ShapefilePart.dbf: 2, ShapefilePart.shp: 5});
    });

    test('companions are ignored', () {
      final names = [
        'a.shp',
        'a.shp.xml',
        'a.SBN',
        'a.sbx',
        'a.qix',
        'a.cst',
        '._a.shp',
        '.DS_Store',
        'a.prj',
        'a.cpg',
        'a.shx',
      ];
      final set = group(names).single as ShapefileGroup;
      expect(set.parts, {ShapefilePart.shp: 0, ShapefilePart.prj: 8, ShapefilePart.cpg: 9, ShapefilePart.shx: 10});
    });

    test('what isn’t whole or clear is refused, with the file', () {
      final cases = <String, (List<String>, String)>{
        'a part without a .shp': (['b.kml', 'a.dbf'], 'a.dbf is part of a shapefile whose a.shp isn’t there.'),
        'two files for one part': (['a.shp', 'a.dbf', 'A.DBF'], 'A.DBF is there twice: a shapefile has one .dbf.'),
        'a loose .prj beside its zip': (['a.zip', 'A.prj'], 'A.prj is loose beside a.zip.'),
        'a whole shapefile beside its zip': (['a.shp', 'a.dbf', 'a.zip'], 'a.shp is loose beside a.zip.'),
        'another type': (['a.shp', 'notes.txt'], 'notes.txt isn’t a file a map reads'),
        'no type': (['shp'], 'shp isn’t a file a map reads'),
        'companions alone': (['a.sbn'], 'a.sbn has no map in it'),
        'nothing': ([], 'The selection has no map in it'),
      };
      for (final MapEntry(key: name, value: (names, text)) in cases.entries) {
        expect(() => group(names), refuses(MapFileProblem.unsupported, text), reason: name);
      }
    });

    test('lengths and the number of layers are checked before anything is read', () {
      const limits = MapLimits.phone;
      for (final (name, most) in [
        ('a.kml', limits.kmlBytes),
        ('a.kmz', limits.zipBytes),
        ('a.zip', limits.zipBytes),
        ('a.shp', limits.shpBytes), //
        ('a.dbf', limits.dbfBytes), ('a.prj', MapLimits.prjBytes), ('a.cpg', MapLimits.cpgBytes),
      ]) {
        List<MapFileInfo> files(int length) => [
          if (name.compareTo('a.k') < 0 || name == 'a.prj') (name: 'a.shp', length: 1),
          (name: name, length: length),
        ];
        groupMapFiles(files(most), limits);
        expect(
          () => groupMapFiles(files(most + 1), limits),
          refuses(MapFileProblem.tooLarge, '$name is'),
          reason: name,
        );
      }
      expect(
        () =>
            groupMapFiles([(name: 'Parcels.shp', length: 1), (name: 'Parcels.shx', length: 100 + 8 * 412000)], limits),
        refuses(MapFileProblem.tooLarge, 'Parcels.shp has 412,000 features. A layer holds 200,000.'),
      );
      expect(group([for (var i = 0; i < 20; i++) '$i.kml']), hasLength(20));
      expect(
        () => group([for (var i = 0; i < 21; i++) '$i.kml']),
        refuses(MapFileProblem.tooLarge, 'has 21 layers. A map holds 20.'),
      );
    });
  });

  group('what a zip holds', () {
    ZipLayers group(List<String> names) => groupZipEntries('a.zip', named(names), MapLimits.desktop);

    test('several shapefiles, in folders, and what belongs to none', () {
      final layers = group([
        'readme.txt',
        'data/',
        'data/Roads.shp',
        'data/roads.dbf',
        'old/roads.shp',
        r'win\lots.shp',
        r'win\lots.dbf',
        'data/zones.dbf', //
        'data/roads.shp.xml',
      ]);
      expect(
        [for (final set in layers.shapefiles) (set.name, set.member)],
        [('Roads', 'data/Roads'), ('roads', 'old/roads'), ('lots', r'win\lots')],
      );
      expect(
        [for (final set in layers.shapefiles) set.parts.values],
        [
          [2, 3],
          [4],
          [5, 6],
        ],
      );
      expect(layers.leftOut, ['zones.dbf']);
    });

    test('macOS’s folder and names that leave the zip are never used', () {
      const outside = [
        '__MACOSX/a.shp',
        'x/__MACOSX/a.shp',
        '../a.shp',
        'x/../../a.shp',
        '/a.shp',
        r'..\a.shp',
        r'C:\a.shp',
        'c:a.shp',
        r'\\host\a.shp',
        'x/._a.shp',
      ];
      expect(group(['in.shp', ...outside]).shapefiles.single.member, 'in');
      expect(() => group(outside), refuses(MapFileProblem.unsupported, 'a.zip has no shapefile in it.'));
    });

    test('two entries for one part are refused', () {
      for (final names in [
        ['a.shp', 'a.shp'],
        ['a.shp', 'A.SHP'],
        ['x/a.dbf', 'x/a.shp', r'x\a.dbf'],
      ]) {
        expect(() => group(names), refuses(MapFileProblem.unsupported, 'is there twice'), reason: '$names');
      }
    });

    test('a refusal names a part without its folders, and nothing that reorders text', () {
      final folder = 'a' * 120;
      expect(
        () => group(['$folder/x.shp', '$folder/x.dbf', '$folder/x.DBF']),
        throwsA(isA<MapFileException>().having((e) => e.message, 'message', startsWith('x.DBF is there twice'))),
      );
      expect(
        () => groupMapFiles([(name: 'a\u202Eb.dbf', length: 10)], MapLimits.desktop),
        refuses(MapFileProblem.unsupported, 'whose a\uFFFDb.shp isn’t there.'),
      );
    });

    test('caps: each part, all together, layers and entries', () {
      const limits = MapLimits.phone;
      expect(
        () => groupZipEntries('a.zip', named(['a.shp'], limits.shpBytes + 1), limits),
        refuses(MapFileProblem.tooLarge, 'a.shp is'),
      );
      final four = named(['a.shp', 'b.shp', 'c.shp', 'd.shp'], limits.shpBytes);
      expect(
        () => groupZipEntries('a.zip', four, limits),
        refuses(MapFileProblem.tooLarge, 'a.zip unpacks to more than the 96 MB'),
      );
      expect(groupZipEntries('a.zip', four.sublist(1), limits).shapefiles, hasLength(3));
      expect(() => group([for (var i = 0; i < 21; i++) '$i.shp']), refuses(MapFileProblem.tooLarge, 'has 21 layers'));
      expect(
        () => group([for (var i = 0; i < 2001; i++) '$i.txt']),
        refuses(MapFileProblem.tooLarge, 'more than 2,000 files'),
      );
    });
  });

  group('a zip of shapefiles', () {
    (String, Uint8List) entry(String name) => (name, fixture(name));

    test('each is read by its member, as its files would be', () {
      final zip = ShapefileZip(
        'all.zip',
        buildZip([
          for (final part in ['shp', 'shx', 'dbf', 'cpg', 'prj']) ...[
            entry('points-wgs84.$part'),
            if (part != 'prj') ('more/lines.$part', fixture('missing-prj.$part')),
          ],
        ]),
        MapLimits.desktop,
      );
      final points = zip.read('points-wgs84');
      expect(points.prj, fixture('points-wgs84.prj'));
      expect(
        describe(readShapefile(points.parts, MapLimits.desktop, projector: null)),
        describe(readShapefile(fixtureParts('points-wgs84'), MapLimits.desktop, projector: null)),
      );
      final lines = zip.read('more/lines');
      expect((lines.prj, lines.parts.name), (null, 'lines'));
      expect(() => zip.read('gone'), refuses(MapFileProblem.damaged, 'no shapefile named gone'));
    });

    test('a bomb, an entry that lies about its size, and what isn’t a zip, are refused', () {
      final bomb = ('a.shp', Uint8List(1 << 22));
      expect(
        () => ShapefileZip('b.zip', buildZip([bomb]), smallLimits()),
        refuses(MapFileProblem.tooLarge, 'a.shp is 4 MB'),
      );
      final lying = ShapefileZip('b.zip', buildZip([bomb], claimed: 100), smallLimits());
      expect(() => lying.read('a'), refuses(MapFileProblem.damaged, 'b.zip can’t be read.'));
      expect(
        () => ShapefileZip('b.zip', Uint8List(100), smallLimits()),
        refuses(MapFileProblem.damaged, 'b.zip can’t be read.'),
      );
      expect(
        () => ShapefileZip('b.zip', Uint8List(100), smallLimits(zipBytes: 99)),
        refuses(MapFileProblem.tooLarge, 'b.zip is'),
      );
    });

    test('a stored table doesn’t keep the zip in memory', () {
      final bytes = buildZip([
        for (final part in ['shp', 'dbf']) entry('points-wgs84.$part'),
      ], deflate: false);
      final parts = ShapefileZip('a.zip', bytes, MapLimits.desktop).read('points-wgs84').parts;
      final features = readShapefile(parts, MapLimits.desktop, projector: null);
      bytes.fillRange(0, bytes.length, 0);
      expect(features.values.valueOf(2, 0), 'empty');
    });
  });
}
