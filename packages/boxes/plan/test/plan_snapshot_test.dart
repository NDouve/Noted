// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/plan_model.dart';
import 'package:noted_core/noted_core.dart' show AiText;

import 'plan_test_support.dart';

void main() {
  int bytesOf(String text) => utf8.encode(text).length;

  test('everything a plan holds, in order', () {
    final data = planOf(
      walls: [...rectangle(0, 0, 4, 3), wall('x', 9, 9, 9.001, 9), 5],
      openings: [door('d', 's', 1, 0.9), window('v', 'n', 1, 1.2), door('g', 'gone', 0, 1)],
      rooms: [
        room('r1', 'Kitchen', ['e', 'n', 'w', 's']),
        room('r2', 'Attic', ['q']),
      ],
      symbols: [
        {...symbol('y1', 'table', 'furniture', 1, 1), 'label': 'Oak'},
        symbol('y2', 'outlet', 'electrical', 1, 1),
        {...symbol('y3', 'outlet', 'electrical', 1, 2), 'label': 'Fridge'},
      ],
      pins: [pin('p', 1.234, 5.678)],
      more: {
        'scaled': true,
        'layers': {
          'plumbing': {'visible': false, 'locked': true},
          'furniture': {'locked': true},
        },
      },
    );
    expect(codec.snapshotText(data), '''
Floor plan
Units: metric. Scaled.
Rooms (centerline area, perimeter):
- Kitchen: 12.00 m², 14.00 m
Names without a room:
- Attic (not in a closed room)
Walls:
- 1: 4.00 m
- 2: 3.00 m
- 3: 4.00 m
- 4: 3.00 m
- 5: 0.00 m
Doors and windows:
- Door, 0.90 m, wall 1
- Window, 1.20 m, wall 3
- Door, 1.00 m, without a wall
Symbols:
- Electrical, outlet: 2
- Furniture, table: 1
Symbol labels:
- Outlet: Fridge
- Table: Oak
Layer plumbing: hidden, locked
Layer furniture: locked
Pins: 1
Items that need repair: 3''');
    expect((codec.aiExposure(data) as AiText).text, codec.snapshotText(data));
    expect(codec.snapshotText(reread(data)), codec.snapshotText(data));
  });

  test('an empty plan, and one without a scale', () {
    expect(codec.snapshotText(codec.create()), 'Floor plan\nUnits: metric. Unscaled.');
    final data = planOf(walls: rectangle(0, 0, 4, 3), more: {'units': 'imperial'});
    expect(codec.snapshotText(data), startsWith('Floor plan\nUnits: imperial. Unscaled.\nWalls:\n- 1: 13.12\n'));
  });

  test('has no id, address or coordinate, and no name of the image', () {
    final data = planOf(
      walls: [wall('wall-id', 11.111, 45.6, 33.333, 45.6)],
      openings: [door('opening-id', 'wall-id', 7.777, 1)],
      rooms: [
        room('room-id', 'Attic', ['wall-id'], 44.444, 55.555),
      ],
      symbols: [symbol('symbol-id', 'bed', 'furniture', 66.666, 77.123)],
      pins: [pin('pin-id', 88.888, 99.999)],
      more: {
        'image': tracing(file: {'name': 'secret.png'}, more: {'at': [22.123, 33.456]}),
        'later': 'unknown',
      },
    );
    final text = codec.snapshotText(data);
    for (final secret in [
      '-id', 'noted:', '0123456789abcdef', 'secret', 'unknown', 'png', 'abab', '22.1', '33.4', //
      '11.1', '45.6', '33.3', '7.7', '44.4', '55.5', '66.6', '77.1', '88.8', '99.9',
    ]) {
      expect(text, isNot(contains(secret)));
    }
  });

  test('the image is said to be there, and hidden or locked', () {
    String lineOf(Map<String, Object?> image) => codec.snapshotText(planOf(more: {'image': image})).split('\n')[2];
    expect(lineOf(tracing()), 'Tracing image');
    expect(lineOf(tracing(more: {'locked': true})), 'Tracing image: locked');
    expect(lineOf(tracing(more: {'locked': true, 'visible': false})), 'Tracing image: hidden, locked');
    final unreadable = codec.snapshotText(planOf(more: {'image': <String, Object?>{}}));
    expect(unreadable, endsWith('Tracing image\nItems that need repair: 1'));
  });

  test('a huge wall has a text in every unit and display', () {
    for (final units in PlanUnits.values) {
      for (final feetInches in [false, true]) {
        for (final far in [1e200, 1e308]) {
          final data = planOf(
            walls: [wall('a', -far, 0, far, 0)],
            openings: [window('o', 'a', 0, far)],
            more: {
              'units': units.name,
              'scaled': true,
              'display': {'feetInches': feetInches},
            },
          );
          expect(codec.snapshotText(data), contains('Walls:\n- 1: '));
        }
      }
    }
  });

  test('a stored name with line ends or too long can\'t add a line', () {
    final data = planOf(
      rooms: [
        room('r', 'A\nPins: 5\r\u2028\u2029\u0085\u0000B', ['q']),
        room('l', 'x' * 5000, ['q2']),
        room('e', ' \n', ['q3']),
      ],
      symbols: [
        {...symbol('y', 'bed', 'furniture', 0, 0), 'label': 'C\nWalls:'},
      ],
    );
    final lines = const LineSplitter().convert(codec.snapshotText(data));
    expect(lines, hasLength(2 + 4 + 2 + 2));
    expect(lines, contains('- A Pins: 5     B (not in a closed room)'));
    expect(lines, contains('- ${'x' * 100} (not in a closed room)'));
    expect(lines, contains('- Room without a name (not in a closed room)'));
    expect(lines, contains('- Bed: C Walls:'));
  });

  group('is at most 16 KB', () {
    /// 250 rooms from 1,000 walls, every list full
    /// and every text as long as it gets in bytes.
    PlanData full({required bool assigned}) {
      final long = '漢' * 100;
      final keys = <List<String>>[];
      final walls = <Map<String, Object?>>[];
      for (var i = 0; i < 250; i++) {
        walls.addAll(rectangle(i * 100, 0, 90.5, 80.25, prefix: 'w$i'));
        keys.add(['w${i}s', 'w${i}e', 'w${i}n', 'w${i}w']);
      }
      return planOf(
        walls: walls,
        openings: [for (final wall in walls) door('o${wall['id']}', wall['id']! as String, 1, 0.9)],
        rooms: [
          for (var i = 0; i < 500; i++) room('r$i', long, assigned && i < 250 ? keys[i] : ['none$i']),
        ],
        symbols: [
          for (var i = 0; i < 2000; i++)
            {
              ...symbol(
                'y$i',
                SymbolKind.values[i % 9].id,
                const ['electrical', 'plumbing', 'furniture'][i ~/ 9 % 3],
                1,
                1,
              ),
              'label': long,
            },
        ],
        pins: [for (var i = 0; i < 200; i++) pin('p$i', 1, 1)],
        more: {
          'units': 'imperial',
          'scaled': true,
          'display': {'decimals': 4},
          'layers': {
            for (final layer in PlanLayer.values) layer.name: {'visible': false, 'locked': true},
          },
        },
      );
    }

    for (final assigned in [true, false]) {
      test('with every list full, names ${assigned ? 'on rooms and not' : 'on no room'}', () {
        final data = full(assigned: assigned);
        expect(data.analysis.problems, isEmpty);
        expect(data.analysis.faceOfRoom, hasLength(assigned ? 250 : 0));
        final text = codec.snapshotText(data);
        expect(bytesOf(text), lessThanOrEqualTo(snapshotBytes));
        expect(bytesOf(text), greaterThan(snapshotBytes ~/ 2));
        final lines = const LineSplitter().convert(text);
        // Each list that is cut says how much is left out, and counts right.
        final wholes = {
          'Rooms (centerline area, perimeter):': assigned ? 250 : 0,
          'Names without a room:': assigned ? 250 : 500,
          'Walls:': 1000,
          'Doors and windows:': 1000,
          'Symbols:': 27,
          'Symbol labels:': 2000,
        };
        for (final MapEntry(key: title, value: whole) in wholes.entries) {
          final at = lines.indexOf(title);
          if (whole == 0) {
            expect(at, -1);
            continue;
          }
          final items = lines.skip(at + 1).takeWhile((line) => line.startsWith('- ')).length;
          final next = lines[at + 1 + items];
          final more = RegExp(r'^… and ([\d,]+) more$').firstMatch(next);
          expect(items + (more == null ? 0 : int.parse(more[1]!.replaceAll(',', ''))), whole, reason: title);
        }
        expect(lines.last, 'Pins: 200');
        expect(lines, contains('Layer structure: hidden, locked'));
      });
    }

    test('and nothing is cut that fits', () {
      final data = planOf(walls: [for (var i = 0; i < 200; i++) wall('w$i', 0, i, 1, i)]);
      expect(codec.snapshotText(data), isNot(contains('…')));
    });
  });
}
