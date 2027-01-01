// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';

import 'model_test_support.dart';
import 'sheet_ui_support.dart';

// The goldens are made on Linux with `flutter test --update-goldens`; the
// package's flutter_test_config.dart lets 0.5 % of the pixels differ.

final SheetData _sample = boxOf(
  [
    sheetJson(
      [
        ['Item', 'Count', 'Price', 'Total', 'Share', 'Ordered', 'Done'],
        for (final (i, (name, count, price, date)) in [
          ('Paper', 12, 4.5, '2024-02-01'),
          ('Ink cartridges, black and three colours', 3, 27.95, '2024-02-12'),
          ('Desk', 1, 1249, '2024-03-01'),
          ('Lamp', 2, 39.9, '2024-03-02'),
        ].indexed)
          [
            {'v': name},
            count,
            {'v': price, 's': 1},
            {'f': '=B${i + 2}*C${i + 2}', 's': 1},
            {'f': '=D${i + 2}/SUM(D\$2:D\$5)', 's': 2},
            {'d': date},
            i.isEven,
          ],
        [
          {'v': 'Sum', 's': 0},
          {'f': '=SUM(B2:B5)', 's': 0},
          null,
          {'f': '=SUM(D2:D5)', 's': 3},
          {'f': '=1/0'},
          {'v': 'centred', 's': 4},
          123456789012,
        ],
      ],
      name: 'Costs',
      more: {
        'header': true,
        'cols': {'0': 130, '1': 60, '4': 70, '6': 56},
      },
    ),
    sheetJson([
      ['x'],
    ], name: 'Notes'),
  ],
  styles: [
    {'b': true},
    {
      'n': {'k': 'currency', 'c': '€', 'p': 2, 'g': true},
    },
    {
      'n': {'k': 'percent', 'p': 1},
    },
    {
      'b': true,
      'n': {'k': 'currency', 'c': '€', 'p': 2, 'g': true},
    },
    {'a': 'center'},
  ],
);

Future<void> _loadFonts() async {
  final loader = FontLoader('Inter');
  for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    final file = File('../../../app/assets/fonts/Inter/Inter-$weight.ttf');
    if (!file.existsSync()) return;
    loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
  }
  await loader.load();
  final icons = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  );
  await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())))).load();
}

void main() {
  setUpAll(_loadFonts);
  final skip = !Platform.isLinux;

  Future<void> matches(String name) =>
      expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/sheet_$name.png'));

  for (final brightness in Brightness.values) {
    final look = brightness.name;
    testWidgets('idle, $look', (t) async {
      final w = SheetWorld(t, _sample);
      await w.pump(window: const Size(700, 480), brightness: brightness, field: false);
      await matches('idle_$look');
    }, skip: skip);

    testWidgets('worked in at 100%, a range, $look', (t) async {
      final w = SheetWorld(t, _sample);
      await w.pump(window: const Size(700, 480), brightness: brightness, field: false);
      await w.click('B3');
      await w.key(LogicalKeyboardKey.arrowRight, shift: true);
      await w.key(LogicalKeyboardKey.arrowDown, shift: true);
      await matches('active_$look');
    }, skip: skip);

    testWidgets('typed in at 150%, $look', (t) async {
      final w = SheetWorld(t, _sample);
      await w.pump(window: const Size(1050, 700), brightness: brightness, field: false);
      w.canvas.currentState!.zoomTo(1.5);
      await t.pump();
      // Back to the box's corner; the pointer is beside the box.
      final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(const Offset(900, 600));
      await t.sendEventToBinding(mouse.scroll(const Offset(-230, -150)));
      await t.pump();
      await w.click('D3');
      await w.key(LogicalKeyboardKey.f2);
      await matches('zoomed_$look');
    }, skip: skip);

    testWidgets('small, with a refusal, $look', (t) async {
      final w = SheetWorld(t, _sample, size: const Size(320, 200));
      await w.pump(window: const Size(380, 320), brightness: brightness, field: false);
      await w.click('A2');
      await w.run(SheetTool.renameSheet.id);
      await t.pump();
      await t.enterText(find.byKey(const ValueKey('sheet-name-field')), 'Notes');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      // The name isn't taken: leaving the field closes it, with the reason.
      await w.click('A2');
      // Undo is off again, and its colour has faded.
      await t.pump(const Duration(seconds: 1));
      await matches('small_$look');
    }, skip: skip);

    testWidgets('large, $look', (t) async {
      final w = SheetWorld(t, _sample, size: const Size(960, 640));
      await w.pump(window: const Size(1020, 760), brightness: brightness, field: false);
      await w.click('A6');
      await matches('large_$look');
    }, skip: skip);

    testWidgets('Focus view on a wide window, $look', (t) async {
      final w = SheetWorld(t, _sample);
      await w.pump(window: const Size(1280, 720), brightness: brightness, field: false);
      w.c.enterFocusView(w.id);
      await t.pump();
      await t.pump();
      await matches('focus_wide_$look');
    }, skip: skip);

    testWidgets('Focus view on a phone, touched, $look', (t) async {
      final w = SheetWorld(t, _sample);
      await w.pump(window: const Size(390, 700), brightness: brightness, field: false, touch: true);
      w.c.enterFocusView(w.id);
      await t.pump();
      await t.pump();
      await t.tapAt(w.place('B3'));
      await t.pump(const Duration(milliseconds: 400));
      await matches('focus_phone_$look');
    }, skip: skip);
  }
}
