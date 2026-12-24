// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The import's dialog over a window, as the map's view would open it.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'map_import_support.dart';

final class ImportWorld {
  ImportWorld(this.t, {MapData? data, PickMapFiles? pickFiles, MapImportRunner run = inline})
    : page = MapPage(data: data) {
    importer = MapImporter(palette: testPalette, pickFiles: pickFiles, limits: MapLimits.desktop, run: run);
  }

  final WidgetTester t;
  final MapPage page;
  late final MapImporter importer;
  late BuildContext context;

  /// How the last import ended, once it has.
  MapImportEnd? end;
  bool ended = false;

  Future<void> pump({
    Size window = const Size(1000, 700),
    Brightness brightness = Brightness.light,
    bool touch = false,
    double textScale = 1,
  }) async {
    t.view.physicalSize = window;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: notedThemeData(brightness, touch: touch),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (c) {
              context = c;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
  }

  /// Not pumpAndSettle: the progress bar never settles.
  Future<void> settle() async {
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> drop(List<Given> files) async {
    _start(importer.import(context, page.target, offered(files)));
    await settle();
  }

  Future<void> pick() async {
    _start(importer.pick(context, page.target));
    await settle();
  }

  void _start(Future<MapImportEnd?> import) {
    ended = false;
    import.then((value) {
      end = value;
      ended = true;
    });
  }

  Future<void> tap(Finder finder) async {
    await t.ensureVisible(finder);
    await t.pump();
    await t.tap(finder);
    await settle();
  }

  Finder button(String label) => find.ancestor(of: find.text(label), matching: find.bySubtype<ButtonStyleButton>());

  bool isEnabled(String label) => t.widget<ButtonStyleButton>(button(label)).enabled;

  Finder get search => find.byKey(const ValueKey('map-import-search'));
  Finder system(String id) => find.byKey(ValueKey(id));
}
