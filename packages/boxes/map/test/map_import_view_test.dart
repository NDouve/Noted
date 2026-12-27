// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The import as the map's view starts and ends it.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'imagery_support.dart' show blockNetwork;
import 'map_ui_support.dart';

void main() {
  blockNetwork();

  /// A buoy far from the rest of the map.
  OfferedFile far([String name = 'far.kml']) {
    final kml = '<kml><Placemark><name>Far</name><Point><coordinates>${seaLon + 2},$seaLat</coordinates></Point></Placemark></kml>';
    final bytes = Uint8List.fromList(kml.codeUnits);
    return OfferedFile(name, length: bytes.length, read: () async => bytes);
  }

  Future<MapWorld> open(WidgetTester t, {PickMapFiles? pickFiles, bool panel = true}) async {
    final folder = MapFolder();
    final w = MapWorld(t, seaMap(folder), folder: folder, pickFiles: pickFiles, panel: panel);
    await w.pump();
    await w.enter();
    return w;
  }

  /// Drops a file on the map and leaves the import's dialog open.
  Future<void> drop(MapWorld w, [String name = 'far.kml']) async {
    // It ends only when the dialog does.
    w.give([far(name)]);
    await w.settle();
  }

  Finder dialog() => find.byType(Dialog);

  Future<void> add(MapWorld w) async {
    await w.tap(find.text(MapImportText.add));
    await w.t.pumpAndSettle();
    await w.settle();
  }

  testWidgets('Add layer picks files; what is added shows, is zoomed to and is one step', (t) async {
    final w = await open(t, pickFiles: () async => [far()]);
    final before = w.saved;
    await w.tap(find.text('Add layer'));
    expect(dialog(), findsOneWidget);
    await add(w);
    expect(dialog(), findsNothing);
    expect(w.saved.layers.length, 3);
    expect(w.state.loader.scene.length, 3);
    expect(w.view.camera.longitude, closeTo(seaLon + 2, 1e-6));
    w.c.undo();
    await w.settle();
    expect(w.saved, before);
    expect(w.c.canUndo, isFalse);
  });

  testWidgets('files dropped go to the map only while it is in Focus view', (t) async {
    final folder = MapFolder();
    final w = MapWorld(t, seaMap(folder), folder: folder);
    await w.pump();
    expect(w.takesDrops, isFalse);
    await w.enter();
    expect(w.takesDrops, isTrue);
    await drop(w);
    await add(w);
    expect(w.saved.layers.length, 3);
    w.c.leaveFocusView();
    await w.settle();
    expect(w.takesDrops, isFalse);
    expect(w.c.fileTakerOf(w.id), isNull);
  });

  testWidgets('without a picker there is no button, and the words say to drop', (t) async {
    final folder = MapFolder();
    final w = MapWorld(t, MapData.empty(), folder: folder, panel: true);
    await w.pump();
    await w.enter();
    expect(find.text('Add layer'), findsNothing);
    expect(find.text('Drop a KML, KMZ or shapefile here to start.'), findsOneWidget);
    expect(find.text('No layers yet. Drop a KML, KMZ or shapefile on the map.'), findsOneWidget);
    await w.map.import();
    await w.settle();
    expect(dialog(), findsNothing);
  });

  // A box that is gone is noticed by the import itself, before the view is.
  for (final (what, why, happens) in <(String, String, void Function(MapWorld w))>[
    (
      'the page is switched',
      MapImportText.closed,
      (w) {
        final next = CanvasController(
          NotedPage.create(PageMeta.create(id: 'q', title: '', order: 1)),
          ModuleRegistry()..register(w.module, isDefault: true),
        );
        addTearDown(next.dispose);
        w.otherPage.value = next;
      },
    ),
    ('the box is deleted', MapImportText.gone, (w) => w.c.delete(w.id)),
    ('Focus view ends', MapImportText.closed, (w) => w.c.leaveFocusView()),
  ]) {
    testWidgets('an import that is open ends with nothing added when $what', (t) async {
      final w = await open(t);
      final files = w.folder.files.length;
      await drop(w);
      expect(dialog(), findsOneWidget);
      expect(w.module.importer.isImporting, isTrue);
      happens(w);
      await w.settle();
      await t.pumpAndSettle();
      expect(dialog(), findsNothing);
      expect(w.module.importer.isImporting, isFalse);
      expect(w.folder.files.length, files);
      expect(w.folder.notices, [MapImportText.notice(why)]);
      if (w.c.page.node(w.id) != null) expect(w.saved.layers.length, 2);
    });
  }

  testWidgets('a second drop is refused, and the first still ends with the view', (t) async {
    final w = await open(t);
    await drop(w);
    await drop(w, 'other.kml');
    expect(w.folder.notices, [MapImportText.busy]);
    w.c.leaveFocusView();
    await w.settle();
    await t.pumpAndSettle();
    expect(dialog(), findsNothing);
    expect(w.module.importer.isImporting, isFalse);
  });
}
