// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/src/ui/map_loader.dart';
import 'package:noted_core/noted_core.dart';

import 'reader_support.dart';

final class Folder extends ChangeNotifier implements MapFileStore {
  final Map<String, Uint8List> files = {};
  final List<String> asked = [];

  /// Each read waits for this, when it is set.
  Completer<void>? gate;

  /// What a file says its length is, instead of its own.
  final Map<String, int> claimed = {};

  @override
  Listenable get changes => this;

  @override
  Future<int?> length(String fileName) async {
    asked.add('length $fileName');
    return claimed[fileName] ?? files[fileName]?.length;
  }

  @override
  Future<Uint8List?> read(String fileName) async {
    asked.add('read $fileName');
    await gate?.future;
    return files[fileName];
  }

  void arrive() => notifyListeners();

  int get reads => asked.where((line) => line.startsWith('read')).length;

  /// Puts [bytes] in the folder, and gives the reference to them.
  Map<String, Object?> put(String name, Uint8List bytes, {bool isThere = true}) {
    final file = '${contentHash(bytes)}.${name.split('.').last}';
    if (isThere) files[file] = bytes;
    return {'name': name, 'size': bytes.length, 'hash': contentHash(bytes), 'file': file};
  }
}

/// A timer that ends when the test says so.
final class Paused implements Timer {
  Paused(this.wait, this.then);
  final Duration wait;
  final void Function() then;

  @override
  bool isActive = true;
  @override
  int tick = 0;

  @override
  void cancel() => isActive = false;

  void end() {
    if (!isActive) return;
    isActive = false;
    then();
  }
}

/// A store of its own over [folder]'s files, with [told]'s changes.
final class Shared implements MapFileStore {
  Shared(this.folder, this.told);
  final Folder folder;
  final Folder told;

  @override
  Future<int?> length(String fileName) => folder.length(fileName);
  @override
  Future<Uint8List?> read(String fileName) => folder.read(fileName);
  @override
  Listenable get changes => told;
}

Uint8List kml([int points = 1]) => utf8.encode(
  '<kml><Document>${[for (var i = 0; i < points; i++) '<Placemark><name>p$i</name><Point><coordinates>-77,40</coordinates></Point></Placemark>'].join()}</Document></kml>',
);

Map<String, Object?> layerJson(
  String id,
  Map<String, Object?> files, {
  String format = 'kml',
  Map<String, Object?>? crs,
  Map<String, Object?> more = const {},
}) => {
  'id': id,
  'name': id,
  'format': format,
  'files': files,
  'crs': crs ?? {'from': format == 'shapefile' ? 'prj' : 'file', 'name': 'x'},
  ...more,
};

List<MapLayer> layersOf(List<Map<String, Object?>> layers) => MapData.read({'layers': layers}).layers;

Future<MapLayerRead> here(MapLayerRead Function() work) async => work();

Future<void> settled(MapLayerLoader loader) async {
  for (var i = 0; i < 1000; i++) {
    await Future<void>.delayed(Duration.zero);
    if (!loader.isBusy) return;
  }
  fail('still busy');
}

