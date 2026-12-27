// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The module: its commands, its template size and its files.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'imagery_support.dart' show FakePermission, blockNetwork;
import 'map_ui_support.dart';

void main() {
  blockNetwork();

  MapWorld world(WidgetTester t, {ImageryPermission? permission, PickMapFiles? pickFiles}) {
    final folder = MapFolder();
    return MapWorld(t, seaMap(folder), folder: folder, permission: permission, pickFiles: pickFiles);
  }

  Command command(MapWorld w, String id) => w.canvas.currentState!.commands[id]!;

  testWidgets('the commands are those of the toolbar, and work while a map is edited', (t) async {
    final w = world(t, permission: FakePermission(const []), pickFiles: noPick);
    await w.pump();
    expect(w.module.codec.typeId, 'noted.map');
    expect(command(w, MapCommandIds.insert).label, 'Map');
    final ids = [for (final group in MapCommandIds.toolbar) ...group];
    for (final id in ids) {
      expect(command(w, id).enabled, isFalse, reason: '$id on the page');
    }
    await w.enter();
    final distance = command(w, MapCommandIds.tool(MapTool.distance));
    await distance.run();
    await w.settle();
    expect(w.map.tool, MapTool.distance);
    expect(distance.checked, isTrue);
    expect(command(w, MapCommandIds.zoomToSelection).enabled, isFalse);
    expect(command(w, MapCommandIds.fitOnPage).enabled, isFalse);
    await command(w, MapCommandIds.showOnPage).run();
    await w.settle();
    expect(command(w, MapCommandIds.fitOnPage).enabled, isTrue);
    final zoom = w.view.camera.zoom;
    await command(w, MapCommandIds.zoomIn).run();
    await w.settle();
    expect(w.view.camera.zoom, zoom + 0.5);
    await command(w, MapCommandIds.unitsOf(MapUnits.imperial)).run();
    await w.settle();
    expect(w.saved.units, MapUnits.imperial);
    w.c.leaveFocusView();
    await w.settle();
    expect(command(w, MapCommandIds.zoomIn).enabled, isFalse);
  });

  testWidgets('without import or imagery those commands aren\'t there', (t) async {
    final w = world(t);
    await w.pump();
    expect(w.canvas.currentState!.commands[MapCommandIds.addLayer], isNull);
    expect(w.canvas.currentState!.commands[MapCommandIds.imagery], isNull);
  });

  testWidgets('Insert adds an empty map of the first size', (t) async {
    final w = world(t);
    await w.pump();
    await command(w, MapCommandIds.insert).run();
    await w.settle();
    final added = w.c.page.nodes.whereType<BoxRecord>().singleWhere((box) => box.id != w.id);
    expect(added.typeId, 'noted.map');
    expect((added.bounds.width, added.bounds.height), (newMapBoxSize.width, newMapBoxSize.height));
  });

  test('a template keeps the proportions of what shows, within its limits', () {
    final module = MapModule();
    MapData of(List<double> bounds) => MapData.read({
      'view': {'bounds': bounds},
    });
    final wide = module.templateSize(of([0, 0, 4, 1]), newMapBoxSize)!;
    expect(wide.width / wide.height, closeTo(2, 0.01), reason: '480 by 240, the least height');
    final square = module.templateSize(of([0, -0.5, 1, 0.5]), newMapBoxSize)!;
    expect(square.width, closeTo(square.height, 1));
    expect(module.templateSize(of([0, 0, 1, 40]), newMapBoxSize)!.width, MapModule.minTemplateSize.width);
    expect(module.templateSize(MapData.empty(), newMapBoxSize), isNull);
  });

  test('its files are embedded and moved back, one reference for a shared file', () async {
    final module = MapModule();
    final folder = _PageFolder(), bytes = plotsKml();
    final ref = folder.add('plots.kml', bytes);
    Map<String, Object?> layer(String id) => {
      'id': id,
      'format': 'kml',
      'files': {'kml': ref},
      'crs': {'from': 'file', 'name': 'x'},
    };
    final data = MapData.read({
      'layers': [layer('a'), layer('b')],
    });
    final embedded = (await module.convertAttachments(data, AttachmentStorage.embedded, folder, []))!;
    for (final layer in embedded.layers) {
      expect(layer.files['kml']!['data'], base64Encode(bytes));
      expect(layer.files['kml']!.containsKey('file'), isFalse);
    }
    expect(await module.convertAttachments(embedded, AttachmentStorage.embedded, folder, []), isNull);
    final moved = (await module.convertAttachments(embedded, AttachmentStorage.folder, folder, []))!;
    expect(moved.folderFiles, [ref['file']]);
  });
}

/// A folder that can confirm what is in it, as the app's does.
class _PageFolder extends MapFolder implements PageFolderAttachmentStore {
  @override
  Future<StoredAttachment> putInPageFolder(Uint8List bytes, {required String extension, AttachmentStorage? storage}) =>
      put(bytes, extension: extension, storage: storage);

  @override
  Future<VerifiedAttachment> readVerified(String fileName, {required int size}) async => switch (files[fileName]) {
    final bytes? => VerifiedAttachment(AttachmentState.ok, bytes: bytes),
    null => const VerifiedAttachment(AttachmentState.syncing),
  };

  @override
  Future<VerifiedAttachment> verify(String fileName, {required int size}) async =>
      VerifiedAttachment((await readVerified(fileName, size: size)).state);

  @override
  Future<VerifiedAttachment> verifyInPageFolder(String fileName, {required int size}) => verify(fileName, size: size);
}
