// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The box as it looks, light and dark: on the page, and in Focus view wide and
// at phone width.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'model_ui_support.dart';

/// The app's fonts, for what is looked at.
Future<void> _loadFonts() async {
  final loader = FontLoader('Inter');
  for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    final file = File('../../../app/assets/fonts/Inter/Inter-$weight.ttf');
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

  for (final brightness in Brightness.values) {
    for (final (name, window, size, focus) in [
      ('page', const Size(420, 440), const Size(320, 240), false),
      ('focus_wide', const Size(1100, 720), const Size(480, 360), true),
      ('focus_phone', const Size(390, 780), const Size(320, 240), true),
    ]) {
      testWidgets('$name, ${brightness.name}', (t) async {
        final folder = ModelFolder();
        final w = ModelWorld(t, folder: folder, size: size, isReal: true, data: modelData(folder, rackStl()));
        await w.pump(window: window, brightness: brightness, touch: name == 'focus_phone');
        if (focus) {
          await w.enter();
        } else {
          await w.select();
        }
        await w.settle();
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/model_${name}_${brightness.name}.png'));
      }, skip: skip);
    }
  }
}
