// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

/// A map holds at most 100 bytes, 10 features and 50 vertices; all maps 150
/// bytes.
const MapLimits limits = MapLimits(
  shpBytes: 1000,
  dbfBytes: 1000,
  kmlBytes: 1000,
  zipBytes: 1000,
  unzippedBytes: 1000,
  vertices: 1000,
  mapVertices: 50,
  heldBytes: 100,
  allHeldBytes: 150,
  mapFeatures: 10,
);

MapCost cost(int bytes, {int features = 1, int vertices = 1}) => (bytes: bytes, features: features, vertices: vertices);

void main() {
  late MapBudget budget;
  late List<String> evicted;
  MapShare share(String map, {bool onScreen = false, bool focused = false}) =>
      budget.share(onEvicted: (layer) => evicted.add('$map $layer'))..show(onScreen: onScreen, focused: focused);

  setUp(() {
    budget = MapBudget(limits);
    evicted = [];
  });

  test('one map keeps within its bytes, features and vertices', () {
    final map = share('a', onScreen: true);
    expect(map.take('1', cost(60, features: 6, vertices: 30)), isTrue);
    expect(map.take('2', cost(41)), isFalse);
    expect(map.take('2', cost(1, features: 5)), isFalse);
    expect(map.take('2', cost(1, vertices: 21)), isFalse);
    expect(map.take('2', cost(40, features: 4, vertices: 20)), isTrue);
    expect(budget.heldBytes, 100);
  });

  test('a layer taken again counts once', () {
    final map = share('a');
    expect(map.take('1', cost(100)), isTrue);
    expect(map.take('1', cost(100)), isTrue);
    expect(budget.heldBytes, 100);
  });

  test('maps off the screen make room, the one shown longest ago first', () {
    final old = share('old', onScreen: true)..take('1', cost(60));
    final newer = share('newer', onScreen: true)..take('1', cost(60));
    // Shown in the other order than made.
    newer.show(onScreen: false);
    old.show(onScreen: false);
    old.show(onScreen: true);
    old.show(onScreen: false);
    final map = share('a', onScreen: true);
    expect(map.take('1', cost(40)), isTrue);
    expect(evicted, ['newer 1']);
    expect(old.holds('1'), isTrue);
  });

  test('a map was last shown when it left the screen', () {
    final first = share('first', onScreen: true)..take('1', cost(60));
    final second = share('second', onScreen: true)..take('1', cost(60));
    second.show(onScreen: false);
    first.show(onScreen: false);
    expect(share('a', onScreen: true).take('1', cost(40)), isTrue);
    expect(evicted, ['second 1']);
  });

  test('a map on the screen takes nothing from another on the screen', () {
    share('other', onScreen: true).take('1', cost(100));
    final map = share('a', onScreen: true);
    expect(map.take('1', cost(60)), isFalse);
    expect(evicted, isEmpty);
    expect(map.fits(cost(50)), isTrue);
  });

  test('the map in Focus view comes first', () {
    final off = share('off', onScreen: true)..take('1', cost(30));
    off.show(onScreen: false);
    share('other', onScreen: true).take('1', cost(100));
    final focused = share('focused', onScreen: true, focused: true);
    expect(focused.take('1', cost(90)), isTrue);
    // What is off the screen goes first.
    expect(evicted, ['off 1', 'other 1']);
    final late = share('late', onScreen: true);
    expect(late.take('1', cost(100)), isFalse);
  });

  test('nothing is taken away when that would not make it fit', () {
    final off = share('off', onScreen: true)..take('1', cost(20));
    off.show(onScreen: false);
    share('other', onScreen: true).take('1', cost(100));
    final map = share('a', onScreen: true);
    expect(map.take('1', cost(80)), isFalse);
    expect(evicted, isEmpty);
    expect(off.holds('1'), isTrue);
  });

  test('room that comes free is told to the other maps', () {
    var told = 0;
    budget.share(onEvicted: (_) {}, onRoom: () => told++);
    final map = share('a')..take('1', cost(10));
    map.release('2');
    expect(told, 0);
    map.release('1');
    expect(told, 1);
    map.take('1', cost(10));
    map.dispose();
    expect(told, 2);
    expect(budget.heldBytes, 0);
  });
}
