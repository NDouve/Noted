// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/plan_model.dart';
import 'package:noted_box_plan/src/model/plan_walls.dart' show debugSegmentTests;

import 'plan_test_support.dart';

void main() {
  /// [count] walls beside each other, 1 m apart.
  List<Object?> walls(int count, {double length = 1}) => [for (var i = 0; i < count; i++) wall('w$i', 0, i, length, i)];
  List<Object?> openings(int count) => [for (var i = 0; i < count; i++) window('o$i', 'w0', i, 1)];
  List<Object?> rooms(int count) => [
    for (var i = 0; i < count; i++) room('r$i', 'Room $i', ['x$i']),
  ];
  List<Object?> symbols(int count) => [for (var i = 0; i < count; i++) symbol('s$i', 'chair', 'furniture', i, 0)];
  List<Object?> pins(int count) => [for (var i = 0; i < count; i++) pin('p$i', i, 0)];

  final lists = <PlanList, (int, PlanRefusalReason, PlanData Function(int), PlanOutcome Function(PlanCommands))>{
    PlanList.walls: (
      1000,
      PlanRefusalReason.tooManyWalls,
      (count) => planOf(walls: walls(count)),
      (c) => c.addWall(const PlanPoint(5, 0), const PlanPoint(5, 1)),
    ),
    PlanList.openings: (
      1000,
      PlanRefusalReason.tooManyOpenings,
      (count) => planOf(walls: walls(1, length: 2000), openings: openings(count)),
      (c) => c.addOpening(OpeningKind.door, 'w0', offset: 1500),
    ),
    PlanList.rooms: (
      500,
      PlanRefusalReason.tooManyRooms,
      (count) => planOf(walls: [...rectangle(0, 0, 1, 1), wall('m', 0.5, 0, 0.5, 1)], rooms: rooms(count)),
      (c) => c.nameRoom(PlanPoint(c.data.analysis.faceOfRoom.isEmpty ? 0.2 : 0.7, 0.5), 'One more'),
    ),
    PlanList.symbols: (
      2000,
      PlanRefusalReason.tooManySymbols,
      (count) => planOf(symbols: symbols(count)),
      (c) => c.addSymbol(SymbolKind.sink, const PlanPoint(0, 0)),
    ),
    PlanList.pins: (
      200,
      PlanRefusalReason.tooManyPins,
      (count) => planOf(pins: pins(count)),
      (c) => c.addPin(const PlanPoint(0, 0), pageLink),
    ),
  };
  for (final MapEntry(key: list, value: (cap, reason, plan, add)) in lists.entries) {
    test('${list.name}: $cap, then no more, and an over-full plan can shrink', () {
      final full = changed(plan(cap - 1), add(edit(plan(cap - 1)))).data;
      expect(full.itemsOf(list), hasLength(cap));
      expectRefused(full, reason, add);
      final message = (add(edit(full)) as PlanRefused).message;
      expect(message, contains(cap == 500 || cap == 200 ? '$cap' : '${cap ~/ 1000},000'));

      final over = plan(cap + 5);
      expect(over.itemsOf(list), hasLength(cap + 5), reason: 'it is shown');
      expectRefused(over, reason, add);
      final first = (over.itemsOf(list).last as UsableItem).id;
      expect(changed(over, edit(over).delete([first])).data.itemsOf(list), hasLength(cap + 4));
      expect(edit(over).setUnits(PlanUnits.imperial), isA<PlanChanged>());
    });
  }

  test('an item this version can\'t use counts', () {
    final data = planOf(pins: [...pins(199), 5]);
    expectRefused(data, PlanRefusalReason.tooManyPins, (c) => c.addPin(const PlanPoint(0, 0), pageLink));
  });

  test('a duplicate counts whole', () {
    final data = planOf(symbols: symbols(1500));
    expectRefused(data, PlanRefusalReason.tooManySymbols, (c) => c.duplicate([for (var i = 0; i < 501; i++) 's$i']));
    expect(edit(data).duplicate([for (var i = 0; i < 500; i++) 's$i']), isA<PlanChanged>());
  });

  test('crossings and T-joints: 4,000, then no more', () {
    PlanData grid(int down, int across) => planOf(
      walls: [
        for (var i = 0; i < down; i++) wall('h$i', -1, i, 200, i),
        for (var i = 0; i < across; i++) wall('v$i', i, -1, i, 200),
      ],
    );
    final full = grid(50, 80);
    expect(full.analysis.walls.crossingCount, 4000);
    expect(full.analysis.faces, hasLength(49 * 79));
    expectRefused(
      full,
      PlanRefusalReason.tooManyCrossings,
      (c) => c.addWall(const PlanPoint(150, 0.5), const PlanPoint(150, 1.5)),
    );
    expectRefused(
      full,
      PlanRefusalReason.tooManyCrossings,
      (c) => c.addWall(const PlanPoint(150, 0), const PlanPoint(150, 0.5)),
    );
    expect(edit(full).addWall(const PlanPoint(300, 0), const PlanPoint(300, 1)), isA<PlanChanged>());
    final over = grid(51, 80);
    expect(over.analysis.walls.crossingCount, 4080);
    expect(over.analysis.faces, isEmpty);
    expect(changed(over, edit(over).delete(['h0'])).data.analysis.faces, hasLength(49 * 79));
    expect(edit(over).addSymbol(SymbolKind.bed, const PlanPoint(0, 0)), isA<PlanChanged>());
  });

  test('1 MB of data, counted as it is written', () {
    PlanData padded(int bytes) {
      final bare = utf8.encode(encoded(planOf(walls: walls(1), more: {'pad': ''}))).length;
      return planOf(walls: walls(1), more: {'pad': 'é' * ((bytes - bare) ~/ 2) + 'x' * ((bytes - bare) % 2)});
    }

    const cap = 1024 * 1024;
    final before = padded(cap - 100);
    expect(before.encodedBytes, cap - 100);
    expect(edit(before).setLayer(PlanLayer.furniture, visible: false), isA<PlanChanged>());
    expectRefused(
      before,
      PlanRefusalReason.tooLarge,
      (c) => c.addSymbol(SymbolKind.bed, const PlanPoint(1.234567, 1.234567)),
    );
    // Exactly the cap: {"id":"new1","a":[0,5],"b":[1,5]} and its comma.
    final exact = padded(cap - 34);
    PlanOutcome add(PlanCommands c) => c.addWall(const PlanPoint(0, 5), const PlanPoint(1, 5));
    expect((add(edit(exact)) as PlanChanged).data.encodedBytes, cap);
    expectRefused(padded(cap - 33), PlanRefusalReason.tooLarge, add);

    final over = padded(cap + 500);
    expectRefused(over, PlanRefusalReason.tooLarge, add);
    expect(edit(over).delete(['w0']), isA<PlanChanged>());
  });

  test('a name and a label: 100 characters on one line', () {
    final data = planOf(walls: rectangle(0, 0, 1, 1), symbols: symbols(1));
    const at = PlanPoint(0.5, 0.5);
    expect(edit(data).nameRoom(at, 'x' * 100), isA<PlanChanged>());
    expect(edit(data).changeSymbol('s0', label: 'x' * 100), isA<PlanChanged>());
    for (final text in ['x' * 101, 'a\nb', 'a\u0000', 'a\u007f', 'a\u0085b', 'a\u2028b', 'a\u2029b']) {
      expectRefused(data, PlanRefusalReason.invalidText, (c) => c.nameRoom(at, text));
      expectRefused(data, PlanRefusalReason.invalidText, (c) => c.changeSymbol('s0', label: text));
      expectRefused(data, PlanRefusalReason.invalidText, (c) => c.addSymbol(SymbolKind.bed, at, label: text));
    }
    for (final text in ['', '  ']) {
      expectRefused(data, PlanRefusalReason.invalidText, (c) => c.nameRoom(at, text));
    }
  });

  test('a coordinate: 100,000 m either way', () {
    final data = planOf();
    expect(edit(data).addWall(const PlanPoint(-100000, 100000), const PlanPoint(100000, -100000)), isA<PlanChanged>());
    for (final far in [100000.000001, double.infinity, double.nan]) {
      for (final at in [PlanPoint(far, 0), PlanPoint(-far, 0), PlanPoint(0, far), PlanPoint(0, -far)]) {
        expectRefused(data, PlanRefusalReason.outOfBounds, (c) => c.addWall(const PlanPoint(0, 1), at));
        expectRefused(data, PlanRefusalReason.outOfBounds, (c) => c.addSymbol(SymbolKind.bed, at));
        expectRefused(data, PlanRefusalReason.outOfBounds, (c) => c.addPin(at, pageLink));
      }
    }
  });

  test('a full plan tests each pair of walls once an edit, and none for other edits', () {
    // Every wall is beside every other one, so no pair can be left out.
    var data = planOf(
      walls: walls(999, length: 9),
      openings: [for (var i = 0; i < 999; i++) window('o$i', 'w$i', 1, 1)],
      symbols: symbols(1999),
    );
    expect(data.analysis.problems, isEmpty);
    void run(int most, PlanOutcome Function(PlanCommands commands) command) {
      debugSegmentTests = 0;
      final change = command(edit(data)) as PlanChanged;
      data = change.data;
      // What the box shows next comes from the same work.
      expect(data.analysis.faces, isEmpty);
      expect(data.analysis.problems, isEmpty);
      expect(debugSegmentTests, lessThanOrEqualTo(most));
      if (most > 0) expect(debugSegmentTests, greaterThan(most * 0.99));
    }

    run(1000 * 999 ~/ 2, (c) => c.addWall(const PlanPoint(0, 2000), const PlanPoint(9, 2000)));
    run(1000 * 999 ~/ 2, (c) => c.moveWallEnd('w5', WallEnd.b, const PlanPoint(8, 5)));
    run(1000 * 999 ~/ 2, (c) => c.move([for (var i = 0; i < 999; i++) 'w$i'], 1, 1));
    run(1000 * 999 ~/ 2, (c) => c.setScale(const PlanPoint(0, 0), const PlanPoint(1, 0), 2));
    run(0, (c) => c.addSymbol(SymbolKind.bed, const PlanPoint(0, 0)));
    run(0, (c) => c.move(['s1'], 1, 1));
    run(0, (c) => c.changeOpening('o1', offset: 3));
    run(0, (c) => c.setLayer(PlanLayer.structure, locked: true));
  });

  test('walls side by side along x aren\'t tested at all', () {
    final data = planOf(walls: [for (var i = 0; i < 1000; i++) wall('w$i', i * 2, 0, i * 2 + 1, 0)]);
    debugSegmentTests = 0;
    expect(data.analysis.problems, isEmpty);
    expect(debugSegmentTests, 0);
  });
}