void main() {
  late Folder folder;
  late MapBudget budget;
  setUp(() {
    folder = Folder();
    budget = MapBudget(MapLimits.desktop);
  });

  MapLayerLoader loader({MapRunner runner = here, MapBudget? of, MapTimer timer = Timer.new}) {
    final loader = MapLayerLoader(budget: of ?? budget, runner: runner, timer: timer);
    addTearDown(loader.dispose);
    return loader;
  }

  List<MapLayer> one(Uint8List bytes, {String id = 'a', bool isThere = true}) => layersOf([
    layerJson(id, {'kml': folder.put('$id.kml', bytes, isThere: isThere)}),
  ]);

  String stateName(MapLayerState state) => switch (state) {
    MapLayerDamaged(:final reason) => 'damaged: $reason',
    MapLayerTooLarge(:final reason) => 'too large: $reason',
    _ => '${state.runtimeType}',
  };

  test('a layer is waiting, then reading, then ready, and tells each', () async {
    final load = loader();
    final states = <String>[];
    load.addListener(() => states.add(stateName(load.stateOf('a'))));
    load.show(one(kml()), folder);
    expect(load.stateOf('a'), isA<MapLayerWaiting>());
    expect(states, isEmpty);
    await settled(load);
    expect(states, ['MapLayerReading', 'MapLayerReady']);
    expect(load.scene.single.prepared.features.length, 1);
    expect(budget.heldBytes, load.scene.single.prepared.heldBytes);
  });

  test('a real isolate reads a layer', () async {
    final load = MapLayerLoader(budget: budget);
    addTearDown(load.dispose);
    final done = Completer<void>();
    load.addListener(() {
      if (load.stateOf('a') is! MapLayerReading) done.complete();
    });
    load.show(one(kml(3)), folder);
    await done.future;
    expect(load.scene.single.prepared.features.length, 3);
  });

  test('hidden layers aren\'t read, and hiding one frees its room', () async {
    final load = loader();
    final files = {'kml': folder.put('a.kml', kml())};
    load.show(
      layersOf([
        layerJson('a', files, more: {'visible': false}),
      ]),
      folder,
    );
    await settled(load);
    expect(folder.asked, isEmpty);
    load.show(layersOf([layerJson('a', files)]), folder);
    await settled(load);
    expect(budget.heldBytes, greaterThan(0));
    load.show(
      layersOf([
        layerJson('a', files, more: {'visible': false}),
      ]),
      folder,
    );
    expect(budget.heldBytes, 0);
    expect(load.scene, isEmpty);
  });

  test('another color, width, name or label reads nothing again; other files do', () async {
    final load = loader();
    final files = {'kml': folder.put('a.kml', kml())};
    load.show(layersOf([layerJson('a', files)]), folder);
    await settled(load);
    load.show(
      layersOf([
        layerJson('a', files, more: {'color': '#112233', 'width': 4, 'name': 'b', 'label': 'Name'}),
      ]),
      folder,
    );
    await settled(load);
    expect(folder.reads, 1);
    expect((load.scene.single.color, load.scene.single.width, load.scene.single.labelField), (0x112233, 4.0, 0));
    load.show(
      layersOf([
        layerJson('a', {'kml': folder.put('a.kml', kml(2))}),
      ]),
      folder,
    );
    await settled(load);
    expect(folder.reads, 2);
    expect(load.scene.single.prepared.features.length, 2);
  });

  test('a missing file, or a part of one, is read when it comes', () async {
    final load = loader();
    final bytes = kml(2);
    final layers = one(bytes, isThere: false);
    load.show(layers, folder);
    await settled(load);
    expect(load.stateOf('a'), isA<MapLayerMissing>());
    // Half of it is there: still syncing, and not read.
    final name = layers.single.files['kml']!['file']! as String;
    folder
      ..files[name] = bytes.sublist(0, 10)
      ..arrive();
    await settled(load);
    expect(load.stateOf('a'), isA<MapLayerMissing>());
    expect(folder.reads, 0);
    folder
      ..files[name] = bytes
      ..arrive();
    await settled(load);
    expect(load.stateOf('a'), isA<MapLayerReady>());
  });

  test('without a folder a layer is missing, and embedded files need none', () async {
    final load = loader();
    load.show(one(kml()), null);
    await settled(load);
    expect(load.stateOf('a'), isA<MapLayerMissing>());
    final bytes = kml(4);
    load.show(
      layersOf([
        layerJson('b', {
          'kml': {'name': 'b.kml', 'size': bytes.length, 'hash': contentHash(bytes), 'data': base64Encode(bytes)},
        }),
      ]),
      null,
    );
    await settled(load);
    expect(load.scene.single.prepared.features.length, 4);
  });

  test('other bytes than the map saved, or another kind of file, is damaged with its reason', () async {
    final load = loader();
    final layers = one(kml());
    final name = layers.single.files['kml']!['file']! as String;
    folder.files[name] = kml(2);
    load.show(layers, folder);
    await settled(load);
    expect(stateName(load.stateOf('a')), allOf(startsWith('damaged: a.kml'), contains('doesn’t hold')));
    // Saved as a KMZ, but the bytes are a KML.
    load.show(
      layersOf([
        layerJson('k', {'kmz': folder.put('k.kmz', kml())}, format: 'kmz'),
      ]),
      folder,
    );
    await settled(load);
    expect(stateName(load.stateOf('k')), startsWith('damaged: k.kmz'));
  });

  test('a name that is no attachment name is never asked for', () async {
    final load = loader();
    load.show(
      layersOf([
        layerJson('a', {
          'kml': {'name': 'a.kml', 'size': 1, 'hash': 'h', 'file': '../outside.kml'},
        }),
      ]),
      folder,
    );
    await settled(load);
    expect(load.stateOf('a'), isA<MapLayerDamaged>());
    expect(folder.asked, isEmpty);
  });

  test('a file over its cap is not read, whatever the layer\'s summary says', () async {
    final load = loader(of: MapBudget(MapLimits.phone));
    final layers = layersOf([
      layerJson(
        'a',
        {'kml': folder.put('a.kml', kml())},
        more: {
          'summary': {'features': 1},
        },
      ),
    ]);
    folder.claimed[layers.single.files['kml']!['file']! as String] = MapLimits.phone.kmlBytes + 1;
    load.show(layers, folder);
    await settled(load);
    expect(stateName(load.stateOf('a')), startsWith('too large: a.kml is 17 MB'));
    expect(folder.reads, 0);
  });

  test('every part\'s length is checked before any is read', () async {
    final load = loader(of: MapBudget(smallLimits(features: 3)));
    final layers = layersOf([
      layerJson('a', {
        for (final part in ['shp', 'shx', 'dbf', 'prj'])
          part: folder.put('points-wgs84.$part', fixture('points-wgs84.$part')),
      }, format: 'shapefile'),
    ]);
    // An index of 1,000 shapes.
    folder.claimed[layers.single.files['shx']!['file']! as String] = 100 + 8 * 1000;
    load.show(layers, folder);
    await settled(load);
    expect(stateName(load.stateOf('a')), contains('has 1,000 features'));
    expect(folder.reads, 0);
  });

  test('shapefiles: with their .prj, with a system picked, and with one this version lacks', () async {
    Map<String, Object?> parts(String name, List<String> extensions) => {
      for (final part in extensions) part: folder.put('$name.$part', fixture('$name.$part')),
    };
    final load = loader();
    load.show(
      layersOf([
        layerJson('prj', parts('points-wgs84', ['shp', 'shx', 'dbf', 'prj', 'cpg']), format: 'shapefile'),
        layerJson(
          'user',
          parts('missing-prj', ['shp', 'shx', 'dbf']),
          format: 'shapefile',
          crs: {'from': 'user', 'id': 'EPSG:4326', 'name': 'WGS 84'},
        ),
        layerJson(
          'newer',
          parts('missing-prj', ['shp']),
          format: 'shapefile',
          crs: {'from': 'user', 'id': 'EPSG:999999', 'name': 'Later'},
        ),
        layerJson('lost', parts('missing-prj', ['shp', 'shx']), format: 'shapefile'),
      ]),
      folder,
    );
    await settled(load);
    expect(load.stateOf('prj'), isA<MapLayerReady>());
    expect(load.stateOf('user'), isA<MapLayerReady>(), reason: stateName(load.stateOf('user')));
    expect(load.stateOf('newer'), isA<MapLayerNeedsNewer>());
    expect(stateName(load.stateOf('lost')), contains('.prj isn’t there'));
    expect(load.scene.map((layer) => (layer.id, layer.place)), [('prj', 0), ('user', 1)]);
  });

  test('one file at a time, and a result nobody waits for is dropped', () async {
    final load = loader();
    folder.gate = Completer<void>();
    final layers = layersOf([
      layerJson('a', {'kml': folder.put('a.kml', kml())}),
      layerJson('b', {'kml': folder.put('b.kml', kml(2))}),
    ]);
    load.show(layers, folder);
    await Future<void>.delayed(Duration.zero);
    expect(folder.reads, 1);
    expect(load.stateOf('b'), isA<MapLayerWaiting>());
    // The one being read is removed.
    load.show([layers.last], folder);
    await Future<void>.delayed(Duration.zero);
    expect(folder.reads, 1);
    folder.gate!.complete();
    folder.gate = null;
    await settled(load);
    expect(load.scene.map((layer) => layer.id), ['b']);
    expect(budget.heldBytes, load.scene.single.prepared.heldBytes);
  });

  test('a disposed loader holds nothing and listens to nothing', () async {
    final load = MapLayerLoader(budget: budget, runner: here);
    var told = 0;
    load.addListener(() => told++);
    folder.gate = Completer<void>();
    load.show(one(kml()), folder);
    await Future<void>.delayed(Duration.zero);
    load.dispose();
    final before = told;
    folder.gate!.complete();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(told, before);
    expect(budget.heldBytes, 0);
    // ignore: invalid_use_of_protected_member
    expect(folder.hasListeners, isFalse);
  });

  test('nothing is read for a map that is off the screen', () async {
    final load = loader();
    final layers = one(kml());
    load.show(layers, folder, onScreen: false);
    await settled(load);
    expect(folder.asked, isEmpty);
    load.show(layers, folder);
    await settled(load);
    expect(load.stateOf('a'), isA<MapLayerReady>());
  });

  test('a layer with no room says so, is not read again, and comes when room does', () async {
    final size = MapPreparedLayer(readKml('a.kml', kml(50), MapLimits.desktop)).heldBytes;
    final small = MapBudget(smallLimits(bytes: size * 3 ~/ 2));
    final load = loader(of: small);
    final layers = layersOf([
      layerJson('a', {'kml': folder.put('a.kml', kml(50))}),
      layerJson('b', {'kml': folder.put('b.kml', kml(50))}),
    ]);
    load.show(layers, folder);
    await settled(load);
    expect(load.stateOf('a'), isA<MapLayerReady>());
    expect(load.stateOf('b'), isA<MapLayerNoRoom>());
    load.show(layers, folder);
    folder.arrive();
    await settled(load);
    expect(folder.reads, 2);
    // Hiding the first frees its room.
    load.show([layers.last], folder);
    await settled(load);
    expect(load.stateOf('b'), isA<MapLayerReady>());
  });

  test('the map in Focus view takes the room, and the other gets it back', () async {
    final size = MapPreparedLayer(readKml('a.kml', kml(50), MapLimits.desktop)).heldBytes;
    final small = MapBudget(smallLimits(bytes: size * 3 ~/ 2));
    final page = loader(of: small), focus = loader(of: small);
    final first = one(kml(50)), second = one(kml(50), id: 'b');
    page.show(first, folder);
    await settled(page);
    focus.show(second, folder, focused: true);
    await settled(focus);
    expect(focus.stateOf('b'), isA<MapLayerReady>());
    expect(page.stateOf('a'), isA<MapLayerNoRoom>());
    expect(page.scene, isEmpty);
    // Focus view is left, and its map closed.
    focus.show(const [], folder);
    await settled(page);
    expect(page.stateOf('a'), isA<MapLayerReady>());
  });

  test('another page\'s folder is looked into at once', () async {
    final load = loader();
    final layers = one(kml(), isThere: false);
    load.show(layers, folder);
    await settled(load);
    expect(load.stateOf('a'), isA<MapLayerMissing>());
    final other = Folder()..put('a.kml', kml());
    load.show(layers, other);
    await settled(load);
    expect(load.stateOf('a'), isA<MapLayerReady>());
  });

  test('a damaged or too large layer is read again only when a file of its own changes length', () async {
    final load = loader(of: MapBudget(MapLimits.phone));
    final layers = layersOf([
      // What the map saved, and no KML.
      layerJson('bad', {'kml': folder.put('bad.kml', utf8.encode('<kml><Placemark>'))}),
      layerJson('big', {'kml': folder.put('big.kml', kml(2))}),
    ]);
    String file(int i) => layers[i].files['kml']!['file']! as String;
    folder.claimed[file(1)] = MapLimits.phone.kmlBytes + 1;
    load.show(layers, folder);
    await settled(load);
    expect(load.stateOf('bad'), isA<MapLayerDamaged>());
    expect(load.stateOf('big'), isA<MapLayerTooLarge>());
    final begun = load.reads;
    // Something else comes to the folder.
    folder
      ..put('other.kml', kml(9))
      ..arrive();
    await settled(load);
    expect(load.reads, begun);
    folder.files[file(0)] = kml(3);
    folder.claimed.remove(file(1));
    folder.arrive();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await settled(load);
    expect(load.reads, begun + 2);
    expect(load.stateOf('bad'), isA<MapLayerDamaged>());
    expect(load.stateOf('big'), isA<MapLayerReady>());
  });

  test('other bytes than the map saved are read again once at each change, as long as they are', () async {
    var during = false;
    final pauses = <Paused>[];
    final load = loader(
      timer: (wait, then) => (pauses..add(Paused(wait, then))).last,
      runner: (work) async {
        if (during) {
          during = false;
          folder
            ..arrive()
            ..arrive();
        }
        return work();
      },
    );
    final wrong = utf8.encode(utf8.decode(kml()).replaceFirst('-77', '-76'));
    final embedded = {'name': 'e.kml', 'size': wrong.length, 'hash': contentHash(kml()), 'data': base64Encode(wrong)};
    final layers = layersOf([
      layerJson('a', {'kml': folder.put('a.kml', kml())}),
      layerJson('e', {'kml': embedded}),
    ]);
    final name = layers.first.files['kml']!['file']! as String;
    folder.files[name] = wrong;
    expect(wrong.length, kml().length);
    Future<void> changed() async {
      folder
        ..arrive()
        ..arrive()
        ..arrive();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await settled(load);
    }

    load.show(layers, folder);
    await settled(load);
    expect(load.stateOf('a'), isA<MapLayerDamaged>());
    expect(load.reads, 2);
    // Only the layer of the folder: the page's own bytes are as they were.
    await changed();
    expect(load.reads, 3);
    Future<void> rested() async {
      pauses.last.end();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await settled(load);
    }

    expect(pauses.single.wait, const Duration(seconds: 10));
    // Within the pause nothing is read, and once after it.
    await changed();
    expect(load.reads, 3);
    await rested();
    expect(load.reads, 4);
    // Nothing came during this pause.
    await rested();
    expect(load.reads, 4);
    // A change while it is read: once more, after the pause.
    during = true;
    await changed();
    expect(load.reads, 5);
    await rested();
    expect(load.reads, 6);
    folder.files[name] = kml();
    await changed();
    expect(load.reads, 6);
    await rested();
    expect(load.stateOf('a'), isA<MapLayerReady>());
    expect(load.stateOf('e'), isA<MapLayerDamaged>());
    expect(load.reads, 7);
  });

  test('a layer that is read again waits for every other that waits', () async {
    final load = loader(timer: Paused.new);
    final layers = layersOf([
      for (final (i, id) in ['a', 'b', 'c'].indexed) layerJson(id, {'kml': folder.put('$id.kml', kml(i + 1))}),
    ]);
    final names = [for (final layer in layers) layer.files['kml']!['file']! as String];
    folder.files[names[0]] = utf8.encode(utf8.decode(kml()).replaceFirst('-77', '-76'));
    load.show([layers.first], folder);
    await settled(load);
    folder.asked.clear();
    load.show(layers, folder);
    folder.arrive();
    await settled(load);
    expect(folder.asked.where((line) => line.startsWith('read')), [for (final i in [1, 2, 0]) 'read ${names[i]}']);
  });

  test('a pause ends with its layer and with the loader', () async {
    final pauses = <Paused>[];
    final load = MapLayerLoader(
      budget: budget,
      runner: here,
      timer: (wait, then) => (pauses..add(Paused(wait, then))).last,
    );
    final layers = one(kml());
    folder.files[layers.single.files['kml']!['file']! as String] = kml(2);
    Future<void> readTwice() async {
      load.show(layers, folder);
      await settled(load);
      folder.arrive();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await settled(load);
    }

    await readTwice();
    load.show(const [], folder);
    expect(pauses.single.isActive, isFalse);
    await readTwice();
    load.dispose();
    expect(pauses, hasLength(2));
    expect(pauses.last.isActive, isFalse);
  });

  test('another store is another folder, though it tells of changes through the same', () async {
    final load = loader();
    final layers = one(kml(), isThere: false);
    load.show(layers, Shared(folder, folder));
    await settled(load);
    expect(load.stateOf('a'), isA<MapLayerMissing>());
    load.show(layers, Shared(Folder()..put('a.kml', kml()), folder));
    await settled(load);
    expect(load.stateOf('a'), isA<MapLayerReady>());
  });

  test('a file that couldn\'t be read for a moment is tried again at any change', () async {
    var fail = true;
    final load = loader(
      runner: (work) async {
        if (fail) throw StateError('busy');
        return work();
      },
    );
    load.show(one(kml()), folder);
    await settled(load);
    expect(load.stateOf('a'), isA<MapLayerDamaged>());
    fail = false;
    folder.arrive();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await settled(load);
    expect(load.stateOf('a'), isA<MapLayerReady>());
  });

  test('a store that fails leaves the layer damaged, and the next is read', () async {
    final load = loader(
      runner: (work) async {
        final read = work();
        if (read case MapLayerReadDone(:final layer) when layer.features.length == 1) throw StateError('no isolate');
        return read;
      },
    );
    load.show(
      layersOf([
        layerJson('a', {'kml': folder.put('a.kml', kml())}),
        layerJson('b', {'kml': folder.put('b.kml', kml(2))}),
      ]),
      folder,
    );
    await settled(load);
    expect(load.stateOf('a'), isA<MapLayerDamaged>());
    expect(load.stateOf('b'), isA<MapLayerReady>());
  });
}
