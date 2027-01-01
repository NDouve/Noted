// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Edits that wait for their picture (design section 9), and adding a file.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/noted_box_model.dart';
import 'package:noted_box_model/src/ui/model_unit_dialog.dart';
import 'package:noted_core/foreign_files.dart' show ImportException;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'model_ui_support.dart';

/// A box in Focus view whose pictures wait to be let through.
Future<(ModelWorld, FakeRenderers)> _waiting(WidgetTester t, {Map<String, Object?> more = const {}}) async {
  final folder = ModelFolder(), fake = FakeRenderers()..holdsPictures = true;
  final w = ModelWorld(
    t,
    folder: folder,
    fake: fake,
    data: modelData(folder, rackStl(), more: more),
  );
  await w.pump();
  await w.enter();
  w.control.setHidden(['1'], hidden: true);
  await w.settle();
  expect(w.control.edits!.isWaiting, isTrue);
  expect(w.saved.hidden, isEmpty, reason: 'the picture first');
  expect(w.c.hasOpenEditorCommits, isTrue);
  return (w, fake);
}

/// Caps with room for [all] bytes of all models.
ModelLimits _shared(int all) => ModelLimits(
  stlBytes: 1 << 28,
  threeMfBytes: 1 << 27,
  partBytes: 1 << 27,
  unpackedBytes: 1 << 28,
  triangles: 2000000,
  vertices: 3000000,
  heldBytes: 1 << 28,
  allHeldBytes: all,
);

/// The edit is in, without a picture.
void _inWithoutPicture(ModelWorld w) {
  expect(w.saved.hidden, {'1'});
  expect(w.saved.json.containsKey('picture'), isFalse);
  expect(w.c.hasOpenEditorCommits, isFalse);
}

