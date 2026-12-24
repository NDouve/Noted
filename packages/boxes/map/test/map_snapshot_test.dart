// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_core/noted_core.dart' show AiText;

import 'map_data_support.dart';

void main() {
  int bytesOf(String text) => utf8.encode(text).length;

  test('everything a map holds, in order', () {
    final data = mapOf(
      layers: [
        layer('a', name: 'Parcels'),
        {
          ...kmlLayer('k'),
          'visible': false,
          'summary': {
            'features': 1200,
            'points': 1,
            'lines': 1199,
            'bounds': [-50, -50, 50, 50],
            'fieldCount': 70,
            'fields': [
              {'name': 'Folder', 'type': 'text'},
            ],
          },
        },
        {
          ...kmlLayer('z'),
          'format': 'kmz',
          'files': {'kmz': fileRef('z', 'kmz')},
        },
        5,
      ],
      pins: [pin('p', -9.1234567, 20.5), pin('q', -0.00000001, 0, '')],
      more: {
        'title': 'Site',
        'units': 'imperial',
        'imagery': {'on': true},
      },
    );
    expect(codec.snapshotText(data), '''
Map: Site
Units: imperial. Imagery: on.
Bounds of what is shown: west -10.000000, south 0.000000, east 0.000000, north 20.500000
Layers:
- Parcels; shapefile; shown; 3 features (2 polygons, 1 without a shape); system NAD83 / Test; west -10.000000, south 20.000000, east -9.500000, north 20.250000; fields: LABEL
- KML k; KML; hidden; 1,200 features (1 point, 1,199 lines); system WGS84; west -50.000000, south -50.000000, east 50.000000, north 50.000000; fields: Folder, … and 69 more
- KML z; KMZ; shown; 0 features; system WGS84
Pins:
- Gate: longitude -9.123457, latitude 20.500000
- Pin without a name: longitude 0.000000, latitude 0.000000
Entries that need repair: 1''');
    expect((codec.aiExposure(data) as AiText).text, codec.snapshotText(data));
    expect(codec.snapshotText(reread(data)), codec.snapshotText(data));
  });

  test('an empty map', () {
    expect(codec.snapshotText(codec.create()), 'Map\nUnits: metric. Imagery: off.');
  });

  test('has no id, file name, hash or address', () {
    final data = mapOf(
      layers: [
        layer(
          'layer-id',
          name: 'Lots',
          more: {
            'files': {'zip': fileRef('secret-hash', 'zip')},
            'member': 'secret-member',
            'crs': userSystem('EPSG:2272'),
            'label': 'secret-label',
          },
        ),
        {
          'id': 'bad-id',
          'name': 'secret-bad',
          'files': {'shp': fileRef('secret')},
        },
      ],
      pins: [
        {...pin('pin-id'), 'href': pageLink, 'title': 'secret-title'},
      ],
      more: {'later': 'secret-later'},
    );
    final text = codec.snapshotText(data);
    for (final secret in ['-id', 'secret', 'Source', 'noted:', '0123456789abcdef', 'EPSG', '.zip']) {
      expect(text, isNot(contains(secret)));
    }
  });

  test('a stored text with line ends, half characters or too long can\'t add a line', () {
    final long = '${'x' * 199}\u{1f600}${'y' * 5000}';
    final data = codec.decode({
      'title': 'A\nPins:\u0000\u0085\u2028\u2029B',
      'layers': [
        layer(
          'a',
          name: '\ud800a\udc00\r\nLayers:',
          more: {
            'crs': {'from': 'prj', 'name': 'S\n- x'},
            'summary': {
              'fields': [
                {'name': 'F\n- y'},
                {'name': '\n'},
              ],
            },
          },
        ),
        layer('b', name: long, more: {'summary': null}),
      ],
      'pins': [pin('p', 0, 0, '\u{1f600}\tok\udfff')],
    }, 1);
    final text = codec.snapshotText(data);
    final lines = text.split('\n');
    expect(lines, hasLength(8));
    expect(lines[0], 'Map: A Pins:    B');
    expect(lines[4], startsWith('- \ufffda\ufffd  Layers:; shapefile; '));
    expect(lines[4], endsWith('; system S - x; fields: F - y, field without a name'));
    expect(lines[5], startsWith('- ${'x' * 199}; shapefile'));
    expect(lines[7], startsWith('- \u{1f600} ok\ufffd: '));
    expect(utf8.decode(utf8.encode(text)), text);
    expect(text, isNot(matches(RegExp('[\u0000-\u0009\u000b-\u001f\u007f-\u009f\u2028\u2029]'))));
  });

  group('is at most 16 KiB', () {
    /// [layers] layers and [pins] pins, every text as long as it gets in bytes.
    MapData full({required int layers, required int pins}) {
      final long = '漢' * 200;
      return mapOf(
        layers: [
          for (var i = 0; i < layers; i++)
            layer(
              'l$i',
              name: long,
              more: {
                'crs': {'from': 'prj', 'name': long},
                'summary': {
                  'features': 9007199254740991,
                  'points': 9007199254740991,
                  'lines': 9007199254740991,
                  'polygons': 9007199254740991,
                  'empty': 9007199254740991,
                  'bounds': [-179.123456, -89.123456, 179.123456, 89.123456],
                  'fieldCount': 255,
                  'fields': [
                    for (var f = 0; f < 64; f++) {'name': '漢' * 60, 'type': 'text'},
                  ],
                },
              },
            ),
          5,
        ],
        pins: [for (var i = 0; i < pins; i++) pin('p$i', -179.123456, -89.123456, long)],
        more: {'title': long, 'units': 'imperial'},
      );
    }

    for (final (layers, pins) in [(20, 500), (1, 500), (20, 0), (0, 500), (3000, 3000)]) {
      test('with $layers layers and $pins pins, and says what is left out', () {
        final text = codec.snapshotText(full(layers: layers, pins: pins));
        expect(bytesOf(text), lessThanOrEqualTo(16 * 1024));
        final lines = const LineSplitter().convert(text);
        for (final (title, whole) in [('Layers:', layers), ('Pins:', pins)]) {
          final at = lines.indexOf(title);
          expect(at >= 0, whole > 0);
          if (whole == 0) continue;
          final items = lines.skip(at + 1).takeWhile((line) => line.startsWith('- ')).length;
          final more = RegExp(r'^… and (\d{1,3}(?:,\d{3})*) more$').firstMatch(lines[at + 1 + items]);
          expect(items, greaterThan(0));
          expect(items + (more == null ? 0 : int.parse(more[1]!.replaceAll(',', ''))), whole, reason: title);
        }
        for (final line in lines.where((line) => line.contains('; fields: '))) {
          final names = line.split('; fields: ').last.split(', ');
          final more = RegExp(r'^… and (\d+) more$').firstMatch(names.last)!;
          expect(names.length - 1 + int.parse(more[1]!), 255);
        }
        expect(lines.last, 'Entries that need repair: 1');
      });
    }

    test('and a full map of ordinary names has every layer in it', () {
      final data = mapOf(
        layers: [for (var i = 0; i < 20; i++) layer('l$i')],
        pins: [for (var i = 0; i < 60; i++) pin('p$i')],
      );
      expect(codec.snapshotText(data), isNot(contains('…')));
    });
  });
}
