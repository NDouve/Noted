// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/plan_model.dart';
import 'package:noted_box_plan/src/model/plan_geometry.dart';
import 'package:noted_box_plan/src/model/plan_joints.dart';

import 'plan_test_support.dart';

/// [sixtyFourths] of an inch as feet and inches, worked out in whole numbers.
String _feetAndInches(int sixtyFourths) {
  var above = sixtyFourths % 64, below = 64;
  while (above > 0 && above.isEven) {
    above ~/= 2;
    below ~/= 2;
  }
  final inches = sixtyFourths ~/ 64;
  return [
    "${inches ~/ 12}'",
    if (inches % 12 > 0 || above == 0) '${inches % 12}',
    if (above > 0) '$above/$below',
  ].join(' ').replaceFirst(RegExp(r'$'), '"');
}

/// The plan after a wall of the [typed] length was drawn in [empty], saved and
/// read again.
PlanWall _drawn(PlanData empty, String typed) {
  const anchor = PlanPoint(0, 0);
  final entry = typedPoint(
    const PlanSnap(PlanPoint(1, 0), PlanSnapKind.none),
    raw: const PlanPoint(1, 0),
    anchor: anchor,
    units: empty.units,
    length: typed,
  );
  final outcome = edit(empty).addWall(anchor, entry.snap!.point);
  if (outcome is! PlanChanged) fail('$typed: ${(outcome as PlanRefused).message}');
  return reread(outcome.data).walls.single;
}

/// Whether an opening at [offset] of [width] is taken on a wall of 4 m.
bool _fits(double offset, double width) =>
    edit(planOf(walls: [wall('w', 0, 0, 4, 0)])).addOpening(OpeningKind.window, 'w', offset: offset, width: width)
        is PlanChanged;

