// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/plan_model.dart';
import 'package:noted_box_plan/src/model/plan_geometry.dart' show debugIdComparisons, leastRotation;

import 'plan_test_support.dart';

const List<String> square = ['e', 'n', 'w', 's'];

PlanFace? faceWith(PlanData data, List<String> key) => data.analysis.walls.faceOf(key);

List<String> keysOf(PlanData data) => [for (final face in data.analysis.faces) face.key.join(' ')]..sort();

/// The rectangle s, e, n, w with its name on it.
PlanData named({List<Object?> walls = const [], List<Object?> openings = const [], num width = 4, num height = 3}) {
  final data = planOf(walls: [...rectangle(0, 0, width, height), ...walls], openings: openings);
  return changed(data, edit(data).nameRoom(const PlanPoint(0.3, 0.3), 'Kitchen')).data;
}

String? nameAt(PlanData data, double x, double y) {
  final face = data.analysis.walls.faceAt(PlanPoint(x, y));
  if (face == null) return null;
  final rooms = data.analysis.faceOfRoom.entries.where((entry) => identical(entry.value, face));
  return rooms.isEmpty ? null : (data[rooms.single.key]! as PlanRoom).name;
}

void main() {
  group('the first rotation of a key', () {
    /// By trying each start.
    List<String> simple(List<String> ids) {
      List<String> from(int start) => [...ids.skip(start), ...ids.take(start)];
      bool isBefore(List<String> a, List<String> b) {
        for (var i = 0; i < a.length; i++) {
          if (a[i] != b[i]) return a[i].compareTo(b[i]) < 0;
        }
        return false;
      }

      var best = ids;
      for (var start = 1; start < ids.length; start++) {
        if (isBefore(from(start), best)) best = from(start);
      }
      return best;
    }

    test('is the one a simple search finds', () {
      final random = math.Random(1);
      for (var i = 0; i < 5000; i++) {
        final letters = 1 + random.nextInt(3);
        var ids = [for (var n = random.nextInt(12); n > 0; n--) 'abc'[random.nextInt(letters)]];
        // Lists that repeat themselves are where a search goes wrong.
        if (random.nextBool()) ids = [...ids, ...ids, ...ids];
        expect(leastRotation(ids), simple(ids), reason: '$ids');
      }
    });

    test('takes no more than three comparisons an id', () {
      const count = 20000;
      for (final (what, face) in [
        ('one id', List.filled(count, 'a')),
        ('one id and another', [...List.filled(count - 1, 'a'), 'b']),
        ('the lowest last', [...List.filled(count - 1, 'b'), 'a']),
        ('two in turn', [for (var i = 0; i < count; i++) i.isEven ? 'a' : 'b']),
        ('falling', [for (var i = 0; i < count; i++) '${count * 2 - i}']),
      ]) {
        debugIdComparisons = 0;
        planOf(rooms: [room('r', 'A', face)]);
        expect(debugIdComparisons, inInclusiveRange(1, 3 * count), reason: what);
      }
    });
  });

  group('faces', () {
    test('a key is counter-clockwise from its least rotation, however the walls run', () {
      final data = planOf(walls: rectangle(0, 0, 4, 3));
      expect(data.analysis.faces.single.key, ['e', 'n', 'w', 's']);
      final turned = planOf(
        walls: [wall('w', 0, 0, 0, 3), wall('n', 0, 3, 4, 3), wall('s', 4, 0, 0, 0), wall('e', 4, 0, 4, 3)],
      );
      expect(turned.analysis.faces.single.key, ['e', 'n', 'w', 's']);
      expect(turned.analysis.faces.single.area, near(12));
    });

    test('walls that cross and run on close a room, and their ends are spurs', () {
      final data = planOf(
        walls: [wall('a', -1, 0, 5, 0), wall('b', 4, -1, 4, 4), wall('c', 5, 3, -1, 3), wall('d', 0, 4, 0, -1)],
      );
      final face = data.analysis.faces.single;
      expect(face.key, ['a', 'b', 'c', 'd']);
      expect((face.area, face.perimeter), (12, 14));
      expect(data.analysis.walls.crossingCount, 4);
    });

    test('a T-joint splits a room, and neither half has its key', () {
      final data = planOf(walls: [...rectangle(0, 0, 4, 3), wall('m', 1, 0, 1, 3)]);
      expect(keysOf(data), ['e n m s', 'm n w s']);
      expect(data.analysis.walls.faceAt(const PlanPoint(0.5, 1))!.area, near(3));
      expect(data.analysis.walls.faceAt(const PlanPoint(2, 1))!.area, near(9));
      expect(data.analysis.walls.crossingCount, 2);
    });

    test('a spur, inside or outside, on a wall or a corner, changes nothing', () {
      final plain = planOf(walls: rectangle(0, 0, 4, 3)).analysis.faces.single;
      for (final spur in [
        [wall('x', 2, 0, 2, 1)],
        [wall('x', 2, 0, 2, -1)],
        [wall('x', 0, 0, 1, 1)],
        [wall('x', 0, 0, -1, -1)],
        [wall('x', 2, -1, 2, 1)],
        [wall('x', 2, 0, 2, 1), wall('y', 2, 1, 3, 1), wall('z', 2, 1, 1, 1)],
        [wall('x', 1.5, 1, 2.5, 1)],
      ]) {
        final face = planOf(walls: [...rectangle(0, 0, 4, 3), ...spur]).analysis.faces.single;
        expect(face.key, plain.key);
        expect(face.points, plain.points);
        expect((face.area, face.labelPoint, face.ambiguous), (plain.area, plain.labelPoint, false));
      }
    });

    test('two rooms share a wall and both count it', () {
      final data = planOf(walls: [...rectangle(0, 0, 4, 3), wall('m', 1, 0, 1, 3)]);
      expect(data.analysis.faces.map((face) => face.perimeter), unorderedEquals([near(8), near(12)]));
    });

    test('a loop inside that doesn\'t touch makes the room ambiguous, not the loop', () {
      final data = planOf(
        walls: [
          ...rectangle(0, 0, 9, 9),
          ...rectangle(3, 3, 2, 2, prefix: 'i'),
        ],
      );
      final outer = data.analysis.walls.faceAt(const PlanPoint(1, 1))!;
      final inner = data.analysis.walls.faceAt(const PlanPoint(4, 4))!;
      expect((outer.ambiguous, outer.area, outer.perimeter), (true, null, null));
      expect((inner.ambiguous, inner.area), (false, 4));
      expectRefused(data, PlanRefusalReason.ambiguousFace, (c) => c.nameRoom(const PlanPoint(1, 1), 'Hall'));
      expect(edit(data).nameRoom(const PlanPoint(4, 4), 'Closet'), isA<PlanChanged>());
      // Three deep: the middle one has a loop inside too.
      final deep = planOf(
        walls: [
          ...rectangle(0, 0, 9, 9),
          ...rectangle(2, 2, 5, 5, prefix: 'i'),
          ...rectangle(3, 3, 1, 1, prefix: 'j'),
        ],
      );
      expect(deep.analysis.faces.map((face) => face.ambiguous), unorderedEquals([true, true, false]));
    });

    test('a loop inside that touches, or a wall that joins it, leaves no doubt', () {
      final joined = planOf(
        walls: [
          ...rectangle(0, 0, 9, 9),
          ...rectangle(3, 3, 2, 2, prefix: 'i'),
          wall('x', 0, 0, 3, 3),
        ],
      );
      expect(joined.analysis.walls.faceAt(const PlanPoint(1, 5))!.area, near(77));
      final touching = planOf(
        walls: [...rectangle(0, 0, 9, 9), wall('x', 0, 0, 3, 1), wall('y', 3, 1, 1, 3), wall('z', 1, 3, 0, 0)],
      );
      expect(touching.analysis.walls.faceAt(const PlanPoint(5, 5))!.area, near(77));
      expect(touching.analysis.faces.every((face) => !face.ambiguous), isTrue);
    });

    test('two parts beside each other have nothing to do with each other', () {
      final data = planOf(
        walls: [
          ...rectangle(0, 0, 4, 3),
          ...rectangle(9, 0, 4, 3, prefix: 'o'),
        ],
      );
      expect(data.analysis.faces.map((face) => (face.area, face.ambiguous)), [(12, false), (12, false)]);
    });

    test('ends 0.000001 m apart are joined, ends further apart are not', () {
      PlanData gap(double width) => planOf(walls: [...rectangle(0, 0, 4, 3).take(3), wall('w', 0, 3, width, 0)]);
      for (final width in [0.000001, 0.000000999, -0.000000999, -0.000001]) {
        final graph = gap(width).analysis.walls;
        expect((graph.faces.length, graph.joints.length, graph.crossingCount), (1, 4, 0), reason: '$width');
      }
      for (final width in [0.000001001, 0.0000011]) {
        final graph = gap(width).analysis.walls;
        expect((graph.faces.length, graph.joints.length), (1, 5), reason: '$width: the end is on the other wall');
      }
      for (final width in [-0.000001001, -0.000002]) {
        expect(gap(width).analysis.faces, isEmpty, reason: '$width');
      }
    });

    test('three walls through one point cross once', () {
      final data = planOf(
        walls: [
          for (var i = 0; i < 3; i++)
            wall(
              'x$i',
              math.cos(i * math.pi / 3),
              math.sin(i * math.pi / 3),
              -math.cos(i * math.pi / 3),
              -math.sin(i * math.pi / 3),
            ),
          for (var i = 0; i < 6; i++)
            wall(
              'r$i',
              math.cos(i * math.pi / 3),
              math.sin(i * math.pi / 3),
              math.cos((i + 1) * math.pi / 3),
              math.sin((i + 1) * math.pi / 3),
            ),
        ],
      );
      expect(data.analysis.faces, hasLength(6));
      expect(data.analysis.faces.map((face) => face.key.length), everyElement(3));
    });

    test('a wall that cuts off a corner of a hair splits the room, and doesn\'t move the corner', () {
      // b ends on a at a small angle, and x crosses both 0.2 mm from there, in
      // two places less than 5 steps apart.
      final walls = [
        wall('a', 4.997316, 5.306352, 4.975514, 5.334824),
        wall('b', 4.993606, 5.311198, 5.002373, 5.299158),
        wall('c', 4.995166, 5.30916, 4.963779, 5.304479),
      ];
      expect(planOf(walls: walls).analysis.faces.single.key, ['a', 'b', 'c']);
      expect(keysOf(planOf(walls: [...walls, wall('x', 4.990906, 5.308525, 8, 8)])), ['a x b c', 'b x c']);
    });

    test('far from the origin nothing is lost', () {
      final data = planOf(walls: rectangle(99990, -99990, 4, 3));
      expect(data.analysis.faces.single.area, near(12));
      expect(data.analysis.faces.single.perimeter, near(14));
    });

    test('the label point is inside, in a room whose centroid is not', () {
      final data = planOf(
        walls: [
          wall('a', 0, 0, 9, 0), wall('b', 9, 0, 9, 9), wall('c', 9, 9, 8, 9), wall('d', 8, 9, 8, 1), //
          wall('e', 8, 1, 1, 1), wall('f', 1, 1, 1, 9), wall('g', 1, 9, 0, 9), wall('h', 0, 9, 0, 0),
        ],
      );
      final face = data.analysis.faces.single;
      expect(face.contains(face.labelPoint), isTrue);
      expect(face.contains(const PlanPoint(4.5, 4.5)), isFalse);
    });

    test('a wall with a problem of its own closes nothing', () {
      final data = planOf(walls: [...rectangle(0, 0, 4, 3), wall('x', 1, 0, 2, 0)]);
      expect(data.analysis.faces, isEmpty);
      final repaired = changed(data, edit(data).delete(['x'])).data;
      expect(repaired.analysis.faces, hasLength(1));
    });

    test('over the crossings cap no room is looked for', () {
      final grid = planOf(
        walls: [
          for (var i = 0; i < 64; i++) wall('h$i', -1, i, 64, i),
          for (var i = 0; i < 63; i++) wall('v$i', i, -1, i, 64),
        ],
      );
      expect(grid.analysis.walls.overCap, PlanRefusalReason.tooManyCrossings);
      expect(grid.analysis.walls.faces, isEmpty);
      expect(grid.analysis.faces, isEmpty);
      expectRefused(grid, PlanRefusalReason.tooManyCrossings, (c) => c.nameRoom(const PlanPoint(0.5, 0.5), 'x'));
    });
  });

  group('a name', () {
    /// Kitchen is on the same region with the same area after [run].
    void keeps(
      String what,
      PlanData Function() plan,
      PlanOutcome Function(PlanCommands commands) run, {
      num area = 12,
    }) {
      test('is kept through $what', () {
        final data = plan();
        final change = changed(data, run(edit(data)));
        expect(change.data.analysis.faceOfRoom.values.single.area, near(area, 1e-4 * area));
        expect(change.note, isNull);
      });
    }

    const all = ['s', 'e', 'n', 'w'];
    keeps('a move', named, (c) => c.move(all, 1.5, -2));
    keeps('a turn', named, (c) => c.rotate(all, 33.3));
    keeps('a mirror', named, (c) => c.mirror(all, PlanFlip.leftToRight));
    keeps('a mirror up and down', named, (c) => c.mirror(all, PlanFlip.topToBottom));
    keeps('a scale', named, (c) => c.setScale(const PlanPoint(1, 1), const PlanPoint(2, 1), 3), area: 108);
    keeps('a corner that moves', named, (c) => c.moveWallEnd('s', WallEnd.b, const PlanPoint(6, 0)), area: 15);
    keeps('a wall that moves', named, (c) => c.move(['e'], 1, 0), area: 15);
    keeps('a spur', named, (c) => c.addWall(const PlanPoint(2, 0), const PlanPoint(2, 1)));
    keeps('a wall that meets it from outside', named, (c) => c.addWall(const PlanPoint(2, 0), const PlanPoint(2, -4)));
    keeps(
      'a new room beside it',
      () => named(walls: [wall('x', 4, 0, 8, 0), wall('y', 8, 0, 8, 3)]),
      (c) => c.addWall(const PlanPoint(8, 3), const PlanPoint(4, 3)),
    );

    test('stays on its region when a wall\'s ends are swapped in the data', () {
      final json = named().json;
      final walls = [
        for (final wall in (json['walls']! as List).cast<Map<String, Object?>>())
          wall['id'] == 'e' ? {...wall, 'a': wall['b'], 'b': wall['a']} : wall,
      ];
      expect(decoded({...json, 'walls': walls}).analysis.faceOfRoom, hasLength(1));
    });

    /// Kitchen is on no room after [run], and is drawn where it was.
    PlanData loses(PlanData plan, PlanOutcome Function(PlanCommands commands) run) {
      // The place in the data is an old one while the room has a face.
      final rooms = [
        for (final room in plan.rooms)
          {
            ...room.json,
            'at': [50, 50],
          },
      ];
      final data = decoded({...plan.json, 'rooms': rooms});
      final was = data.analysis.faceOfRoom.values.single.labelPoint;
      final change = changed(data, run(edit(data)));
      expect(change.data.analysis.faceOfRoom, isEmpty);
      expect(change.data.rooms.single.name, 'Kitchen');
      expect(change.data.rooms.single.at, was);
      expect(change.note, contains('Kitchen isn\'t on a closed room any more.'));
      expect(codec.snapshotText(change.data), contains('Kitchen (not in a closed room)'));
      return change.data;
    }

    test('is unassigned by a split, and the user puts it on one half', () {
      var data = loses(named(), (c) => c.addWall(const PlanPoint(1, 0), const PlanPoint(1, 3)));
      final room = data.rooms.single.id;
      data = changed(data, edit(data).assignRoom(room, const PlanPoint(3, 1))).data;
      expect(data.analysis.faceOfRoom[room]!.area, near(9));
      expect(nameAt(data, 0.5, 1), isNull);
    });

    test('is unassigned by a merge', () {
      final split = planOf(walls: [...rectangle(0, 0, 4, 3), wall('m', 1, 0, 1, 3)]);
      final data = changed(split, edit(split).nameRoom(const PlanPoint(3, 1), 'Kitchen')).data;
      final merged = loses(data, (c) => c.delete(['m']));
      expect(nameAt(merged, 3, 1), isNull);
    });

    test('is unassigned by a deleted wall and by a corner pulled open', () {
      loses(named(), (c) => c.delete(['n']));
      loses(named(walls: [wall('m', 1, 0, 1, 3)]), (c) => c.move(['m'], 9, 0));
    });

    test('doesn\'t go to the room the same walls make the other way round', () {
      // s and n run far; e moves past f, so the room between them is another.
      final data = planOf(
        walls: [wall('s', 0, 0, 20, 0), wall('n', 0, 3, 20, 3), wall('f', 4, 0, 4, 3), wall('e', 8, 0, 8, 3)],
      );
      final before = changed(data, edit(data).nameRoom(const PlanPoint(6, 1), 'Kitchen')).data;
      final after = loses(before, (c) => c.move(['e'], -7, 0));
      expect(after.analysis.faces, hasLength(1));
      expect(nameAt(after, 2, 1), isNull);
      // The new room can have a name of its own, and the old order brings
      // Kitchen back.
      final both = changed(after, edit(after).nameRoom(const PlanPoint(2, 1), 'Hall')).data;
      final back = changed(both, edit(both).move(['e'], 7, 0)).data;
      expect(nameAt(back, 6, 1), 'Kitchen');
      expect(back.rooms.last.name, 'Hall');
      expect(back.analysis.faceOfRoom, hasLength(1));
    });

    test('a mirror of the whole room turns its key round, of part of it not', () {
      final walls = [wall('s', 0, 0, 20, 0), wall('n', 0, 3, 20, 3), wall('f', 4, 0, 4, 3), wall('e', 8, 0, 8, 3)];
      final plain = planOf(walls: walls);
      final data = changed(plain, edit(plain).nameRoom(const PlanPoint(6, 1), 'Kitchen')).data;
      final whole = changed(data, edit(data).mirror(['s', 'n', 'e', 'f'], PlanFlip.leftToRight)).data;
      expect(nameAt(whole, 14, 1), 'Kitchen');
      expect(data.rooms.single.face, ['e', 'n', 'f', 's']);
      expect(whole.rooms.single.face, ['e', 's', 'f', 'n']);
      // e and f trade places: the room is there, but the other way round.
      final part = loses(data, (c) => c.mirror(['e', 'f'], PlanFlip.leftToRight));
      expect(part.analysis.walls.faceAt(const PlanPoint(6, 1)), isNotNull);
      expect(nameAt(part, 6, 1), isNull);
      expect(part.rooms.single.face, data.rooms.single.face);
    });

    test('of two rooms with one key neither is assigned, and that is a problem', () {
      final data = planOf(
        walls: rectangle(0, 0, 4, 3),
        rooms: [
          room('r1', 'A', square),
          room('r2', 'B', ['s', 'e', 'n', 'w']),
        ],
      );
      expect(data.analysis.faceOfRoom, isEmpty);
      expect(problemsOf(data), ['roomsShareFace r1 r2']);
      expectRefused(data, PlanRefusalReason.faceTaken, (c) => c.nameRoom(const PlanPoint(1, 1), 'C'));
      final repaired = changed(data, edit(data).delete(['r2'])).data;
      expect(nameAt(repaired, 1, 1), 'A');
    });

    test('goes only on a closed room without a name', () {
      final data = named();
      expectRefused(data, PlanRefusalReason.faceTaken, (c) => c.nameRoom(const PlanPoint(1, 1), 'Hall'));
      expectRefused(data, PlanRefusalReason.notClosed, (c) => c.nameRoom(const PlanPoint(9, 9), 'Hall'));
      expectRefused(
        data,
        PlanRefusalReason.notClosed,
        (c) => c.assignRoom(data.rooms.single.id, const PlanPoint(9, 9)),
      );
      expect(edit(data).assignRoom(data.rooms.single.id, const PlanPoint(1, 1)), isA<PlanUnchanged>());
    });

    test('isn\'t lost by rounding when its walls turn together', () {
      // i1, i3 and i10 cross in one place, or nearly: a hair further to the
      // left i4 cuts the corner off the room, and turning can be that hair.
      PlanData crossing(double i4) => planOf(
        walls: [
          wall('i1', 2, 1, 4, 4), wall('i3', 5, 2, 1, 3), wall('i4', 5 + i4, 5, 1 + i4, 0), wall('i10', 0, 1, 5, 4), //
        ],
        rooms: [
          room('r', 'Kitchen', ['i1', 'i10', 'i3']),
        ],
      );
      const walls = ['i1', 'i3', 'i4', 'i10'];
      final data = crossing(0), edge = crossing(-0.000000535);
      expect(edge.analysis.faceOfRoom, hasLength(1));
      expectRefused(edge, PlanRefusalReason.roomLost, (c) => c.rotate(walls, 64.3));
      expect(data.analysis.faceOfRoom, hasLength(1));
      for (final run in <PlanOutcome Function(PlanCommands c)>[
        (c) => c.rotate(walls, 115),
        // Refused when a wall was turned to the nearest 0.000001 m.
        (c) => c.rotate(walls, 115.69765349538925),
        (c) => c.move(walls, 0.1, 0.7),
        (c) => c.mirror(walls, PlanFlip.topToBottom),
      ]) {
        expect(changed(data, run(edit(data))).data.analysis.faceOfRoom, hasLength(1));
      }
    });

    test('isn\'t lost by moving all its walls onto another wall', () {
      final base = named();
      final data = changed(base, edit(base).addWall(const PlanPoint(21, -9), const PlanPoint(21, 9))).data;
      for (final run in <PlanOutcome Function(PlanCommands c)>[
        (c) => c.move(all, 19, 0),
        (c) => c.move(['s', 'n'], 19, 0),
      ]) {
        expectRefused(data, PlanRefusalReason.roomLost, run);
      }
    });

    test('goes with a mirror of two walls that take the others along', () {
      final data = named();
      final change = changed(data, edit(data).mirror(['s', 'n'], PlanFlip.leftToRight));
      expect(change.note, isNull);
      expect(change.data.analysis.faceOfRoom.values.single.key, ['e', 's', 'w', 'n']);
    });

    test('can be lost by a scale, which says so', () {
      final data = planOf(
        walls: [
          // Three of them cross in one place, a rounding apart.
          wall('i1', 0.5041, -0.373015, 2.4959, 3.373015), wall('i2', 0.211729, 0.58329, 2.788271, 2.41671),
          wall('i5', 1.539595, 3.080643, 2.124338, 1.168033), wall('i7', 3.373015, 0.5041, 0.875662, 1.831967),
        ],
        rooms: [
          room('r', 'Kitchen', ['i1', 'i2', 'i5'], 1.753797, 1.809969),
        ],
      );
      expect(data.analysis.faceOfRoom, hasLength(1));
      final change = changed(data, edit(data).setScale(const PlanPoint(0, 0), const PlanPoint(1, 0), 40));
      expect(change.note, 'Kitchen isn\'t on a closed room any more.');
      expect(change.data.analysis.faceOfRoom, isEmpty);
      expect(change.data.rooms.single.name, 'Kitchen');
      expectPoint(change.data.rooms.single.at, 1.753797 * 40, 1.809969 * 40, 1e-4);
    });

    test('from a file is one line in a note', () {
      String? noteFor(List<String> names) {
        final data = planOf(
          walls: [for (var i = 0; i < names.length; i++) ...rectangle(i * 10, 0, 4, 3, prefix: '$i')],
          rooms: [
            for (final (i, name) in names.indexed) room('r$i', name, ['${i}s', '${i}e', '${i}n', '${i}w']),
          ],
        );
        return changed(data, edit(data).delete([for (var i = 0; i < names.length; i++) '${i}s'])).note;
      }

      expect(noteFor(['A\nB\u2028C\u0000']), 'A B C isn\'t on a closed room any more.');
      expect(noteFor(['x' * 5000]), '${'x' * 100} isn\'t on a closed room any more.');
      expect(
        noteFor(['\n', 'A\r', 'B', 'C\n', 'D']),
        'Room without a name, A, B and 2 more aren\'t on a closed room any more.',
      );
    });

    test('stays when a loop is drawn inside, with no area', () {
      var data = named(width: 9, height: 9);
      for (final json in rectangle(3, 3, 2, 2)) {
        final [ax as num, ay as num] = json['a']! as List;
        final [bx as num, by as num] = json['b']! as List;
        data = changed(
          data,
          PlanCommands(data).addWall(PlanPoint(ax + 0.0, ay + 0.0), PlanPoint(bx + 0.0, by + 0.0)),
        ).data;
      }
      expect(data.analysis.faceOfRoom.values.single.area, isNull);
      expect(codec.snapshotText(data), contains('Kitchen: no area, another loop of walls is inside it'));
    });
  });
}
