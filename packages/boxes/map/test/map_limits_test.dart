// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_core/foreign_files.dart' show ImportException;

void main() {
  test('the caps are those of the design', () {
    const mib = 1024 * 1024;
    List<int> caps(MapLimits l) => [
      ...[
        l.shpBytes,
        l.dbfBytes,
        l.kmlBytes,
        l.zipBytes,
        l.unzippedBytes,
        l.heldBytes,
        l.allHeldBytes,
      ].map((n) => n ~/ mib),
      ...[l.features, l.mapFeatures, l.vertices, l.mapVertices],
    ];
    expect(caps(MapLimits.desktop), [100, 128, 50, 128, 256, 384, 512, 200000, 300000, 3000000, 4000000]);
    expect(caps(MapLimits.phone), [32, 48, 16, 64, 96, 96, 128, 200000, 300000, 1000000, 1500000]);
    expect(
      [
        MapLimits.fields,
        MapLimits.shxBytes,
        MapLimits.prjBytes,
        MapLimits.cpgBytes,
        MapLimits.zipEntries,
        MapLimits.xmlDepth,
      ],
      [255, 2 * mib, 64 * 1024, 1024, 2000, 64],
    );
    expect(
      [MapLimits.layers, MapLimits.pins, MapLimits.nameLength, MapLimits.valueLength, MapLimits.encodedBytes],
      [20, 500, 200, 10000, mib],
    );
    expect([MapLimits.summaryFields, MapLimits.summaryFieldLength], [64, 60]);
  });

  test('a refusal is a sentence a user can read', () {
    expect(
      MapFileException.tooManyFeatures('Parcels.shp', 412000, 200000).message,
      'Parcels.shp has 412,000 features. A layer holds 200,000.',
    );
    // One byte over reads as more than the cap.
    expect(
      MapFileException.tooManyBytes('a.kml', 50 * 1024 * 1024 + 1, 50 * 1024 * 1024).message,
      'a.kml is 51 MB. The most this device reads is 50 MB.',
    );
    final zip = MapFileException.of('a.zip', const ImportException('is encrypted and can’t be imported'));
    expect((zip.message, zip.problem), ('a.zip is encrypted and can’t be imported.', MapFileProblem.unsupported));
  });

  test('a file’s name is shown on one line, in one direction, and not too long', () {
    expect(shownFileName('a\nb\u202Egnp.shp\uD800'), 'a\uFFFDb\uFFFDgnp.shp\uFFFD');
    expect(shownFileName('x' * 500), hasLength(100));
  });

  test('text is cut before a character, not in it', () {
    expect(cutText('a😀b', 2), 'a');
    expect(cutText('a😀b', 3), 'a😀');
    expect(wellFormed('a😀b'), 'a😀b');
    expect(wellFormed('\uDE00a\uD83D'), '\uFFFDa\uFFFD');
  });
}
