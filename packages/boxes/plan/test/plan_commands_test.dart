// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/plan_model.dart';
import 'package:noted_box_plan/src/model/plan_joints.dart';

import 'plan_test_support.dart';

const PlanPoint origin = PlanPoint(0, 0);

/// The stored JSON of the item with [id], without its id.
Map<String, Object?> jsonOf(PlanData data, String id) => {...data[id]!.json}..remove('id');

PlanWall wallOf(PlanData data, String id) => data[id]! as PlanWall;

void expectWall(PlanData data, String id, num ax, num ay, num bx, num by) {
  expectPoint(wallOf(data, id).a, ax, ay);
  expectPoint(wallOf(data, id).b, bx, by);
}

/// Each T-joint and joint as the walls that meet there.
Set<String> jointsOf(PlanData data) {
  final graph = data.analysis.walls;
  final ends = <int, List<String>>{};
  for (final (i, wall) in graph.walls.indexed) {
    for (final end in WallEnd.values) {
      (ends[graph.jointOf(i, end)] ??= []).add('${wall.id}.${end.name}');
    }
  }
  return {
    for (final joined in ends.values)
      if (joined.length > 1) joined.join('+'),
    for (final (i, wall) in graph.walls.indexed)
      for (final station in graph.stationsOf(i))
        if (station.joint != null) '${ends[station.joint]!.join('+')} on ${wall.id}',
  };
}

