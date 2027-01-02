// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// VIS-01 and VIS-02: every box type and the window, in both themes, at 100%,
// 125% and 150%, and with text at 200%.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/app_theme.dart';
import 'package:noted/src/window_channel.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart' show BoxRecord;

import 'support/look_page.dart';
import 'support/shell_world.dart';

// The goldens are made on Linux with `flutter test --update-goldens`.

/// Up to this share of the pixels may differ (anti-aliasing).
const double _tolerance = 0.005;

final class _TolerantComparator extends LocalFileComparator {
  _TolerantComparator(super.testFile);

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    final result = await GoldenFileComparator.compareLists(imageBytes, await getGoldenBytes(golden));
    if (result.passed || result.diffPercent <= _tolerance) return true;
    throw FlutterError(await generateFailureOutput(result, golden, basedir));
  }
}

Future<void> _loadFonts() async {
  Future<ByteData> read(String path) async => ByteData.sublistView(File(path).readAsBytesSync());
  final inter = FontLoader('Inter');
  for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    inter.addFont(read('assets/fonts/Inter/Inter-$weight.ttf'));
  }
  await inter.load();
  // The families the app takes from the system: Inter stands in for them.
  for (final family in ['Segoe UI', 'monospace']) {
    await (FontLoader(family)..addFont(read('assets/fonts/Inter/Inter-Regular.ttf'))).load();
  }
  final icons =
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf';
  await (FontLoader('MaterialIcons')..addFont(read(icons))).load();
}

/// No layout error, or the widget it comes from.
void _noError(WidgetTester t) {
  final error = t.takeException();
  expect(error is FlutterError ? error.toStringDeep() : error, isNull);
}

/// The name of a picture's scale, the pixels per logical pixel, and the size of
/// the text.
const List<(String, double, double)> _scales = [
  ('100', 1, 1),
  ('125', 1.25, 1),
  ('150', 1.5, 1),
  ('text200', 1, 2),
];

/// The build's modules, with the flow box's today line on a fixed day.
ModuleRegistry _modules() {
  final modules = ModuleRegistry();
  for (final module in buildModules().enabled) {
    final isNote = module is NoteModule;
    modules.register(
      module is FlowModule
          ? FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6)), weekStart: DateTime.monday)
          : module,
      alwaysOn: isNote,
      isDefault: isNote,
    );
  }
  return modules;
}

// The picture box decodes its image outside the test's clock, and a busy
// machine takes longer: until the picture is there.
Future<void> _pictureShown(WidgetTester t) async {
  final picture = find.byWidgetPredicate((w) => w is RawImage && w.image != null);
  for (var i = 0; i < 500 && picture.evaluate().isEmpty; i++) {
    // no-fixed-wait: a step of a bounded poll on the picture.
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump(const Duration(milliseconds: 100));
  }
  expect(picture, findsOneWidget);
}

void main() {
  final skip = !Platform.isLinux;

  setUpAll(() async {
    if (skip) return;
    await _loadFonts();
    final base = goldenFileComparator as LocalFileComparator;
    goldenFileComparator = _TolerantComparator(base.basedir.resolve('look_golden_test.dart'));
  });

  for (final brightness in Brightness.values) {
    for (final (scale, dpr, text) in _scales) {
      final name = '${brightness.name}_$scale';

      testWidgets('every box type, $name', (t) async {
        t.view.devicePixelRatio = dpr;
        t.view.physicalSize = const Size(1160, 920) * dpr;
        t.platformDispatcher.textScaleFactorTestValue = text;
        addTearDown(t.view.reset);
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        final c = CanvasController(lookPage(), _modules());
        await t.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildNotedTheme(brightness),
            localizationsDelegates: noteLocalizationsDelegates,
            home: Scaffold(body: PageCanvas(controller: c)),
          ),
        );
        await _pictureShown(t);
        // The page opens with its conflict's dialog.
        await t.tap(find.text('Silence'));
        await t.pumpAndSettle();
        _noError(t);
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/look/boxes_$name.png'));
        await t.pumpWidget(const SizedBox());
        c.dispose();
      }, skip: skip);

      testWidgets('the window, $name', (t) async {
        t.platformDispatcher.textScaleFactorTestValue = text;
        t.platformDispatcher.platformBrightnessTestValue = brightness;
        addTearDown(t.platformDispatcher.clearAllTestValues);
        final window = WindowChannel();
        addTearDown(window.dispose);
        final w = await ShellWorld.open(t, dpr: dpr, window: window, modules: _modules);
        w.settings.theme = brightness == Brightness.dark ? ThemeSetting.dark : ThemeSetting.light;
        w.nb.current!.insertBoxes(lookPage().nodes.whereType<BoxRecord>().toList());
        await w.settle(t);
        await _pictureShown(t);
        // The change of theme is animated.
        await t.pump(const Duration(seconds: 1));
        _noError(t);
        await expectLater(find.byType(MaterialApp).first, matchesGoldenFile('goldens/look/window_$name.png'));
        await w.close(t);
      }, skip: skip);
    }
  }
}