void main() {
  group('a coordinate', () {
    test('is saved to 0.000000001 m, half away from zero', () {
      expect(normalize(0.0000000014), 0.000000001);
      expect(normalize(0.0000000015), 0.000000002);
      expect(normalize(-0.0000000015), -0.000000002);
      expect(normalize(-0.0000000004).isNegative, isFalse);
      expect(normalize(1 / 3), 0.333333333);
      // 1/64 in.
      expect(normalize(0.0254 / 64), 0.000396875);
    });

    test('is right up to the limit, and one step is still a step there', () {
      const most = PlanLimits.coordinate;
      final random = math.Random(1);
      for (final sign in [1, -1]) {
        expect(normalize(sign * most), sign * most);
        for (var steps = 1; steps <= 5000; steps++) {
          final text = '99999.${(1000000000 - steps * 7).toString().padLeft(9, '0')}';
          final value = sign * double.parse(text);
          expect(normalize(value), value, reason: text);
          // Any double beside it goes to it.
          expect(normalize(value + (random.nextDouble() - 0.5) * 9e-10), value, reason: text);
        }
      }
    });

    test('past what a double can hold in steps stays as it is', () {
      for (final value in [1e6, 1234567.1234567, 8388608.123456789, 1e9 + 0.1234567, 1e15, 1e300, double.maxFinite]) {
        for (final stored in [value, -value]) {
          expect(normalize(stored), stored);
        }
      }
      final random = math.Random(2);
      for (var i = 0; i < 20000; i++) {
        final stored = 1e6 * math.pow(10, random.nextDouble() * 6);
        expect(normalize(stored), stored);
      }
      // The same number each time below it.
      for (var i = 0; i < 20000; i++) {
        final once = normalize(random.nextDouble() * 1e6);
        expect(normalize(once), once);
      }
      expect(normalize(double.infinity), double.infinity);
      expect(normalize(double.nan), isNaN);
    });
  });

  test('angles and opacities stay at 0.000001', () {
    final data = planOf(symbols: [symbol('c', 'chair', 'furniture', 1, 1)]);
    final turned = changed(data, edit(data).changeSymbol('c', angle: 12.3456784)).data;
    expect(turned['c']!.json['angle'], 12.345678);
    expect(edit(turned).changeSymbol('c', angle: 12.3456781), isA<PlanUnchanged>());
    expect(normalizeAngle(359.9999996), 0);
    final image = planOf(
      more: {
        'image': {
          'file': {'name': 'a.png', 'hash': '0', 'size': 1},
          'width': 100,
          'height': 100,
          'at': [0, 0],
          'metersPerPixel': 0.01,
        },
      },
    );
    final faint = changed(image, edit(image).showImage(opacity: 0.1234564)).data;
    expect((faint.json['image']! as Map)['opacity'], 0.123456);
  });

  test('a plan with six decimals is read and written as it was, and an edit leaves the rest', () {
    const text =
        '{"v":1,"units":"imperial","scaled":true,"later":[1.0],'
        '"walls":[{"id":"a","a":[0.123457,-3.000001],"b":[4.866025,-3.000001],"x":1.0},'
        '{"id":"b","a":[4.866025,-3.000001],"b":[99999.999999,2.500001]}],'
        '"openings":[{"id":"o","kind":"window","wall":"a","offset":1.000001,"width":0.900001}],'
        '"symbols":[{"id":"s","kind":"bed","layer":"furniture","at":[1.123456,2.654321],"size":[1.500001,2.000001],'
        '"angle":30.123456}],'
        '"pins":[{"id":"p","at":[0.000001,-0.000001],"href":"noted:page/0123456789abcdef"}]}';
    final data = codec.decode(jsonDecode(text), 1);
    expect(encoded(data), text);
    // Nothing is taken for a change, since no value has another nearest step.
    expect(edit(data).changeSymbol('s', at: const PlanPoint(1.123456, 2.654321), width: 1.500001), isA<PlanUnchanged>());
    expect(edit(data).changeOpening('o', offset: 1.000001, width: 0.900001), isA<PlanUnchanged>());
    expect(edit(data).moveWallEnd('b', WallEnd.b, const PlanPoint(99999.999999, 2.500001)), isA<PlanUnchanged>());
    final change = changed(data, edit(data).addPin(const PlanPoint(1, 1), pageLink));
    expect(encoded(change.data).replaceFirst(RegExp(r',\{"id":"new1"[^}]*\}'), ''), text);
  });

  group('a typed length is saved and shown as it was typed', () {
    test('for every 1/64 in from the shortest wall to 100 ft', () {
      final empty = planOf(
        more: {
          'units': 'imperial',
          'scaled': true,
          'display': {'feetInches': true},
        },
      );
      const shortest = 26, longest = 100 * 12 * 64;
      expect((shortest - 1) * 0.0254 / 64, lessThan(PlanLimits.wallLength));
      for (var count = shortest; count <= longest; count++) {
        final text = _feetAndInches(count), it = _drawn(empty, text);
        // 0.000396875 m each.
        if (it.length != count * 396875 / 1000000000) fail('$text is ${it.length}');
        final shown = empty.labels.editableLength(it.length);
        if (shown != text) fail('$text shows as $shown');
        if (count % 4 == 0 && empty.labels.length(it.length) != text) fail('$text has another label');
      }
    });

    test('in decimal feet no two 1/64 in alike, to 100 ft', () {
      final empty = planOf(more: {'units': 'imperial', 'scaled': true});
      final typed = <String, String>{};
      for (var count = 26; count <= 100 * 12 * 64; count++) {
        final text = _feetAndInches(count), shown = empty.labels.editableLength(_drawn(empty, text).length);
        if (typed[shown] case final other?) fail('$other and $text both show as $shown');
        typed[shown] = text;
      }
      // The chosen decimals say these.
      expect((typed['5.00 ft'], typed['5.25 ft']), ("5' 0\"", "5' 3\""));
    });

    test('for every whole millimeter to 30 m', () {
      // Of the default two decimals, and a third where there is one.
      final empty = planOf(more: {'scaled': true});
      for (var count = 10; count <= 30000; count++) {
        final it = _drawn(empty, '$count mm');
        if (it.length != count / 1000) fail('$count mm is ${it.length}');
        final decimals = (count % 1000).toString().padLeft(3, '0');
        final text = '${count ~/ 1000}.${count % 10 == 0 ? decimals.substring(0, 2) : decimals} m';
        final shown = empty.labels.editableLength(it.length);
        if (shown != text) fail('$text shows as $shown');
        if (_drawn(empty, shown).length != it.length) fail('$shown is typed again as another length');
      }
    });
  });

  test('1,000 walls of 3 5/16 in end to end have the exact total', () {
    // 0.0841375 m, which is no whole number of 0.000001 m.
    final typed = parseLength('3 5/16"', PlanUnits.imperial)!;
    var data = planOf(more: {'units': 'imperial', 'scaled': true});
    var at = const PlanPoint(0, 0);
    // Added to the JSON, since each edit checks the whole plan; the point is
    // the one the edit saves.
    final walls = <Object?>[];
    for (var i = 0; i < 1000; i++) {
      final to = (at + PlanPoint(typed, 0)).normalized;
      walls.add(wall('w$i', at.x, at.y, to.x, to.y));
      at = to;
    }
    data = planOf(walls: walls, more: {'units': 'imperial', 'scaled': true});
    expect(data.walls.last.b, const PlanPoint(84.1375, 0));
    expect(data.walls.first.a.distanceTo(data.walls.last.b), 84.1375);
    // The last two by the edit itself.
    final shorter = planOf(walls: walls.take(998).toList(), more: {'units': 'imperial', 'scaled': true});
    var drawn = shorter;
    for (var i = 0; i < 2; i++) {
      final from = drawn.walls.last.b;
      drawn = changed(drawn, edit(drawn).addWall(from, from + PlanPoint(typed, 0))).data;
    }
    expect(drawn.walls.last.b, const PlanPoint(84.1375, 0));
    expect(drawn.analysis.walls.joints, hasLength(1001));
  });

  group('touching is still 0.000001 m', () {
    test('for a wall end on another wall', () {
      for (final (off, meets) in [
        (0.000000999, true),
        (0.000001, true),
        (0.000001001, false),
        (0.000002, false),
      ]) {
        final data = planOf(walls: [wall('a', 0, 0, 4, 0), wall('b', 2, off, 2, 3)]);
        expect(data.analysis.walls.crossingCount, meets ? 1 : 0, reason: '$off');
      }
    });

    test('for walls that lie on each other', () {
      for (final (off, overlaps) in [(0.000000999, true), (0.000001001, false)]) {
        final data = planOf(walls: [wall('a', 0, 0, 4, 0), wall('b', 1, off, 3, off)]);
        expect(problemsOf(data), overlaps ? ['wallsOverlap a b'] : isEmpty, reason: '$off');
        final alone = planOf(walls: [wall('a', 0, 0, 4, 0)]);
        final outcome = edit(alone).addWall(PlanPoint(1, off), PlanPoint(3, off));
        expect(outcome, overlaps ? isA<PlanRefused>() : isA<PlanChanged>(), reason: '$off');
      }
    });

    test('for the two points of a scale', () {
      final data = planOf(walls: [wall('a', 0, 0, 1, 0)]);
      expectRefused(
        data,
        PlanRefusalReason.samePoint,
        (c) => c.setScale(const PlanPoint(0, 0), const PlanPoint(0.000000999, 0), 1),
      );
      expect(
        edit(planOf()).setScale(const PlanPoint(0, 0), const PlanPoint(0.000001001, 0), 1),
        isA<PlanChanged>(),
      );
    });

    test('for crossings of three walls, which are one within 0.000005 m', () {
      // Of the diagonals and a level wall [off] above their crossing. Apart, a
      // diagonal is a side of the room beside the other one.
      int mostSides(double off) => planOf(
        walls: [
          ...rectangle(0, 0, 4, 4),
          wall('d1', 0, 0, 4, 4),
          wall('d2', 0, 4, 4, 0),
          wall('l', -1, 2 + off, 5, 2 + off),
        ],
      ).analysis.faces.map((face) => face.key.length).reduce(math.max);
      expect(mostSides(0), 3);
      // The furthest two are 0.0000048 m apart, and the nearest 0.0000051 m.
      expect(mostSides(0.0000024), 3);
      expect(mostSides(0.0000036), 4);
    });

    test('for ten times that, for openings', () {
      expect(_fits(3, 1.00000999), isTrue);
      expect(_fits(3, 1.00001001), isFalse);
      expect(_fits(-0.00000999, 1), isTrue);
      expect(_fits(-0.00001001, 1), isFalse);
      for (final (offset, fits) in [(1.99999001, true), (1.99998999, false)]) {
        final data = planOf(walls: [wall('w', 0, 0, 4, 0)], openings: [window('o', 'w', 1, 1)]);
        final next = edit(data).addOpening(OpeningKind.window, 'w', offset: offset, width: 1);
        expect(next, fits ? isA<PlanChanged>() : isA<PlanRefused>(), reason: '$offset');
      }
      for (final (at, fits) in [(1.00000999, true), (1.00001001, false)]) {
        final data = planOf(walls: [wall('w', 0, 0, 4, 0), wall('t', at, 0, at, 2)]);
        final over = edit(data).addOpening(OpeningKind.window, 'w', offset: 1, width: 1);
        expect(over, fits ? isA<PlanChanged>() : isA<PlanRefused>(), reason: '$at');
      }
    });

    test('and half of it is the least size of an opening and a symbol', () {
      expect(_fits(1, 0.0000005), isTrue);
      expect(_fits(1, 0.000000499), isFalse);
      final data = planOf(symbols: [symbol('c', 'chair', 'furniture', 1, 1)]);
      expect(edit(data).changeSymbol('c', width: 0.0000005), isA<PlanChanged>());
      expectRefused(data, PlanRefusalReason.tinySegment, (c) => c.changeSymbol('c', width: 0.000000499));
    });

    test('and the reach in which a joint is put back on its walls', () {
      // `t` ends on three walls that don't meet in one point: where the first
      // two cross is too far from the third.
      final data = planOf(
        walls: [
          wall('a', 0, 0, 4, 0),
          wall('b', 2, -2, 2, 2),
          wall('c', 1.00000212, -1, 3.00000212, 1),
          wall('t', 2.000001, 0, 3, 3),
        ],
      );
      final graph = data.analysis.walls;
      final t = graph.jointOf(graph.indexOf('t')!, WallEnd.a);
      bool isOnAll(PlanPoint point) => data.walls.take(3).every((wall) => isOnSegment(point, wall.a, wall.b));
      expect((isOnAll(graph.joints[t]), isOnAll(const PlanPoint(2, 0))), (true, false));
      final moved = moveJoints(
        graph,
        {for (var joint = 0; joint < graph.joints.length; joint++) joint},
        (point) => point == graph.joints[t] ? point + const PlanPoint(0.000005, 0.000005) : point,
      );
      expect(isOnAll(moved![t]!), isTrue);
    });
  });
}
