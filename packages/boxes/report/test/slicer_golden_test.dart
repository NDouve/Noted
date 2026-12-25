// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_core/noted_core.dart';

import 'chart_test_support.dart' show loadFonts;
import 'page_test_support.dart';
import 'slicer_test_support.dart';

// The goldens are made on Linux with `flutter test --update-goldens`; the
// package's flutter_test_config.dart lets 0.5 % of the pixels differ. Only the
// box is in the picture.

const _rows = [
  ['Region', 'Amount', 'Day'],
  ['North', 1, '2024-01-10'],
  ['South', 2, '2024-02-05'],
  ['East', 3, '2024-03-01'],
  ['West', 5, '2024-03-02'],
  [null, 4, '2024-03-15'],
];

Future<void> _loadIcons() async {
  await loadFonts();
  final icons = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  );
  await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())))).load();
}

BoxRecord _slicer(String field, {String type = 'text', Map<String, Object?> pick = const {'mode': 'all'}}) =>
    slicer('f', regionSlicer(pick, field: field, type: type));

void main() {
  setUpAll(_loadIcons);
  final skip = !Platform.isLinux;

  Future<void> picture(
    WidgetTester t,
    String name,
    List<BoxRecord> boxes, {
    Brightness brightness = Brightness.light,
    double textScale = 1,
  }) async {
    final world = SlicerWorld(t, boxes);
    await world.pump(brightness: brightness, textScale: textScale);
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(SlicerWorld.pictureKey));
    final area = t.getRect(world.view()).inflate(6);
    final whole = boundary.toImageSync(), recorder = ui.PictureRecorder();
    Canvas(recorder).drawImageRect(whole, area, Offset.zero & area.size, Paint());
    final image = recorder.endRecording().toImageSync(area.width.round(), area.height.round());
    addTearDown(whole.dispose);
    addTearDown(image.dispose);
    await expectLater(image, matchesGoldenFile('goldens/slicer_$name.png'));
  }

  final cells = sheet(_rows), chart = visual('v', sumJson());
  final picked = _slicer('Region', pick: values(['North', 'East', 'Central']));

  testWidgets('a list, light', (t) => picture(t, 'list_light', [cells, chart, picked]), skip: skip);

  testWidgets(
    'a list, dark',
    (t) => picture(t, 'list_dark', [cells, chart, picked], brightness: Brightness.dark),
    skip: skip,
  );

  testWidgets(
    'a range',
    (t) => picture(t, 'range', [
      cells,
      chart,
      _slicer('Day', type: 'date', pick: {'mode': 'range', 'min': '2024-02-05'}),
    ]),
    skip: skip,
  );

  testWidgets(
    'the fields to pick from',
    (t) => picture(t, 'fields', [
      cells,
      chart,
      slicer('f', const {'v': 1}),
    ]),
    skip: skip,
  );

  testWidgets(
    'a state',
    (t) => picture(t, 'state', [boxOf('s', SheetCodec.id, 'secret', isEncrypted: true), _slicer('Region')]),
    skip: skip,
  );

  testWidgets(
    'long values, and nothing picked',
    (t) => picture(t, 'long_values', [
      sheet([
        ['Region', 'Amount'],
        for (final end in ['North', 'South']) ['Extremely long category name that goes on and on, $end', 1],
        ['A name that takes two lines', 1],
        ['East', 1],
      ]),
      chart,
      _slicer('Region'),
    ]),
    skip: skip,
  );

  testWidgets('at 200% text',(t) => picture(t, 'large_text', [cells, chart, picked], textScale: 2), skip: skip);
}