void main() {
  testWidgets('it goes in with its picture as one step, under the box id', (t) async {
    final (w, fake) = await _waiting(t);
    fake.finishPicture(90);
    await w.settle();
    expect(w.saved.hidden, {'1'});
    expect(w.saved.pictureBytes, testPng(90));
    expect(w.c.hasOpenEditorCommits, isFalse);
    w.c.undo();
    await w.settle();
    expect(w.saved.hidden, isEmpty);
    expect(w.c.canUndo, isFalse);
  });

  testWidgets('undo during the wait puts it in, and undoes it', (t) async {
    final (w, fake) = await _waiting(t);
    w.c.undo();
    await w.settle();
    expect(w.saved.hidden, isEmpty);
    expect(w.c.canRedo, isTrue);
    fake.finishPicture();
    await w.settle();
    expect(w.saved.hidden, isEmpty, reason: 'the late picture writes nothing');
    w.c.redo();
    _inWithoutPicture(w);
  });

  testWidgets('a save, a page switch or closing puts it in at once, without a picture', (t) async {
    final (w, fake) = await _waiting(t);
    w.c.commitOpenEditors();
    await w.settle();
    _inWithoutPicture(w);
    fake.finishPicture();
    await w.settle();
    _inWithoutPicture(w);
  });

  testWidgets('leaving Focus view puts it in', (t) async {
    final (w, _) = await _waiting(t);
    w.c.leaveFocusView();
    _inWithoutPicture(w);
    await w.settle();
  });

  testWidgets('clicking away doesn\'t end it, and the model stays until it is done', (t) async {
    final (w, fake) = await _waiting(t);
    // Leaving Focus view put the first in; what is asked now waits again.
    await w.leave();
    await w.deselect();
    expect(fake.live, 0, reason: 'nothing waits and it isn\'t selected');
    await w.select();
    w.control.setHidden(['0'], hidden: true);
    w.control.setHidden(['1'], hidden: false);
    await w.settle();
    expect(w.control.edits!.isWaiting, isTrue);
    await w.deselect();
    expect(fake.live, 1, reason: 'the picture is still being made');
    fake.finishPicture();
    await w.settle();
    fake.finishPicture();
    await w.settle();
    expect(w.control.edits!.isWaiting, isFalse);
    expect(fake.live, 0);
    expect(w.saved.hidden, {'0'});
  });

  testWidgets('a read-only page takes what waits before it turns', (t) async {
    final (w, _) = await _waiting(t);
    w.c.readOnly = true;
    await w.settle();
    _inWithoutPicture(w);
  });

  testWidgets('a box that is only shown read-only takes no edit: it is dropped, with a notice', (t) async {
    final (w, fake) = await _waiting(t);
    w.frozen.value = true;
    await w.settle();
    fake.finishPicture();
    await w.settle();
    expect(w.saved.hidden, isEmpty);
    expect(w.folder.notices, ['A change to a model was dropped: the box can\'t be changed now.']);
    expect(w.c.hasOpenEditorCommits, isFalse);
  });

  testWidgets('a box deleted by sync keeps the edit: the canvas commits it first', (t) async {
    final (w, fake) = await _waiting(t);
    w.c.applyExternal(w.c.page.removeNode(w.id), save: false);
    await w.settle();
    _inWithoutPicture(w);
    expect(w.record.isConflicted, isTrue);
    fake.finishPicture();
    await w.settle();
    expect(w.saved.json.containsKey('picture'), isFalse);
  });

  testWidgets('a box deleted here during the wait keeps the edit, a step below the removal', (t) async {
    final (w, fake) = await _waiting(t);
    await w.leave();
    w.c.undo();
    await w.settle();
    w.control.setHidden(['1'], hidden: true);
    await w.settle();
    await w.select();
    w.control.setHidden(['1'], hidden: true);
    await w.settle();
    expect(w.control.edits!.isWaiting, isTrue);
    w.c.delete(w.id);
    await w.settle();
    for (final picture in fake.made.expand((worker) => worker.pictures)) {
      if (!picture.isCompleted) picture.complete(testPicture());
    }
    await w.settle();
    expect(w.c.page.node(w.id), isNull);
    expect(w.folder.notices, isEmpty);
    expect(w.c.hasOpenEditorCommits, isFalse);
    expect(t.takeException(), isNull);
    w.c.undo();
    await w.settle();
    expect((const ModelCodec().decode((w.c.page.node(w.id)! as BoxRecord).data!.decode(), 1)).hidden, {'1'});
  });

  testWidgets('a type the page disallows gets what waits first', (t) async {
    final (w, _) = await _waiting(t);
    w.c.disallowedTypes = {ModelCodec.id};
    await w.settle();
    expect(w.saved.hidden, {'1'});
  });

  testWidgets('when the look changes meanwhile the picture is made once more', (t) async {
    final (w, fake) = await _waiting(t);
    Future<void> outside(String key) async {
      final data = w.saved.change({
        'hidden': [key],
      });
      w.c.applyExternal(w.c.page.replaceNode(commitBox(w.record, w.module.codec, data)), save: false);
      await w.settle();
    }

    await outside('7');
    fake.finishPicture(60);
    await w.settle();
    expect(w.saved.hidden, {'7'}, reason: 'asked again');
    fake.finishPicture(70);
    await w.settle();
    expect(w.saved.hidden, {'7', '1'});
    expect(w.saved.pictureBytes, testPng(70));
  });

  testWidgets('after a second change it goes in without a picture, and the old one is removed', (t) async {
    final (w, fake) = await _waiting(t);
    for (final key in ['7', '8']) {
      final data = w.saved.change({
        'hidden': [key],
      });
      w.c.applyExternal(w.c.page.replaceNode(commitBox(w.record, w.module.codec, data)), save: false);
      fake.finishPicture();
      await w.settle();
    }
    expect(w.saved.hidden, {'8', '1'});
    expect(w.saved.json.containsKey('picture'), isFalse);
    expect(fake.made.expand((worker) => worker.pictures), hasLength(2));
  });

  testWidgets('several go in in the order they were asked', (t) async {
    final (w, fake) = await _waiting(t);
    w.control.setTitle('Rack');
    w.control.setHidden(['1'], hidden: false);
    await w.settle();
    expect(w.saved.title, isEmpty);
    fake.finishPicture();
    await w.settle();
    expect(w.saved.title, 'Rack');
    expect(w.saved.hidden, {'1'});
    fake.finishPicture();
    await w.settle();
    expect(w.saved.hidden, isEmpty);
    w.c.undo();
    await w.settle();
    expect(w.saved.hidden, {'1'});
    expect(w.saved.title, 'Rack');
    w.c.undo();
    await w.settle();
    expect(w.saved.title, isEmpty);
  });

  testWidgets('an edit that changes no picture waits for none', (t) async {
    final folder = ModelFolder(), fake = FakeRenderers()..holdsPictures = true;
    final w = ModelWorld(t, folder: folder, fake: fake, data: modelData(folder, rackStl()));
    await w.pump();
    await w.enter();
    w.control.setUnits(ModelUnits.inch);
    w.control.setTitle('Rack');
    w.control.setBackground(ModelBackground.dark);
    w.control.setFileUnit(ModelFileUnit.cm);
    expect(
      (w.saved.units, w.saved.title, w.saved.background, w.saved.fileUnit),
      (ModelUnits.inch, 'Rack', ModelBackground.dark, ModelFileUnit.cm),
    );
    expect(w.c.hasOpenEditorCommits, isFalse);
    expect(w.saved.picture, isNotNull);
  });

  testWidgets('a model with a waiting edit keeps its memory; the next one loads when it is done', (t) async {
    final folder = ModelFolder(),
        fake = FakeRenderers()
          ..holdsPictures = true
          ..heldBytes = 700;
    final w = ModelWorld(
      t,
      folder: folder,
      fake: fake,
      data: modelData(folder, rackStl()),
      limits: _shared(1000),
      boxes: 2,
    );
    await w.pump();
    await w.select(w.ids[0]);
    w.state(0).control.setHidden(['1'], hidden: true);
    await w.settle();
    await w.select(w.ids[1]);
    expect((w.state(0).control.hasModel, w.state(1).control.hasModel), (true, false));
    expect(find.text('Shown as a picture: other models are using the memory'), findsOneWidget);
    fake.finishPicture(90);
    await w.settle();
    expect(
      const ModelCodec().decode((w.c.page.node(w.ids[0])! as BoxRecord).data!.decode(), 1).pictureBytes,
      testPng(90),
    );
    expect((w.state(0).control.hasModel, w.state(1).control.hasModel), (false, true));
    expect(find.text('Shown as a picture: other models are using the memory'), findsNothing);
  });

  testWidgets('a title waits behind the pictures, which are still made', (t) async {
    final (w, fake) = await _waiting(t);
    await t.enterText(find.byType(TextField), 'Rack');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect(w.saved.title, isEmpty);
    expect(w.saved.hidden, isEmpty);
    expect(find.widgetWithText(TextField, 'Rack'), findsOneWidget);
    fake.finishPicture(90);
    await w.settle();
    expect(w.saved.title, 'Rack');
    expect(w.saved.hidden, {'1'});
    expect(w.saved.pictureBytes, testPng(90));
  });

  for (final flushed in [false, true]) {
    testWidgets('a waiting part to hide is dropped when the file is replaced${flushed ? ', also when flushed' : ''}', (
      t,
    ) async {
      final (w, fake) = await _waiting(t);
      w.control.setTitle('Rack');
      final other = modelData(w.folder, partsStl(), name: 'other.stl');
      w.c.applyExternal(w.c.page.replaceNode(commitBox(w.record, w.module.codec, other)), save: false);
      if (flushed) w.c.commitOpenEditors();
      await w.settle();
      for (var i = 0; i < 2; i++) {
        for (final picture in fake.made.expand((worker) => worker.pictures)) {
          if (!picture.isCompleted) picture.complete(testPicture(90));
        }
        await w.settle();
      }
      expect(w.saved.fileName, 'other.stl');
      expect(w.saved.hidden, isEmpty);
      expect(w.saved.pictureBytes, other.pictureBytes);
      expect(w.saved.title, 'Rack');
      expect(w.folder.notices, ['A change to a model was dropped: its file was replaced.']);
      expect(w.c.hasOpenEditorCommits, isFalse);
    });
  }

  group('adding a file', () {
    Future<(ModelWorld, FakeRenderers)> open(
      WidgetTester t,
      Future<OfferedFile?> Function() pick, {
      bool isBrowser = false,
      ModelLimits? limits,
      FakeRenderers? renderers,
    }) async {
      final fake = renderers ?? FakeRenderers();
      final w = ModelWorld(t, fake: fake, pick: pick, isBrowser: isBrowser, limits: limits);
      await w.pump();
      await w.select();
      await w.tap(find.text('Add file'));
      return (w, fake);
    }

    testWidgets('an STL asks its unit once, millimeters chosen, then keeps the file with its picture', (t) async {
      final (w, fake) = await open(t, () async => offered('rack.stl', rackStl()));
      expect(find.byKey(modelUnitDialogKey), findsOneWidget);
      expect(
        t.widget<DropdownButton<ModelFileUnit>>(find.byType(DropdownButton<ModelFileUnit>)).value,
        ModelFileUnit.mm,
      );
      expect(w.folder.files, isEmpty, reason: 'nothing before the answer');
      await w.tap(find.widgetWithText(FilledButton, 'Add'));
      expect((w.saved.fileName, w.saved.format, w.saved.fileUnit), ('rack.stl', ModelFormat.stl, ModelFileUnit.mm));
      expect(w.saved.summary.triangles, 24);
      expect(w.saved.summary.parts.map((part) => part.name), ['Base', 'Lid']);
      expect(w.saved.picture, isNotNull);
      expect(w.folder.files.values.single, rackStl());
      expect(fake.made, hasLength(1), reason: 'the model that was read is the one shown');
      expect(find.byKey(modelFrameKey), findsOneWidget);
      w.c.undo();
      await w.settle();
      expect(w.saved.file, isNull);
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('canceling the question adds nothing', (t) async {
      final (w, fake) = await open(t, () async => offered('rack.stl', rackStl()));
      await w.tap(find.text('Cancel'));
      expect(w.saved.file, isNull);
      expect(w.folder.files, isEmpty);
      expect(fake.live, 0);
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('a 3MF isn\'t asked', (t) async {
      final fake = FakeRenderers();
      final (w, _) = await open(t, () async => offered('rack.3mf', plainThreeMf(rack)), renderers: fake);
      expect(find.byKey(modelUnitDialogKey), findsNothing);
      expect((w.saved.format, w.saved.fileUnit), (ModelFormat.threeMf, ModelFileUnit.mm));
    });

    Future<void> refused(WidgetTester t, ModelWorld w, FakeRenderers fake, String words) async {
      expect(find.text(words), findsOneWidget);
      expect(w.saved.file, isNull);
      expect(w.folder.files, isEmpty);
      expect(fake.live, 0);
      expect(w.c.canUndo, isFalse);
    }

    testWidgets('a refused file says why and changes nothing', (t) async {
      final fake = FakeRenderers()..refusal = const ImportException('is cut off');
      final (w, _) = await open(t, () async => offered('Case.stl', rackStl()), renderers: fake);
      await refused(t, w, fake, 'Case.stl is cut off.');
    });

    testWidgets('a file that is no model is refused', (t) async {
      final read = <String>[];
      final (w, fake) = await open(t, () async => offered('case.step', rackStl(), read: read));
      await refused(t, w, fake, 'case.step isn\'t an STL or 3MF file.');
      expect(read, isEmpty);
    });

    testWidgets('a file over the cap is refused before it is read', (t) async {
      final read = <String>[];
      final (w, fake) = await open(t, () async => offered('big.stl', rackStl(), length: 300 << 20, read: read));
      await refused(t, w, fake, 'big.stl is 300 MB. The most this device reads is 256 MB.');
      expect(read, isEmpty);
    });

    for (final (name, bytes) in [('big.stl', rackStl()), ('big.3mf', plainThreeMf(rack))]) {
      testWidgets('a model that would hold too much is refused before its unit is asked: $name', (t) async {
        final fake = FakeRenderers()..heldBytes = ModelLimits.desktop.heldBytes + 1;
        final (w, _) = await open(t, () async => offered(name, bytes), renderers: fake);
        expect(find.byKey(modelUnitDialogKey), findsNothing);
        await refused(t, w, fake, 'Too large for this device.');
      });
    }

    testWidgets('a 3MF in the browser is refused', (t) async {
      final read = <String>[];
      final (w, fake) = await open(t, () async => offered('a.3mf', plainThreeMf(rack), read: read), isBrowser: true);
      await refused(t, w, fake, '3MF files can\'t be opened in the browser yet.');
      expect(read, isEmpty);
    });

    testWidgets('undo while its picture is made keeps the file, without one', (t) async {
      final fake = FakeRenderers()..holdsPictures = true;
      final (w, _) = await open(t, () async => offered('rack.stl', rackStl()), renderers: fake);
      await w.tap(find.widgetWithText(FilledButton, 'Add'));
      expect(w.saved.file, isNull);
      w.c.commitOpenEditors();
      await w.settle();
      expect(w.saved.fileName, 'rack.stl');
      expect(w.saved.picture, isNull);
    });

    testWidgets('a page that turns read-only while the file is chosen gets nothing', (t) async {
      final fake = FakeRenderers();
      final w = ModelWorld(t, fake: fake, pick: () async => offered('rack.stl', rackStl()));
      await w.pump();
      await w.select();
      await w.tap(find.text('Add file'));
      w.c.readOnly = true;
      await w.settle();
      await w.tap(find.widgetWithText(FilledButton, 'Add'));
      expect(w.saved.file, isNull);
      expect(w.folder.files, isEmpty);
      expect(w.folder.notices, hasLength(1));
      expect(fake.live, 0);
    });

    testWidgets('Insert makes the box and asks for its file, in the app\'s units', (t) async {
      var asked = 0;
      final w = ModelWorld(t, boxes: 0, pick: () async => ++asked > 0 ? null : null);
      await w.pump();
      w.canvas.currentState!.commands[ModelCommandIds.insert]!.run();
      await w.settle();
      final box = w.c.page.nodes.single as BoxRecord;
      expect((box.typeId, asked), (ModelCodec.id, 1));
      expect(w.c.selectedId, box.id);
      w.c.undo();
      await w.settle();
      expect(w.c.page.nodes, isEmpty);
    });

    for (final device in ['here', null]) {
      testWidgets('Insert says when and where the box was made: ${device ?? 'no device'}', (t) async {
        final before = DateTime.now().millisecondsSinceEpoch;
        final w = ModelWorld(t, boxes: 0, deviceName: device);
        await w.pump();
        w.canvas.currentState!.commands[ModelCommandIds.insert]!.run();
        final box = w.c.page.nodes.single as BoxRecord;
        expect(box.device, device);
        expect(box.editedAt, device == null ? isNull : inInclusiveRange(before, DateTime.now().millisecondsSinceEpoch));
      });
    }
  });
}
