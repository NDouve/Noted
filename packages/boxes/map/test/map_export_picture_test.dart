// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A map's picture for export: what it reads and holds, what it says it left
// out, and how it looks. The places are invented, in open sea.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_box_map/src/ui/export/map_export_picture.dart';
import 'package:noted_box_map/src/ui/map_overlay.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'imagery_support.dart' show blockNetwork;
import 'map_export_support.dart';
import 'map_ui_support.dart';

Map<String, Object?> _pin(String id, double lon, double lat, String name) => {
  'id': id,
  'lon': lon,
  'lat': lat,
  'name': name,
};

final _pins = [
  _pin('p1', seaLon + 0.001, seaLat + 0.003, 'Mooring'),
  _pin('p2', seaLon + 0.007, seaLat + 0.001, 'Beacon'),
];

MapModule _module({MapLimits? limits}) =>
    MapModule(runner: readHere, limits: limits);

/// The plots and the track over them, a hidden layer and one whose file isn't
/// there, with imagery switched on.
MapData _everything(MapFolder folder) => MapData.read({
  'title': 'Sea plots',
  'units': 'metric',
  'imagery': {'on': true, 'source': 'usgs-imagery'},
  'pins': _pins,
  'layers': [
    kmlLayer(folder, 'plots', 'Plots', plotsKml()),
    kmlLayer(folder, 'track', 'Track', trackKml()),
    kmlLayer(folder, 'old', 'Old survey', plotsKml(), more: {'visible': false}),
    // Bytes of its own, so that no other layer brings its file.
    kmlLayer(
      folder,
      'gone',
      'Wrecks',
      Uint8List.fromList([...trackKml(), 10]),
      isThere: false,
    ),
  ],
});

MapData _many(MapFolder folder, int count) => MapData.read({
  'units': 'metric',
  'layers': [
    for (var i = 0; i < count; i++)
      kmlLayer(
        folder,
        'l$i',
        'A layer with a long descriptive name, number $i',
        plotsKml(),
      ),
  ],
});

