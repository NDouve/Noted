// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/plan_model.dart';

import 'plan_test_support.dart';

void main() {
  /// Stored data with [problem], and an edit that would make it in a plan
  /// without it.
  final cases =
      <(String, PlanData Function(), PlanData Function(), PlanOutcome Function(PlanCommands), PlanRefusalReason)>[
        (
          'wallTooShort x',
          () => planOf(walls: [wall('x', 1, 1, 1.009, 1)]),
          () => planOf(walls: [wall('x', 1, 1, 2, 1)]),
          (c) => c.moveWallEnd('x', WallEnd.b, const PlanPoint(1.009, 1)),
          PlanRefusalReason.tinySegment,
        ),
        (
          'outOfBounds x',
          () => planOf(walls: [wall('x', 1, 1, 100000.1, 1)]),
          () => planOf(walls: [wall('x', 1, 1, 2, 1)]),
          (c) => c.moveWallEnd('x', WallEnd.b, const PlanPoint(100000.1, 1)),
          PlanRefusalReason.outOfBounds,
        ),
        (
          'outOfBounds x',
          () => planOf(symbols: [symbol('x', 'bed', 'furniture', 0, -100001)]),
          () => planOf(symbols: [symbol('x', 'bed', 'furniture', 0, 0)]),
          (c) => c.move(['x'], 0, -100001),
          PlanRefusalReason.outOfBounds,
        ),
        (
          'outOfBounds x',
          () => planOf(pins: [pin('x', 100001, 0)]),
          () => planOf(pins: [pin('x', 0, 0)]),
          (c) => c.changePin('x', at: const PlanPoint(100001, 0)),
          PlanRefusalReason.outOfBounds,
        ),
        (
          'wallsOverlap x y',
          () => planOf(walls: [wall('x', 0, 0, 2, 0), wall('y', 1, 0, 3, 0)]),
          () => planOf(walls: [wall('x', 0, 0, 2, 0), wall('y', 1, 1, 3, 1)]),
          (c) => c.move(['y'], 0, -1),
          PlanRefusalReason.overlap,
        ),
        (
          'openingWithoutWall d',
          () => planOf(walls: [wall('x', 0, 0, 2, 0)], openings: [door('d', 'gone', 0, 1)]),
          // An edit can't make this one: the door goes with its wall.
          () => planOf(walls: [wall('x', 0, 0, 2, 0)]),
          (c) => c.addOpening(OpeningKind.door, 'gone', offset: 0),
          PlanRefusalReason.notFound,
        ),
        (
          'openingOutsideWall d',
          () => planOf(walls: [wall('x', 0, 0, 2, 0)], openings: [door('d', 'x', 1.5, 1)]),
          () => planOf(walls: [wall('x', 0, 0, 3, 0)], openings: [door('d', 'x', 1.5, 1)]),
          (c) => c.setWallLength('x', 2),
          PlanRefusalReason.openingOutsideWall,
        ),
        (
          'openingOutsideWall d',
          () => planOf(walls: [wall('x', 0, 0, 2, 0)], openings: [window('d', 'x', -0.1, 1)]),
          () => planOf(walls: [wall('x', 0, 0, 2, 0)], openings: [window('d', 'x', 0, 1)]),
          (c) => c.changeOpening('d', offset: -0.1),
          PlanRefusalReason.openingOutsideWall,
        ),
        (
          'openingsOverlap d f',
          () => planOf(walls: [wall('x', 0, 0, 4, 0)], openings: [door('f', 'x', 1, 1), door('d', 'x', 1.9, 1)]),
          () => planOf(walls: [wall('x', 0, 0, 4, 0)], openings: [door('f', 'x', 1, 1), door('d', 'x', 2, 1)]),
          (c) => c.changeOpening('d', offset: 1.9),
          PlanRefusalReason.openingsOverlap,
        ),
        (
          'jointInOpening d y',
          () => planOf(walls: [wall('x', 0, 0, 4, 0), wall('y', 1.5, 0, 1.5, 2)], openings: [door('d', 'x', 1, 1)]),
          () => planOf(walls: [wall('x', 0, 0, 4, 0)], openings: [door('d', 'x', 1, 1)]),
          (c) => c.addWall(const PlanPoint(1.5, 0), const PlanPoint(1.5, 2)),
          PlanRefusalReason.jointInOpening,
        ),
        (
          'jointInOpening d y',
          () => planOf(walls: [wall('x', 0, 0, 4, 0), wall('y', 1.5, -2, 1.5, 2)], openings: [window('d', 'x', 1, 1)]),
          () => planOf(walls: [wall('x', 0, 0, 4, 0), wall('y', 2.5, -2, 2.5, 2)], openings: [window('d', 'x', 1, 1)]),
          (c) => c.move(['y'], -1, 0),
          PlanRefusalReason.jointInOpening,
        ),
        (
          'roomsShareFace q r',
          () => planOf(
            rooms: [
              room('r', 'A', ['x', 'y', 'z']),
              room('q', 'B', ['y', 'z', 'x']),
            ],
          ),
          () => planOf(
            walls: rectangle(0, 0, 1, 1),
            rooms: [
              room('r', 'A', ['s', 'e', 'n', 'w']),
              room('q', 'B', ['z']),
            ],
          ),
          (c) => c.assignRoom('q', const PlanPoint(0.5, 0.5)),
          PlanRefusalReason.faceTaken,
        ),
        (
          'imageOutOfBounds',
          () => planOf(more: {'image': tracing(more: {'at': [0, -99998]})}),
          () => planOf(more: {'image': tracing()}),
          (c) => c.changeImage(at: const PlanPoint(0, -99998)),
          PlanRefusalReason.outOfBounds,
        ),
        (
          'imageTooSmall',
          () => planOf(more: {'image': tracing(more: {'metersPerPixel': 0.00001})}),
          () => planOf(more: {'image': tracing()}),
          (c) => c.scaleImage(const PlanPoint(0, 0), const PlanPoint(1, 0), 0.001),
          PlanRefusalReason.imageTooSmall,
        ),
      ];
  for (final (i, (problem, broken, whole, make, reason)) in cases.indexed) {
    test('$problem ($i): shown, no bar to other edits, and no edit makes it', () {
      final data = broken();
      expect(problemsOf(data), [problem]);
      expect(encoded(reread(data)), encoded(data));
      // Every other edit goes on.
      final other = changed(data, edit(data).addSymbol(SymbolKind.bed, const PlanPoint(50, 50))).data;
      expect(problemsOf(other), [problem]);
      final drawn = changed(data, edit(data).addWall(const PlanPoint(40, 40), const PlanPoint(41, 40))).data;
      expect(problemsOf(drawn), [problem]);

      expect(problemsOf(whole()), isEmpty);
      expectRefused(whole(), reason, make);
    });
  }

  test('every kind of problem is here, or with the unusable items or the tracing image', () {
    expect({
      for (final (problem, _, _, _, _) in cases) problem.split(' ').first,
      'unusableItem',
      'unreadableImage',
    }, PlanProblemKind.values.map((kind) => kind.name).toSet());
  });

  test('walls overlap whatever their direction, and touching isn\'t overlapping', () {
    List<String> of(Map<String, Object?> other) => problemsOf(planOf(walls: [wall('x', 0, 0, 2, 0), other]));
    expect(of(wall('y', 2, 0, 0, 0)), ['wallsOverlap x y'], reason: 'reversed');
    expect(of(wall('y', 0, 0, 2, 0)), ['wallsOverlap x y'], reason: 'the same');
    expect(of(wall('y', 0.5, 0, 1, 0)), ['wallsOverlap x y'], reason: 'inside');
    expect(of(wall('y', 0, 0, 5, 0)), ['wallsOverlap x y'], reason: 'from the same corner');
    expect(of(wall('y', 2, 0, 5, 0)), isEmpty, reason: 'end to end');
    expect(of(wall('y', 3, 0, 5, 0)), isEmpty, reason: 'apart on one line');
    expect(of(wall('y', 0, 0.00001, 2, 0.00001)), isEmpty, reason: 'beside it');
    expect(of(wall('y', 0, 0, 2, 0.01)), isEmpty, reason: 'at a small angle');
    expect(problemsOf(planOf(walls: [wall('x', 0, 0, 3, 3), wall('y', 1, 1, 2, 2)])), ['wallsOverlap x y']);
  });

  test('openings may touch each other, a joint and their wall\'s ends', () {
    final data = planOf(
      walls: [wall('x', 0, 0, 3, 0), wall('y', 1, 0, 1, 2), wall('z', 3, 0, 3, 1)],
      openings: [door('d', 'x', 0, 1), door('e', 'x', 1, 1), window('f', 'x', 2, 1)],
    );
    expect(problemsOf(data), isEmpty);
  });

  test('a plan with problems can be repaired step by step', () {
    var data = planOf(
      walls: [wall('x', 0, 0, 2, 0), wall('y', 1, 0, 3, 0), wall('t', 5, 5, 5.001, 5)],
      openings: [door('d', 'x', 1.5, 1), door('g', 'gone', 0, 1)],
    );
    expect(data.analysis.repairCount, 5);
    void run(PlanOutcome Function(PlanCommands c) command) => data = changed(data, command(edit(data))).data;
    run((c) => c.move(['y'], 0, 2));
    run((c) => c.setWallLength('t', 1));
    run((c) => c.changeOpening('d', offset: 0));
    run((c) => c.changeOpening('g', wall: 'y'));
    expect(data.analysis.problems, isEmpty);
    expect(data.analysis.repairCount, 0);
  });

  test('an old problem doesn\'t let a new one of its kind in', () {
    final data = planOf(walls: [wall('x', 0, 0, 2, 0), wall('y', 1, 0, 3, 0), wall('z', 0, 5, 2, 5)]);
    expectRefused(data, PlanRefusalReason.overlap, (c) => c.move(['z'], 0.5, -5));
    // Nor does a second wall in the same opening.
    final open = planOf(walls: [wall('x', 0, 0, 4, 0), wall('y', 1.5, 0, 1.5, 2)], openings: [door('d', 'x', 1, 1)]);
    expectRefused(
      open,
      PlanRefusalReason.jointInOpening,
      (c) => c.addWall(const PlanPoint(1.7, 0), const PlanPoint(1.7, 2)),
    );
  });

  test('deleting an item never makes a problem of another', () {
    // Once x is gone y is a wall again, with a joint in its door; the door had
    // that problem all along.
    final data = planOf(
      walls: [wall('x', 0, 0, 4, 0), wall('y', 0, 0, 4, 0), wall('z', 1.5, 0, 1.5, 2)],
      openings: [door('d', 'y', 1, 1)],
    );
    expect(problemsOf(data), ['wallsOverlap x y', 'jointInOpening d z']);
    expect(problemsOf(changed(data, edit(data).delete(['x'])).data), ['jointInOpening d z']);
    // Nor does it when it moves the places of the ones after it.
    final unusable = planOf(walls: [wall('x', 0, 0, 4, 0), 5]);
    expect(changed(unusable, edit(unusable).delete(['x'])).data.analysis.problems.single.place, (
      list: PlanList.walls,
      index: 0,
    ));
  });
}
