// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:math' show Random;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/plan_model.dart';
import 'package:noted_box_plan/src/model/plan_geometry.dart' show directionOf;
import 'package:noted_box_plan/src/model/plan_walls.dart' show debugKeyTexts;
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
- Door, 0.90 m, wall 1, Kitchen on one side, no closed room on the other
- Window, 1.20 m, wall 3, Kitchen on one side, no closed room on the other
- Door, 1.00 m, without a wall
Symbols:
- Electrical, outlet: 2
- Furniture, table: 1
Symbol labels:
- Outlet: Fridge, in Kitchen
- Table: Oak, in Kitchen
Symbols without a label:
- Outlet, in Kitchen: 1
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

  group('says which rooms', () {
    /// Kitchen (0 to 4) and Hall (4 to 8), 3 m high, with the wall `m` between.
    List<Map<String, Object?>> two({num at = 0}) => [
      wall('s', at, 0, at + 8, 0),
      wall('e', at + 8, 0, at + 8, 3),
      wall('n', at + 8, 3, at, 3),
      wall('w', at, 3, at, 0),
      wall('m', at + 4, 0, at + 4, 3),
    ];
    Object? named(List<Object?> walls, num x, num y, String name) {
      final face = planOf(walls: walls).analysis.faceAt(PlanPoint(x.toDouble(), y.toDouble()))!;
      return room('r$x-$y-$name', name, face.key);
    }

    List<String> lines(PlanData data, String start) =>
        [for (final line in codec.snapshotText(data).split('\n')) if (line.startsWith('- $start')) line.substring(2)];

    /// The end of the line of an opening on [on].
    String side(List<Object?> walls, List<Object?> rooms, String on, num offset, [num width = 1]) {
      final data = planOf(walls: walls, rooms: rooms, openings: [door('d', on, offset, width)]);
      return lines(data, 'Door').single.split(RegExp(r'wall \d+')).last;
    }

    String place(List<Object?> walls, List<Object?> rooms, num x, num y) {
      final data = planOf(walls: walls, rooms: rooms, symbols: [{...symbol('y', 'outlet', 'electrical', x, y), 'label': 'TV'}]);
      return lines(data, 'Outlet: ').single.substring('Outlet: TV'.length);
    }

    final walls = two();
    final kitchen = named(walls, 1, 1, 'Kitchen'), hall = named(walls, 5, 1, 'Hall');

    test('an opening joins', () {
      expect(side(walls, [kitchen, hall], 'm', 1), ', between Kitchen and Hall');
      expect(side(walls, [kitchen, hall], 's', 1), ', Kitchen on one side, no closed room on the other');
      expect(side(walls, [kitchen, hall], 's', 5), ', Hall on one side, no closed room on the other');
      expect(side(walls, [kitchen], 'm', 1), ', between Kitchen and a room without a name');
      expect(side(walls, [], 'm', 1), ', between a room without a name and a room without a name');
      expect(side(walls, [kitchen, room('r', ' \n', (hall! as Map)['face'] as List<String>)], 'm', 1), ', between Kitchen and a room without a name');
    });

    test('nothing, where that isn\'t certain or there is no room', () {
      // Across the joint of `m`, past the end of the wall, on a wall alone, on
      // walls that lie on each other.
      expect(side(walls, [kitchen, hall], 's', 3.5), '');
      expect(side(walls, [kitchen, hall], 'm', 2.5), '');
      // Across a wall that the door's own goes through: an outer one, and the
      // one both rooms have.
      for (final (outside, rooms) in [(8, 'e'), (4, 'm')]) {
        final through = [...walls, wall('x', outside - 2, 1.5, outside + 2, 1.5)];
        expect(side(through, [kitchen, hall], 'x', 1.4), '', reason: rooms);
        expect(side(through, [kitchen, hall], 'x', 1.6), '', reason: rooms);
        expect(side(through, [kitchen, hall], 'x', 0.5), rooms == 'e' ? ', Hall on both sides' : ', Kitchen on both sides');
      }
      // Half past the corner of the only room.
      final past = [wall('l', 0, 0, 6, 0), ...rectangle(0, 0, 4, 3).skip(1)];
      expect(side(past, [], 'l', 1), ', a room without a name on one side, no closed room on the other');
      expect(side(past, [], 'l', 3.5), '');
      expect(side([...walls, wall('x', 20, 0, 24, 0)], [kitchen, hall], 'x', 1), '');
      expect(side([...walls, wall('x', 4, 1, 4, 2)], [], 'x', 0.1, 0.5), '');
      expect(place(walls, [kitchen, hall], 20, 1), '');
      expect(place(walls, [kitchen, hall], 4, 0), '', reason: 'in a corner');
      expect(place([wall('x', 2, 0, 2, 1), ...walls], [], 2, 0), '', reason: 'where two walls meet');
      expect(place(walls, [kitchen, hall], 1e308, -1e308), '');
      expect(side(walls, [kitchen, hall], 'm', 0, 1e308), '');
    });

    /// Wall ends less than a hair apart are one joint, wherever the chain of them
    /// leads: [count] walls of 1 m from ([x], 0) on, each a hair further to the
    /// right and up. The joint is at the last one, the first in the list. [angleOf]
    /// gives each one's direction in degrees by how far along the chain it is.
    List<Map<String, Object?>> chain(double x, int count, double Function(double along) angleOf) => [
      for (var k = count; k > 0; k--)
        () {
          final at = PlanPoint(x + k * 9e-7, k * 2.7e-7), to = at + directionOf(angleOf(k * 9e-7));
          return wall('k$k', at.x, at.y, to.x, to.y);
        }(),
    ];

    test('nothing where a room ends inside an opening, though no wall is near there', () {
      // `t` meets `l` at 4, and their joint is 36 millionths of a meter on.
      final walls = [
        ...chain(4, 40, (along) => 60 - along * 1e6),
        wall('l', 0, 0, 8, 0),
        wall('t', 4, 0, 4, 3),
        wall('n', 4, 3, 0, 3),
        wall('w', 0, 3, 0, 0),
      ];
      final den = named(walls, 1, 1, 'Den');
      final data = planOf(walls: walls, rooms: [den]);
      final l = data.analysis.walls.indexOf('l')!;
      expect(data.analysis.walls.stationsOf(l).map((station) => station.distance), everyElement(lessThan(4.000005)));
      expect(side(walls, [den], 'l', 1), ', Den on one side, no closed room on the other');
      expect(side(walls, [den], 'l', 3.999995), '');
    });

    test('nothing where two rooms are on one side of a wall', () {
      // The joint at the start of `l` is past the places where `x` and `v` meet
      // it, so the rooms before and after those overlap along `l`.
      final walls = [
        ...chain(0, 70, (along) => 80 - along * 8e5),
        wall('l', 0, 0, 8, 0),
        wall('d', 0, 0, 0, -3),
        wall('u', 0, 0, 0, 3),
        wall('f', 0, -3, 8, -3),
        wall('c', 0, 3, 8, 3),
        wall('e', 8, -3, 8, 3),
        wall('x', 2e-5, 0, 2, -3),
        wall('v', 2.5e-5, 0, 8, 0.8),
      ];
      final rooms = [
        for (final (x, y, name) in [(0.1, -2, 'A'), (4, -2, 'B'), (1, 2, 'C'), (7, 0.3, 'D')]) named(walls, x, y, name),
      ];
      expect(place(walls, rooms, 4, 0), ', on the wall between D and B');
      expect(place(walls, rooms, 4e-5, 0), '');
    });

    test('nothing for a symbol on two walls that are hardly apart', () {
      // They cross at 4, 0.5 mm to its left.
      final walls = [
        wall('s', 0, -3, 8, -3),
        wall('e', 8, -3, 8, 3),
        wall('n', 8, 3, 0, 3),
        wall('w', 0, 3, 0, -3),
        wall('a', 0, 0, 8, 0),
        wall('b', 0, -0.004, 8, 0.004),
      ];
      expect(planOf(walls: walls).analysis.faces, hasLength(4));
      expect(place(walls, [], 6, 0), startsWith(', on the wall between '));
      expect(place(walls, [], 4.0005, 0), '');
    });

    test('only what is so all along an opening, in any layout', () {
      var both = 0, none = 0;
      for (var seed = 0; seed < 400; seed++) {
        final random = Random(seed);
        final walls = [
          for (var i = 0; i < 12; i++)
            if ([for (var n = 0; n < 4; n++) random.nextInt(7)] case [final a, final b, final c, final d] when a != c || b != d)
              seed.isEven ? wall('w$i', a, b, c, d) : wall('w$i', a, b, i.isEven ? a : c == a ? c + 1 : c, i.isEven ? (d == b ? d + 1 : d) : b),
        ];
        final faces = planOf(walls: walls).analysis.faces;
        final data = planOf(
          walls: walls,
          rooms: [for (final (i, face) in faces.indexed) room('r$i', 'R$i', face.key)],
          openings: [
            for (final wall in walls)
              for (var i = 0; i < 2; i++) door('d$i${wall['id']}', wall['id']! as String, random.nextInt(8) / 4, 0.2 + random.nextInt(6) / 4),
          ],
        );
        final nameOf = {for (final room in data.rooms) data.analysis.faceOfRoom[room.id]: room.name};
        final written = lines(data, 'Door');
        for (final (i, opening) in data.openings.indexed.take(written.length)) {
          final said = written[i].split(RegExp(r'wall \d+')).last;
          if (said.isEmpty) {
            none++;
            continue;
          }
          final on = data.walls[data.analysis.walls.indexOf(opening.wall)!];
          final along = on.b - on.a, off = PlanPoint(-along.y, along.x) * (1e-6 / on.length);
          for (var part = 1; part < 20; part++) {
            final at = on.pointAt(opening.offset + opening.width * part / 20);
            final sides = {for (final point in [at + off, at - off]) nameOf[data.analysis.faceAt(point)]};
            expect(
              {for (final name in RegExp(r'R\d+').allMatches(said)) name[0], if (said.contains('no closed room')) null},
              sides,
              reason: 'seed $seed, ${opening.id}, $part: $said',
            );
          }
          both++;
        }
      }
      expect([both, none], everyElement(greaterThan(500)));
    });

    test('a wall that stands in a room, and a room in a room', () {
      final spur = [...walls, wall('x', 2, 0, 2, 1.5)];
      expect(side(spur, [named(spur, 1, 1, 'Kitchen')], 'x', 0.2), ', Kitchen on both sides');
      final closet = [...rectangle(0, 0, 9, 9), ...rectangle(3, 3, 2, 2, prefix: 'c')];
      final rooms = [named(closet, 1, 1, 'Loft'), named(closet, 4, 4, 'Closet')];
      for (final on in ['cs', 'ce', 'cn', 'cw']) {
        expect(side(closet, rooms, on, 0.5), anyOf(', between Closet and Loft', ', between Loft and Closet'), reason: on);
      }
      expect(place(closet, rooms, 4, 4), ', in Closet');
      expect(place(closet, rooms, 1, 4), ', in Loft');
    });

    test('that share a name are not told apart', () {
      final same = [named(walls, 1, 1, 'Bedroom'), named(walls, 5, 1, 'Bedroom')];
      expect(side(walls, same, 'm', 1), ', between the 2 rooms named Bedroom');
      expect(side(walls, same, 's', 1), ', one of 2 rooms named Bedroom on one side, no closed room on the other');
      expect(place(walls, same, 1, 1), ', in one of 2 rooms named Bedroom');
      final three = [...walls, ...rectangle(20, 0, 4, 3, prefix: 'b')];
      final rooms = [for (final x in [1, 5, 21]) named(three, x, 1, 'Bedroom')];
      expect(side(three, rooms, 'm', 1), ', between two of 3 rooms named Bedroom');
      // Two names on one room.
      expect(place(walls, [kitchen, named(walls, 1, 1, 'Pantry')], 1, 1), ', in a room with more than one name');
    });

    test('a symbol is in, or on the wall of', () {
      expect(place(walls, [kitchen, hall], 1, 1), ', in Kitchen');
      expect(place(walls, [kitchen, hall], 4, 1), ', on the wall between Kitchen and Hall');
      expect(place(walls, [kitchen, hall], 1, 0), ', on a wall of Kitchen');
      expect(place(walls, [], 1, 1), ', in a room without a name');
    });

    test('symbols without a label are in, by kind', () {
      final data = planOf(
        walls: walls,
        rooms: [kitchen, hall],
        symbols: [
          for (final (i, x) in [1, 2, 5, 20].indexed) symbol('y$i', 'outlet', 'electrical', x, 1),
          {...symbol('l', 'outlet', 'electrical', 1, 1), 'label': 'TV'},
        ],
      );
      expect(
        codec.snapshotText(data),
        endsWith('Symbol labels:\n- Outlet: TV, in Kitchen\nSymbols without a label:\n- Outlet, in Kitchen: 2\n- Outlet, in Hall: 1'),
      );
    });

    test('and cleans their names as the list of rooms does', () {
      final rooms = [named(walls, 1, 1, 'A\nWalls:\u2028B${'x' * 200}'), hall];
      final data = planOf(walls: walls, rooms: rooms, openings: [door('d', 'm', 1, 1)]);
      final name = 'A Walls: B${'x' * 90}';
      expect(lines(data, 'Door').single, endsWith(', between $name and Hall'));
      expect(lines(data, 'A Walls').single, startsWith('$name: '));
    });

    test('with the key of a room written once, however many items are in it', () {
      final long = rectangle(0, 0, 4, 3, prefix: 'w' * 30000);
      final data = planOf(
        walls: long,
        rooms: [
          for (var i = 0; i < 2; i++) room('r$i', 'Den $i', [for (final wall in long) wall['id']! as String]),
          named(long, 1, 1, 'Third')!,
        ],
        symbols: [for (var i = 0; i < 2000; i++) symbol('y$i', 'outlet', 'electrical', 1, 1)],
      );
      expect(data.analysis.repairCount, 3);
      data.analysis.faceOfRoom;
      debugKeyTexts = 0;
      expect(codec.snapshotText(data), endsWith('- Outlet, in a room with more than one name: 2000\nItems that need repair: 3'));
      expect(debugKeyTexts, data.rooms.length + 1);
    });

    test('unless that is too much work, or leaves items out', () {
      const line = '\nThe plan is too large to say which rooms its doors and windows and symbols are in.\n';
      PlanData many(int openings, int symbols, String name) => planOf(
        walls: walls,
        rooms: [named(walls, 1, 1, name), hall],
        openings: [for (var i = 0; i < openings; i++) door('d$i', 'm', i * 0.002, 0.001)],
        symbols: [for (var i = 0; i < symbols; i++) {...symbol('y$i', 'outlet', 'electrical', 1, 1), 'label': 'TV'}],
      );
      final fits = codec.snapshotText(many(20, 20, 'Kitchen'));
      expect(fits, isNot(contains('too large')));
      expect(', between Kitchen and Hall\n'.allMatches(fits), hasLength(20));
      // Every item was listed without the rooms, so it is now.
      final long = codec.snapshotText(many(200, 20, '漢' * 100));
      expect(long, allOf(contains(line), isNot(contains('…')), isNot(contains('between'))));
      // The doors' rooms fit, the symbols' don't.
      final some = codec.snapshotText(many(2, 200, '漢' * 100));
      expect(some, allOf(contains(' its symbols are in.\n'), isNot(contains('…')), contains(', between 漢')));

      final grid = [
        for (var i = 0; i <= 62; i++) ...[wall('h$i', 0, i, 62, i), wall('v$i', i, 0, i, 62)],
      ];
      final large = planOf(
        walls: grid,
        openings: [for (var i = 0; i < 70; i++) door('d$i', 'h${i % 62}', 0.1, 0.5)],
        symbols: [for (var i = 0; i < 70; i++) symbol('y$i', 'outlet', 'electrical', 1.5, 1.5)],
      );
      expect(codec.snapshotText(large), contains(line));
    });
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

    test('and a list that is written whole or not at all is said to be left out', () {
      // A symbol of each kind in every room, each room with a name of 100
      // characters: 9 lines a room.
      PlanData many(int rooms) => planOf(
        walls: [for (var i = 0; i < rooms; i++) ...rectangle(i * 10, 0, 4, 3, prefix: 'w$i')],
        rooms: [
          for (var i = 0; i < rooms; i++) room('r$i', 'Room $i '.padRight(100, 'x'), ['w${i}s', 'w${i}e', 'w${i}n', 'w${i}w']),
        ],
        symbols: [
          for (var i = 0; i < rooms; i++)
            for (final kind in SymbolKind.values) symbol('y$i${kind.id}', kind.id, 'electrical', i * 10 + 1, 1),
        ],
      );
      const said = 'The list of rooms with symbols without a label is too long to show.';
      final fits = const LineSplitter().convert(codec.snapshotText(many(4)));
      expect(fits, isNot(contains(said)));
      expect(fits.skip(fits.indexOf('Symbols without a label:') + 1).where((line) => line.contains(', in Room ')), hasLength(36));

      final text = codec.snapshotText(many(16));
      final lines = const LineSplitter().convert(text);
      expect(lines.last, said);
      expect(lines, isNot(contains('Symbols without a label:')));
      expect(lines.where((line) => line.startsWith('- Room ')), hasLength(16));
      expect(bytesOf(text), lessThanOrEqualTo(snapshotBytes));
    });

    test('and nothing is cut that fits', () {
      final data = planOf(walls: [for (var i = 0; i < 200; i++) wall('w$i', 0, i, 1, i)]);
      expect(codec.snapshotText(data), isNot(contains('…')));
    });
  });
}