void main() {
  blockNetwork();
  setUpAll(loadFonts);
  final skip = !Platform.isLinux;

  testWidgets(
    'the picture shows the visible layers, pins and legend, and says what it left out',
    (t) async {
      final folder = MapFolder(), module = _module();
      final data = _everything(folder);
      final file = (await exportOf(
        t,
        module,
        data,
        folder: folder,
        whileHeld: () async {
          final hold = module.exports.of(data)!;
          expect(
            [for (final layer in hold.scene) layer.id],
            ['plots', 'track'],
          );
          expect([for (final layer in hold.unread) layer.id], ['gone']);
          // What is held counts against the maps' memory.
          expect(module.budget.heldBytes, greaterThan(0));
        },
      ))!;
      expect(
        file.notice,
        'Imagery left out; hidden layer left out: Old survey; layer that couldn\'t be read left out: Wrecks.',
      );
      expect(module.exports.length, 0);
      expect(module.budget.heldBytes, 0);
      await matchesPicture(t, file.bytes, 'map_export_layers');
    },
    skip: skip,
  );

  testWidgets(
    'the picture has no imagery, no credit, and nothing is asked of the network',
    (t) async {
      final folder = MapFolder(), module = _module();
      final data = _everything(folder);
      await exportOf(
        t,
        module,
        data,
        folder: folder,
        whileHeld: () async {
          await t.pumpWidget(
            MaterialApp(
              home: SizedBox(
                width: 480,
                height: 360,
                child: _view(module, data),
              ),
            ),
          );
          expect(find.byType(MapImagery), findsNothing);
          expect(find.textContaining('USGS'), findsNothing);
          expect(find.byType(MapExportPicture), findsOneWidget);
          // Too small a thing for the goldens to hold.
          expect(find.text('Sea plots'), findsOneWidget);
          expect(find.byType(MapScaleBarView), findsOneWidget);
          await t.pumpWidget(const MaterialApp(home: Scaffold()));
        },
      );
    },
  );

  testWidgets('a long legend leaves the map its room and counts the rest', (
    t,
  ) async {
    final folder = MapFolder(), module = _module();
    final data = _many(folder, 14);
    await t.pumpWidget(const MaterialApp(home: Scaffold()));
    double? mapHeight, legendHeight;
    final file = (await exportOf(
      t,
      module,
      data,
      folder: folder,
      whileHeld: () async {
        final legend = layMapLegend(
          mapLegendItems(data, module.exports.of(data)!.scene),
          const TextStyle(fontSize: 12, fontFamily: 'Inter'),
          464,
          108,
        );
        expect(legend.leftOut, greaterThan(0));
        expect(legend.items.last.$1.name, 'and ${legend.leftOut} more');
        expect(legend.items.length - 1 + legend.leftOut, 14);
        for (final (_, at, words) in legend.items) {
          expect(at.dx + words.width, lessThanOrEqualTo(464));
          expect(at.dy + words.height, lessThanOrEqualTo(108));
        }
        await t.pumpWidget(
          MaterialApp(
            home: Center(
              child: SizedBox(
                width: 480,
                height: 360,
                child: _view(module, data),
              ),
            ),
          ),
        );
        mapHeight = t.getSize(find.byKey(mapExportMapKey)).height;
        legendHeight = t.getSize(find.byKey(mapExportLegendKey)).height;
        await t.pumpWidget(const MaterialApp(home: Scaffold()));
      },
    ))!;
    expect(mapHeight, greaterThanOrEqualTo(360 * 0.69));
    expect(mapHeight! + legendHeight!, 360);
    await matchesPicture(t, file.bytes, 'map_export_long_legend');
  }, skip: skip);

  testWidgets('a box too small for a legend says it left it out', (t) async {
    final folder = MapFolder(), module = _module();
    final data = seaMap(folder);
    final file = (await exportOf(
      t,
      module,
      data,
      folder: folder,
      size: const Size(120, 60),
    ))!;
    expect(file.notice, 'Legend left out: the box is too small.');
  });

  testWidgets('labels that find no room are told of', (t) async {
    final folder = MapFolder(), module = _module();
    // Plots laid on each other: not every name has room.
    final data = seaMap(folder, plots: {'label': 'Owner'});
    final file = (await exportOf(
      t,
      module,
      data,
      folder: folder,
      size: const Size(90, 90),
    ))!;
    expect(file.notice, startsWith('Some labels left out: no room'));
  });

  testWidgets('a map with nothing on it still exports', (t) async {
    final module = _module();
    final file = (await exportOf(t, module, MapData.empty()))!;
    expect(file.notice, isNull);
    await matchesPicture(t, file.bytes, 'map_export_empty');
  }, skip: skip);

  testWidgets('a layer the box on the screen holds is not read again', (
    t,
  ) async {
    final folder = MapFolder();
    final w = MapWorld(t, seaMap(folder), folder: folder);
    await w.pump();
    folder.asked.clear();
    final data = w.state.boxData;
    await exportOf(
      t,
      w.module,
      data,
      folder: folder,
      whileHeld: () async {
        expect(w.module.exports.of(data)!.scene, hasLength(2));
      },
    );
    expect(folder.asked, isEmpty);
  });

  testWidgets(
    'a box that leaves the screen while its layers are read stops the export',
    (t) async {
      final folder = MapFolder();
      final w = MapWorld(t, seaMap(folder), folder: folder);
      await w.pump();
      final data = w.state.boxData;
      // The page's box has nothing ready: the export reads, and the page goes.
      folder.held = Future.delayed(const Duration(seconds: 1));
      w.module.live.single.loader.show(const [], null);
      var ended = false;
      ExportedFile? file;
      var isAsked = false;
      final future = w.module
          .export(
            data,
            ExportFormat.png,
            ExportContext(
              attachments: folder,
              size: newMapBoxSize,
              viewRenderer: () async {
                isAsked = true;
                return null;
              },
            ),
          )
          .then((value) {
            file = value;
            ended = true;
          });
      await t.pump(const Duration(milliseconds: 10));
      await t.pumpWidget(const MaterialApp(home: Scaffold()));
      await t.pump(const Duration(seconds: 2));
      await future;
      expect((ended, file, isAsked), (true, null, false));
      expect(w.module.exports.length, 0);
      expect(w.module.budget.heldBytes, 0);
      await t.pump(const Duration(seconds: 2));
    },
  );

  testWidgets(
    'what is held is released when the host makes no picture or fails',
    (t) async {
      final folder = MapFolder(), module = _module();
      final data = seaMap(folder);
      expect(
        await exportOf(t, module, data, folder: folder, hasNoView: true),
        isNull,
      );
      expect((module.exports.length, module.budget.heldBytes), (0, 0));

      final failing = module.export(
        data,
        ExportFormat.png,
        ExportContext(
          attachments: folder,
          size: newMapBoxSize,
          viewRenderer: () async => throw StateError('lost'),
        ),
      );
      Object? error;
      failing.then<void>(
        (_) {},
        onError: (Object e) {
          error = e;
        },
      );
      for (var i = 0; i < 50 && error == null; i++) {
        await t.pump(const Duration(milliseconds: 1));
      }
      expect(error, isStateError);
      expect((module.exports.length, module.budget.heldBytes), (0, 0));
    },
  );

  testWidgets('two exports at once each end with a picture', (t) async {
    final folder = MapFolder(), module = _module();
    final data = seaMap(folder);
    ExportedFile? other;
    final first = await exportOf(
      t,
      module,
      data,
      folder: folder,
      whileHeld: () async {
        other = await exportOf(t, module, data, folder: folder);
        expect(module.exports.length, 1);
      },
    );
    expect(first!.bytes, other!.bytes);
    expect((module.exports.length, module.budget.heldBytes), (0, 0));
  });

  testWidgets('a map offers only what can be made of it', (t) async {
    final module = _module();
    expect(module.exportFormats(MapData.empty()), [ExportFormat.png]);
    expect(
      await exportOf(t, module, MapData.empty(), format: ExportFormat.svg),
      isNull,
    );
  });
}

Widget _view(MapModule module, MapData data) => Builder(
  builder: (context) => module.hostBuild(
    context,
    BoxBinding(
      boxId: '0123456789abcdef',
      data: data,
      bounds: Offset.zero & const Size(480, 360),
      readOnly: true,
      autoHeight: false,
      autofocus: false,
      commit: (_) {},
      requestBounds: (_) {},
      offscreen: true,
    ),
  ),
);
