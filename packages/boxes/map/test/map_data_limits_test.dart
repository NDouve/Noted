// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

import 'map_data_support.dart';

void main() {
  List<Object?> layers(int count) => [for (var i = 0; i < count; i++) layer('l$i')];
  List<Object?> pins(int count) => [for (var i = 0; i < count; i++) pin('p$i')];

  /// A map of exactly [bytes] bytes.
  MapData sized(int bytes) {
    MapData filled(int length) => mapOf(layers: [layer('a')], pins: [pin('p')], more: {'later': 'x' * length});
    return filled(bytes - filled(0).encodedBytes);
  }

  test('the numbers', () {
    expect((MapDataLimits.layers, MapDataLimits.pins, MapDataLimits.nameLength), (20, 500, 200));
    expect(MapDataLimits.encodedBytes, 1048576);
    expect((MapDataLimits.summaryFields, MapDataLimits.summaryFieldLength), (64, 60));
  });

  test('20 layers, all of an add or none', () {
    final data = mapOf(layers: layers(18));
    expect(after(data, (c) => c.addLayers([newLayer('x'), newLayer('y')])).layers, hasLength(20));
    final refused = expectRefused(
      data,
      MapRefusalReason.tooManyLayers,
      (c) => c.addLayers([newLayer('x'), newLayer('y'), newLayer('z')]),
    );
    expect((refused.isOverCap, refused.message), (false, 'A map holds 20 layers.'));
    // Entries that can't be used count.
    expectRefused(
      mapOf(layers: [...layers(19), 5]),
      MapRefusalReason.tooManyLayers,
      (c) => c.addLayers([newLayer('x')]),
    );
  });

  test('500 pins', () {
    expect(after(mapOf(pins: pins(499)), (c) => c.addPin(1, 1)).pins, hasLength(500));
    expectRefused(mapOf(pins: pins(500)), MapRefusalReason.tooManyPins, (c) => c.addPin(1, 1));
  });

  test('1 MiB of data, to the byte', () {
    const most = MapDataLimits.encodedBytes;
    final data = sized(most - 1);
    expect(after(data, (c) => c.renamePin('p', 'Gates')).encodedBytes, most);
    expectRefused(data, MapRefusalReason.tooLarge, (c) => c.renamePin('p', 'Gates!'));
    expectRefused(data, MapRefusalReason.tooLarge, (c) => c.addPin(1, 1));
  });

  test('embedded files don\'t count', () {
    final big = 'A' * (2 * MapDataLimits.encodedBytes);
    final data = mapOf(
      layers: [
        layer(
          'a',
          more: {
            'files': {'shp': embeddedRef('h', big)},
          },
        ),
        // Nor those of an entry this version can't use.
        {
          'files': {'shp': embeddedRef('h', big)},
        },
      ],
    );
    expect(data.encodedBytes, lessThan(1000));
    expect(data.totalBytes, data.encodedBytes + 2 * big.length);
    expect(data.overCap, isNull);
    expect(after(data, (c) => c.addPin(1, 1)).pins, hasLength(1));
  });

  test('a move to the folder may take the data over 1 MiB, and nothing else then', () {
    MapData filled(int length) => mapOf(
      layers: [
        layer(
          'a',
          more: {
            'files': {'shp': embeddedRef('h', 'A' * 5000), 'cpg': embeddedRef('c', 'QQ==')},
          },
        ),
      ],
      more: {'later': 'x' * length},
    );
    final data = filled(MapDataLimits.encodedBytes - filled(0).encodedBytes);
    expect((data.encodedBytes, data.overCap), (MapDataLimits.encodedBytes, null));
    final MapFilePlace folder = (file: '${'f' * 64}.shp', data: null);
    final moved = after(data, (c) => c.storeFiles({'h': folder, 'c': folder}));
    expect(moved.overCap, MapRefusalReason.tooLarge);
    // Of a small file the name is longer than its bytes.
    final small = after(data, (c) => c.storeFiles({'c': folder}));
    expect(small.totalBytes, greaterThan(data.totalBytes));
    expect(after(small, (c) => c.storeFiles({'h': folder})).overCap, MapRefusalReason.tooLarge);
    expectRefused(moved, MapRefusalReason.tooLarge, (c) => c.storeFiles({'h': (file: null, data: 'A' * 5000)}));
    expectRefused(
      moved,
      MapRefusalReason.tooLarge,
      (c) => c.storeFiles({'h': (file: null, data: 'A' * 5000), 'c': (file: 'c.cpg', data: null)}),
    );
    expectRefused(moved, MapRefusalReason.tooLarge, (c) => c.addPin(1, 1));
  });

  group('a stored map over a cap', () {
    final maps = {
      MapRefusalReason.tooManyLayers: () => mapOf(layers: layers(22), pins: [pin('p')]),
      MapRefusalReason.tooManyPins: () => mapOf(layers: layers(2), pins: [...pins(501), pin('p')]),
      MapRefusalReason.tooLarge: () =>
          mapOf(layers: layers(2), pins: [pin('p')], more: {'later': 'x' * MapDataLimits.encodedBytes}),
    };
    for (final MapEntry(key: cap, value: make) in maps.entries) {
      test('takes only edits that make it smaller: ${cap.name}', () {
        final data = make();
        expect(data.overCap, cap);
        for (final run in <MapOutcome Function(MapCommands)>[
          (c) => c.addPin(1, 1),
          (c) => c.addLayers([newLayer('x')]),
          (c) => c.renamePin('p', 'Gate 2'),
          (c) => c.renamePin('p', 'Gats'),
          (c) => c.moveLayerUp('l0'),
          (c) => c.showLayer('l0', visible: false),
          (c) => c.setTitle('x'),
          (c) => c.setImagery(on: true),
        ]) {
          final refused = expectRefused(data, cap, run);
          expect(refused.isOverCap, isTrue);
          expect(
            refused.message,
            allOf(startsWith('This map is over a limit. '), endsWith(' Delete something first.')),
          );
        }
        expect(after(data, (c) => c.renamePin('p', 'G')).overCap, cap);
        expect(after(data, (c) => c.removeLayer('l0')).layers, hasLength(data.layers.length - 1));
        expect(after(data, (c) => c.deletePin('p')).pins, hasLength(data.pins.length - 1));
      });
    }

    test('is shown up to the caps, and decoded whole', () {
      final data = mapOf(layers: [5, ...layers(22)], pins: pins(502));
      expect((data.layers.length, data.pins.length), (22, 502));
      expect((data.shownLayers.length, data.shownPins.length), (20, 500));
      expect(data.shownLayers.first.id, 'l0');
      expect(encoded(reread(data)), encoded(data));
    });

    test('lets its embedded files move to the folder, not the other way', () {
      final data = mapOf(
        layers: [
          layer(
            'a',
            more: {
              'files': {'shp': embeddedRef('h', 'A' * 5000)},
            },
          ),
          ...layers(20),
        ],
      );
      final moved = after(data, (c) => c.storeFiles({'h': (file: 'h.shp', data: null)}));
      expect(moved.encodedBytes, greaterThan(data.encodedBytes));
      expectRefused(moved, MapRefusalReason.tooManyLayers, (c) => c.storeFiles({'h': (file: null, data: 'A' * 5000)}));
    });
  });
}
