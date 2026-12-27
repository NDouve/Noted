// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Random damage to the fixtures: a reader gives a whole result or its own
// refusal, nothing else.

import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

import 'reader_support.dart';

const int seed = 20261224;
const int rounds = 4000;

/// [bytes] with one to four bytes changed, often to a value at an edge, or cut.
Uint8List damage(Uint8List bytes, Random random) {
  if (random.nextInt(5) == 0) return Uint8List.fromList(Uint8List.sublistView(bytes, 0, random.nextInt(bytes.length)));
  final copy = Uint8List.fromList(bytes);
  for (var i = random.nextInt(4); i >= 0; i--) {
    copy[random.nextInt(copy.length)] = switch (random.nextInt(6)) {
      0 => 0,
      1 => 0xFF,
      2 => 0x7F,
      3 => 0x80,
      _ => random.nextInt(256),
    };
  }
  return copy;
}

/// Reads damaged copies. Some must be refused and some must be read, or the
/// rounds show nothing. [read] states the bytes it was given, which bound what
/// the result can hold.
void fuzz(String name, (MapFeatures, int) Function(Random) read) {
  test(name, () {
    final random = Random(seed);
    var refused = 0, whole = 0;
    for (var round = 0; round < rounds; round++) {
      try {
        final (features, bytes) = read(random);
        whole++;
        expectWhole(features);
        // A vertex takes sixteen bytes of a shapefile and four characters of a
        // KML; closing a ring can add one to each.
        expect(features.vertexCount, lessThanOrEqualTo(bytes));
      } on MapFileException catch (e) {
        refused++;
        expect(e.reason, endsWith('.'));
      } on Object catch (e, stack) {
        fail('seed $seed, round $round: $e\n$stack');
      }
    }
    expect(refused, greaterThan(rounds ~/ 20));
    expect(whole, greaterThan(0));
  });
}

void main() {
  for (final name in ['points-wgs84', 'lines-utm', 'polygons-state-plane', 'missing-prj']) {
    final parts = fixtureParts(name);
    fuzz('$name.*', (random) {
      Uint8List maybe(Uint8List bytes, bool hit) => hit ? damage(bytes, random) : bytes;
      final target = random.nextInt(5);
      // Without its index and table, more damage to a .shp gets past them.
      final alone = random.nextBool();
      final ShapefileParts damaged = (
        name: name,
        shp: maybe(parts.shp, target < 2),
        shx: alone ? null : maybe(parts.shx!, target == 2),
        dbf: alone && target < 2 ? null : maybe(parts.dbf!, target == 3 || target == 2),
        cpg: maybe(parts.cpg!, target == 4),
      );
      final projector = name.contains('-wgs84') || name == 'missing-prj' ? null : FakeProjector();
      return (readShapefile(damaged, MapLimits.desktop, projector: projector), damaged.shp.length);
    });
  }

  final kml = fixture('survey.kml');
  fuzz('survey.kml', (random) => (readKml('a.kml', damage(kml, random), MapLimits.desktop), kml.length));

  // Damage inside the entry almost always fails its checksum, so half of the
  // rounds damage the KML first.
  final kmz = fixture('survey.kmz');
  fuzz('survey.kmz', (random) {
    final bytes = random.nextBool() ? damage(kmz, random) : buildZip([('doc.kml', damage(kml, random))]);
    return (readKmz('a.kmz', bytes, MapLimits.desktop), kml.length);
  });

  final zip = buildZip([
    for (final part in ['shp', 'shx', 'dbf', 'cpg', 'prj']) ('a.$part', fixture('points-wgs84.$part')),
  ], deflate: false);
  fuzz('a zip of a shapefile', (random) {
    final opened = ShapefileZip('a.zip', damage(zip, random), MapLimits.desktop);
    final parts = opened.read(opened.layers.shapefiles.first.member).parts;
    return (readShapefile(parts, MapLimits.desktop, projector: null), zip.length);
  });
}
