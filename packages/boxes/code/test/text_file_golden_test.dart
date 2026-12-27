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
import 'fake_store.dart';
import 'text_test_support.dart';

// The goldens are made on Linux with `flutter test --update-goldens`; the
// limits on what may differ are in noted_canvas's test/support/goldens.dart.

const _sample =
    '# Notes\n\n- buy milk\n- call the office\n- write the report\n\nDone by Friday.';

final class _Box implements BoxContext<TextFileData> {
  _Box(this.data, this.attachments);

  @override
  TextFileData data;
  @override
  final AttachmentStore attachments;
  @override
  String get boxId => 't000000000000001';
  @override
  Rect get bounds => const Rect.fromLTWH(0, 0, 520, 320);
  @override
  bool get readOnly => false;
  @override
  bool get autoHeight => false;
  @override
  bool get autofocus => false;
  @override
  void commit(TextFileData data) => this.data = data;
  @override
  ValueListenable<BoxFind?> get find => ValueNotifier<BoxFind?>(null);
  @override
  void requestBounds(Rect bounds) {}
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

// Inter for the interface and, as `monospace`, for the code (see the code
// block's golden test).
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

// One golden pair (light, dark) per state of the box. The box has no canvas
// here; the module's owner is the install id below.
const _owner = 'e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0';

final _scenarios = <String, Future<(TextFileData, FakeStore)> Function()>{
  'ok': () async {
    final store = FakeStore();
    return (await textData(store, _sample, name: 'todo.md'), store);
  },
  // This device's draft whose save fails on load: the header says Unsaved and
  // the notice sits under it.
  'unsaved': () async {
    final store = PageFolderFakeStore();
    final data = await textData(store, _sample, name: 'todo.md');
    store.failPut = true;
    return (data.copyWith(draft: '$_sample\n- water the plants', draftBy: _owner), store);
  },
  // Another device's draft: the notice and the Save button.
  'other_device': () async {
    final store = FakeStore();
    final data = await textData(store, _sample, name: 'todo.md');
    return (
      data.copyWith(draft: '$_sample\n- water the plants', draftBy: 'device-b'),
      store,
    );
  },
  // A file over 1 MiB: the notice over the read-only text.
  'too_large': () async {
    final store = FakeStore();
    final line = '${'0123456789 ' * 100}\n';
    final data = await textData(store, line * 1000, name: 'big.log');
    return (data, store);
  },
};

void main() {
  setUpAll(_loadFonts);

  for (final entry in _scenarios.entries) {
    for (final b in Brightness.values) {
      codeTest('the text file, ${entry.key}, ${b.name}', (t) async {
        t.view.physicalSize = const Size(560, 360);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final (data, store) = await entry.value();
        final module = TextFileModule(draftOwner: () => _owner);
        await t.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: _theme(b),
            home: Scaffold(
              body: Center(
                child: RepaintBoundary(
                  child: SizedBox(
                    width: 520,
                    height: 320,
                    child: ColoredBox(
                      color: _theme(b).colorScheme.surface,
                      child: Builder(
                        builder: (context) =>
                            module.buildEditor(context, _Box(data, store)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        for (var i = 0; i < 4; i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await t.pump();
        }
        await expectLater(
          find.byType(RepaintBoundary).first,
          matchesGoldenFile('goldens/text_file_${entry.key}_${b.name}.png'),
        );
      }, skip: goldenSkip);
    }
  }
}
