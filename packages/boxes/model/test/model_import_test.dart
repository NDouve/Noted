// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A file an import makes a box of: read first, kept once. And the box as it is
// drawn off the screen, for an export.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/noted_box_model.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'model_ui_support.dart';

Future<String> _refusal(Future<Object?> Function() read) async {
  try {
    await read();
  } on ModelImportRefused catch (e) {
    return e.message;
  }
  fail('not refused');
}

void main() {
  testWidgets('a prepared file becomes a box, kept once, with its picture and the unit given', (t) async {
    final module = ModelModule(renderer: inlineRenderer, newUnits: () => ModelUnits.inch);
    final folder = ModelFolder(), bytes = partsStl();
    final made = await t.runAsync(() async {
      final file = await module.prepareImport('rack.stl', bytes, ModelFileUnit.cm);
      expect(folder.files, isEmpty, reason: 'reading stores nothing');
      return module.createFromFile(file, folder);
    });
    final (data, size) = made!;
    expect(size, newModelBoxSize);
    expect((data.fileName, data.fileUnit, data.units), ('rack.stl', ModelFileUnit.cm, ModelUnits.inch));
    expect(data.picture, isNotNull);
    expect(data.summary.triangles, 24);
    expect(folder.files.values.single, bytes);
  });

  testWidgets('a file that was not prepared is not taken', (t) async {
    final module = ModelModule(renderer: inlineRenderer), folder = ModelFolder();
    final made = await t.runAsync(() => module.createFromFile(IncomingFile('a.stl', partsStl()), folder));
    expect(made, isNull);
    expect(folder.files, isEmpty);
  });

  testWidgets('a file that cannot be a model is refused with the reason', (t) async {
    final module = ModelModule(renderer: inlineRenderer, limits: ModelLimits.desktop);
    final browser = ModelModule(renderer: inlineRenderer, isBrowser: true);
    await t.runAsync(() async {
      expect(await _refusal(() => module.prepareImport('a.obj', partsStl(), null)), 'a.obj isn\'t an STL or 3MF file.');
      expect(
        await _refusal(() => module.prepareImport('a.stl', utf8.encode('solid x\nendsolid x\n'), null)),
        startsWith('a.stl '),
      );
      expect(await _refusal(() => browser.prepareImport('a.3mf', partsStl(), null)), endsWith('.'));
      expect(browser.importRefusal('a.3mf', 10), isNotNull);
      expect(browser.importRefusal('a.stl', 10), isNull);
    });
    expect(module.importRefusal('a.3mf', ModelLimits.desktop.threeMfBytes), isNull);
    expect(module.importRefusal('a.3mf', ModelLimits.desktop.threeMfBytes + 1), startsWith('a.3mf is 129 MB.'));
    expect(module.importRefusal('a.stl', ModelLimits.desktop.stlBytes), isNull);
  });

  testWidgets('a model that would hold more than this device gives one is refused', (t) async {
    const desktop = ModelLimits.desktop;
    final module = ModelModule(
      renderer: inlineRenderer,
      limits: ModelLimits(
        stlBytes: desktop.stlBytes,
        threeMfBytes: desktop.threeMfBytes,
        partBytes: desktop.partBytes,
        unpackedBytes: desktop.unpackedBytes,
        triangles: desktop.triangles,
        vertices: desktop.vertices,
        heldBytes: 1000,
        allHeldBytes: desktop.allHeldBytes,
      ),
    );
    await t.runAsync(() async {
      expect(await _refusal(() => module.prepareImport('a.stl', partsStl(), null)), 'Too large for this device.');
    });
  });

  testWidgets('off the screen the box is its saved picture, and no file is read', (t) async {
    final module = ModelModule(renderer: () => throw StateError('nothing is loaded'));
    final folder = ModelFolder();
    final data = modelData(folder, partsStl());
    folder.asked.clear();
    await t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(Brightness.light, touch: false),
        home: Center(
          child: SizedBox(
            width: 480,
            height: 360,
            child: Builder(
              builder: (context) => module.hostBuild(
                context,
                BoxBinding(
                  boxId: 'b',
                  data: data,
                  bounds: const Rect.fromLTWH(0, 0, 480, 360),
                  readOnly: true,
                  autoHeight: false,
                  autofocus: false,
                  commit: (_) {},
                  requestBounds: (_) {},
                  attachments: folder,
                  offscreen: true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pump();
    final image = t.widget<Image>(find.byType(Image)).image as MemoryImage;
    expect(image.bytes, data.picture!.bytes);
    expect(folder.asked, isEmpty);
  });
}
