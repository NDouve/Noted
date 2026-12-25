// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/plan_model.dart';

import 'plan_test_support.dart';

// The vectors are the oracle; this has what they leave out.
void main() {
  PlanSnap snap(
    PlanData data,
    double x,
    double y, {
    PlanPoint? anchor,
    Set<PlanSnapKind> kinds = allSnaps,
    double radius = 0.08,
  }) => snapPoint(data, PlanPoint(x, y), anchor: anchor, kinds: kinds, radius: radius);

  test('a locked layer is snapped to, a hidden one not', () {
    PlanData layered(Map<String, Object?> state) => planOf(
      walls: [wall('a', 2, 0, 4, 0)],
      more: {
        'layers': {'structure': state},
      },
    );
    expect(snap(layered({'locked': true}), 2.01, 0.01).kind, PlanSnapKind.endpoint);
    expect(snap(layered({'visible': false}), 2.01, 0.01).kind, PlanSnapKind.grid);
  });

  // P-HIDDEN has the new wall refused, so what it snaps to is shown here.
  test('no part of a hidden wall is a snap target', () {
    PlanData shown(bool visible) => planOf(
      walls: [wall('a', 2, 0, 4, 0)],
      more: {
        'layers': {
          'structure': {'visible': visible},
        },
      },
    );
    const anchor = PlanPoint(3.5, 2);
    for (final (kind, x) in [
      (PlanSnapKind.endpoint, 2.02),
      (PlanSnapKind.midpoint, 3.02),
      (PlanSnapKind.perpendicular, 3.52),
      (PlanSnapKind.wall, 2.5),
    ]) {
      final seen = snap(shown(true), x, 0.01, anchor: anchor, kinds: {kind});
      expect((seen.kind, seen.wall), (kind, 'a'));
      final hidden = snap(shown(false), x, 0.01, anchor: anchor, kinds: {kind});
      expect((hidden.kind, hidden.wall, hidden.point), (PlanSnapKind.none, null, PlanPoint(x, 0.01)));
    }
  });

  test('every kind in its order, and the wall it is on', () {
    final data = planOf(walls: [wall('a', 2, 0, 4, 0)]);
    const anchor = PlanPoint(3, 2);
    // The midpoint is the perpendicular's foot, on the wall, on the grid and at 270°.
    final order = [...allSnaps]..remove(PlanSnapKind.endpoint);
    for (var i = 0; i < order.length; i++) {
      final found = snap(data, 3.001, 0.001, anchor: anchor, kinds: order.skip(i).toSet());
      expect(found.kind, order[i]);
      expect(found.wall, i < 3 ? 'a' : null);
    }
  });

  test('a wall being drawn again isn\'t snapped to', () {
    final data = planOf(walls: [wall('a', 2, 0, 4, 0)]);
    final found = snapPoint(
      data,
      const PlanPoint(2.03, 0.03),
      radius: 0.08,
      except: {'a'},
      kinds: {PlanSnapKind.endpoint},
    );
    expect(found.kind, PlanSnapKind.none);
  });

  test('noise doesn\'t decide between two walls as near', () {
    // As doubles 0.4 is further from 0.3 than 0.2 is.
    final data = planOf(walls: [wall('b', 0, 0.2, 1, -1), wall('a', 0, 0.4, 1, 2)]);
    expect(snap(data, 0, 0.3, kinds: {PlanSnapKind.endpoint}, radius: 0.2).wall, 'a');
  });

  test('the grid is the plan\'s own', () {
    expect(snap(planOf(more: {'units': 'imperial'}), 0.15, 0, kinds: {PlanSnapKind.grid}).point.x, near(0.1524));
  });

  test('a snapped point is at a step and never -0', () {
    final found = snap(planOf(), -0.0000000001, 0.12345678949, kinds: const {});
    expect(found.point, const PlanPoint(0, 0.123456789));
    expect(found.point.x.isNegative, isFalse);
  });

  test('a typed point wins, both parts or one', () {
    const anchor = PlanPoint(0, 0), raw = PlanPoint(3, 4);
    const snapped = PlanSnap(PlanPoint(0, 5), PlanSnapKind.endpoint);
    PlanEntry typed({String? length, String? angle}) =>
        typedPoint(snapped, raw: raw, anchor: anchor, units: PlanUnits.metric, length: length, angle: angle);
    expect(typed().snap, same(snapped));
    expect(typed(length: '2').snap!.point, const PlanPoint(0, 2));
    expect(typed(angle: '180').snap!.point, const PlanPoint(-5, 0));
    expect(typed(length: '2', angle: '-90').snap!.point, const PlanPoint(0, -2));
    expect(typed(length: '2').snap!.kind, PlanSnapKind.typed);
    expect(typed(length: '1,5').refused, PlanRefusalReason.invalidLength);
    expect(typed(angle: 'x').refused, PlanRefusalReason.invalidAngle);
  });
}
