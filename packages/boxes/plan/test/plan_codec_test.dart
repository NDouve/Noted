// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/plan_model.dart';
import 'package:noted_core/noted_core.dart';

import 'plan_test_support.dart';

void main() {
  test('a new plan starts with the units it is given, an imperial one in feet and inches', () {
    var units = PlanUnits.metric;
    final asked = PlanCodec(newUnits: () => units);
    expect(jsonEncode(asked.encode(asked.create())), '{"v":1,"units":"metric"}');
    units = PlanUnits.imperial;
    expect(jsonEncode(asked.encode(asked.create())), '{"v":1,"units":"imperial","display":{"feetInches":true}}');
    expect(encoded(codec.create()), '{"v":1,"units":"metric"}');
    // What is read has its own, or metric.
    for (final (text, reads) in [
      ('{"v":1}', PlanUnits.metric),
      ('{"v":1,"units":"metric"}', PlanUnits.metric),
      ('{"v":1,"units":"imperial"}', PlanUnits.imperial),
    ]) {
      final data = asked.decode(jsonDecode(text), 1);
      expect((data.units, data.labels.feetInches, encoded(data)), (reads, false, text));
    }
  });

  test('a new box is metric and unscaled, and the canvas never discards one as empty', () {
    final data = codec.create();
    expect(encoded(data), '{"v":1,"units":"metric"}');
    expect(codec.isEmpty(data), isFalse);
    expect(codec.isEmpty(reread(data)), isFalse);
    expect(codec.typeId, 'noted.plan');
    expect(codec.dataVersion, 1);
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

  group('a number JSON can\'t write', () {
    /// What `1e999` in a file reads as.
    const huge = double.infinity;
    final far = {
      'id': 'far',
      'a': [huge, 0],
      'b': [0, 0],
    };

    /// Every command on [data], by name. They name items that [data] may have.
    Map<String, PlanOutcome Function()> commandsOn(PlanData data) {
      final c = edit(data);
      const at = PlanPoint(2, 1), to = PlanPoint(9, 9);
      return {
        'addWall': () => c.addWall(at, to),
        'moveWallEnd': () => c.moveWallEnd('s', WallEnd.a, const PlanPoint(-1, 0)),
        'setWallLength': () => c.setWallLength('s', 5),
        'addOpening': () => c.addOpening(OpeningKind.window, 'n', offset: 0),
        'changeOpening': () => c.changeOpening('d', offset: 0),
        'nameRoom': () => c.nameRoom(at, 'x'),
        'renameRoom': () => c.renameRoom('r', 'x'),
        'assignRoom': () => c.assignRoom('r', at),
        'addSymbol': () => c.addSymbol(SymbolKind.bed, at),
        'changeSymbol': () => c.changeSymbol('y', angle: 3),
        'addPin': () => c.addPin(at, pageLink),
        'changePin': () => c.changePin('p', at: to),
        'move': () => c.move(['y'], 1, 1),
        'rotate': () => c.rotate(['y'], 1),
        'rotate by nothing': () => c.rotate(['y'], double.nan),
        'mirror': () => c.mirror(['y'], PlanFlip.topToBottom),
        'duplicate': () => c.duplicate(['y']),
        'delete': () => c.delete(['y']),
        'delete a wall': () => c.delete(['s']),
        'delete a place': () => c.delete(const [], places: [(list: PlanList.walls, index: 4)]),
        'setLayer': () => c.setLayer(PlanLayer.furniture, visible: false),
        'setUnits': () => c.setUnits(PlanUnits.imperial),
        'setDisplay': () => c.setDisplay(decimals: 4),
        'acceptScale': c.acceptScale,
        'setScale': () => c.setScale(at, to, 1),
        // The image's scale would be too large a number.
        'setScale far': () => c.setScale(const PlanPoint(0, 0), const PlanPoint(1, 0), 10),
        'placeImage': () =>
            c.placeImage(tracing()['file']! as Map<String, Object?>, width: 4, height: 3, at: at, metersPerPixel: 1),
        'replaceImage': () => c.replaceImage(tracing()['file']! as Map<String, Object?>, width: 4, height: 3),
        'changeImage': () => c.changeImage(at: at),
        'showImage': () => c.showImage(opacity: 0.5),
        'scaleImage': () => c.scaleImage(at, to, 10),
        'removeImage': c.removeImage,
      };
    }

    PlanData plan({List<Object?> walls = const [], Map<String, Object?> more = const {}}) => codec.decode({
      'v': 1,
      'units': 'metric',
      'walls': [...rectangle(0, 0, 4, 3), ...walls],
      'openings': [door('d', 's', 1, 1)],
      'rooms': [
        room('r', 'Kitchen', ['s', 'e', 'n', 'w']),
      ],
      'symbols': [symbol('y', 'bed', 'furniture', 1, 1)],
      'pins': [pin('p', 1, 1)],
      ...more,
    }, 1);

    final image = {
      'image': tracing(more: {'width': 1, 'height': 1, 'at': [0, 0], 'metersPerPixel': 1e308}),
    };

    test('stops every edit until its items are removed, in one step', () {
      final data = plan(
        walls: [
          far,
          {...far, 'id': 'far2'},
        ],
      );
      expect(data.unwritableCount, 2);
      expect(data.hasUnwritableField, isFalse);
      expect(data.isWritable, isFalse);
      expect(() => codec.encode(data), throwsA(isA<JsonUnsupportedObjectError>()), reason: 'nothing of it is written');
      commandsOn(data).forEach((name, run) {
        final outcome = run();
        expect(outcome, isA<PlanRefused>(), reason: name);
        expect((outcome as PlanRefused).reason, PlanRefusalReason.unwritable, reason: name);
        expect(outcome.message, '2 items in this plan can\'t be saved. Remove them first.', reason: name);
      });

      final change = edit(data).removeUnwritable() as PlanChanged;
      expect(encoded(change.data), encoded(plan()));
      expect(change.data.isWritable, isTrue);
      expect(change.undo, isNull);
      expect(change.note, '2 items that couldn\'t be saved were removed. This can\'t be undone.');
      expect(edit(change.data).removeUnwritable(), isA<PlanUnchanged>());

      final one = plan(walls: [far]);
      expect((edit(one).delete(['s']) as PlanRefused).message, '1 item in this plan can\'t be saved. Remove it first.');
      expect(
        (edit(one).removeUnwritable() as PlanChanged).note,
        '1 item that couldn\'t be saved was removed. This can\'t be undone.',
      );
    });

    test('never comes out of a command', () {
      var changes = 0;
      for (final data in [
        plan(),
        plan(walls: [5], more: image),
        plan(more: image),
        plan(walls: [far]),
        plan(walls: [far, 5], more: image),
        plan(more: {'later': huge}),
        plan(more: {'image': tracing()}),
        plan(walls: [far], more: {'image': tracing(more: {'later': huge})}),
      ]) {
        final all = {...commandsOn(data), 'removeUnwritable': edit(data).removeUnwritable};
        all.forEach((name, run) {
          final outcome = run();
          if (outcome is! PlanChanged) return;
          changes++;
          expect(outcome.data.isWritable, isTrue, reason: name);
          expect(() => encoded(outcome.data), returnsNormally, reason: name);
          expect(outcome.undo == null, name == 'removeUnwritable', reason: name);
          if (outcome.undo case final undo?) expect(encoded(undo.applyTo(outcome.data).$1), encoded(data));
        });
      }
      expect(changes, greaterThan(50));
      expect(
        (commandsOn(plan(more: image))['setScale far']!() as PlanRefused).message,
        'That would make a number that can\'t be saved.',
      );
    });

    test('takes a usable item with it, whatever is locked, and leaves the openings of its wall', () {
      final data = codec.decode({
        'v': 1,
        'walls': [
          {...wall('s', 0, 0, 9, 0), 'later': huge},
          wall('t', 0, 5, 9, 5),
        ],
        'openings': [door('d', 's', 1, 1), window('v', 't', 1, 1)],
        'pins': [
          {
            ...pin('p', 1, 1),
            'later': [
              {'deep': -huge},
            ],
          },
        ],
        'layers': {
          'structure': {'visible': false, 'locked': true},
        },
      }, 1);
      expect(data['s'], isA<PlanWall>());
      expect(data.unwritableCount, 2);
      final after = (edit(data).removeUnwritable() as PlanChanged).data;
      expect(after.walls.map((wall) => wall.id), ['t']);
      expect(after.openings.map((opening) => opening.id), ['d', 'v']);
      expect(problemsOf(after), ['openingWithoutWall d']);
      expect(after.json.containsKey('pins'), isFalse);
      expect(after.layer(PlanLayer.structure), (visible: false, locked: true));
    });

    test('leaves what the next read gives: a repeated id is usable once the first is gone', () {
      final data = codec.decode({
        'v': 1,
        'walls': [
          {...wall('s', 0, 0, 9, 0), 'later': huge},
          wall('s', 0, 5, 9, 5),
        ],
      }, 1);
      final after = (edit(data).removeUnwritable() as PlanChanged).data;
      expect((after['s']! as PlanWall).a.y, 5);
      expect(after.analysis.problems, reread(after).analysis.problems);
    });

    test('outside the items is never dropped', () {
      for (final more in <Map<String, Object?>>[
        {'later': huge},
        {
          'display': {'decimals': huge},
        },
        {
          'layers': {
            'plumbing': {'later': huge},
          },
        },
      ]) {
        for (final walls in [
          <Object?>[],
          <Object?>[far],
        ]) {
          final data = plan(walls: walls, more: more);
          expect(data.hasUnwritableField, isTrue);
          expect(data.unwritableCount, walls.length);
          for (final outcome in [
            edit(data).removeUnwritable(),
            edit(data).delete(['y']),
          ]) {
            expect((outcome as PlanRefused).reason, PlanRefusalReason.unwritable);
            expect(outcome.message, contains('outside its items'));
          }
        }
      }
    });
  });

  group('unknown keys at every level survive', () {
    // The levels full() leaves out: the image and its file.
    final stored = {
      ...full(),
      'image': tracing(file: {'origin': 'scanner'}, more: {'lens': {'k': 1}}),
    };
    final before = commitBox(createBox(codec, const Bounds(0, 0, 400, 300)), codec, decoded(stored));
    NotedPage pageWith(BoxRecord box) =>
        NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box);
    BoxRecord boxOf(NotedPage page) => readPage(writePage(page)).node(before.id)! as BoxRecord;
    BoxRecord commit(PlanOutcome outcome) => commitBox(before, codec, (outcome as PlanChanged).data);
    final drawn = commit(edit(decoded(stored)).addWall(const PlanPoint(9, 9), const PlanPoint(9, 8)));
    final withDrawn = jsonEncode({
      ...stored,
      'walls': [...stored['walls']! as List, wall('new1', 9, 9, 9, 8)],
    });
    final traced = commit(edit(decoded(stored)).changeImage(at: const PlanPoint(1, 2)));
    final withTraced = jsonEncode({
      ...stored,
      'image': {
        ...stored['image']! as Map,
        'at': [1, 2],
      },
    });

    test('a save, unedited and edited', () {
      for (final (box, text) in [(before, jsonEncode(stored)), (drawn, withDrawn), (traced, withTraced)]) {
        expect(boxOf(pageWith(box)).data!.text, text);
        expect(encoded(codec.decode(boxOf(pageWith(box)).data!.decode(), 1)), text);
      }
    });

    test('a merge, with the edit on either side or on both', () {
      final codecs = CodecRegistry()..register(codec);
      PageMerge merge(BoxRecord mine, BoxRecord theirs) =>
          mergePage(pageWith(before), pageWith(mine), pageWith(theirs), codecs, theirsTime: 5);
      final moved = before.withBounds(const Bounds(50, 50, 400, 300));
      for (final (mine, theirs) in [(drawn, moved), (moved, drawn)]) {
        final merged = merge(mine, theirs);
        expect(merged.conflictedIds, isEmpty);
        expect(boxOf(merged.page).data!.text, withDrawn);
        expect(boxOf(merged.page).bounds, moved.bounds);
      }
      final both = merge(drawn, traced);
      expect(both.conflictedIds, {before.id});
      final kept = boxOf(both.page), other = kept.conflicts.single.node!.decode()! as Map;
      expect((kept.data!.text, jsonEncode((other['noted'] as Map)['data'])), (withDrawn, withTraced));
    });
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

  test('two different edits of a plan are a conflict, never a plan mixed of both', () {
    final base = planOf(walls: rectangle(0, 0, 4, 3), more: {'image': tracing()});
    PlanData edited(PlanOutcome Function(PlanCommands c) change) => (change(PlanCommands(base)) as PlanChanged).data;
    final other = edited((c) => c.showImage(locked: true));
    for (final (name, mine, theirs) in [
      ('two items', edited((c) => c.delete({'s'})), edited((c) => c.delete({'n'}))),
      ('a wall and the image', edited((c) => c.delete({'s'})), other),
      ('the image twice', edited((c) => c.changeImage(at: const PlanPoint(1, 2))), other),
    ]) {
      expect(mine, isNot(theirs), reason: name);
      expect(codec.merge(base, mine, theirs), isA<Conflicted<PlanData>>(), reason: name);
      expect(codec.merge(base, theirs, mine), isA<Conflicted<PlanData>>(), reason: name);
    }
  });

  test('too deep nesting is refused, so it is never written back cut', () {
    Object? deep = 1;
    for (var i = 0; i < 200; i++) {
      deep = [deep];
    }
    expect(() => decoded({'v': 1, 'x': deep}), throwsFormatException);
  });
}
