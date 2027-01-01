// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/plan_model.dart';
import 'package:noted_box_plan/src/model/plan_analysis.dart' show debugProblemsFound;
import 'package:noted_box_plan/src/model/plan_walls.dart' show debugEndTests, debugSegmentTests;

import 'plan_test_support.dart';

/// What a file can hold that is too much to check. The tests count the work,
/// not the time.
void main() {
  List<Map<String, Object?>> same(int count) => [for (var i = 0; i < count; i++) wall('w$i', 0, 0, 4, 0)];

  /// Every wall crosses every other one, all in places of their own.
  List<Map<String, Object?>> crossing(int count) => [
    for (var i = 0; i < count; i++) wall('w$i', 0, i * 0.01, 100, (count - i) * 0.01 + 0.003),
  ];

  PlanData stacked(int count) =>
      planOf(walls: [wall('w', 0, 0, 9, 0)], openings: [for (var i = 0; i < count; i++) window('o$i', 'w', 1, 1)]);

  PlanData oneKey(int count) => planOf(
    walls: rectangle(0, 0, 4, 3),
    rooms: [
      for (var i = 0; i < count; i++) room('r$i', 'Room $i', ['s', 'e', 'n', 'w']),
    ],
  );

  /// The work of everything the box does with a plan it has read: its
  /// analysis, its snapshot, and every kind of edit.
  void expectWork(PlanData data, {required int pairs, required int problems, int ends = 0}) {
    debugSegmentTests = debugProblemsFound = debugEndTests = 0;
    final reason = data.analysis.overCap;
    expect(reason, isNotNull);
    expect(data.analysis.isChecked, isFalse);
    expect(data.analysis.problems, isEmpty);
    expect(data.analysis.repairCount, 0);
    expect(data.analysis.faces, isEmpty);
    expect(data.analysis.faceOfRoom, isEmpty);
    expect(data.analysis.faceAt(const PlanPoint(1, 1)), isNull);
    expect(codec.snapshotText(data), contains('\nThe plan is too large to check'));
    expect(edit(data).addWall(const PlanPoint(0, 50), const PlanPoint(1, 50)), isA<PlanRefused>());
    // The data is another object after a change of units, and is checked again.
    final other = (edit(data).setUnits(PlanUnits.imperial) as PlanChanged).data;
    expect(other.analysis.overCap, reason);
    expect(other == reread(other), isTrue);
    expect(debugSegmentTests, lessThanOrEqualTo(pairs));
    expect(debugProblemsFound, lessThanOrEqualTo(2 * problems));
    expect(debugEndTests, lessThanOrEqualTo(ends));
  }

  const most = PlanLimits.problems + 1;

  group('the work stops', () {
    test('at too many walls on each other', () {
      final data = planOf(walls: same(1000));
      expect(data.analysis.overCap, PlanRefusalReason.tooManyProblems);
      expect(data.analysis.walls.overlaps, hasLength(most));
      expectWork(
        planOf(walls: same(1000)),
        pairs: most,
        problems: 0,
        ends: 2000 * 1999 ~/ 2,
      );
    });

    test('at too many crossings', () {
      final data = planOf(walls: crossing(999));
      expect(data.analysis.overCap, PlanRefusalReason.tooManyCrossings);
      final walls = data.analysis.walls;
      expect(walls.crossingCount, PlanLimits.crossings + 1);
      expect([for (var i = 0; i < 999; i++) ...walls.stationsOf(i)], hasLength(2 * walls.crossingCount));
      expectWork(planOf(walls: crossing(999)), pairs: PlanLimits.crossings + 1, problems: 0);
    });

    test('at too many openings on each other', () {
      expect(stacked(1000).analysis.overCap, PlanRefusalReason.tooManyProblems);
      expectWork(stacked(1000), pairs: 0, problems: most);
    });

    test('at too many names for one room', () {
      expect(oneKey(500).analysis.overCap, PlanRefusalReason.tooManyProblems);
      expectWork(oneKey(500), pairs: 6, problems: most, ends: 8);
    });

    test('at too many joints in openings', () {
      final data = planOf(
        walls: [wall('w', 0, 0, 900, 0), for (var i = 1; i < 100; i++) wall('v$i', i, 0, i, 1)],
        openings: [for (var i = 0; i < 41; i++) window('o$i', 'w', 0.5, 99)],
      );
      expect(data.analysis.overCap, PlanRefusalReason.tooManyProblems);
    });
  });

  group('no work is done far over a cap', () {
    final plans = <String, (PlanRefusalReason, PlanData Function())>{
      'walls on each other': (PlanRefusalReason.tooManyWalls, () => planOf(walls: same(8000))),
      'crossing walls': (PlanRefusalReason.tooManyWalls, () => planOf(walls: crossing(8000))),
      'stacked openings': (PlanRefusalReason.tooManyOpenings, () => stacked(8000)),
      'names for one room': (PlanRefusalReason.tooManyRooms, () => oneKey(8000)),
      'symbols': (
        PlanRefusalReason.tooManySymbols,
        () => planOf(symbols: [for (var i = 0; i < 8000; i++) symbol('y$i', 'bed', 'furniture', 0, 0)]),
      ),
      'items no version can use': (PlanRefusalReason.tooManyPins, () => planOf(pins: List.filled(8000, 5))),
    };
    for (final MapEntry(key: name, value: (reason, plan)) in plans.entries) {
      test('of $name', () {
        final data = plan();
        expectWork(data, pairs: 0, problems: 0);
        expect(data.analysis.overCap, reason);
        // The joints of too many walls are no work either.
        if (reason != PlanRefusalReason.tooManyWalls) return;
        expect(data.analysis.walls.joints, hasLength(2 * data.walls.length));
        expect(data.analysis.walls.faces, isEmpty);
        expect(data.analysis.walls.overlaps, isEmpty);
        expect(data.analysis.walls.crossingCount, 0);
        expect(debugEndTests + debugSegmentTests, 0);
      });
    }
  });

  test('exactly 4,000 problems are checked, one more isn\'t', () {
    // 89 openings on each other are 3,916 pairs, 84 pins are the rest.
    PlanData plan(int pins) => planOf(
      walls: [wall('w', 0, 0, 9, 0)],
      openings: [for (var i = 0; i < 89; i++) window('o$i', 'w', 1, 1)],
      pins: List.filled(pins, 5),
    );
    final full = plan(84);
    expect(full.analysis.isChecked, isTrue);
    expect(full.analysis.problems, hasLength(PlanLimits.problems));
    expect(full.analysis.repairCount, 89 + 84);
    final over = plan(85);
    expect(over.analysis.overCap, PlanRefusalReason.tooManyProblems);
    // A delete brings it back. The problems that show then are old ones.
    final back = changed(over, edit(over).delete(const [], places: [(list: PlanList.pins, index: 0)])).data;
    expect(back.analysis.problems, hasLength(PlanLimits.problems));
    expect(changed(back, edit(back).delete(['o0'])).data.analysis.isChecked, isTrue);
  });

  test('an unchecked plan takes deletes, layers, units and display, and nothing else', () {
    final data = planOf(
      walls: rectangle(0, 0, 4, 3),
      openings: [door('d', 's', 1, 1)],
      rooms: [
        room('r', 'Kitchen', ['s', 'e', 'n', 'w']),
      ],
      symbols: [symbol('y', 'bed', 'furniture', 1, 1)],
      pins: [for (var i = 0; i < 201; i++) pin('p$i', 1, 1)],
    );
    expect(data.analysis.overCap, PlanRefusalReason.tooManyPins);
    const at = PlanPoint(2, 2), far = PlanPoint(9, 9);
    final refused = <String, PlanOutcome Function(PlanCommands c)>{
      'addWall': (c) => c.addWall(at, far),
      'moveWallEnd': (c) => c.moveWallEnd('s', WallEnd.a, const PlanPoint(-1, 0)),
      'setWallLength': (c) => c.setWallLength('s', 5),
      'addOpening': (c) => c.addOpening(OpeningKind.window, 'n', offset: 0),
      'changeOpening': (c) => c.changeOpening('d', offset: 0),
      'nameRoom': (c) => c.nameRoom(at, 'x'),
      'renameRoom': (c) => c.renameRoom('r', 'x'),
      'assignRoom': (c) => c.assignRoom('r', at),
      'addSymbol': (c) => c.addSymbol(SymbolKind.bed, at),
      'changeSymbol': (c) => c.changeSymbol('y', angle: 3),
      'addPin': (c) => c.addPin(at, pageLink),
      'changePin': (c) => c.changePin('p0', at: far),
      'move': (c) => c.move(['y'], 1, 1),
      'rotate': (c) => c.rotate(['y'], 1),
      'mirror': (c) => c.mirror(['y'], PlanFlip.topToBottom),
      'duplicate': (c) => c.duplicate(['y']),
      'acceptScale': (c) => c.acceptScale(),
      'setScale': (c) => c.setScale(at, far, 1),
    };
    for (final MapEntry(key: name, value: run) in refused.entries) {
      expectRefused(data, PlanRefusalReason.tooManyPins, run);
      final outcome = run(edit(data)) as PlanRefused;
      expect(outcome.isUnchecked, isTrue, reason: name);
      expect(outcome.message, 'This plan is too large to check. A plan holds 200 pins. Delete items first.');
    }
    for (final run in <PlanOutcome Function(PlanCommands c)>[
      (c) => c.setLayer(PlanLayer.furniture, visible: false),
      (c) => c.setUnits(PlanUnits.imperial),
      (c) => c.setDisplay(decimals: 4),
      (c) => c.delete(['y']),
    ]) {
      expect(changed(data, run(edit(data))).data.analysis.isChecked, isFalse);
    }
    // Locks still count.
    final locked = changed(data, edit(data).setLayer(PlanLayer.structure, locked: true)).data;
    expectRefused(locked, PlanRefusalReason.layerLocked, (c) => c.delete(['p0']));

    final text = codec.snapshotText(data);
    expect(
      text,
      contains('Unscaled.\nThe plan is too large to check: its rooms and problems aren\'t known.\nRoom names:'),
    );
    expect(text, contains('\n- Kitchen\n'));
    expect(text, isNot(contains('repair')));

    // One pin fewer and it is a plan like any other, its rooms known.
    final change = changed(data, edit(data).delete(['p7', 's']));
    expect(change.note, '1 door or window was deleted with the walls.');
    final whole = changed(data, edit(data).delete(['p7'])).data;
    expect(whole.analysis.isChecked, isTrue);
    expect(whole.analysis.faceOfRoom.keys, ['r']);
    expect(edit(whole).renameRoom('r', 'x'), isA<PlanChanged>());
  });

  test('items that can\'t be saved go from an unchecked plan without checking it', () {
    final data = codec.decode({
      'v': 1,
      'walls': [
        for (final json in same(8000)) {...json, if (json['id'] != 'w7') 'later': double.infinity},
        ...same(1001).map((json) => {...json, 'id': 'x${json['id']}'}),
      ],
    }, 1);
    debugSegmentTests = debugProblemsFound = debugEndTests = 0;
    final after = (edit(data).removeUnwritable() as PlanChanged).data;
    expect(debugSegmentTests + debugProblemsFound + debugEndTests, 0);
    expect(after.walls, hasLength(1002));
    expect(after.analysis.overCap, PlanRefusalReason.tooManyWalls);
    expect(edit(after).delete(['w7']), isA<PlanChanged>());
  });

  test('an edit that would make a plan unchecked is refused with the cap it hits', () {
    // 63 openings on a wall and its copy next to it: 1,953 pairs each. A third
    // is over 4,000.
    final data = planOf(
      walls: [wall('x', 0, 0, 9, 0), wall('y', 0, 5, 9, 5)],
      openings: [
        for (final on in ['x', 'y'])
          for (var i = 0; i < 63; i++) window('$on$i', on, 1, 1),
      ],
    );
    expect(data.analysis.isChecked, isTrue);
    expectRefused(data, PlanRefusalReason.tooManyProblems, (c) => c.duplicate(['x']));
    final outcome = edit(data).duplicate(['x']) as PlanRefused;
    expect(outcome.isUnchecked, isFalse);
    expect(outcome.message, contains('4,000 problems'));
  });
}
