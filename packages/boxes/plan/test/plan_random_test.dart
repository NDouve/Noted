// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/plan_model.dart';

import 'plan_test_support.dart';

/// Random edits of a plan small enough that walls meet, cross and close rooms
/// all the time.
final class RandomEdits {
  RandomEdits(this.seed) : random = Random(seed);

  final int seed;
  final Random random;
  int _ids = 0;

  T pick<T>(List<T> from) => from[random.nextInt(from.length)];

  /// Mostly on a coarse grid, so ends meet; else anywhere.
  double coordinate() => random.nextInt(5) == 0 ? random.nextDouble() * 8 : random.nextInt(5) * 2.0;

  PlanPoint point(PlanData data) {
    if (data.walls.isNotEmpty && random.nextInt(3) == 0) {
      final wall = pick(data.walls);
      return wall.pointAt(wall.length * random.nextDouble());
    }
    return PlanPoint(coordinate(), coordinate());
  }

  List<String> selection(PlanData data) {
    final all = [
      for (final list in PlanList.values)
        for (final item in data.itemsOf(list).whereType<UsableItem>()) item.id,
    ];
    if (all.isEmpty) return const [];
    if (random.nextInt(3) == 0) return all;
    return {for (var i = 0; i <= random.nextInt(4); i++) pick(all)}.toList();
  }

  /// A plan to start from: some with problems and items this version can't use.
  PlanData start() {
    if (random.nextInt(3) > 0) return codec.create();
    return planOf(
      walls: [
        ...rectangle(0, 0, 4, 4),
        wall('o1', 0, 6, 4, 6),
        wall('o2', 2, 6, 6, 6),
        {
          'id': 's',
          'a': [1, 1],
          'b': [2, 2],
        },
        {
          ...wall('odd', 6.12345678, 0, 6.12345678, 4),
          'unknown': [1.5, null],
        },
      ],
      openings: [
        door('od', 'gone', 0, 1),
        {'id': 'half', 'kind': 'door'},
      ],
      rooms: [
        room('r1', 'Kitchen', ['s', 'e', 'n', 'w'], 1, 1),
      ],
      symbols: [symbol('y1', 'piano', 'furniture', 1, 1), symbol('y2', 'bed', 'furniture', 1, 1)],
      more: {
        'later': true,
        'layers': {'hvac': 1},
      },
    );
  }

  /// A random edit and its name.
  (String, PlanOutcome) next(PlanData data) {
    final commands = PlanCommands(data, newId: () => 'id${_ids++}');
    WallEnd end() => pick(WallEnd.values);
    final rooms = data.rooms, faces = data.analysis.faces;
    switch (random.nextInt(24)) {
      case <= 7:
        return ('add a wall', commands.addWall(point(data), point(data)));
      case 8 when data.walls.isNotEmpty:
        return ('move an end', commands.moveWallEnd(pick(data.walls).id, end(), point(data)));
      case 9 when data.walls.isNotEmpty:
        return ('set a length', commands.setWallLength(pick(data.walls).id, random.nextDouble() * 6));
      case 10 when data.walls.isNotEmpty:
        final wall = pick(data.walls);
        return (
          'add an opening',
          commands.addOpening(pick(OpeningKind.values), wall.id, offset: random.nextDouble() * wall.length, width: 0.5),
        );
      case 11 when data.openings.isNotEmpty:
        return (
          'change an opening',
          commands.changeOpening(
            pick(data.openings).id,
            offset: random.nextDouble() * 3,
            kind: pick(OpeningKind.values),
          ),
        );
      case 12 || 13 when faces.isNotEmpty:
        return ('name a room', commands.nameRoom(pick(faces).labelPoint, 'Room ${_ids++}'));
      case 14 when faces.isNotEmpty && rooms.isNotEmpty:
        return ('assign a room', commands.assignRoom(pick(rooms).id, pick(faces).labelPoint));
      case 15:
        return (
          'add a symbol',
          commands.addSymbol(pick(SymbolKind.values), point(data), angle: random.nextDouble() * 360),
        );
      case 16:
        return ('add a pin', commands.addPin(point(data), pageLink));
      case 17:
        return ('move', commands.move(selection(data), random.nextInt(5) - 2, random.nextDouble() * 2 - 1));
      case 18:
        return ('rotate', commands.rotate(selection(data), pick([90.0, 45.0, random.nextDouble() * 360])));
      case 19:
        return ('mirror', commands.mirror(selection(data), pick(PlanFlip.values)));
      case 20:
        return ('duplicate', commands.duplicate(selection(data).take(3)));
      case 21:
        final places = [
          for (final list in PlanList.values)
            for (final (index, item) in data.itemsOf(list).indexed)
              if (item is UnusableItem) (list: list, index: index),
        ];
        return places.isNotEmpty && random.nextInt(3) == 0
            ? ('delete by place', commands.delete(const [], places: [pick(places)]))
            : ('delete', commands.delete(selection(data).take(2)));
      case 22:
        return ('scale', commands.setScale(point(data), point(data), pick([0.5, 3.0, 4.0])));
      case 23:
        return (
          'lock',
          commands.setLayer(pick(PlanLayer.values), locked: random.nextInt(4) == 0, visible: random.nextInt(5) > 0),
        );
      default:
        return ('add a wall', commands.addWall(point(data), point(data)));
    }
  }
}

