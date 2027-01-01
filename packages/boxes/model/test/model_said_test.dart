// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What a box says of a file it doesn't show, and of what it can't do itself.


import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/noted_box_model.dart';
import 'package:noted_box_model/src/ui/model_import.dart';
import 'package:noted_box_model/src/ui/model_words_ui.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'model_ui_support.dart';

/// A folder that has set a file aside.
class _SetAside extends ModelFolder implements SetAsideAttachmentStore {
  final Set<String> aside = {};

  @override
  Future<String?> damagedCopy(String fileName) async =>
      aside.contains(fileName) ? '$fileName.damaged-0123456789ab' : null;
}

ModelLimits _triangles(int most) => ModelLimits(
  stlBytes: ModelLimits.desktop.stlBytes,
  threeMfBytes: ModelLimits.desktop.threeMfBytes,
  partBytes: ModelLimits.desktop.partBytes,
  unpackedBytes: ModelLimits.desktop.unpackedBytes,
  triangles: most,
  vertices: ModelLimits.desktop.vertices,
  heldBytes: ModelLimits.desktop.heldBytes,
  allHeldBytes: ModelLimits.desktop.allHeldBytes,
);

Future<ModelWorld> _selected(WidgetTester t, ModelFolder folder, ModelData data, {ModelLimits? limits, FakeRenderers? fake}) async {
  final w = ModelWorld(t, folder: folder, data: data, limits: limits, fake: fake);
  await w.pump();
  await w.select();
  return w;
}

