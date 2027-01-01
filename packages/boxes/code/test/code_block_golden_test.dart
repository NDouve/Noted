// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'code_test_support.dart';

// The goldens are made on Linux with `flutter test --update-goldens`; the
// limits on what may differ are in noted_canvas's test/support/goldens.dart.

const _sample = CodeData(
  language: 'dart',
  text:
      "import 'dart:math';\n\n"
      '/// Adds two numbers.\n'
      'int add(int a, int b) {\n'
      '  return a + b;\n'
      '}\n\n'
      'void main() {\n'
      "  print('2 + 3 = \${add(2, 3)}');\n"
      '}\n',
);

final class _Box implements BoxContext<CodeData> {
  _Box(this.data);

  @override
  CodeData data;
  @override
  String get boxId => 'c000000000000001';
  @override
  Rect get bounds => const Rect.fromLTWH(0, 0, 480, 240);
  @override
  bool get readOnly => false;
  @override
  bool get autoHeight => false;
  @override
  bool get autofocus => false;
  @override
  void commit(CodeData data) => this.data = data;
  @override
  ValueListenable<BoxFind?> get find => ValueNotifier<BoxFind?>(null);
  @override
  void requestBounds(Rect bounds) {}
  @override
  AttachmentStore? get attachments => null;
  @override
  void insertFilesBeside(List<IncomingFile> files) {}
  @override
  bool get offscreen => false;
}

ThemeData _theme(Brightness b) => ThemeData(
  useMaterial3: true,
  colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo, brightness: b),
  fontFamily: 'Inter',
);

// Inter for the interface and, as `monospace`, for the code: tests have no
// other fonts, and the same glyphs on every machine keep the goldens stable.
Future<void> _loadFonts() async {
  for (final family in ['Inter', 'monospace']) {
    final loader = FontLoader(family);
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      final f = File('../../../app/assets/fonts/Inter/Inter-$w.ttf');
      if (!f.existsSync()) return;
      loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
    }
    await loader.load();
  }
}

void main() {
  setUpAll(_loadFonts);

  for (final b in Brightness.values) {
    codeTest('the code block, ${b.name}', (t) async {
      t.view.physicalSize = const Size(520, 280);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: _theme(b),
          home: Scaffold(
            body: Center(
              child: RepaintBoundary(
                child: SizedBox(
                  width: 480,
                  height: 240,
                  child: ColoredBox(
                    color: _theme(b).colorScheme.surface,
                    child: Builder(builder: (context) => const CodeModule().buildEditor(context, _Box(_sample))),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pump();
      await expectLater(find.byType(RepaintBoundary).first, matchesGoldenFile('goldens/code_block_${b.name}.png'));
    }, skip: goldenSkip);
  }
}