/// Whether two boundaries are one region.
bool sameRegion(PlanFace a, PlanFace b) {
  if (a.points.length != b.points.length) return false;
  for (var i = 0; i < a.points.length; i++) {
    if (a.points[i].distanceTo(b.points[i]) > 1e-5) return false;
  }
  return a.labelPoint.distanceTo(b.labelPoint) < 1e-4;
}

void main() {
  test('random edits: valid or refused, undone to the byte, and no name moves by itself', () {
    final accepted = <String, int>{}, refusals = <PlanRefusalReason>{};
    var keptRooms = 0, lostRooms = 0;
    for (var seed = 0; seed < 250; seed++) {
      final edits = RandomEdits(seed);
      var data = edits.start();
      final history = <(String, PlanChanged)>[];
      for (var step = 0; step < 60; step++) {
        final bytes = encoded(data);
        final (name, outcome) = edits.next(data);
        final reason = 'seed $seed, step $step: $name';
        expect(encoded(data), bytes, reason: reason);
        if (outcome is PlanRefused) refusals.add(outcome.reason);
        if (outcome is! PlanChanged) continue;
        accepted.update(name, (count) => count + 1, ifAbsent: () => 1);
        try {
          checkChange(data, outcome);
        } on TestFailure catch (failure) {
          fail('$reason: ${failure.message}');
        }
        final after = outcome.data;

        data.analysis.faceOfRoom.forEach((id, face) {
          final room = after[id] as PlanRoom?;
          if (room == null) return expect(name, 'delete', reason: reason);
          final now = after.analysis.faceOfRoom[id];
          if (now == null) {
            lostRooms++;
            if (name != 'scale') expect(room.at, face.labelPoint, reason: '$reason: where the name was');
            return;
          }
          keptRooms++;
          // The key is the walls and their direction. A name given again by
          // the user may go anywhere.
          if (name == 'assign a room') return;
          final still = face.key.every((wall) => jsonEncode(data[wall]!.json) == jsonEncode(after[wall]?.json));
          if (still) expect(sameRegion(face, now), isTrue, reason: '$reason: ${room.name} is somewhere else');
          if (name != 'mirror') expect(now.key, face.key, reason: reason);
        });
        history.add((bytes, outcome));
        // Now and then the box is read again, as the host does.
        data = edits.random.nextInt(3) == 0 ? reread(after) : after;
      }
      for (final (bytes, change) in history.reversed) {
        data = change.undo!.applyTo(data).$1;
        expect(encoded(data), bytes, reason: 'seed $seed, undone from the last edit on');
      }
    }
    // The run did reach what it is for.
    expect(accepted.values.fold(0, (sum, count) => sum + count), greaterThan(4000), reason: '$accepted');
    expect(accepted, hasLength(greaterThanOrEqualTo(17)), reason: '$accepted');
    expect(refusals, hasLength(greaterThanOrEqualTo(12)), reason: '$refusals');
    expect(keptRooms, greaterThan(1000));
    expect(lostRooms, greaterThan(50));
  });
}
