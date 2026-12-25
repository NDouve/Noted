// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// One number of a shapefile wrong at a time. Each is refused whole, with the
// part and what is wrong.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

import 'reader_support.dart';

void main() {
  // Two polygons, the first with a hole. The first record's shape is at 108: its
  // number of parts at 144, of points at 148, its part offsets at 152.
  final shapes = [
    partsShape(5, [square(0, 0, 9), square(2, 2)]),
    partsShape(5, [square(20, 0)]),
  ];
  final shp = buildShp(5, shapes), shx = buildShx(5, shapes), dbf = textTable(['one', 'two']);
  final second = 108 + shapes.first.length;

  void refused(ShapefileParts parts, String text) =>
      expect(() => readShapefile(parts, MapLimits.desktop, projector: null), refuses(MapFileProblem.damaged, text));

  test('the set is sound to begin with', () {
    expectWhole(readShapefile(partsOf(shp, shx: shx, dbf: dbf), MapLimits.desktop, projector: null));
  });

  const little = Endian.little;
  final damage = <String, (void Function(ByteData), String)>{
    'the file code': ((d) => d.setInt32(0, 9995), 'isn’t part of a shapefile'),
    'the version': ((d) => d.setInt32(28, 1001, little), 'isn’t part of a shapefile'),
    'the length, more than there is': ((d) => d.setInt32(24, 1 << 30), 'cut short'),
    'the length, less than there is': ((d) => d.setInt32(24, 50), 'longer than its header'),
    'the length, negative': ((d) => d.setInt32(24, -1), 'longer than its header'),
    'the type, unknown': ((d) => d.setInt32(32, 7, little), 'a kind of shape there isn’t'),
    'the type, another': ((d) => d.setInt32(32, 3, little), 'it isn’t the kind of shape the file holds'),
    'a record number': ((d) => d.setInt32(100, 2), '(1): its number is wrong'),
    'the second record number': ((d) => d.setInt32(second, 1), '(2): its number is wrong'),
    'a record length of zero': ((d) => d.setInt32(104, 0), 'its length is wrong'),
    'a record length, negative': ((d) => d.setInt32(104, -4), 'its length is wrong'),
    'a record length past the end': ((d) => d.setInt32(104, 0x7FFFFFFF), 'its length is wrong'),
    'a record length into the next record': (
      (d) => d.setInt32(104, shapes.first.length ~/ 2 + 8),
      'its length is wrong',
    ),
    'a record type': ((d) => d.setInt32(108, 1, little), 'it isn’t the kind of shape the file holds'),
    'a null shape with a body': ((d) => d.setInt32(108, 0, little), 'its length is wrong'),
    'the parts, negative': ((d) => d.setInt32(144, -1, little), 'its number of parts is wrong'),
    'the parts, none for its points': ((d) => d.setInt32(144, 0, little), 'its number of parts is wrong'),
    'the parts, more than its points': ((d) => d.setInt32(144, 11, little), 'its number of parts is wrong'),
    'the parts, 2^31 - 1': ((d) => d.setInt32(144, 0x7FFFFFFF, little), 'its number of parts is wrong'),
    'the parts, one too few': ((d) => d.setInt32(144, 1, little), 'its length is wrong'),
    'the points, negative': ((d) => d.setInt32(148, -1, little), 'its number of points is wrong'),
    'the points, past the end': ((d) => d.setInt32(148, 0x7FFFFFFF, little), 'its number of points is wrong'),
    'the points, one too few': ((d) => d.setInt32(148, 9, little), 'its length is wrong'),
    'the first part, not at the first point': ((d) => d.setInt32(152, 1, little), 'don’t start at its first point'),
    'a part, negative': ((d) => d.setInt32(156, -1, little), 'its parts aren’t in order'),
    'a part, past the end': ((d) => d.setInt32(156, 10, little), 'its parts aren’t in order'),
    'a part, the same as the one before': ((d) => d.setInt32(156, 0, little), 'its parts aren’t in order'),
    'NaN': ((d) => d.setFloat64(160, double.nan, little), 'a coordinate that isn’t a number'),
    'infinity': ((d) => d.setFloat64(168, double.infinity, little), 'a coordinate that isn’t a number'),
    '"no data" for a coordinate': ((d) => d.setFloat64(160, -2e38, little), 'a coordinate that isn’t a number'),
  };
  for (final MapEntry(key: name, value: (edit, text)) in damage.entries) {
    test('.shp: $name', () => refused(partsOf(changed(shp, edit)), text));
  }

  test('.shp: parts in the wrong order', () {
    final three = [square(0, 0), square(2, 2), square(4, 4)];
    refused(
      partsOf(
        buildShp(5, [
          partsShape(5, three, starts: [0, 10, 5]),
        ]),
      ),
      'its parts aren’t in order',
    );
  });

  test('.shp: cut anywhere, its header saying so or not', () {
    for (var length = 0; length < shp.length; length++) {
      final cut = Uint8List.fromList(Uint8List.sublistView(shp, 0, length));
      refused(partsOf(cut), 'Parcels.shp');
      if (length < 100 || length.isOdd || length == 100 || length == second) continue;
      refused(partsOf(changed(cut, (d) => d.setInt32(24, length ~/ 2))), 'has a damaged shape');
    }
  });

  final index = <String, (void Function(ByteData), String)>{
    'the file code': ((d) => d.setInt32(0, 0), 'isn’t part of a shapefile'),
    'the length': ((d) => d.setInt32(24, 1000), 'is cut short'),
    'the type': ((d) => d.setInt32(32, 3, little), 'is for another kind of shape'),
    'an offset': ((d) => d.setInt32(108, 51), 'doesn’t agree'),
    'an offset, negative': ((d) => d.setInt32(108, -50), 'doesn’t agree'),
    'a length': ((d) => d.setInt32(112, 2), 'doesn’t agree'),
  };
  for (final MapEntry(key: name, value: (edit, text)) in index.entries) {
    test('.shx: $name', () => refused(partsOf(shp, shx: changed(shx, edit)), 'Parcels.shx $text'));
  }

  test('.shx: an entry too few, too many, or cut', () {
    refused(partsOf(shp, shx: buildShx(5, shapes.sublist(0, 1))), 'Parcels.shx doesn’t agree');
    refused(partsOf(shp, shx: buildShx(5, [...shapes, nullShape])), 'Parcels.shx doesn’t agree');
    final cut = changed(Uint8List.fromList(Uint8List.sublistView(shx, 0, 112)), (d) => d.setInt32(24, 56));
    refused(partsOf(shp, shx: cut), 'ends in the middle of an entry');
  });

  test('.dbf: another number of rows than the index has, from the headers alone', () {
    expect(
      () => readShapefileHead(partsOf(shp, shx: shx, dbf: textTable(['one'])), MapLimits.desktop),
      refuses(MapFileProblem.damaged, 'Parcels.dbf has 1 rows for the 2 shapes of Parcels.shp.'),
    );
  });

  test('.dbf: another number of rows than shapes', () {
    for (final rows in [
      ['one'],
      ['one', 'two', 'three'],
    ]) {
      refused(partsOf(shp, dbf: textTable(rows)), 'rows for the 2 shapes of Parcels.shp');
      refused(partsOf(shp, shx: shx, dbf: textTable(rows)), 'rows for the 2 shapes of Parcels.shp');
    }
  });
}
