// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A map reads its files through the page's real store: a kept copy beside a
// missing file is put back (0132), a damaged file is set aside and said once,
// and a page that can't be changed keeps its folder as it is.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/page_attachments.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/src/ui/map_files_store.dart';
import 'package:noted_box_map/src/ui/map_loader.dart';
import 'package:noted_core/noted_core.dart';

import 'support/working_copies.dart';

Uint8List _kml(String lon) =>
    utf8.encode('<kml><Placemark><name>p</name><Point><coordinates>$lon,40</coordinates></Point></Placemark></kml>');

void main() {
  late Directory root;
  late Directory assets;
  late List<String> notices;
  PageMapFiles? files;

  final good = _kml('-40');
  final bad = _kml('-41');
  final name = '${contentHash(good)}.kml';
  final aside = '$name.damaged-${contentHash(bad).substring(0, 12)}';
  final layers = MapData.read({
    'layers': [
      {
        'id': 'a',
        'name': 'a',
        'format': 'kml',
        'files': {
          'kml': {'name': 'a.kml', 'size': good.length, 'hash': contentHash(good), 'file': name},
        },
        'crs': {'from': 'file', 'name': 'x'},
      },
    ],
  }).layers;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_map_kept');
    addTearDown(() => root.deleteSync(recursive: true));
    assets = Directory('${root.path}/pages/p.assets')..createSync(recursive: true);
    notices = [];
  });

  File asset(String name) => File('${assets.path}/$name');
  List<String> names() => [for (final f in assets.listSync()) f.uri.pathSegments.last]..sort();

  Future<void> settled(MapLayerLoader loader) async {
    for (var i = 0; i < 500; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      if (!loader.isBusy) return;
    }
    fail('It reads in a loop.');
  }

  Future<MapLayerLoader> shown({bool readOnly = false}) async {
    final store = PageAttachments(
      pageFolder: Directory('${root.path}/pages'),
      pageId: 'p',
      storage: () => AttachmentStorage.folder,
      cacheDirectory: Directory('${root.path}/cache'),
      recoveryDirectory: Directory('${root.path}/recovery'),
      onNotice: notices.add,
      opener: (_) async {},
      workingCopies: testCopies(root),
      watch: false,
      readOnly: readOnly,
    );
    addTearDown(store.dispose);
    final loader = MapLayerLoader(budget: MapBudget(MapLimits.desktop), runner: (work) async => work());
    addTearDown(loader.dispose);
    loader.show(layers, files = PageMapFiles.of(store));
    await settled(loader);
    return loader;
  }

  test('a map shows the kept copy of a file that is gone', () async {
    asset('$name.kept-1').writeAsBytesSync(good);
    final loader = await shown();
    expect(loader.stateOf('a'), isA<MapLayerReady>());
    expect(asset(name).readAsBytesSync(), good);
    expect(notices, isEmpty);
  });

  test('a map shows the recovery copy of a file that is too short', () async {
    final part = Uint8List.sublistView(good, 0, 20);
    asset(name).writeAsBytesSync(part);
    final copy = File('${root.path}/recovery/p.assets/$name')
      ..createSync(recursive: true)
      ..writeAsBytesSync(good);
    expect((await shown()).stateOf('a'), isA<MapLayerReady>());
    expect(asset(name).readAsBytesSync(), part);
    expect(names(), [name]);
    expect(copy.readAsBytesSync(), good);
    expect(notices, isEmpty);
    // Without the copy it is still arriving.
    copy.deleteSync();
    expect((await shown()).stateOf('a'), isA<MapLayerMissing>());
    expect(names(), [name]);
    expect(notices, isEmpty);
  });

  test('a damaged file is set aside, and the layer says so', () async {
    asset(name).writeAsBytesSync(bad);
    final loader = await shown();
    expect(loader.stateOf('a'), isA<MapLayerDamaged>());
    expect(names(), [aside]);
    expect(asset(aside).readAsBytesSync(), bad);
    expect(notices.single, contains('"a.kml" is damaged'));
    expect(loader.reads, lessThanOrEqualTo(2));
  });

  test('a damaged file that comes again in part is still arriving', () async {
    asset(name).writeAsBytesSync(bad);
    final loader = await shown();
    expect(loader.stateOf('a'), isA<MapLayerDamaged>());
    asset(name).writeAsBytesSync(Uint8List.sublistView(good, 0, 20));
    loader
      ..show(const [], files)
      ..show(layers, files);
    await settled(loader);
    expect(loader.stateOf('a'), isA<MapLayerMissing>());
    expect(names(), [name, aside]);
    expect(notices, hasLength(1));
  });

  test('on a page that can\'t be changed nothing is renamed or put back', () async {
    asset(name).writeAsBytesSync(bad);
    expect((await shown(readOnly: true)).stateOf('a'), isA<MapLayerDamaged>());
    expect(names(), [name]);
    expect(notices.single, endsWith('It was left where it is.'));
    asset(name).deleteSync();
    asset('$name.kept-1').writeAsBytesSync(good);
    expect((await shown(readOnly: true)).stateOf('a'), isA<MapLayerMissing>());
    expect(names(), ['$name.kept-1']);
  });
}