void main() {
  /// Rectangle with a door, a window, a name, a symbol on each layer and a pin.
  PlanData house() => planOf(
    walls: rectangle(0, 0, 4, 3),
    openings: [door('d', 's', 1, 0.9), window('v', 'n', 1, 1.2)],
    rooms: [
      room('r', 'Kitchen', ['e', 'n', 'w', 's'], 2, 1.5),
      room('u', 'Lost', ['q'], 1, 1),
    ],
    symbols: [
      symbol('y', 'outlet', 'electrical', 1, 0, angle: 30),
      symbol('k', 'sink', 'plumbing', 1, 1),
      symbol('t', 'table', 'furniture', 2, 1),
    ],
    pins: [pin('p', 1, 1)],
  );

  group('walls', () {
    test('a new one, at a step', () {
      final change = changed(
        planOf(),
        edit(planOf()).addWall(const PlanPoint(-0.0, 0.1234567894), const PlanPoint(4, 0.1234567895)),
      );
      expect(jsonEncode(change.data['new1']!.json), '{"id":"new1","a":[0,0.123456789],"b":[4,0.12345679]}');
      expect(change.created, ['new1']);
    });

    test('a new id avoids every id in the data', () {
      final data = planOf(
        walls: [
          wall('new1', 0, 0, 1, 0),
          {'id': 'new2'},
        ],
      );
      expect(changed(data, edit(data).addPin(origin, pageLink)).created, ['new3']);
    });

    test('a length, with the a end fixed and the joined ends following', () {
      final data = house();
      final after = changed(data, edit(data).setWallLength('s', 6)).data;
      expectWall(after, 's', 0, 0, 6, 0);
      expectWall(after, 'e', 6, 0, 4, 3);
      expectWall(after, 'n', 4, 3, 0, 3);
      expect(edit(data).setWallLength('s', 4), isA<PlanUnchanged>());
      for (final length in [0.0, -1.0, double.nan, double.infinity]) {
        expectRefused(data, PlanRefusalReason.invalidLength, (c) => c.setWallLength('s', length));
      }
      expectRefused(data, PlanRefusalReason.tinySegment, (c) => c.setWallLength('s', 0.009));
      expectRefused(data, PlanRefusalReason.openingOutsideWall, (c) => c.setWallLength('s', 1.5));
    });

    test('every end at a joint moves with one of them', () {
      final data = planOf(walls: [wall('a', 0, 0, 1, 1), wall('b', 5, 5, 1, 1), wall('c', 1, 1, 1, 9)]);
      final after = changed(data, edit(data).moveWallEnd('b', WallEnd.b, const PlanPoint(2, 1))).data;
      expectWall(after, 'a', 0, 0, 2, 1);
      expectWall(after, 'b', 5, 5, 2, 1);
      expectWall(after, 'c', 2, 1, 1, 9);
    });

    test('a T-joint doesn\'t follow its host', () {
      final data = planOf(walls: [wall('a', 0, 0, 4, 0), wall('t', 2, 0, 2, 3)]);
      final after = changed(data, edit(data).move(['a'], 0, -1)).data;
      expectWall(after, 't', 2, 0, 2, 3);
    });

    test('exactly 1 cm is long enough wherever it is', () {
      for (final x in [0.0, 0.05, 1.0, 77.77, 99999.0]) {
        expect(edit(planOf()).addWall(PlanPoint(x, 0), PlanPoint(x + 0.01, 0)), isA<PlanChanged>(), reason: '$x');
        expectRefused(
          planOf(),
          PlanRefusalReason.tinySegment,
          (c) => c.addWall(PlanPoint(x, 0), PlanPoint(x + 0.009999, 0)),
        );
      }
    });
  });

  group('openings', () {
    test('a door and a window, with their own width', () {
      final data = house();
      final added = changed(data, edit(data).addOpening(OpeningKind.door, 'e', offset: 1, swing: WallSide.right)).data;
      expect(jsonOf(added, 'new1'), {
        'kind': 'door',
        'wall': 'e',
        'offset': 1,
        'width': 0.9,
        'hinge': 'a',
        'swing': 'right',
      });
      final glass = changed(data, edit(data).addOpening(OpeningKind.window, 'e', offset: 1)).data;
      expect(jsonOf(glass, 'new1'), {'kind': 'window', 'wall': 'e', 'offset': 1, 'width': 1.2});
      for (final width in [0.0, -1.0, double.nan]) {
        expectRefused(
          data,
          PlanRefusalReason.invalidLength,
          (c) => c.addOpening(OpeningKind.door, 'e', offset: 1, width: width),
        );
      }
      expectRefused(
        data,
        PlanRefusalReason.invalidLength,
        (c) => c.addOpening(OpeningKind.door, 'e', offset: double.nan),
      );
      expectRefused(
        data,
        PlanRefusalReason.tinySegment,
        (c) => c.addOpening(OpeningKind.door, 'e', offset: 1, width: 1e-7),
      );
      expectRefused(data, PlanRefusalReason.notFound, (c) => c.addOpening(OpeningKind.door, 'y', offset: 1));
      expectRefused(data, PlanRefusalReason.openingsOverlap, (c) => c.addOpening(OpeningKind.door, 's', offset: 1.5));
    });

    test('each change, and a change of kind', () {
      final data = house();
      PlanData after(PlanOutcome Function(PlanCommands c) run) => changed(data, run(edit(data))).data;
      expect(
        jsonOf(after((c) => c.changeOpening('d', offset: 2, width: 1, hinge: WallEnd.b, swing: WallSide.right)), 'd'),
        {
          'kind': 'door', 'wall': 's', 'offset': 2, 'width': 1, 'hinge': 'b', 'swing': 'right', //
        },
      );
      expect(jsonOf(after((c) => c.changeOpening('d', wall: 'e')), 'd')['wall'], 'e');
      expect(
        jsonOf(after((c) => c.changeOpening('d', kind: OpeningKind.window)), 'd'),
        jsonOf(planOf(walls: rectangle(0, 0, 4, 3), openings: [window('d', 's', 1, 0.9)]), 'd'),
      );
      expect(jsonOf(after((c) => c.changeOpening('v', kind: OpeningKind.door)), 'v')..remove('width'), {
        'kind': 'door', 'wall': 'n', 'offset': 1, 'hinge': 'a', 'swing': 'left', //
      });
      expect(edit(data).changeOpening('d'), isA<PlanUnchanged>());
      expect(edit(data).changeOpening('v', hinge: WallEnd.b), isA<PlanUnchanged>(), reason: 'a window has no hinge');
      expectRefused(data, PlanRefusalReason.notFound, (c) => c.changeOpening('d', wall: 'gone'));
      expectRefused(data, PlanRefusalReason.notFound, (c) => c.changeOpening('s', offset: 1));
    });
  });

  test('rooms: a name, its place and its walls; renamed', () {
    final plain = planOf(walls: rectangle(0, 0, 4, 3));
    final data = changed(plain, edit(plain).nameRoom(const PlanPoint(0.1, 0.1), ' Kitchen ')).data;
    expect(jsonOf(data, 'new1'), {
      'name': 'Kitchen',
      'face': ['e', 'n', 'w', 's'],
      'at': [2, 1.5],
    });
    expect(jsonOf(changed(data, edit(data).renameRoom('new1', 'Bath')).data, 'new1')['name'], 'Bath');
    expect(edit(data).renameRoom('new1', 'Kitchen'), isA<PlanUnchanged>());
    expect(changed(data, edit(data).delete(['new1'])).data.walls, hasLength(4));
  });

  test('symbols: a new one with its layer and size, and each change', () {
    final data = planOf();
    final added = changed(
      data,
      edit(data).addSymbol(SymbolKind.lightSwitch, const PlanPoint(1, 2), angle: -30, label: ' Hall '),
    ).data;
    expect(jsonOf(added, 'new1'), {
      'kind': 'switch', 'layer': 'electrical', 'at': [1, 2], 'size': [0.3, 0.3], 'angle': 330, 'mirrored': false, //
      'label': 'Hall',
    });
    PlanData after(PlanOutcome Function(PlanCommands c) run) => changed(added, run(edit(added))).data;
    final all = after(
      (c) => c.changeSymbol(
        'new1',
        kind: SymbolKind.rectangle,
        layer: PlanLayer.furniture,
        at: origin,
        width: 2,
        angle: 725,
        mirrored: true,
        label: '',
      ),
    );
    expect(jsonOf(all, 'new1'), {
      'kind': 'rectangle', 'layer': 'furniture', 'at': [0, 0], 'size': [2, 0.3], 'angle': 5, 'mirrored': true, //
    });
    expect(edit(added).changeSymbol('new1', angle: 330.0000000001), isA<PlanUnchanged>());
    expect((after((c) => c.changeSymbol('new1', angle: 359.9999999))['new1']! as PlanSymbol).angle, 0);
    expectRefused(added, PlanRefusalReason.invalidAngle, (c) => c.changeSymbol('new1', angle: double.nan));
    expectRefused(added, PlanRefusalReason.invalidLength, (c) => c.changeSymbol('new1', width: 0));
    expect(() => edit(added).changeSymbol('new1', layer: PlanLayer.structure), throwsArgumentError);
  });

  test('pins link to a page and nothing else', () {
    final data = planOf();
    final added = changed(data, edit(data).addPin(const PlanPoint(1, 2), pageLink)).data;
    expect(jsonOf(added, 'new1'), {
      'at': [1, 2],
      'href': pageLink,
    });
    for (final href in ['https://example.org', 'noted:box/0123456789abcdef', 'noted:page/../x', 'noted:page/1', '']) {
      expectRefused(data, PlanRefusalReason.invalidLink, (c) => c.addPin(origin, href));
      expectRefused(added, PlanRefusalReason.invalidLink, (c) => c.changePin('new1', href: href));
    }
  });

  group('a selection', () {
    const every = ['s', 'e', 'n', 'w', 'd', 'v', 'r', 'u', 'y', 'k', 't', 'p'];

    test('moves whole: openings with their walls, an assigned name with its room', () {
      final data = house();
      final after = changed(data, edit(data).move(every, 1, -2)).data;
      expectWall(after, 's', 1, -2, 5, -2);
      expect(jsonOf(after, 'd'), jsonOf(data, 'd'));
      expect(jsonOf(after, 'r'), jsonOf(data, 'r'));
      expect(after.analysis.faceOfRoom['r']!.labelPoint, const PlanPoint(3, -0.5));
      expect(jsonOf(after, 'u')['at'], [2, -1]);
      expect(jsonOf(after, 'y')['at'], [2, -2]);
      expect(jsonOf(after, 'p')['at'], [2, -1]);
      expect(edit(data).move(every, 0, 0), isA<PlanUnchanged>());
      expect(edit(data).move(const [], 1, 0), isA<PlanUnchanged>());
      expectRefused(data, PlanRefusalReason.outOfBounds, (c) => c.move(every, double.nan, 0));
    });

    test('takes the joined ends of other walls along', () {
      final data = planOf(walls: rectangle(0, 0, 4, 3));
      final after = changed(data, edit(data).move(['e'], 1, 1)).data;
      expectWall(after, 's', 0, 0, 5, 1);
      expectWall(after, 'n', 5, 4, 0, 3);
      expectWall(after, 'w', 0, 3, 0, 0);
    });

    test('slides an opening along its wall, and no further than its end', () {
      final data = house();
      final after = changed(data, edit(data).move(['d'], 0.5, 7)).data;
      expect(jsonOf(after, 'd')['offset'], 1.5);
      expect(
        jsonOf(changed(data, edit(data).move(['v'], 0.5, 0)).data, 'v')['offset'],
        0.5,
        reason: 'n runs to the left',
      );
      expectRefused(data, PlanRefusalReason.openingOutsideWall, (c) => c.move(['d'], 3, 0));
    });

    test('turns about its center, exactly for a right angle', () {
      final data = house();
      final after = changed(data, edit(data).rotate(['s', 'e', 'n', 'w'], 90)).data;
      expect(after.analysis.walls.walls.map((wall) => [wall.a, wall.b]), [
        [const PlanPoint(3.5, -0.5), const PlanPoint(3.5, 3.5)],
        [const PlanPoint(3.5, 3.5), const PlanPoint(0.5, 3.5)],
        [const PlanPoint(0.5, 3.5), const PlanPoint(0.5, -0.5)],
        [const PlanPoint(0.5, -0.5), const PlanPoint(3.5, -0.5)],
      ]);
      expect(jsonOf(after, 'd'), jsonOf(data, 'd'));
      final turned = changed(data, edit(data).rotate(['y'], 45)).data;
      expect(jsonOf(turned, 'y')['angle'], 75);
      expectPoint((turned['y']! as PlanSymbol).at, 1, 0);
      expectRefused(data, PlanRefusalReason.invalidAngle, (c) => c.rotate(['y'], double.nan));
      expect(edit(data).rotate(every, 0), isA<PlanUnchanged>());
    });

    test('is mirrored: swing, mirrored and angle flip, hinge stays', () {
      final data = house();
      final after = changed(data, edit(data).mirror(['s', 'e', 'n', 'w', 'y'], PlanFlip.leftToRight)).data;
      // The outlet's corners stick out below, not to the sides.
      expectWall(after, 's', 4, 0, 0, 0);
      expect(jsonOf(after, 'd'), {...jsonOf(data, 'd'), 'swing': 'right'});
      expect(jsonOf(after, 'v'), jsonOf(data, 'v'));
      expect((jsonOf(after, 'y')['mirrored'], jsonOf(after, 'y')['angle']), (true, 330));
      final up = changed(data, edit(data).mirror(['y'], PlanFlip.topToBottom)).data;
      expect(((up['y']! as PlanSymbol).mirrored, (up['y']! as PlanSymbol).angle), (true, 150));
    });

    test('mirrored twice is as it was, and a symbol\'s corners go where the mirror puts them', () {
      final data = house();
      for (final flip in PlanFlip.values) {
        final once = changed(data, edit(data).mirror(every, flip)).data;
        final twice = changed(once, edit(once).mirror(every, flip)).data;
        for (final id in every.where((id) => id != 'r')) {
          final was = data[id]!.json, now = twice[id]!.json;
          expect(jsonEncode(now), jsonEncode(was), reason: '$flip $id');
        }
        expect(twice.analysis.faceOfRoom.keys, ['r']);
        // A corner marked by the flip: the symbol's right side becomes its left.
        final before = data['y']! as PlanSymbol, after = once['y']! as PlanSymbol;
        final (low, high) = edit(data).boundsOf(every)!;
        PlanPoint mirrored(PlanPoint point) => flip == PlanFlip.leftToRight
            ? PlanPoint(low.x + high.x - point.x, point.y)
            : PlanPoint(point.x, low.y + high.y - point.y);
        final corners = after.corners;
        for (final (i, corner) in before.corners.indexed) {
          final at = mirrored(corner);
          expectPoint(corners[[1, 0, 3, 2][i]], at.x, at.y, 1e-5);
        }
      }
    });

    test('is duplicated a grid cell away, with fresh ids and no names', () {
      final data = house();
      final change = changed(data, edit(data).duplicate(['s', 'e', 'n', 'w', 'r', 'y', 'p']));
      final after = change.data;
      expect(change.created, ['new1', 'new2', 'new3', 'new4', 'new5', 'new6', 'new7', 'new8']);
      expectWall(after, 'new1', 0.1, -0.1, 4.1, -0.1);
      expect(jsonOf(after, 'new5'), {...jsonOf(data, 'd'), 'wall': 'new1'});
      expect(jsonOf(after, 'new6'), {...jsonOf(data, 'v'), 'wall': 'new3'});
      expect(jsonOf(after, 'new7'), {
        ...jsonOf(data, 'y'),
        'at': [1.1, -0.1],
      });
      expect(jsonOf(after, 'new8')['at'], [1.1, 0.9]);
      expect(after.rooms, hasLength(2));
      expect(edit(data).duplicate(['r']), isA<PlanUnchanged>());
      final imperial = planOf(pins: [pin('p', 0, 0)], more: {'units': 'imperial'});
      expect(jsonOf(changed(imperial, edit(imperial).duplicate(['p'])).data, 'new1')['at'], [0.1524, -0.1524]);
    });

    test('an opening alone is duplicated next to itself, where it fits', () {
      final data = house();
      final after = changed(data, edit(data).duplicate(['d'])).data;
      expect(jsonOf(after, 'new1'), {...jsonOf(data, 'd'), 'offset': 1.9});
      expectRefused(after, PlanRefusalReason.openingsOverlap, (c) => c.duplicate(['d']));
      expectRefused(
        data,
        PlanRefusalReason.openingOutsideWall,
        (c) => PlanCommands(changed(data, c.changeOpening('d', offset: 3.1)).data).duplicate(['d']),
      );
    });

    test('a wall that runs down to the right is duplicated the other way', () {
      final data = planOf(walls: [wall('a', 0, 1, 1, 0)]);
      final change = changed(data, edit(data).duplicate(['a']));
      expectWall(change.data, change.created.single, 0.1, 1.1, 1.1, 0.1);
    });

    test('is deleted, a wall with its openings, and the note says what went', () {
      final data = house();
      final change = changed(data, edit(data).delete(['s']));
      expect(change.data['d'], isNull);
      expect(change.data['v'], isNotNull);
      expect(change.note, '1 door or window was deleted with the walls. Kitchen isn\'t on a closed room any more.');
      expect(changed(data, edit(data).delete(['y', 'd'])).note, isNull);
      expect(changed(data, edit(data).delete(['s', 'd', 'n'])).note, startsWith('2 doors and windows were deleted'));
      expect(edit(data).delete(const []), isA<PlanUnchanged>());
      expect(encoded(changed(data, edit(data).delete(every)).data), encoded(codec.create()));
    });

    test('an opening that names another item than a wall stays when that is deleted', () {
      final data = planOf(
        walls: rectangle(0, 0, 4, 3),
        openings: [door('d', 's', 1, 0.9), window('v', 'chair', 1, 1.2), window('u', 'd', 1, 1.2)],
        symbols: [symbol('chair', 'chair', 'furniture', 2, 1)],
        more: {
          'layers': {
            'structure': {'locked': true},
          },
        },
      );
      final change = changed(data, edit(data).delete(['chair']));
      expect(change.data['chair'], isNull);
      expect(jsonOf(change.data, 'v'), jsonOf(data, 'v'));
      expect(change.note, isNull);

      final open = changed(data, edit(data).setLayer(PlanLayer.structure, locked: false)).data;
      final without = changed(open, edit(open).delete(['d']));
      expect(jsonOf(without.data, 'u'), jsonOf(data, 'u'));
      expect(without.note, isNull);
    });

    test('an opening that names another item than a wall isn\'t copied with that', () {
      final data = planOf(
        walls: rectangle(0, 0, 4, 3),
        openings: [door('d', 's', 1, 0.9), window('u', 'd', 1, 1.2)],
      );
      final change = changed(data, edit(data).duplicate(['d']));
      expect(change.data.openings.map((opening) => opening.id), ['d', 'u', 'new1']);
    });

    test('an id that is gone refuses the whole edit', () {
      final data = house();
      for (final run in <PlanOutcome Function(PlanCommands c)>[
        (c) => c.move(['s', 'gone'], 1, 0),
        (c) => c.rotate(['s', 'gone'], 5),
        (c) => c.mirror(['s', 'gone'], PlanFlip.leftToRight),
        (c) => c.duplicate(['s', 'gone']),
        (c) => c.delete(['s', 'gone']),
      ]) {
        expectRefused(data, PlanRefusalReason.notFound, run);
      }
    });

    test('deleting one with a repeated id leaves its twin, whichever way', () {
      // x twice: the first is used by a door and a room.
      final data = planOf(
        walls: [
          wall('s', 0, 0, 4, 0),
          wall('x', 4, 0, 4, 3),
          wall('n', 4, 3, 0, 3),
          wall('w', 0, 3, 0, 0),
          wall('x', 9, 0, 9, 3),
        ],
        openings: [door('d', 'x', 1, 1)],
        rooms: [
          room('r', 'Kitchen', ['n', 'w', 's', 'x']),
        ],
      );
      const twin = (list: PlanList.walls, index: 4);
      expect(data.analysis.problems.single.place, twin);
      final after = changed(data, edit(data).delete(const [], places: [twin])).data;
      expect(wallOf(after, 'x').a.x, 4);
      expect(after.analysis.faceOfRoom.keys, ['r']);
      expect(after.openings, hasLength(1));
      // Without the first the twin would become x, with its name and door.
      expectRefused(data, PlanRefusalReason.repeatedId, (c) => c.delete(['x']));
      expect(changed(data, edit(data).delete(['x'], places: [twin])).data.walls, hasLength(3));
    });
  });

  group('a locked or hidden layer', () {
    const target = {
      PlanLayer.structure: 's',
      PlanLayer.electrical: 'y',
      PlanLayer.plumbing: 'k',
      PlanLayer.furniture: 't',
    };
    final edits = <PlanLayer, List<PlanOutcome Function(PlanCommands c)>>{
      PlanLayer.structure: [
        (c) => c.addWall(origin, const PlanPoint(9, 9)),
        (c) => c.moveWallEnd('s', WallEnd.a, const PlanPoint(-1, 0)),
        (c) => c.setWallLength('s', 5),
        (c) => c.addOpening(OpeningKind.window, 'e', offset: 0),
        (c) => c.changeOpening('d', offset: 0),
        (c) => c.nameRoom(const PlanPoint(1, 1), 'x'),
        (c) => c.renameRoom('r', 'x'),
        (c) => c.assignRoom('u', const PlanPoint(1, 1)),
        (c) => c.addPin(origin, pageLink),
        (c) => c.changePin('p', at: origin),
        for (final id in ['d', 'r', 'u', 'p']) ...[
          (c) => c.delete([id]),
          (c) => c.move([id], 0.1, 0),
        ],
      ],
      PlanLayer.electrical: [(c) => c.addSymbol(SymbolKind.outlet, origin)],
      PlanLayer.plumbing: [(c) => c.addSymbol(SymbolKind.sink, origin)],
      PlanLayer.furniture: [(c) => c.addSymbol(SymbolKind.bed, origin)],
    };
    for (final layer in PlanLayer.values) {
      final id = target[layer]!;
      final runs = [
        ...edits[layer]!,
        if (layer != PlanLayer.structure) ...[
          (PlanCommands c) => c.changeSymbol(id, label: 'x'),
          // From another layer onto it.
          (PlanCommands c) => c.changeSymbol(layer == PlanLayer.furniture ? 'y' : 't', layer: layer),
        ],
        (PlanCommands c) => c.move([id], 1, 0),
        (PlanCommands c) => c.rotate([id], 5),
        (PlanCommands c) => c.mirror([id], PlanFlip.topToBottom),
        (PlanCommands c) => c.duplicate([id]),
        (PlanCommands c) => c.delete([id]),
        // One item on it is enough to refuse the whole selection.
        (PlanCommands c) => c.move([for (final other in target.values) other], 1, 0),
      ];
      test('${layer.name} refuses each edit of its items', () {
        final open = house();
        for (final (reason, closed) in [
          (PlanRefusalReason.layerLocked, changed(open, edit(open).setLayer(layer, locked: true)).data),
          (PlanRefusalReason.layerHidden, changed(open, edit(open).setLayer(layer, visible: false)).data),
        ]) {
          for (final (i, run) in runs.indexed) {
            if (run(edit(open)) case PlanRefused(reason: final other)) expect(other, isNot(reason), reason: '$i');
            final outcome = run(edit(closed));
            expect(refused(closed, encoded(closed), outcome), reason, reason: '$i');
          }
          // The layer itself, units, display and scale aren't on it.
          for (final run in <PlanOutcome Function(PlanCommands c)>[
            (c) => c.setLayer(layer, visible: true, locked: false),
            (c) => c.setUnits(PlanUnits.imperial),
            (c) => c.setDisplay(decimals: 1),
            (c) => c.setScale(origin, const PlanPoint(1, 0), 2),
            (c) => c.acceptScale(),
          ]) {
            changed(closed, run(edit(closed)));
          }
        }
      });
    }

    test('keeps the items this version can\'t use on it', () {
      final data = planOf(
        walls: [5],
        symbols: [
          {'id': 'a', 'layer': 'electrical'},
          {'id': 'b', 'layer': 'hvac'},
        ],
        more: {
          'layers': {
            'electrical': {'locked': true},
            'structure': {'locked': true},
          },
        },
      );
      expectRefused(
        data,
        PlanRefusalReason.layerLocked,
        (c) => c.delete(const [], places: [(list: PlanList.walls, index: 0)]),
      );
      expectRefused(
        data,
        PlanRefusalReason.layerLocked,
        (c) => c.delete(const [], places: [(list: PlanList.symbols, index: 0)]),
      );
      expect(edit(data).delete(const [], places: [(list: PlanList.symbols, index: 1)]), isA<PlanChanged>());
    });
  });

  test('units, display and accepting 1:1', () {
    final data = house();
    expect(data.labels.length(4), '4.00');
    var after = changed(data, edit(data).acceptScale()).data;
    expect(after.labels.length(4), '4.00 m');
    expect(edit(after).acceptScale(), isA<PlanUnchanged>());
    after = changed(after, edit(after).setUnits(PlanUnits.imperial)).data;
    expect(after.labels.length(4), '13\' 1 1/2"');
    after = changed(after, edit(after).setDisplay(decimals: 1, feetInches: false)).data;
    expect(after.labels.length(4), '13.1 ft');
    after = changed(after, edit(after).setDisplay(feetInches: true)).data;
    expect(after.labels.length(4), '13\' 1 1/2"');
    expect(after.labels.decimals, 1);
    expect(edit(data).setUnits(PlanUnits.metric), isA<PlanUnchanged>());
    for (final decimals in [-1, 5]) {
      expectRefused(data, PlanRefusalReason.invalidDecimals, (c) => c.setDisplay(decimals: decimals));
    }
  });

  test('imperial comes with feet and inches, in one step, and leaves the drawing to the byte', () {
    final data = planOf(
      walls: [wall('a', 0.1, 0.0841375, 4.123456789, 1 / 3), wall('b', 1e-7, 5, 99999.999999999, 5.5)],
      openings: [door('d', 'a', 0.123456789, 0.9)],
      symbols: [symbol('s', 'bed', 'furniture', 1.23456789, 2)],
      pins: [pin('p', 0.000396875, 1)],
      more: {
        'display': {'decimals': 3, 'later': 1.0},
      },
    );
    String drawing(PlanData data) =>
        jsonEncode({...data.json}..removeWhere((key, _) => key == 'units' || key == 'display'));
    final first = changed(data, edit(data).setUnits(PlanUnits.imperial));
    expect(jsonEncode(first.data.json['display']), '{"decimals":3,"later":1.0,"feetInches":true}');
    expect(encoded(first.undo!.applyTo(first.data).$1), encoded(data));
    var now = first.data;
    for (var i = 0; i < 20; i++) {
      now = reread(changed(now, edit(now).setUnits(now.units == PlanUnits.metric ? PlanUnits.imperial : PlanUnits.metric)).data);
      expect(drawing(now), drawing(data));
    }
    // Decimal feet stays a choice until imperial is chosen again.
    now = changed(first.data, edit(first.data).setDisplay(feetInches: false)).data;
    expect(edit(now).setUnits(PlanUnits.imperial), isA<PlanUnchanged>());
    now = changed(now, edit(now).setUnits(PlanUnits.metric)).data;
    expect(now.labels.feetInches, isFalse);
    expect(changed(now, edit(now).setUnits(PlanUnits.imperial)).data.labels.feetInches, isTrue);
  });

  group('a scale', () {
    test('goes for every coordinate, offset, width, size and the image, about the first point', () {
      final data = decoded({
        ...house().json,
        'image': tracing(more: {'at': [2, 2], 'angle': 5, 'x': 1}),
      });
      final after = changed(data, edit(data).setScale(const PlanPoint(1, 0), const PlanPoint(1, 2), 4)).data;
      expect(after.scaled, isTrue);
      expectWall(after, 's', -1, 0, 7, 0);
      expect(jsonOf(after, 'd'), {...jsonOf(data, 'd'), 'offset': 2, 'width': 1.8});
      expect(jsonOf(after, 'u')['at'], [1, 2]);
      expect(jsonOf(after, 'y'), {
        ...jsonOf(data, 'y'),
        'size': [1, 1],
      });
      expect(jsonOf(after, 'p')['at'], [1, 2]);
      expect(after.json['image'], {
        ...tracing(),
        'at': [3, 4],
        'metersPerPixel': 0.02,
        'angle': 5,
        'x': 1,
        'locked': true,
      });
      expect(after.analysis.faceOfRoom['r']!.area, near(48));
    });

    test('is refused for a bad length, one point, a plan too large or too small', () {
      final data = house();
      const one = PlanPoint(1, 0);
      for (final length in [0.0, -1.0, double.nan, double.infinity]) {
        expectRefused(data, PlanRefusalReason.invalidLength, (c) => c.setScale(origin, one, length));
      }
      expectRefused(data, PlanRefusalReason.samePoint, (c) => c.setScale(one, one, 1));
      expectRefused(data, PlanRefusalReason.outOfBounds, (c) => c.setScale(origin, const PlanPoint(double.nan, 0), 1));
      expectRefused(data, PlanRefusalReason.outOfBounds, (c) => c.setScale(origin, one, 25001));
      expectRefused(data, PlanRefusalReason.outOfBounds, (c) => c.setScale(origin, const PlanPoint(1e-5, 0), 1e308));
      expectRefused(data, PlanRefusalReason.tinySegment, (c) => c.setScale(origin, one, 0.003));
      final small = planOf(symbols: [symbol('y', 'bed', 'furniture', 0, 0)]);
      expectRefused(small, PlanRefusalReason.tinySegment, (c) => c.setScale(origin, one, 1e-7));
      final slit = planOf(walls: [wall('s', 0, 0, 9, 0)], openings: [window('v', 's', 1, 0.00001)]);
      expectRefused(slit, PlanRefusalReason.tinySegment, (c) => c.setScale(origin, one, 0.01));
    });

    test('is refused with an item that can\'t be scaled with the rest', () {
      final data = planOf(
        walls: [
          wall('s', 0, 0, 4, 0),
          {
            'id': 'broken',
            'a': [1, 1],
          },
        ],
      );
      PlanOutcome scale(PlanCommands c) => c.setScale(origin, const PlanPoint(4, 0), 8);
      expectRefused(data, PlanRefusalReason.unusableItem, scale);
      expect((scale(edit(data)) as PlanRefused).message, contains('Delete it first'));
      final repaired = changed(data, edit(data).delete(const [], places: [(list: PlanList.walls, index: 1)])).data;
      expect(changed(repaired, scale(edit(repaired))).data.walls.single.length, 8);
      final image = planOf(
        walls: [wall('s', 0, 0, 4, 0)],
        more: {
          'image': {'at': 'x'},
        },
      );
      expectRefused(image, PlanRefusalReason.unreadableImage, scale);
      expect((scale(edit(image)) as PlanRefused).message, contains('Remove it first'));
    });

    test('keeps openings at their wall\'s end, at a joint and at each other', () {
      // Turned first, so that nothing is at a whole step.
      final plan = planOf(
        walls: [...rectangle(0, 0, 4, 3), wall('m', 1.7, 0, 1.7, 3), wall('c', 2.9, -1, 2.9, 1)],
        openings: [
          door('a', 's', 0, 1.7),
          door('b', 's', 1.7, 0.6),
          window('c1', 's', 2.3, 0.6),
          window('c2', 's', 2.9, 1.1),
        ],
      );
      for (final factor in [0.0371, 0.313, 7.77, 111.1, 1000.0]) {
        var data = changed(plan, edit(plan).rotate(['s', 'e', 'n', 'w', 'm', 'c'], 17.3)).data;
        data = changed(data, edit(data).setScale(const PlanPoint(3, 3), const PlanPoint(4, 3), factor)).data;
        expect((data['a']! as PlanOpening).offset, 0);
        final wall = wallOf(data, 's');
        final ends = [
          for (final opening in data.openings) ...[opening.offset, opening.far],
        ];
        expect(ends[1], near(ends[2], 2e-6));
        expect(ends[3], near(ends[4], 2e-6));
        expect(ends[5], near(ends[6], 2e-6));
        expect(ends[7], near(wall.length, 2e-6));
      }
    });
  });

  group('joints on slanted walls are kept', () {
    /// A crooked room, a wall across it, one onto that one, and one into the
    /// place where two cross.
    PlanData crooked(math.Random random) {
      double off() => (random.nextDouble() - 0.5) * 0.7;
      final corners = [
        PlanPoint(off(), off()),
        PlanPoint(5 + off(), off()),
        PlanPoint(5 + off(), 4 + off()),
        PlanPoint(off(), 4 + off()), //
      ];
      var data = planOf();
      String draw(PlanPoint a, PlanPoint b) {
        final change = PlanCommands(data).addWall(a, b) as PlanChanged;
        data = change.data;
        return change.created.single;
      }

      PlanPoint on(String id, double share) => wallOf(data, id).pointAt(wallOf(data, id).length * share);
      final [s, e, n, w] = [for (var i = 0; i < 4; i++) draw(corners[i], corners[(i + 1) % 4])];
      final across = draw(on(w, 0.3 + random.nextDouble() * 0.4), on(e, 0.3 + random.nextDouble() * 0.4));
      draw(on(across, 0.3), on(n, 0.6));
      final up = draw(on(s, 0.7) - const PlanPoint(0, 1), on(n, 0.2) + const PlanPoint(0, 1));
      final crossing = data.analysis.walls
          .stationsOf(data.analysis.walls.indexOf(across)!)
          .firstWhere((station) => data.walls[station.other].id == up);
      draw(on(s, 0.2), wallOf(data, across).pointAt(crossing.distance));
      return data;
    }

    test('through scales from x0.01 to x1000, turns, moves and mirrors', () {
      for (var seed = 0; seed < 40; seed++) {
        final random = math.Random(seed);
        final data = crooked(random);
        final joints = jointsOf(data);
        expect(joints.where((joint) => joint.contains(' on ')), hasLength(greaterThanOrEqualTo(6)));
        final named = changed(data, PlanCommands(data).nameRoom(data.analysis.faces.first.labelPoint, 'Room')).data;
        final all = [for (final wall in named.walls) wall.id];
        for (final factor in [0.01, 0.0313, 0.37, 1.7, 12.3, 1000.0]) {
          final after = changed(
            named,
            PlanCommands(named).setScale(const PlanPoint(0.3, 0.7), const PlanPoint(1.3, 0.7), factor),
          ).data;
          expect(jointsOf(after), joints, reason: 'seed $seed, x$factor');
          expect(after.analysis.faceOfRoom, hasLength(1), reason: 'seed $seed, x$factor');
        }
        var data2 = named;
        for (var step = 0; step < 12; step++) {
          final commands = PlanCommands(data2);
          final outcome = switch (step % 4) {
            0 => commands.rotate(all, random.nextDouble() * 360),
            1 => commands.move(all, random.nextDouble() * 9 - 4, random.nextDouble() * 9 - 4),
            2 => commands.mirror(all, PlanFlip.values[step ~/ 4 % 2]),
            _ => commands.setScale(const PlanPoint(1, 1), const PlanPoint(2, 1), step == 3 ? 40 : 0.2),
          };
          data2 = changed(data2, outcome).data;
          expect(jointsOf(data2), joints, reason: 'seed $seed, step $step');
          expect(data2.analysis.faceOfRoom, hasLength(1), reason: 'seed $seed, step $step');
        }
      }
    });

    test('of walls that each end on the next', () {
      // No wall can be put back before the one it is on.
      var data = planOf(
        walls: [
          wall('a', 0.13, 0, 3.7, 1),
          wall('b', 3, 0, 2.9, 4.1),
          wall('c', 4, 3, -1, 2.9),
          wall('d', 1, 4, 1.1, 0),
        ],
      );
      PlanPoint meet(String one, String two) {
        final a = wallOf(data, one), b = wallOf(data, two);
        final along = a.b - a.a, other = b.b - b.a;
        return a.a + along * ((b.a - a.a).cross(other) / along.cross(other));
      }

      final ends = {'a': meet('a', 'b'), 'b': meet('b', 'c'), 'c': meet('c', 'd'), 'd': meet('d', 'a')};
      data = planOf(
        walls: [
          for (final MapEntry(key: id, value: end) in ends.entries)
            wall(id, wallOf(data, id).a.x, wallOf(data, id).a.y, end.normalized.x, end.normalized.y),
        ],
      );
      expect(jointsOf(data), {'a.b on b', 'b.b on c', 'c.b on d', 'd.b on a'});
      for (final factor in [0.03, 3.3, 777.7, 1000.0]) {
        final after = changed(
          data,
          edit(data).setScale(const PlanPoint(0.1, 0.2), const PlanPoint(1.1, 0.2), factor),
        ).data;
        expect(jointsOf(after), jointsOf(data), reason: 'x$factor');
      }
    });

    test('of the copies of a selection', () {
      final data = crooked(math.Random(7));
      final change = changed(data, edit(data).duplicate([for (final wall in data.walls) wall.id]));
      final copies = planOf(walls: [for (final id in change.created) change.data[id]!.json]);
      expect(jointsOf(copies).length, jointsOf(data).length);
      expect(copies.analysis.faces, hasLength(data.analysis.faces.length));
    });

    test('or the change is refused: a joint can'
        't be on two walls that part', () {
      // No turn or scale does this; the check is what holds if one ever would.
      final data = planOf(walls: [wall('a', 0, 0, 4, 0), wall('b', 2, -2, 2, 2), wall('t', 2, 0, 3, 3)]);
      final graph = data.analysis.walls;
      final all = {for (var joint = 0; joint < graph.joints.length; joint++) joint};
      expect(moveJoints(graph, all, (point) => point * 3), isNotNull);
      expect(
        moveJoints(graph, all, (point) => point.x == 2 && point.y != 0 ? const PlanPoint(9, 9) + point : point),
        isNull,
      );
    });

    test('of ends stored 0.000001 m apart, which become one', () {
      final data = planOf(walls: [wall('a', 0, 0, 1, 0), wall('b', 1.000001, 0, 1, 1)]);
      final after = changed(data, edit(data).setScale(origin, const PlanPoint(1, 0), 1000)).data;
      expect(wallOf(after, 'a').b, wallOf(after, 'b').a);
    });
  });

  group('undo', () {
    test('restores the exact bytes when the box was read again between', () {
      // Bytes this version wouldn't write itself.
      final data = codec.decode(
        jsonDecode('{"walls":[{"b":[4.0,0],"id":"s","a":[0,0.12345678901]}],"pins":[],"v":1,"scaled":false,"z":[1.0]}'),
        1,
      );
      final bytes = encoded(data);
      final change = changed(data, edit(data).moveWallEnd('s', WallEnd.a, const PlanPoint(1, 1)));
      final (undone, redo) = change.undo!.apply(reread(change.data));
      expect(encoded(undone! as PlanData), bytes);
      final (redone, again) = redo.apply(reread(undone as PlanData));
      expect(encoded(redone! as PlanData), encoded(change.data));
      expect(encoded(again.apply(redone).$1! as PlanData), bytes);
    });

    test('over other data changes nothing, and neither does its inverse', () {
      final data = house();
      final change = changed(data, edit(data).move(['s'], 0, -1));
      final outside = changed(change.data, edit(change.data).renameRoom('r', 'Elsewhere')).data;
      final (kept, inverse) = change.undo!.applyTo(outside);
      expect(kept, same(outside));
      expect(encoded(inverse.applyTo(kept).$1), encoded(outside));
      expect(change.undo!.applyTo(data).$1, same(data));
    });

    test('keeps the items that didn\'t change as they are', () {
      final data = house();
      final change = changed(data, edit(data).renameRoom('r', 'Bath'));
      expect(change.data.itemsOf(PlanList.walls), same(data.itemsOf(PlanList.walls)));
      expect(change.data['u'], same(data['u']));
      expect(change.data.analysis.walls, same(data.analysis.walls));
    });
  });
}
