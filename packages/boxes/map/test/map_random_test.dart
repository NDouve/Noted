// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

import 'map_data_support.dart';

/// Random edits, some of them on what can't be used or isn't there.
final class RandomEdits {
  RandomEdits(int seed) : random = Random(seed);

  final Random random;
  int _ids = 0;

  T pick<T>(List<T> from) => from[random.nextInt(from.length)];

  MapData start() => switch (random.nextInt(4)) {
    0 => codec.create(),
    // Close to a cap, and over one.
    1 => mapOf(layers: [for (var i = 0; i < 18 + random.nextInt(5); i++) layer('s$i')]),
    _ => mapOf(
      layers: [
        layer(
          'a',
          more: {
            'later': [1.5, null],
            'crs': userSystem('EPSG:2272'),
          },
        ),
        5,
        layer('b'),
        layer('a', name: 'Repeats'),
        kmlLayer('k'),
      ],
      pins: [
        pin('p'),
        {'id': 'half'},
        {...pin('q', 5.12345678901, 6), 'icon': 1},
        pin('b'),
      ],
      more: {
        'later': true,
        'view': {'tilt': 1},
      },
    ),
  };

  String name() => pick(['', 'Gate', 'Lots', 'a\nb', 'x' * 201, '漢字 ${random.nextInt(9)}']);

  /// A random edit and its name.
  (String, MapOutcome) next(MapData data) {
    final commands = MapCommands(data, newId: () => 'id${_ids++}');
    final layerId = pick([...data.layers.map((layer) => layer.id), 'gone', 'p']);
    final pinId = pick([...data.pins.map((pin) => pin.id), 'half']);
    double degrees(double most) => (random.nextDouble() * 2.1 - 1.05) * most;
    switch (random.nextInt(21)) {
      case 0 || 1:
        return (
          'add layers',
          commands.addLayers([for (var i = 0; i <= random.nextInt(3); i++) newLayer(name(), hash: 'h${_ids++}')]),
        );
      case 2:
        return ('remove a layer', commands.removeLayer(layerId));
      case 3:
        return ('move up', commands.moveLayerUp(layerId));
      case 4:
        return ('move down', commands.moveLayerDown(layerId));
      case 5:
        return ('move to', commands.moveLayer(layerId, random.nextInt(24) - 2));
      case 6:
        return ('rename a layer', commands.renameLayer(layerId, name()));
      case 7:
        return ('show', commands.showLayer(layerId, visible: random.nextBool()));
      case 8:
        return ('color', commands.setLayerColor(layerId, pick([null, 0, 0xff00ff, -1])));
      case 9:
        return ('width', commands.setLayerWidth(layerId, pick([null, 0.5, 3.3, 12, 13])));
      case 10:
        return ('label', commands.setLayerLabel(layerId, pick([null, 'LABEL', ''])));
      case 11:
        return ('system', commands.changeLayerSystem(layerId, pick(['EPSG:4326', 'x']), name: 'S', bounds: null));
      case 12 || 13:
        return ('add a pin', commands.addPin(degrees(180), degrees(90), name: name(), href: pick([null, pageLink])));
      case 14:
        return ('move a pin', commands.movePin(pinId, degrees(180), degrees(90)));
      case 15:
        return ('rename a pin', commands.renamePin(pinId, name()));
      case 16:
        return ('link a pin', commands.linkPin(pinId, pick([null, pageLink, 'x'])));
      case 17:
        return random.nextBool()
            ? ('delete a pin', commands.deletePin(pinId))
            : ('delete an entry', commands.deleteEntry((list: pick(MapList.values), index: random.nextInt(4))));
      case 18:
        return ('title', commands.setTitle(name()));
      case 19:
        return random.nextBool()
            ? ('units', commands.setUnits(pick(MapUnits.values)))
            : ('imagery', commands.setImagery(on: random.nextBool()));
      default:
        final view = MapBounds.tryOf(random.nextInt(3) - 2.0, 0, 0, 1)!;
        return random.nextInt(3) == 0
            ? ('fit', commands.clearView())
            : random.nextBool()
            ? ('view', commands.setView(view))
            : (
                'store files',
                commands.storeFiles({
                  'hb': pick([(file: null, data: 'QUJD'), (file: 'hb.shp', data: null)]),
                }),
              );
    }
  }
}

void main() {
  test('random edits: valid or refused, and undone to the byte', () {
    final accepted = <String, int>{}, refusals = <MapRefusalReason>{};
    for (var seed = 0; seed < 200; seed++) {
      final edits = RandomEdits(seed);
      var data = edits.start();
      final history = <(String, MapChanged)>[];
      for (var step = 0; step < 60; step++) {
        final bytes = encoded(data), over = data.overCap;
        final (name, outcome) = edits.next(data);
        final reason = 'seed $seed, step $step: $name';
        expect(encoded(data), bytes, reason: reason);
        if (outcome is MapRefused) refusals.add(outcome.reason);
        if (outcome is! MapChanged) continue;
        accepted.update(name, (count) => count + 1, ifAbsent: () => 1);
        try {
          checkChange(data, outcome);
        } on TestFailure catch (failure) {
          fail('$reason: ${failure.message}');
        }
        if (over == null) {
          expect(outcome.data.overCap, isNull, reason: reason);
        } else {
          expect(outcome.data.totalBytes, lessThan(data.totalBytes), reason: reason);
        }
        history.add((bytes, outcome));
        // Now and then the box is read again, as the host does.
        data = edits.random.nextInt(3) == 0 ? reread(outcome.data) : outcome.data;
      }
      for (final (bytes, change) in history.reversed) {
        data = change.undo!.applyTo(data).$1;
        expect(encoded(data), bytes, reason: 'seed $seed, undone from the last edit on');
      }
    }
    // The run did reach what it is for.
    expect(accepted.values.fold(0, (sum, count) => sum + count), greaterThan(4000), reason: '$accepted');
    expect(accepted, hasLength(23), reason: '$accepted');
    expect(refusals, hasLength(greaterThanOrEqualTo(12)), reason: '$refusals');
  });
}
