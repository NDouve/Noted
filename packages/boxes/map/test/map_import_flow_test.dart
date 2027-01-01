// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The import without widgets.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show Listenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/foreign_files.dart';
import 'package:noted_core/noted_core.dart';

import 'map_data_support.dart' show fileRef;
import 'map_import_support.dart';
import 'reader_support.dart';

MapImportFlow flowOf(MapPage page, {MapLimits limits = MapLimits.desktop, MapImportRunner run = inline}) =>
    MapImportFlow(page.target, limits: limits, palette: testPalette, run: run);

Matcher refused(Object reason) => isA<MapImportRefused>().having((end) => end.reason, 'reason', reason);

MapData mapWith(int layers) => MapData.read({
  'layers': [
    for (var i = 0; i < layers; i++)
      {
        'id': 'layer$i',
        'name': 'Old $i',
        'format': 'kml',
        'files': {'kml': fileRef('h$i', 'kml')},
        'crs': {'from': 'file', 'name': 'WGS84'},
      },
  ],
});

final MapCrsEntry pennsylvania = findMapCrs('EPSG:2272')!;

void main() {
  test('a whole import: read, show, then store the files unchanged and add one undo step', () async {
    final page = MapPage(), parts = shapefile('points-wgs84'), kml = Given('survey.kml', fixture('survey.kml'));
    final flow = flowOf(page);

    final report = await flow.read(offered([...parts, kml])) as MapImportReport;
    expect(report.layers.map((layer) => layer.name), ['points-wgs84', 'survey']);
    expect(page.store.puts, 0, reason: 'nothing is stored before Add');
    expect(page.saved.layers, isEmpty);

    final end = await flow.add() as MapImportAdded;
    final saved = page.saved;
    expect(saved.layers.map((layer) => layer.id), end.ids);
    expect(saved.layers.map((layer) => layer.name), ['points-wgs84', 'survey']);
    expect(saved.layers.first.files.keys, unorderedEquals(['shp', 'shx', 'dbf', 'prj', 'cpg']));
    expect(saved.layers.first.system.from, MapSystemSource.prj);
    expect(saved.layers.last.system.from, MapSystemSource.file);
    expect((saved.layers.first.summary.points, saved.layers.first.summary.empty), (2, 1));
    for (final given in [...parts, kml]) {
      expect(page.store.folder.values, contains(given.bytes), reason: given.name);
    }
    expect(page.committed.single, saved);

    page.c.undo();
    expect(page.saved.layers, isEmpty);
  });

  test('a page that embeds its files keeps them in the box', () async {
    final page = MapPage()..store.storage = AttachmentStorage.embedded;
    final flow = flowOf(page);
    await flow.read(offered([Given('survey.kml', fixture('survey.kml'))]));
    await flow.add();
    final ref = page.saved.layers.single.files['kml']!;
    expect(base64Decode(ref['data']! as String), fixture('survey.kml'));
    expect(ref['file'], isNull);
    expect(page.store.folder, isEmpty);
  });

  test('the default runner reads in another isolate, and places a layer there', () async {
    final page = MapPage();
    final flow = MapImportFlow(page.target, limits: MapLimits.desktop, palette: testPalette);
    await flow.read(offered(shapefile('polygons-state-plane', without: {'prj'})));
    expect((await flow.preview(pennsylvania.crs, forAll: true)).bounds, isNotNull);
    expect(await flow.choose(pennsylvania, forAll: true), isA<MapImportReport>());
    expect(await flow.add(), isA<MapImportAdded>());

    final bad = MapImportFlow(page.target, limits: MapLimits.desktop, palette: testPalette);
    expect(await bad.read(offered([Given('bad.kml', fixture('malformed.kml'))])), refused(startsWith('bad.kml ')));
  });

  group('refused before anything is read', () {
    Future<void> expectUnread(List<Given> files, Object reason, {MapData? data, MapLimits? limits}) async {
      final page = MapPage(data: data);
      final flow = flowOf(page, limits: limits ?? MapLimits.desktop);
      expect(await flow.read(offered(files)), refused(reason));
      expect([for (final file in files) file.reads], everyElement(0));
    }

    test('by name', () => expectUnread([text('a.kml', '<kml/>'), text('photo.png', '')], contains('photo.png')));

    test('by length', () async {
      await expectUnread([
        Given('big.kml', Uint8List(1), length: MapLimits.desktop.kmlBytes + 1),
      ], startsWith('big.kml is '));
    });

    test('by the number of layers', () async {
      await expectUnread([text('a.kml', '<kml/>')], 'A map holds 20 layers.', data: mapWith(20));
    });

    test('in a map that can\'t be changed', () async {
      final page = MapPage()..c.readOnly = true;
      final file = text('a.kml', '<kml/>');
      expect(await flowOf(page).read([file.file]), refused(MapImportText.gone));
      expect(file.reads, 0);
    });

    test('a message never has a folder in it', () async {
      await expectUnread([text(r'C:\Users\someone\photo.png', '')], startsWith('photo.png '));
    });
  });

  test('files are read one at a time, in order', () async {
    final log = <String>[];
    final parts = shapefile('points-wgs84');
    for (final given in parts) {
      given.onRead = (_) async {
        log.add('start ${given.name}');
        await Future<void>.delayed(Duration.zero);
        log.add('end ${given.name}');
      };
    }
    final flow = flowOf(MapPage())..onReading = (name) => log.add(name);
    await flow.read(offered(parts));
    expect(log, [
      for (final given in parts) ...[given.name, 'start ${given.name}', 'end ${given.name}'],
    ]);
  });

  test('a file that is not the length it was offered with is refused', () async {
    final page = MapPage(), survey = fixture('survey.kml');
    final flow = flowOf(page);
    expect(
      await flow.read([Given('survey.kml', survey, length: survey.length - 1).file]),
      refused('survey.kml changed while it was being imported.'),
    );
  });

  test('a file that can\'t be read is named', () async {
    final file = Given('a.kml', fixture('survey.kml'), onRead: (_) => throw const FileSystemException('denied', '/x'));
    expect(await flowOf(MapPage()).read([file.file]), refused('a.kml couldn’t be read.'));
  });

  test('one damaged file refuses the whole import', () async {
    final page = MapPage();
    final flow = flowOf(page);
    expect(
      await flow.read(offered([Given('good.kml', fixture('survey.kml')), Given('bad.kml', fixture('malformed.kml'))])),
      refused(startsWith('bad.kml ')),
    );
    expect(await flow.add(), isA<MapImportRefused>());
    expect(page.store.puts, 0);
  });

  group('a shapefile without a .prj', () {
    test('asks, with nothing chosen, and adds what was chosen', () async {
      final page = MapPage(), flow = flowOf(page);
      final asked = await flow.read(offered(shapefile('polygons-state-plane', without: {'prj'}))) as MapImportAsking;
      expect((asked.file, asked.waiting, asked.takesPrj, asked.problem), ('polygons-state-plane.shp', 1, true, null));
      expect(await flow.add(), same(asked), reason: 'there is nothing to add yet');

      final placement = await flow.preview(pennsylvania.crs, forAll: true);
      final report = await flow.choose(pennsylvania, forAll: true) as MapImportReport;
      expect(report.layers.single.lines, contains('Coordinates: ${pennsylvania.name}, as you picked.'));
      expect(report.layers.single.lines, contains(MapImportText.nad83Remark));
      expect(report.layers.single.lines, contains(MapImportText.bounds(placement.bounds)));

      await flow.add();
      final layer = page.saved.layers.single;
      expect((layer.system.from, layer.system.id), (MapSystemSource.user, 'EPSG:2272'));
      expect(layer.summary.bounds, placement.bounds);
      expect(layer.files.containsKey('prj'), isFalse);
    });

    test('a coordinate the system can\'t have is refused with the reason, and asked again', () async {
      final page = MapPage(), flow = flowOf(page);
      await flow.read(offered(shapefile('polygons-state-plane', without: {'prj'})));
      final degrees = findMapCrs('EPSG:4326')!;
      final placement = await flow.preview(degrees.crs, forAll: true);
      expect(placement.bounds, isNull);
      expect(placement.problem, startsWith('polygons-state-plane.shp has a coordinate'));
      final again = await flow.choose(degrees, forAll: true) as MapImportAsking;
      expect(again.problem, placement.problem);
      expect(flow.end, isNull);
      expect(await flow.choose(pennsylvania, forAll: true), isA<MapImportReport>());
    });

    test('one answer for all of them, or one each', () async {
      List<Given> two() => [
        ...shapefile('polygons-state-plane', without: {'prj'}, as: 'a'),
        ...shapefile('polygons-state-plane', without: {'prj'}, as: 'b'),
      ];
      final all = flowOf(MapPage());
      expect((await all.read(offered(two())) as MapImportAsking).waiting, 2);
      expect(await all.choose(pennsylvania, forAll: true), isA<MapImportReport>());

      final page = MapPage(), each = flowOf(page);
      await each.read(offered(two()));
      final second = await each.choose(pennsylvania, forAll: false) as MapImportAsking;
      expect((second.file, second.waiting), ('b.shp', 1));
      await each.choose(findMapCrs('EPSG:2271')!, forAll: false);
      await each.add();
      expect(page.saved.layers.map((layer) => layer.system.id), ['EPSG:2272', 'EPSG:2271']);
    });

    test('takes a .prj file, and keeps it with the layer', () async {
      final page = MapPage(), flow = flowOf(page);
      await flow.read(offered(shapefile('polygons-state-plane', without: {'prj'})));
      final prj = Given('any.PRJ', fixture('polygons-state-plane.prj'));
      expect(await flow.usePrj(prj.file, forAll: true), isA<MapImportReport>());
      await flow.add();
      final layer = page.saved.layers.single;
      expect(layer.system.from, MapSystemSource.prj);
      expect(page.store.folder[layer.files['prj']!['file']], prj.bytes);
    });

    test('a file that is no .prj, or too long, is asked for again without being read', () async {
      final flow = flowOf(MapPage());
      await flow.read(offered(shapefile('polygons-state-plane', without: {'prj'})));
      final other = text('notes.txt', 'x');
      final asked = await flow.usePrj(other.file, forAll: true) as MapImportAsking;
      expect(asked.problem, 'notes.txt isn’t a .prj file.');
      final long = Given('long.prj', Uint8List(1), length: MapLimits.prjBytes + 1);
      expect((await flow.usePrj(long.file, forAll: true) as MapImportAsking).problem, startsWith('long.prj is '));
      expect((other.reads, long.reads), (0, 0));
    });

    final prjs = <String, (Given Function(), Matcher)>{
      'refused': (() => text('old.prj', nad27Prj), contains('NAD27')),
      'unreadable': (
        () => Given('old.prj', Uint8List(3), onRead: (_) => throw const FileSystemException('no')),
        equals('old.prj couldn’t be read.'),
      ),
      'changed': (
        () => Given('old.prj', Uint8List(3), length: 4),
        equals('old.prj changed while it was being imported.'),
      ),
    };
    for (final MapEntry(key: name, value: (file, reason)) in prjs.entries) {
      test('a picked .prj that is $name says why and is asked for again', () async {
        final page = MapPage(), flow = flowOf(page);
        await flow.read(offered(shapefile('polygons-state-plane', without: {'prj'})));
        final step = await flow.usePrj(file().file, forAll: true);
        expect(step, isA<MapImportAsking>().having((asking) => asking.problem, 'problem', reason));
        expect(flow.end, isNull);

        await flow.choose(pennsylvania, forAll: true);
        await flow.add();
        expect(page.saved.layers.single.files.keys, unorderedEquals(['shp', 'shx', 'dbf', 'cpg']), reason: 'no .prj');
      });
    }

    test('a .prj with the files that is refused doesn\'t ask', () async {
      final files = [
        ...shapefile('polygons-state-plane', without: {'prj'}),
        text('polygons-state-plane.prj', nad27Prj),
      ];
      expect(
        await flowOf(MapPage()).read(offered(files)),
        refused('polygons-state-plane.prj uses the datum NAD27, which needs a conversion grid Noted doesn\'t have.'),
      );
    });

    test('in a zip takes no .prj file, and keeps the zip once', () async {
      final page = MapPage(), flow = flowOf(page);
      final zip = Given(
        'data.zip',
        buildZip([
          for (final name in ['a', 'b'])
            for (final part in ['shp', 'shx', 'dbf']) ('$name.$part', fixture('polygons-state-plane.$part')),
          ('c.dbf', fixture('polygons-state-plane.dbf')),
        ]),
      );
      final asked = await flow.read([zip.file]) as MapImportAsking;
      expect((asked.takesPrj, asked.waiting), (false, 2));
      final prj = Given('any.prj', fixture('polygons-state-plane.prj'));
      expect(await flow.usePrj(prj.file, forAll: true), isA<MapImportAsking>());
      expect(prj.reads, 0);
      final report = await flow.choose(pennsylvania, forAll: true) as MapImportReport;
      expect(report.leftOut, 'Not imported, without a .shp: c.dbf.');
      await flow.add();
      expect(page.saved.layers.map((layer) => layer.member), ['a', 'b']);
      expect(page.saved.layers.map((layer) => layer.files.keys.single), ['zip', 'zip']);
      expect(page.store.puts, 1);
    });
  });

  group('canceled', () {
    test('while a file is read: the read is dropped', () async {
      final gate = Completer<void>(), page = MapPage(), flow = flowOf(page);
      final file = Given('survey.kml', fixture('survey.kml'), onRead: (_) => gate.future);
      final read = flow.read([file.file]);
      flow.cancel();
      gate.complete();
      expect(await read, isA<MapImportCanceled>());
      expect(await flow.add(), isA<MapImportCanceled>());
      expect(page.store.puts, 0);
    });

    test('while a file is parsed: what comes of it is dropped', () async {
      final gate = Completer<void>(),
          flow = flowOf(
            MapPage(),
            run: <R>(job) async {
              await gate.future;
              return job();
            },
          );
      final read = flow.read([Given('bad.kml', fixture('malformed.kml')).file]);
      await Future<void>.delayed(Duration.zero);
      flow.cancel();
      gate.complete();
      expect(await read, isA<MapImportCanceled>());
    });

    test('at the question', () async {
      final flow = flowOf(MapPage());
      await flow.read(offered(shapefile('polygons-state-plane', without: {'prj'})));
      flow.cancel();
      expect(await flow.choose(pennsylvania, forAll: true), isA<MapImportCanceled>());
    });

    test('while the files are stored: no more are, and nothing is added', () async {
      final page = MapPage(), flow = flowOf(page);
      await flow.read(offered(shapefile('points-wgs84')));
      page.store.putGate = Completer();
      final added = flow.add();
      await pumpEventQueue();
      flow.cancel();
      page.store.putGate!.complete();
      expect(await added, isA<MapImportCanceled>());
      expect(page.store.puts, 1);
      expect(page.saved.layers, isEmpty);
    });

    test('while the last file is stored: nothing is added', () async {
      final page = MapPage(), flow = flowOf(page);
      await flow.read([Given('survey.kml', fixture('survey.kml')).file]);
      page.store.putGate = Completer();
      final added = flow.add();
      await pumpEventQueue();
      flow.cancel();
      page.store.putGate!.complete();
      expect(await added, isA<MapImportCanceled>());
      expect(page.saved.layers, isEmpty);
    });
  });

  group('the box, the page or the right to edit goes', () {
    final ways = <String, void Function(MapPage)>{
      'the box is deleted': (page) => page.delete(),
      'the page turns read-only': (page) => page.c.readOnly = true,
      'the type is disallowed': (page) => page.c.disallowedTypes = {MapCodec.id},
      'the module is switched off': (page) => page.c.modules.codecs.setEnabled(MapCodec.id, false),
      'the page is closed': (page) => page.c.dispose(),
    };
    for (final MapEntry(key: name, value: go) in ways.entries) {
      test('$name before Add', () async {
        final page = MapPage(), flow = flowOf(page);
        await flow.read([Given('survey.kml', fixture('survey.kml')).file]);
        go(page);
        expect(await flow.add(), refused(MapImportText.gone));
        expect(page.store.puts, 0);
      });
    }

    test('while a file is read', () async {
      final page = MapPage(), flow = flowOf(page);
      final parts = shapefile('points-wgs84');
      parts.first.onRead = (_) => page.delete();
      expect(await flow.read(offered(parts)), refused(MapImportText.gone));
      expect(parts.last.reads, 0);
    });

    test('while a file is stored', () async {
      final page = MapPage(), flow = flowOf(page);
      await flow.read(offered(shapefile('points-wgs84')));
      page.store.putGate = Completer();
      final added = flow.add();
      await pumpEventQueue();
      page.delete();
      page.store.putGate!.complete();
      expect(await added, refused(MapImportText.gone));
      expect(page.store.puts, 1);
    });
  });

  group('the data changes meanwhile', () {
    test('the layers are added to it as it is then', () async {
      final page = MapPage(), flow = flowOf(page);
      await flow.read([Given('survey.kml', fixture('survey.kml')).file]);
      page.outside(mapWith(2));
      await flow.add();
      expect(page.saved.layers.map((layer) => layer.name), ['Old 0', 'Old 1', 'survey']);
    });

    test('and also while the files are stored', () async {
      final page = MapPage(), flow = flowOf(page);
      await flow.read([Given('survey.kml', fixture('survey.kml')).file]);
      page.store.putGate = Completer();
      final added = flow.add();
      await pumpEventQueue();
      page.outside(mapWith(1));
      page.store.putGate!.complete();
      expect(await added, isA<MapImportAdded>());
      expect(page.saved.layers.map((layer) => layer.name), ['Old 0', 'survey']);
    });

    test('over a cap by then, it is refused with nothing stored', () async {
      final page = MapPage(), flow = flowOf(page);
      await flow.read([Given('survey.kml', fixture('survey.kml')).file]);
      page.outside(mapWith(20));
      expect(await flow.add(), refused('A map holds 20 layers.'));
      expect(page.store.puts, 0);
    });

    test('over a cap while the files are stored, it is refused', () async {
      final page = MapPage(), flow = flowOf(page);
      await flow.read([Given('survey.kml', fixture('survey.kml')).file]);
      page.store.putGate = Completer();
      final added = flow.add();
      await pumpEventQueue();
      page.outside(mapWith(20));
      page.store.putGate!.complete();
      expect(await added, refused('A map holds 20 layers.'));
      expect(page.saved.layers, hasLength(20));
    });

    test('a zip with more layers than there is room for is refused before Add is offered', () async {
      final zip = Given(
        'data.zip',
        buildZip([
          for (final name in ['a', 'b'])
            for (final part in ['shp', 'shx', 'dbf', 'prj']) ('$name.$part', fixture('points-wgs84.$part')),
        ]),
      );
      expect(await flowOf(MapPage(data: mapWith(19))).read([zip.file]), refused('A map holds 20 layers.'));
    });

    test('and before anything is asked about them', () async {
      final zip = Given(
        'data.zip',
        buildZip([
          for (final name in ['a', 'b'])
            for (final part in ['shp', 'shx', 'dbf']) ('$name.$part', fixture('polygons-state-plane.$part')),
        ]),
      );
      expect(await flowOf(MapPage(data: mapWith(19))).read([zip.file]), refused('A map holds 20 layers.'));
    });
  });

  group('storing', () {
    test('a file that can\'t be saved ends it, named', () async {
      final page = MapPage()..store.failPut = 2;
      final flow = flowOf(page);
      await flow.read(offered(shapefile('points-wgs84')));
      expect(await flow.add(), refused('points-wgs84.shx couldn’t be saved.'));
      expect(page.store.puts, 2);
      expect(page.saved.layers, isEmpty);
    });

    test('a file that changed since it was read is not stored', () async {
      final page = MapPage(), flow = flowOf(page);
      final file = Given('survey.kml', fixture('survey.kml'));
      await flow.read([file.file]);
      file.bytes = Uint8List.fromList(file.bytes)..[file.bytes.length - 2] ^= 1;
      expect(await flow.add(), refused('survey.kml changed while it was being imported.'));
      expect(page.store.puts, 0);
    });

    test('every file is checked before the first one is stored', () async {
      final page = MapPage(), flow = flowOf(page);
      final first = Given('survey.kml', fixture('survey.kml')), last = Given('other.kml', fixture('survey.kml'));
      await flow.read([first.file, last.file]);
      last.bytes = Uint8List.fromList(last.bytes)..[last.bytes.length - 2] ^= 1;
      expect(await flow.add(), refused('other.kml changed while it was being imported.'));
      expect(page.store.puts, 0);
    });

    test('a file that changes after the check is not stored', () async {
      final page = MapPage(), flow = flowOf(page);
      final file = Given('survey.kml', fixture('survey.kml'));
      file.onRead = (read) {
        if (read == 3) file.bytes = Uint8List.fromList(file.bytes)..[file.bytes.length - 2] ^= 1;
      };
      await flow.read([file.file]);
      expect(await flow.add(), refused('survey.kml changed while it was being imported.'));
      expect(page.store.puts, 0);
    });

    test('a commit the page refuses is said', () async {
      final page = MapPage();
      final flow = MapImportFlow(_Refusing(page.target), limits: MapLimits.desktop, palette: testPalette, run: inline);
      await flow.read([Given('survey.kml', fixture('survey.kml')).file]);
      expect(await flow.add(), refused(MapImportText.commitRefused));
    });

    test('Add twice stores once', () async {
      final page = MapPage(), flow = flowOf(page);
      await flow.read([Given('survey.kml', fixture('survey.kml')).file]);
      page.store.putGate = Completer();
      final first = flow.add(), second = flow.add();
      await pumpEventQueue();
      page.store.putGate!.complete();
      await first;
      await second;
      expect(page.store.puts, 1);
      expect(page.saved.layers, hasLength(1));
    });

    test('a page without files takes no import', () async {
      final page = MapPage();
      final target = CanvasMapImportTarget(page.c, page.id, attachments: null);
      final flow = MapImportFlow(target, limits: MapLimits.desktop, palette: testPalette, run: inline);
      final file = text('a.kml', '<kml/>');
      expect(await flow.read([file.file]), refused(MapImportText.noStore));
      expect(file.reads, 0);
    });
  });

  group('a layer\'s first color', () {
    Uint8List styled() => Uint8List.fromList(
      '<kml><Placemark><Style><LineStyle><color>ff0000ff</color></LineStyle></Style>'
              '<LineString><coordinates>0,0 1,1</coordinates></LineString></Placemark></kml>'
          .codeUnits,
    );

    MapData colored(List<String?> colors) => MapData.read({
      'layers': [
        for (final (i, layer) in (mapWith(colors.length).json['layers']! as List).indexed)
          {...layer as Map<String, Object?>, if (colors[i] != null) 'color': colors[i]},
      ],
    });

    Future<List<int?>> imported(MapData before, List<Given> files) async {
      final page = MapPage(data: before), flow = flowOf(page);
      await flow.read(offered(files));
      expect(await flow.add(), isA<MapImportAdded>());
      return [for (final layer in page.saved.layers.skip(before.layers.length)) layer.color];
    }

    test('is for a layer whose file has no styles', () async {
      final survey = Given('survey.kml', fixture('survey.kml'));
      expect(await imported(MapData.empty(), [survey]), [null], reason: 'it has a style of its own');
      expect(await imported(MapData.empty(), shapefile('points-wgs84')), [0x110000]);
      expect(await imported(MapData.empty(), [Given('s.kml', styled())]), [null]);
    });

    test('is the first no layer uses, then the least used, the new ones counted', () async {
      List<Given> sets(int count) => [for (var i = 0; i < count; i++) ...shapefile('points-wgs84', as: 'p$i')];
      expect(await imported(MapData.empty(), sets(4)), [0x110000, 0x002200, 0x000033, 0x110000]);
      expect(await imported(colored(['#110000', '#000033', '#ABCDEF', null]), sets(3)), [0x002200, 0x110000, 0x002200]);
    });

    test('is chosen on the map as it is at Add', () async {
      final page = MapPage(), flow = flowOf(page);
      await flow.read(offered(shapefile('points-wgs84')));
      page.outside(colored(['#110000']));
      await flow.add();
      expect(page.saved.layers.last.color, 0x002200);
    });

    test('a color that is none is refused', () {
      final layer = NewMapLayer(
        name: 'a',
        format: MapLayerFormat.kml,
        files: {'kml': fileRef('h', 'kml')},
        system: const MapLayerSystem.file(),
        summary: MapSummary(),
        color: 0x1000000,
      );
      expect(
        MapCommands(MapData.empty()).addLayers([layer]),
        isA<MapRefused>().having((r) => r.reason, 'reason', MapRefusalReason.invalidColor),
      );
    });
  });

  test('a layer\'s name loses the characters that reorder text', () async {
    final page = MapPage(), flow = flowOf(page);
    await flow.read([Given('a\u202Elmk.kml', fixture('survey.kml')).file]);
    await flow.add();
    expect(page.saved.layers.single.name, 'a\uFFFDlmk');
  });

  // What an import doesn't read can be had from the file the page keeps.
  group('what is left out of a layer is in its stored file', () {
    final survey = fixture('survey.kml');
    Uint8List point(String name) => utf8.encode(
      '<kml><Placemark><name>$name</name><Point><coordinates>-77,40</coordinates></Point></Placemark></kml>',
    );

    /// Imports [given] alone, and gives the one layer's stored file.
    Future<Uint8List> stored(Given given, String part) async {
      final page = MapPage(), flow = flowOf(page);
      expect(await flow.read([given.file]), isA<MapImportReport>());
      expect(await flow.add(), isA<MapImportAdded>());
      return page.store.folder[page.saved.layers.single.files[part]!['file']]!;
    }

    Uint8List taken(Uint8List zip, String name) =>
        ZipReader(zip, MapLimits.desktop.zip(entryBytes: MapLimits.desktop.kmlBytes)).read(name)!;

    test('a KML beside a shapefile in a zip, which is then imported by itself', () async {
      final parts = shapefile('points-wgs84');
      final zip = Given(
        'data.zip',
        buildZip([for (final part in parts) (part.name, part.bytes), ('survey.kml', survey)]),
      );
      final kept = await stored(zip, 'zip');
      expect(kept, zip.bytes);
      final kml = taken(kept, 'survey.kml');
      expect(kml, survey);
      expect(await stored(Given('survey.kml', kml), 'kml'), survey);
    });

    test('the other KMLs of a KMZ, which are then imported by themselves', () async {
      final kmz = Given(
        'a.kmz',
        buildZip([('doc.kml', point('first')), ('b.kml', point('second')), ('more/c.kml', point('third'))]),
      );
      final kept = await stored(kmz, 'kmz');
      expect(kept, kmz.bytes);
      for (final (name, feature) in [('b.kml', 'second'), ('more/c.kml', 'third')]) {
        final kml = taken(kept, name);
        expect(kml, point(feature));
        expect(await stored(Given('other.kml', kml), 'kml'), point(feature));
      }
    });

    test('the cascading styles of a KML', () async {
      final kml = text(
        'a.kml',
        '<kml xmlns="http://www.opengis.net/kml/2.2" xmlns:gx="http://www.google.com/kml/ext/2.2"><Document>'
            '<gx:CascadingStyle kml:id="s"><Style><LineStyle><color>ff0000ff</color></LineStyle></Style>'
            '</gx:CascadingStyle><Placemark><name>p</name><styleUrl>#s</styleUrl>'
            '<Point><coordinates>-77,40</coordinates></Point></Placemark></Document></kml>',
      );
      expect(await stored(kml, 'kml'), kml.bytes);
    });
  });
}

/// A page whose box takes no commit.
final class _Refusing implements MapImportTarget {
  _Refusing(this.inner);

  final MapImportTarget inner;

  @override
  Object get box => inner.box;

  @override
  AttachmentStore? get attachments => inner.attachments;

  @override
  Listenable get changes => inner.changes;

  @override
  MapData? current() => inner.current();

  @override
  bool commit(MapChanged change) => false;
}
