// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The import's dialogs, light and dark, wide and phone width.
//
// The goldens are made on Linux with `flutter test --update-goldens`; the
// package's flutter_test_config.dart lets 0.5 % of the pixels differ.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

import 'map_import_dialog_support.dart';
import 'map_import_support.dart';
import 'reader_support.dart';

void main() {
  setUpAll(loadFonts);
  final skip = !Platform.isLinux;

  Future<void> matches(String name) =>
      expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/map_import_$name.png'));

  for (final brightness in Brightness.values) {
    for (final (size, window, touch) in [
      ('wide', const Size(1000, 700), false),
      ('phone', const Size(390, 800), true),
    ]) {
      final look = '${size}_${brightness.name}';

      Future<ImportWorld> open(WidgetTester t, List<Given> files) async {
        final w = ImportWorld(t, pickFiles: () async => const []);
        await w.pump(window: window, brightness: brightness, touch: touch);
        await w.drop(files);
        return w;
      }

      testWidgets('reading, $look', (t) async {
        await open(t, [Given('survey.kml', fixture('survey.kml'), onRead: (_) => Completer<void>().future)]);
        await matches('reading_$look');
      }, skip: skip);

      testWidgets('the question with a system selected, $look', (t) async {
        final w = await open(t, [
          ...shapefile('polygons-state-plane', without: {'prj'}, as: 'parcels'),
          ...shapefile('polygons-state-plane', without: {'prj'}, as: 'roads'),
        ]);
        await t.enterText(w.search, 'pennsylvania south');
        await w.settle();
        await w.tap(w.system('EPSG:2272'));
        // The caret blinks.
        FocusManager.instance.primaryFocus?.unfocus();
        await w.settle();
        await matches('question_$look');
      }, skip: skip);

      testWidgets('the report, $look', (t) async {
        await open(t, [
          ...shapefile('polygons-state-plane', as: 'parcels'),
          Given('survey.kml', fixture('survey.kml')),
        ]);
        await matches('report_$look');
      }, skip: skip);

      testWidgets('a refusal, $look', (t) async {
        await open(t, [text('parcels.shp', 'x'), text('parcels.prj', nad27Prj), text('photo.jpg', '')]);
        expect(find.text(MapImportText.refusedTitle), findsOneWidget);
        await matches('refused_$look');
      }, skip: skip);
    }
  }
}
