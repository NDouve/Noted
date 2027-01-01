// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A layer's files are read through the page's own check: a damaged file is set
// aside and said once, a kept copy is put back, and nothing is read in a loop.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/src/ui/map_files_store.dart';
import 'package:noted_box_map/src/ui/map_loader.dart';
import 'package:noted_box_map/src/ui/map_module.dart';

import 'map_ui_support.dart';

Uint8List _kml([String lon = '-40']) =>
    utf8.encode('<kml><Placemark><name>p</name><Point><coordinates>$lon,40</coordinates></Point></Placemark></kml>');

void main() {
  late CheckedMapFolder folder;
  late List<MapLayerLoader> loaders;
  setUp(() {
    folder = CheckedMapFolder();
    loaders = [];
    addTearDown(() {
      for (final loader in loaders) {
        loader.dispose();
      }
    });
  });

  MapLayerLoader loader([MapLimits limits = MapLimits.desktop]) {
    loaders.add(MapLayerLoader(budget: MapBudget(limits), runner: readHere));
    return loaders.last;
  }

  MapData dataOf(Map<String, Object?> ref) => MapData.read({
    'layers': [
      {
        'id': 'a',
        'name': 'a',
        'format': 'kml',
        'files': {'kml': ref},
        'crs': {'from': 'file', 'name': 'x'},
      },
    ],
  });

  Future<void> settled(MapLayerLoader loader) async {
    for (var i = 0; i < 1000; i++) {
      await Future<void>.delayed(Duration.zero);
      if (!loader.isBusy) return;
    }
    fail('It reads in a loop.');
  }

  Future<MapLayerState> shown(MapLayerLoader loader, MapData data) async {
    loader.show(data.layers, PageMapFiles.of(folder));
    await settled(loader);
    return loader.stateOf('a');
  }

  Future<MapLayerState> changed(MapLayerLoader loader) async {
    for (var i = 0; i < 5; i++) {
      folder.arrive('other$i.bin', _kml('1'));
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await settled(loader);
    }
    return loader.stateOf('a');
  }

  final damaged = isA<MapLayerDamaged>().having((s) => s.reason, 'reason', startsWith('a.kml doesn’t hold'));

  test('a damaged file is set aside and said once, and the layer stays damaged while it is gone', () async {
    final ref = folder.add('a.kml', _kml()), file = ref['file']! as String;
    folder.files[file] = _kml('-41');
    final load = loader();
    expect(await shown(load, dataOf(ref)), damaged);
    final aside = folder.files.keys.single;
    expect(aside, startsWith('$file.damaged-'));
    expect(folder.notices, [
      '"a.kml" is damaged: the file in the page\'s folder does not match its hash, so it was not used. '
          'The damaged copy was kept as "$aside" beside it.',
    ]);
    expect(await changed(load), damaged);
    expect(load.reads, lessThanOrEqualTo(3));
    // Shown again, and read by another: the same answer, and nothing new to say.
    load.show(const [], PageMapFiles.of(folder));
    expect(await shown(load, dataOf(ref)), damaged);
    expect(await shown(loader(), dataOf(ref)), damaged);
    expect(folder.notices, hasLength(1));

    folder.arrive(file, _kml());
    expect(await shown(loader(), dataOf(ref)), isA<MapLayerReady>());
  });

  test('a damaged layer is read when its file comes back', () async {
    final ref = folder.add('a.kml', _kml()), file = ref['file']! as String;
    folder.files[file] = _kml('-41');
    final pauses = <void Function()>[];
    final load = MapLayerLoader(
      budget: MapBudget(MapLimits.desktop),
      runner: readHere,
      timer: (wait, then) {
        pauses.add(then);
        return Timer(Duration.zero, () {});
      },
    );
    loaders.add(load);
    expect(await shown(load, dataOf(ref)), damaged);
    folder.arrive(file, _kml());
    expect(pauses, hasLength(1));
    pauses.single();
    await settled(load);
    expect(load.stateOf('a'), isA<MapLayerReady>());
    expect(folder.notices, hasLength(1));
  });

  test('a file that was set aside and is arriving again isn\'t here yet', () async {
    final ref = folder.add('a.kml', _kml()), file = ref['file']! as String;
    folder.files[file] = _kml('-41');
    expect(await shown(loader(), dataOf(ref)), damaged);
    folder.files[file] = Uint8List.sublistView(_kml(), 0, 20);
    expect(await shown(loader(), dataOf(ref)), isA<MapLayerMissing>());
    folder.files.remove(file);
    expect(await shown(loader(), dataOf(ref)), damaged);
    folder.placeholders.add(file);
    final load = loader();
    expect(await shown(load, dataOf(ref)), isA<MapLayerMissing>());
    folder.placeholders.clear();
    folder.arrive(file, _kml());
    await settled(load);
    expect(load.stateOf('a'), isA<MapLayerReady>());
    expect(folder.notices, hasLength(1));
  });

  test('other damage of the same file is said again, and a retry of it isn\'t', () async {
    final ref = folder.add('a.kml', _kml()), file = ref['file']! as String;
    for (final lon in ['-41', '-42']) {
      folder.files[file] = _kml(lon);
      expect(await shown(loader(), dataOf(ref)), damaged);
      expect(await shown(loader(), dataOf(ref)), damaged);
    }
    final asides = folder.files.keys.toList();
    expect(asides, hasLength(2));
    expect(folder.notices, [for (final aside in asides) contains('was kept as "$aside"')]);
  });

  test('a kept copy is put back and shown', () async {
    final ref = folder.add('a.kml', _kml(), isThere: false), file = ref['file']! as String;
    folder.files['$file.kept-1'] = _kml();
    final load = loader();
    expect(await shown(load, dataOf(ref)), isA<MapLayerReady>());
    expect(folder.files.keys, [file]);
    expect(load.reads, 1);
    expect(folder.notices, isEmpty);
  });

  test('a good copy kept for recovery is shown while the folder\'s file is too short', () async {
    final ref = folder.add('a.kml', _kml()), file = ref['file']! as String;
    final part = Uint8List.sublistView(_kml(), 0, 20);
    folder
      ..files[file] = part
      ..recovery[file] = _kml();
    final load = loader();
    expect(await shown(load, dataOf(ref)), isA<MapLayerReady>());
    expect(load.reads, 1);
    expect(folder.files, {file: part});
    expect(folder.notices, isEmpty);
  });

  test('a layer that can\'t be read from a recovery copy is read again only when the short file changes', () async {
    final bytes = utf8.encode('<kml><Placemark>');
    final ref = folder.add('a.kml', bytes), file = ref['file']! as String;
    folder
      ..files[file] = Uint8List.sublistView(bytes, 0, 5)
      ..recovery[file] = bytes;
    final load = loader();
    expect(await shown(load, dataOf(ref)), isA<MapLayerDamaged>());
    expect(await changed(load), isA<MapLayerDamaged>());
    expect(load.reads, 1);
    folder.arrive(file, Uint8List.sublistView(bytes, 0, 9));
    await Future<void>.delayed(const Duration(milliseconds: 2));
    await settled(load);
    expect(load.reads, 2);
  });

  test('a short file without a good copy is still arriving', () async {
    final ref = folder.add('a.kml', _kml()), file = ref['file']! as String;
    folder.files[file] = Uint8List.sublistView(_kml(), 0, 20);
    final load = loader();
    expect(await shown(load, dataOf(ref)), isA<MapLayerMissing>());
    expect(folder.files.keys, [file]);
    expect(folder.notices, isEmpty);
    folder.arrive(file, _kml());
    await settled(load);
    expect(load.stateOf('a'), isA<MapLayerReady>());
  });

  test('a good copy beside a damaged file that stays is used, and said once', () async {
    final ref = folder.add('a.kml', _kml()), file = ref['file']! as String;
    folder.files[file] = _kml('-41');
    folder.files['$file.kept-1'] = _kml();
    folder.stuck.add(file);
    expect(await shown(loader(), dataOf(ref)), isA<MapLayerReady>());
    expect(await shown(loader(), dataOf(ref)), isA<MapLayerReady>());
    expect(folder.notices, [
      '"a.kml": the file "$file" does not match its hash, so the good copy "$file.kept-1" beside it was used. '
          'The damaged file was left where it is.',
    ]);
  });

  test('on a page that can\'t be changed a damaged file stays where it is', () async {
    final ref = folder.add('a.kml', _kml()), file = ref['file']! as String;
    folder
      ..files[file] = _kml('-41')
      ..isReadOnly = true;
    final load = loader();
    expect(await shown(load, dataOf(ref)), damaged);
    expect(folder.files.keys, [file]);
    expect(await changed(load), damaged);
    expect(load.reads, lessThanOrEqualTo(3));
    expect(folder.notices, [
      '"a.kml" is damaged: the file in the page\'s folder does not match its hash, so it was not used. '
          'It was left where it is.',
    ]);
  });

  test('a file named by another hash is damaged and never asked for', () async {
    final ref = folder.add('a.kml', _kml()), other = folder.add('b.kml', _kml('-41'));
    final load = loader();
    final data = dataOf({...ref, 'file': other['file']});
    expect(
      await shown(load, data),
      isA<MapLayerDamaged>().having((s) => s.reason, 'reason', startsWith('a.kml points to a file with other content')),
    );
    expect(await changed(load), isA<MapLayerDamaged>());
    expect(folder.asked, isEmpty);
    expect(load.reads, 1);
    expect(folder.notices, [
      '"a.kml" was not shown: the file it points to belongs to different content, so it was not used.',
    ]);
  });

  test('a file that changes while it is checked isn\'t here yet', () async {
    final ref = folder.add('a.kml', _kml()), file = ref['file']! as String;
    folder.moving.add(file);
    final load = loader();
    expect(await shown(load, dataOf(ref)), isA<MapLayerMissing>());
    folder.moving.clear();
    expect(await changed(load), isA<MapLayerReady>());
    expect(folder.notices, isEmpty);
  });

  test('a file that was saved over its cap isn\'t looked for among the kept copies', () async {
    final ref = {...folder.add('a.kml', _kml(), isThere: false), 'size': MapLimits.phone.kmlBytes + 1};
    folder.files['${ref['file']}.kept-1'] = _kml();
    expect(await shown(loader(MapLimits.phone), dataOf(ref)), isA<MapLayerTooLarge>());
    expect(folder.asked.where((line) => !line.startsWith('length')), isEmpty);
  });

  test('an export sets a damaged file aside, leaves its layer out and ends', () async {
    final ref = folder.add('a.kml', _kml()), file = ref['file']! as String;
    folder.files[file] = _kml('-41');
    final module = MapModule(runner: readHere);
    final data = dataOf(ref);
    for (var i = 0; i < 2; i++) {
      final hold = (await module.exports.hold(module, data, folder))!;
      expect(hold.scene, isEmpty);
      expect(hold.unread.single.id, 'a');
      module.exports.release(hold);
    }
    expect(folder.files.keys.single, startsWith('$file.damaged-'));
    expect(folder.notices, hasLength(1));
  });

  test('an export uses a kept copy', () async {
    final ref = folder.add('a.kml', _kml(), isThere: false);
    folder.files['${ref['file']}.kept-1'] = _kml();
    final module = MapModule(runner: readHere);
    final hold = (await module.exports.hold(module, dataOf(ref), folder))!;
    expect(hold.scene.single.id, 'a');
    module.exports.release(hold);
  });
}
