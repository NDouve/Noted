// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/plan_model.dart';

import 'plan_test_support.dart';

void main() {
  test('a new box is empty, metric and unscaled, and nothing else is empty', () {
    final data = codec.create();
    expect(encoded(data), '{"v":1,"units":"metric"}');
    expect(codec.isEmpty(data), isTrue);
    expect(codec.isEmpty(reread(data)), isTrue);
    expect(codec.typeId, 'noted.plan');
    expect(codec.dataVersion, 1);
    expect(codec.isEmpty(planOf(more: {'x': 1})), isFalse);
    expect(codec.isEmpty(planOf(more: {'units': 'imperial'})), isFalse);
    expect(codec.isEmpty(planOf(walls: [wall('a', 0, 0, 1, 0)])), isFalse);
    expect(codec.isEmpty(planOf(walls: [5])), isFalse);
  });

  test('what is absent is the default', () {
    final data = decoded({'v': 1});
    expect(data.units, PlanUnits.metric);
    expect(data.scaled, isFalse);
    expect((data.labels.decimals, data.labels.feetInches), (2, false));
    for (final layer in PlanLayer.values) {
      expect(data.layer(layer), (visible: true, locked: false));
    }
    expect(PlanList.values.expand(data.itemsOf), isEmpty);
    expect(encoded(data), '{"v":1}');
  });

  test('a default isn\'t written', () {
    var data = decoded({'v': 1, 'units': 'metric'});
    data = changed(data, edit(data).setDisplay(decimals: 3, feetInches: true)).data;
    data = changed(data, edit(data).setLayer(PlanLayer.plumbing, visible: false, locked: true)).data;
    data = changed(data, edit(data).addWall(const PlanPoint(0, 0), const PlanPoint(1, 0))).data;
    expect(
      encoded(data),
      '{"v":1,"units":"metric","display":{"decimals":3,"feetInches":true},'
      '"layers":{"plumbing":{"visible":false,"locked":true}},"walls":[{"id":"new1","a":[0,0],"b":[1,0]}]}',
    );
    data = changed(data, edit(data).setDisplay(decimals: 2, feetInches: false)).data;
    data = changed(data, edit(data).setLayer(PlanLayer.plumbing, visible: true, locked: false)).data;
    data = changed(data, edit(data).delete(['new1'])).data;
    expect(encoded(data), '{"v":1,"units":"metric"}');
  });

  /// Every known key and an unknown one at every level, in an odd order.
  Map<String, Object?> full() => {
    'later': {
      'k': [1, null, 'x'],
    },
    'pins': [
      {
        'href': pageLink,
        'note': 1,
        'at': [1, 1],
        'id': 'p1',
      },
    ],
    'walls': [
      {
        'b': [4, 0],
        'thick': 0.2,
        'id': 's',
        'a': [0, 0],
      },
      {
        'id': 'e',
        'a': [4, 0],
        'b': [4, 3],
      },
      {
        'id': 'n',
        'a': [4.0, 3.0],
        'b': [0, 3],
      },
      {
        'id': 'w',
        'a': [0, 3],
        'b': [0, 0],
        'x': null,
      },
    ],
    'v': 1,
    'display': {'theme': 'x', 'decimals': 3},
    'layers': {
      'hvac': {'visible': false},
      'electrical': {'color': 'red', 'locked': true},
      'plumbing': {'visible': true},
    },
    'openings': [
      {...door('d1', 's', 1, 0.9), 'glass': true},
    ],
    'rooms': [
      {
        'tags': ['a'],
        ...room('r1', 'Kitchen', ['e', 'n', 'w', 's'], 2, 1.5),
      },
    ],
    'symbols': [
      {...symbol('y1', 'outlet', 'electrical', 1, 0), 'maker': 'ACME'},
      {
        'id': 'y2',
        'kind': 'bed',
        'layer': 'furniture',
        'at': [2, 2],
        'size': [1, 2],
      },
    ],
    'units': 'metric',
  };

  test('what no edit touched has the same bytes, order and unknown keys included', () {
    final json = full();
    final data = decoded(json);
    expect(encoded(data), jsonEncode(json));
    expect(data.analysis.problems, isEmpty);
    expect(data.encodedBytes, utf8.encode(jsonEncode(json)).length);

    final moved = changed(data, edit(data).moveWallEnd('s', WallEnd.a, const PlanPoint(-1, 0))).data;
    ((json['walls']! as List)[0] as Map)['a'] = [-1, 0];
    ((json['walls']! as List)[3] as Map)['b'] = [-1, 0];
    expect(encoded(moved), jsonEncode(json));
  });

  test('an unknown key stays with its item and its level through every kind of edit', () {
    var data = decoded(full());
    void run(PlanOutcome Function(PlanCommands commands) command) => data = changed(data, command(edit(data))).data;
    run((c) => c.setLayer(PlanLayer.electrical, locked: false));
    run((c) => c.setLayer(PlanLayer.plumbing, visible: false));
    run((c) => c.setDisplay(decimals: 2));
    run((c) => c.rotate(['s', 'e', 'n', 'w', 'y1', 'p1'], 30));
    run((c) => c.mirror(['s', 'e', 'n', 'w', 'y1', 'p1'], PlanFlip.leftToRight));
    run((c) => c.setScale(const PlanPoint(0, 0), const PlanPoint(1, 0), 2));
    run((c) => c.changeOpening('d1', kind: OpeningKind.window));
    run((c) => c.renameRoom('r1', 'Bath'));
    final json = data.json;
    expect(json['later'], full()['later']);
    expect(json['display'], {'theme': 'x'});
    expect(json['layers'], {
      'hvac': {'visible': false},
      'electrical': {'color': 'red'},
      'plumbing': {'visible': false},
    });
    Object? item(PlanList list, int index, String key) => ((json[list.name]! as List)[index] as Map)[key];
    expect(item(PlanList.walls, 0, 'thick'), 0.2);
    expect((data['w']!.json).containsKey('x'), isTrue);
    expect(item(PlanList.openings, 0, 'glass'), true);
    expect(data['d1']!.json.containsKey('hinge'), isFalse);
    expect(item(PlanList.rooms, 0, 'tags'), ['a']);
    expect(item(PlanList.symbols, 0, 'maker'), 'ACME');
    expect(item(PlanList.pins, 0, 'note'), 1);
    expect(json.keys, containsAllInOrder(['later', 'pins', 'walls', 'v', 'display', 'layers']));
  });

  test('an explicit empty list or object stays while no edit touches it', () {
    final data = decoded({
      'v': 1,
      'units': 'metric',
      'openings': <Object?>[],
      'walls': [wall('a', 0, 0, 1, 0)],
      'layers': <String, Object?>{},
      'display': <String, Object?>{},
    });
    expect(edit(data).setLayer(PlanLayer.structure, visible: true), isA<PlanUnchanged>());
    expect(edit(data).setDisplay(decimals: 2), isA<PlanUnchanged>());
    final moved = changed(data, edit(data).move(['a'], 1, 0)).data;
    expect(moved.json['openings'], isEmpty);
    expect(moved.json.keys, data.json.keys);
  });

  test('decode refuses what isn\'t a version 1 plan', () {
    for (final json in <Object?>[
      null, 5, 'x', <Object?>[], //
      <String, Object?>{}, {'v': 2}, {'v': '1'}, {'v': null},
      for (final list in PlanList.values) ...[
        {'v': 1, list.name: <String, Object?>{}},
        {'v': 1, list.name: null},
      ],
      {'v': 1, 'units': 5}, {'v': 1, 'units': null}, //
      {'v': 1, 'scaled': 'yes'}, {'v': 1, 'display': 2}, {'v': 1, 'layers': <Object?>[]}, {'v': 1, 'image': 'x.png'},
    ]) {
      expect(() => decoded(json), throwsFormatException, reason: '$json');
    }
  });

  test('unknown units and layer values are kept, and the default holds', () {
    final json = {
      'v': 1,
      'units': 'furlong',
      'display': {'decimals': 9, 'feetInches': 'x'},
      'layers': {
        'structure': 5,
        'plumbing': {'visible': 'no'},
      },
    };
    final data = decoded(json);
    expect(data.units, PlanUnits.metric);
    expect(data.labels.decimals, 2);
    expect(data.layer(PlanLayer.structure), (visible: true, locked: false));
    expect(data.layer(PlanLayer.plumbing), (visible: true, locked: false));
    expect(encoded(data), jsonEncode(json));
    expectRefused(data, PlanRefusalReason.unusableItem, (c) => c.setLayer(PlanLayer.structure, visible: false));
    expect(changed(data, edit(data).setUnits(PlanUnits.imperial)).data.units, PlanUnits.imperial);
  });

  group('an item this version can\'t use', () {
    final good = {
      PlanList.walls: wall('x', 0, 9, 1, 9),
      PlanList.openings: door('x', 's', 1, 1),
      PlanList.rooms: room('x', 'Hall', ['s', 'e', 'n']),
      PlanList.symbols: symbol('x', 'bed', 'furniture', 1, 1),
      PlanList.pins: pin('x', 1, 1),
    };
    final bad = <(String, PlanList, Object?)>[
      for (final list in PlanList.values) ...[
        ('null', list, null),
        ('a number', list, 7),
        ('a list', list, [1]),
        ('no id', list, {...good[list]!}..remove('id')),
        ('an empty id', list, {...good[list]!, 'id': ''}),
        ('a number for an id', list, {...good[list]!, 'id': 5}),
        ('a repeated id', list, {...good[list]!, 'id': 's'}),
      ],
      ('no b', PlanList.walls, {...good[PlanList.walls]!}..remove('b')),
      (
        'three coordinates',
        PlanList.walls,
        {
          ...good[PlanList.walls]!,
          'a': [0, 0, 0],
        },
      ),
      (
        'a text coordinate',
        PlanList.walls,
        {
          ...good[PlanList.walls]!,
          'a': ['0', 0],
        },
      ),
      ('an unknown kind', PlanList.openings, {...good[PlanList.openings]!, 'kind': 'arch'}),
      ('no wall', PlanList.openings, {...good[PlanList.openings]!}..remove('wall')),
      ('a text offset', PlanList.openings, {...good[PlanList.openings]!, 'offset': '1'}),
      ('no width', PlanList.openings, {...good[PlanList.openings]!, 'width': 0}),
      ('an unknown hinge', PlanList.openings, {...good[PlanList.openings]!, 'hinge': 'c'}),
      ('no swing', PlanList.openings, {...good[PlanList.openings]!}..remove('swing')),
      ('a number for a name', PlanList.rooms, {...good[PlanList.rooms]!, 'name': 5}),
      (
        'a number in its face',
        PlanList.rooms,
        {
          ...good[PlanList.rooms]!,
          'face': ['s', 5],
        },
      ),
      ('no place', PlanList.rooms, {...good[PlanList.rooms]!, 'at': null}),
      ('an unknown kind', PlanList.symbols, {...good[PlanList.symbols]!, 'kind': 'piano'}),
      ('an unknown layer', PlanList.symbols, {...good[PlanList.symbols]!, 'layer': 'hvac'}),
      ('the structure layer', PlanList.symbols, {...good[PlanList.symbols]!, 'layer': 'structure'}),
      (
        'a size of 0',
        PlanList.symbols,
        {
          ...good[PlanList.symbols]!,
          'size': [0, 1],
        },
      ),
      ('a text angle', PlanList.symbols, {...good[PlanList.symbols]!, 'angle': '5'}),
      ('a null label', PlanList.symbols, {...good[PlanList.symbols]!, 'label': null}),
      ('a number for an address', PlanList.pins, {...good[PlanList.pins]!, 'href': 5}),
    ];
    for (final (name, list, json) in bad) {
      test('${list.name}: $name', () {
        final first = good[list]!, last = {...good[list]!, 'id': 'last'};
        final data = decoded({
          'v': 1,
          'units': 'metric',
          'walls': [
            wall('s', 0, 0, 9, 0),
            if (list == PlanList.walls) ...[first, json, wall('last', 0, 8, 1, 8)],
          ],
          if (list == PlanList.openings) 'openings': [first, json, door('last', 's', 3, 1)],
          if (list == PlanList.rooms)
            'rooms': [
              first,
              json,
              room('last', 'Den', ['e']),
            ],
          if (list == PlanList.symbols || list == PlanList.pins) list.name: [first, json, last],
        });
        final index = list == PlanList.walls ? 2 : 1;
        final place = (list: list, index: index);
        // Kept in its place, and one problem.
        expect(data.itemsOf(list)[index], isA<UnusableItem>());
        expect(data.itemsOf(list)[index].json, json);
        final problem = data.analysis.problems.single;
        expect((problem.kind, problem.place), (PlanProblemKind.unusableItem, place));
        expect(data.analysis.repairCount, 1);
        // Other edits go on, and leave it there.
        final other = changed(data, edit(data).addPin(const PlanPoint(5, 5), pageLink)).data;
        expect(jsonEncode(other.itemsOf(list)[index].json), jsonEncode(json));
        // It can be deleted, by its place only.
        final after = changed(data, edit(data).delete(const [], places: [place])).data;
        expect(after.itemsOf(list), hasLength(data.itemsOf(list).length - 1));
        expect(after.analysis.problems, isEmpty);
        expect(after['s'], isNotNull);
        expect(after['x'], isNotNull);
      });
    }

    test('can\'t be edited or selected by its id', () {
      final data = planOf(
        walls: [
          wall('s', 0, 0, 9, 0),
          {
            'id': 'broken',
            'a': [0, 1],
          },
        ],
      );
      expectRefused(
        data,
        PlanRefusalReason.unusableItem,
        (c) => c.moveWallEnd('broken', WallEnd.a, const PlanPoint(0, 0)),
      );
      expectRefused(data, PlanRefusalReason.unusableItem, (c) => c.move(['broken'], 1, 0));
      expectRefused(data, PlanRefusalReason.unusableItem, (c) => c.delete(['broken']));
      expectRefused(data, PlanRefusalReason.notFound, (c) => c.delete(['other']));
      expectRefused(
        data,
        PlanRefusalReason.notFound,
        (c) => c.delete(const [], places: [(list: PlanList.walls, index: 0)]),
      );
      expectRefused(
        data,
        PlanRefusalReason.notFound,
        (c) => c.delete(const [], places: [(list: PlanList.walls, index: 2)]),
      );
    });

    test('has the points that can be read', () {
      final data = planOf(
        walls: [
          {
            'id': 'broken',
            'a': [0, 1],
            'b': 'x',
          },
          5,
        ],
      );
      expect((data.itemsOf(PlanList.walls)[0] as UnusableItem).points, [const PlanPoint(0, 1)]);
      expect((data.itemsOf(PlanList.walls)[1] as UnusableItem).points, isEmpty);
    });

    test('can be deleted with an equal one left', () {
      final data = planOf(walls: [5, 5, 5]);
      final after = changed(
        data,
        edit(data).delete(const [], places: [(list: PlanList.walls, index: 0), (list: PlanList.walls, index: 2)]),
      ).data;
      expect(after.itemsOf(PlanList.walls), hasLength(1));
    });

    test('an id is one across the lists, and the first keeps it', () {
      final data = planOf(walls: [wall('s', 0, 0, 9, 0)], pins: [pin('s', 1, 1), pin('t', 1, 1), pin('t', 2, 2)]);
      expect(data['s'], isA<PlanWall>());
      expect((data['t']! as PlanPin).at.x, 1);
      expect(data.itemsOf(PlanList.pins).whereType<UnusableItem>().map((item) => item.reason), [
        UnusableReason.repeatedId,
        UnusableReason.repeatedId,
      ]);
    });
  });

  test('a number JSON can\'t write is kept until its item is deleted', () {
    // What `1e999` in a file reads as.
    final data = codec.decode({
      'v': 1,
      'walls': [
        wall('s', 0, 0, 9, 0),
        {
          'id': 'far',
          'a': [double.infinity, 0],
          'b': [0, 0],
        },
      ],
    }, 1);
    expect(data.analysis.problems.single.kind, PlanProblemKind.unusableItem);
    final outcome = edit(data).addPin(const PlanPoint(1, 1), pageLink);
    expect((outcome as PlanRefused).reason, PlanRefusalReason.unwritable);
    final repaired = edit(data).delete(const [], places: [(list: PlanList.walls, index: 1)]) as PlanChanged;
    expect(encoded(repaired.data), '{"v":1,"walls":[{"id":"s","a":[0,0],"b":[9,0]}]}');
  });

  test('two items with a number JSON can\'t write are deleted one by one', () {
    final huge = {
      'id': 'x',
      'a': [double.infinity, 0],
      'b': [1, 1],
    };
    final data = codec.decode({
      'v': 1,
      'walls': [
        huge,
        wall('s', 0, 0, 9, 0),
        {...huge, 'id': 'y'},
      ],
    }, 1);
    expect(data.isWritable, isFalse);
    expect(() => codec.encode(data), throwsA(isA<JsonUnsupportedObjectError>()), reason: 'nothing of it is written');

    const first = (list: PlanList.walls, index: 0), last = (list: PlanList.walls, index: 1);
    final one = edit(data).delete(const [], places: [first]) as PlanChanged;
    expect(one.data.isWritable, isFalse);
    expect(() => codec.encode(one.data), throwsA(isA<JsonUnsupportedObjectError>()));
    // A usable item can go as well, and nothing else is let in.
    expect(edit(data).delete(['s']), isA<PlanChanged>());
    expect(edit(data).setUnits(PlanUnits.imperial), isA<PlanRefused>());

    final both = edit(one.data).delete(const [], places: [last]) as PlanChanged;
    expect(both.data.isWritable, isTrue);
    const repaired = '{"v":1,"walls":[{"id":"s","a":[0,0],"b":[9,0]}]}';
    expect(encoded(both.data), repaired);
    // The repair can't be undone: there is nothing that could be saved.
    final (undone, redo) = both.undo.applyTo(both.data);
    expect(encoded(undone), repaired);
    expect(encoded(redo.applyTo(undone).$1), repaired);
  });

  test('the data can\'t be changed from outside', () {
    final json = full();
    final data = codec.decode(json, 1);
    final bytes = encoded(data);
    (json['walls']! as List).clear();
    expect(encoded(data), bytes);
    expect(() => (data.json['walls']! as List).clear(), throwsUnsupportedError);
    expect(() => data.itemsOf(PlanList.walls).clear(), throwsUnsupportedError);
  });

  test('too deep nesting is refused, so it is never written back cut', () {
    Object? deep = 1;
    for (var i = 0; i < 200; i++) {
      deep = [deep];
    }
    expect(() => decoded({'v': 1, 'x': deep}), throwsFormatException);
  });
}