void main() {
  testWidgets('a file set aside before is damaged, not still arriving, and loads when it is back', (t) async {
    final folder = _SetAside();
    final data = modelData(folder, rackStl(), isThere: false);
    final file = data.file!['file']! as String;
    folder.aside.add(file);
    final w = await _selected(t, folder, data);
    expect(find.text('The file is damaged. A copy is kept in the page\'s folder.'), findsOneWidget);
    expect(find.text(ModelText.syncing), findsNothing);
    folder.arrive(file, rackStl());
    await w.settle();
    expect(w.control.hasModel, isTrue);
  });

  testWidgets('a good file still arriving beside a set aside copy says it is syncing', (t) async {
    final folder = _SetAside();
    final data = modelData(folder, rackStl(), isThere: false);
    final file = data.file!['file']! as String;
    folder
      ..aside.add(file)
      ..arrive(file, rackStl().sublist(0, 100));
    await _selected(t, folder, data);
    expect(find.text(ModelText.syncing), findsOneWidget);
    expect(find.textContaining(ModelText.damaged), findsNothing);
  });

  testWidgets('the original of a file set aside before is refused as damaged', (t) async {
    final folder = _SetAside();
    final data = modelData(folder, rackStl(), isThere: false);
    folder.aside.add(data.file!['file']! as String);
    final w = ModelWorld(t, folder: folder, data: data);
    await w.pump();
    Object? error;
    w.module
        .export(data, ExportFormat.original, ExportContext(attachments: folder, size: const Size(480, 360)))
        .then<void>((_) {}, onError: (Object e) {
          error = e;
        });
    await w.settle();
    expect((error! as ExportRefused).message, 'The file is damaged. Nothing was exported.');
  });

  testWidgets('a box of more triangles than the device holds says it before the file is read', (t) async {
    final folder = ModelFolder(), fake = FakeRenderers();
    await _selected(t, folder, modelData(folder, rackStl()), limits: _triangles(10), fake: fake);
    expect(find.textContaining('Too large for this device\nrack.stl has '), findsOneWidget);
    expect(folder.asked, isEmpty);
    expect(fake.made, isEmpty);
  });

  testWidgets('a box of just as many triangles as the device holds is read', (t) async {
    final folder = ModelFolder(), fake = FakeRenderers();
    final data = modelData(folder, rackStl());
    await _selected(t, folder, data, limits: _triangles(data.summary.triangles), fake: fake);
    expect(fake.made, hasLength(1));
  });

  testWidgets('a binary STL whose header says it is too large gets no renderer', (t) async {
    final folder = ModelFolder(), fake = FakeRenderers();
    // Without a summary of it, as of a file put in another's place.
    final data = modelData(folder, rackStl()).change({'summary': null});
    await _selected(t, folder, data, limits: _triangles(10), fake: fake);
    expect(find.textContaining('Too large for this device\nrack.stl has '), findsOneWidget);
    expect(fake.made, isEmpty);
  });

  testWidgets('a reader\'s refusal over a cap says too large, with the count under it', (t) async {
    final folder = ModelFolder(), fake = FakeRenderers()..refusal = tooManyTriangles(null, 5);
    await _selected(t, folder, modelData(folder, partsStl()), fake: fake);
    expect(find.text('Too large for this device\nrack.stl has more than 5 triangles. A model holds 5.'), findsOneWidget);
  });

  test('what an STL\'s header tells against it is said before any question', () {
    final module = ModelModule(renderer: inlineRenderer, limits: _triangles(1000));
    String? said(Uint8List bytes) => modelImportRefusal(
      module,
      'a.stl',
      bytes.length,
      Uint8List.sublistView(bytes, 0, bytes.length < 84 ? bytes.length : 84),
    );
    expect(said(Uint8List.fromList('this is not a model\n'.codeUnits)), 'a.stl isn’t an STL file.');
    expect(said(Uint8List.fromList(List.filled(200, 65))), 'a.stl is cut off.');
    expect(said(rackStl().sublist(0, 200)), 'a.stl is cut off.');
    expect(said(Uint8List(0)), 'a.stl is empty.');
    // What only the whole file tells comes later.
    expect(said(rackStl()), isNull);
    expect(said(partsStl()), isNull);
    expect(said(Uint8List.fromList('${' ' * 100}solid x\nendsolid x\n'.codeUnits)), isNull);
    final many = modelImportRefusal(
      ModelModule(renderer: inlineRenderer, limits: _triangles(10)),
      'a.stl',
      rackStl().length,
      Uint8List.sublistView(rackStl(), 0, 84),
    );
    expect(many, startsWith('a.stl has '));
  });

  for (final (platform, shown) in [(TargetPlatform.windows, 1), (TargetPlatform.android, 0)]) {
    testWidgets('the panel says how to export where the app can: ${platform.name}', (t) async {
      debugDefaultTargetPlatformOverride = platform;
      final folder = ModelFolder();
      final w = ModelWorld(t, folder: folder, data: modelData(folder, rackStl()));
      await w.pump(window: const Size(1100, 1500));
      await w.enter();
      final words = find.text('To export, choose File, then Export.', skipOffstage: false);
      final found = words.evaluate().length;
      debugDefaultTargetPlatformOverride = null;
      expect(found, shown);
    });
  }

  testWidgets('a measurement\'s words take the text size', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, data: modelData(folder, rackStl()));
    await w.pump(textScale: 2);
    await w.select();
    expect(w.control.look!.ink.text.fontSize, 24);
  });

  for (final file in <Object>[
    'rack.stl',
    {'later': 1},
  ]) {
    testWidgets('a file this version can\'t find isn\'t available, and none is offered in its place: $file', (t) async {
      var asked = 0;
      final data = ModelData.empty().change({'file': file});
      final w = ModelWorld(
        t,
        data: data,
        pick: () async {
          asked++;
          return null;
        },
      );
      void saysSo() {
        expect(find.text('The file isn\'t available'), findsOneWidget);
        expect(find.textContaining('STL or 3MF'), findsNothing);
        expect(find.text('Add file'), findsNothing);
      }

      await w.pump();
      saysSo();
      await w.select();
      saysSo();
      await w.enter();
      expect(find.text('The file isn\'t available'), findsOneWidget);
      expect(w.canvas.currentState!.commands[ModelCommandIds.addFile]!.enabled, isFalse);
      await w.control.addFile();
      expect(asked, 0);
      await w.leave();
      w.c.readOnly = true;
      await w.settle();
      saysSo();
      expect(w.saved.json['file'], file);
    });
  }
}
