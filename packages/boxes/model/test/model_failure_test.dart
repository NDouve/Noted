// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Every way a model can't be shown (design section 8), and the memory all of
// them share.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/src/model/model_budget.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/foreign_files.dart' show ImportException;

import 'model_ui_support.dart';

/// A folder that says where it kept a damaged copy (0132).
class _Verifying extends ModelFolder implements VerifyingAttachmentStore {
  @override
  Future<VerifiedAttachment> readVerified(String fileName, {required int size}) async =>
      const VerifiedAttachment(AttachmentState.damaged, keptAs: 'rack-damaged.stl');

  @override
  Future<VerifiedAttachment> verify(String fileName, {required int size}) async => readVerified(fileName, size: size);
}

/// A folder that can't tell a length.
class _Unsized extends ChangeNotifier implements AttachmentStore {
  @override
  Listenable get changes => this;

  @override
  Object? noSuchMethod(Invocation invocation) => throw StateError('nothing is read');
}

/// A folder that can't be read.
class _Unreadable extends ModelFolder {
  @override
  Future<Uint8List?> read(String fileName) async => throw const FileSystemException('locked');
}

Future<ModelWorld> _selected(
  WidgetTester t, {
  required ModelFolder folder,
  required ModelData data,
  FakeRenderers? fake,
  ModelLimits? limits,
  bool isReal = false,
  bool isBrowser = false,
  AttachmentStore? store,
}) async {
  final w = ModelWorld(
    t,
    folder: folder,
    data: data,
    fake: fake,
    limits: limits,
    isReal: isReal,
    isBrowser: isBrowser,
    store: store,
  );
  await w.pump();
  await w.select();
  return w;
}

/// The saved picture stays, with [words] over it and nothing drawn.
void _shows(ModelWorld w, String words) {
  expect(find.text(words), findsOneWidget);
  expect(find.byKey(modelPictureKey), findsOneWidget);
  expect(find.byKey(modelFrameKey), findsNothing);
  expect(w.control.hasModel, isFalse);
}

ModelLimits _limits({int stlBytes = 1 << 28, int heldBytes = 1 << 28, int allHeldBytes = 1 << 29}) => ModelLimits(
  stlBytes: stlBytes,
  threeMfBytes: 1 << 27,
  partBytes: 1 << 27,
  unpackedBytes: 1 << 28,
  triangles: 2000000,
  vertices: 3000000,
  heldBytes: heldBytes,
  allHeldBytes: allHeldBytes,
);

void main() {
  testWidgets('a file that isn\'t here is still syncing, and loads when it comes', (t) async {
    final folder = ModelFolder(), bytes = rackStl();
    final w = await _selected(t, folder: folder, data: modelData(folder, bytes, isThere: false));
    _shows(w, 'Still syncing');
    folder.arrive(w.saved.file!['file']! as String, bytes);
    await w.settle();
    expect(find.byKey(modelFrameKey), findsOneWidget);
    expect(find.text('Still syncing'), findsNothing);
  });

  testWidgets('a file shorter than recorded is still syncing, and isn\'t read', (t) async {
    final folder = ModelFolder(), bytes = rackStl();
    final data = modelData(folder, bytes);
    folder.files[data.file!['file']! as String] = bytes.sublist(0, 100);
    final w = await _selected(t, folder: folder, data: data);
    _shows(w, 'Still syncing');
    expect(folder.asked.where((ask) => ask.startsWith('read')), isEmpty);
  });

  testWidgets('bytes that don\'t match the hash are damaged', (t) async {
    final folder = ModelFolder(), bytes = rackStl();
    final data = modelData(folder, bytes);
    folder.files[data.file!['file']! as String] = Uint8List.fromList(bytes)..[90] ^= 1;
    final w = await _selected(t, folder: folder, data: data);
    _shows(w, 'The file is damaged.');
    expect(w.fake.made, isEmpty);
  });

  testWidgets('a damaged file says where the copy is kept', (t) async {
    final folder = _Verifying();
    final w = await _selected(t, folder: folder, data: modelData(folder, rackStl()));
    _shows(w, 'The file is damaged. A copy is kept in the page\'s folder.');
    expect(folder.notices.single, contains('rack-damaged.stl'));
    // In full in the panel.
    await w.enter();
    expect(find.textContaining('rack-damaged.stl'), findsOneWidget);
  });

  testWidgets('a folder that can\'t tell lengths has no file, and is never asked for bytes', (t) async {
    final folder = ModelFolder();
    final w = await _selected(t, folder: folder, data: modelData(folder, rackStl()), store: _Unsized());
    _shows(w, 'The file isn\'t available');
  });

  testWidgets('a file that can\'t be read isn\'t available', (t) async {
    final folder = _Unreadable();
    final w = await _selected(t, folder: folder, data: modelData(folder, rackStl()));
    _shows(w, 'The file isn\'t available');
  });

  testWidgets('a file over the cap is too large, and isn\'t read', (t) async {
    final folder = ModelFolder();
    final w = await _selected(t, folder: folder, data: modelData(folder, rackStl()), limits: _limits(stlBytes: 100));
    _shows(w, 'Too large for this device');
    expect(folder.asked.where((ask) => ask.startsWith('read')), isEmpty);
    expect(w.fake.made, isEmpty);
  });

  testWidgets('a model that would take more memory than one may is too large', (t) async {
    final folder = ModelFolder(), fake = FakeRenderers()..heldBytes = 2000;
    final w = await _selected(
      t,
      folder: folder,
      fake: fake,
      data: modelData(folder, rackStl()),
      limits: _limits(heldBytes: 1000),
    );
    _shows(w, 'Too large for this device');
    expect(fake.last.isStopped, isTrue);
    expect(w.module.budget.heldBytes, 0);
  });

  testWidgets('a file the reader refuses says why, after its name', (t) async {
    final folder = ModelFolder();
    final data = modelData(folder, bytesOf('not a model'), name: 'Case.stl');
    final w = await _selected(t, folder: folder, data: data, isReal: true);
    final words = t.widgetList<Text>(find.textContaining('Case.stl ')).single.data!;
    expect(words, endsWith('.'));
    _shows(w, words);
  });

  testWidgets('a renderer that ends shows the picture with Try again, which loads again', (t) async {
    final folder = ModelFolder(), fake = FakeRenderers()..failsDrawing = true;
    final w = await _selected(t, folder: folder, fake: fake, data: modelData(folder, rackStl()));
    _shows(w, 'The model couldn\'t be shown');
    expect(fake.made, hasLength(1));
    fake.failsDrawing = false;
    await w.tap(find.text('Try again'));
    expect(find.byKey(modelFrameKey), findsOneWidget);
    expect(fake.made, hasLength(2));
    expect(find.text('Try again'), findsNothing);
  });

  testWidgets('a format this version doesn\'t know needs a newer one', (t) async {
    final folder = ModelFolder();
    final w = await _selected(
      t,
      folder: folder,
      data: modelData(folder, rackStl(), more: const {'format': 'step'}),
    );
    _shows(w, 'This file needs a newer version of Noted');
  });

  testWidgets('a 3MF in the browser says so, without reading it; an STL works there', (t) async {
    final folder = ModelFolder();
    final data = modelData(folder, plainThreeMf(rack), name: 'rack.3mf');
    final w = await _selected(t, folder: folder, data: data, isBrowser: true);
    _shows(w, '3MF files can\'t be opened in the browser yet');
    expect(folder.asked, isEmpty);
  });

  testWidgets('a renderer\'s refusal in the browser never shows as an error of the platform', (t) async {
    final folder = ModelFolder(), fake = FakeRenderers()..refusal = const ImportException('can’t be read');
    final w = await _selected(t, folder: folder, fake: fake, data: modelData(folder, rackStl()));
    _shows(w, 'rack.stl can’t be read.');
    expect(find.textContaining('Unsupported'), findsNothing);
  });

  testWidgets('a box whose file is embedded reads nothing from the folder', (t) async {
    final bytes = rackStl(), folder = ModelFolder();
    final data = modelData(folder, bytes);
    final embedded = data.change({
      'file': {...data.file!, 'file': null, 'data': base64Encode(bytes)}..removeWhere((_, value) => value == null),
    });
    await _selected(t, folder: folder, data: embedded);
    expect(find.byKey(modelFrameKey), findsOneWidget);
    expect(folder.asked, isEmpty);
  });

  testWidgets('only the box selected now holds memory', (t) async {
    final folder = ModelFolder(), fake = FakeRenderers()..heldBytes = 700;
    final w = ModelWorld(
      t,
      folder: folder,
      fake: fake,
      data: modelData(folder, rackStl()),
      limits: _limits(allHeldBytes: 1000),
      boxes: 2,
    );
    await w.pump();
    await w.select(w.ids[0]);
    expect(w.state(0).control.hasModel, isTrue);
    await w.select(w.ids[1]);
    expect((w.state(0).control.hasModel, w.state(1).control.hasModel), (false, true));
    expect(w.module.budget.heldBytes, 700);
  });

  testWidgets('a model the memory left for all models can\'t take shows as a picture, and says so', (t) async {
    final folder = ModelFolder(), fake = FakeRenderers()..heldBytes = 700;
    final w = await _selected(
      t,
      folder: folder,
      fake: fake,
      data: modelData(folder, rackStl()),
      limits: _limits(allHeldBytes: 500),
    );
    _shows(w, 'Shown as a picture: other models are using the memory');
    expect(fake.last.isStopped, isTrue);
  });

  for (final (what, over, one, all) in [
    ('a model\'s own', 0, 1000, 2000),
    ('a model\'s own', 1, 1000, 2000),
    ('that of all models', 0, 2000, 1000),
    ('that of all models', 1, 2000, 1000),
  ]) {
    testWidgets('memory $over over $what cap', (t) async {
      final folder = ModelFolder(), fake = FakeRenderers()..heldBytes = 1000 + over;
      final w = await _selected(
        t,
        folder: folder,
        fake: fake,
        data: modelData(folder, rackStl()),
        limits: _limits(heldBytes: one, allHeldBytes: all),
      );
      expect(w.control.hasModel, over == 0);
    });
  }

  testWidgets('a box whose file fails still takes a title and units', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, data: modelData(folder, rackStl(), isThere: false));
    await w.pump();
    await w.enter();
    await w.tap(find.widgetWithText(ChoiceChip, 'in'));
    expect(w.saved.units, ModelUnits.inch);
    w.control.setTitle('Rack');
    expect(w.saved.title, 'Rack');
    expect(w.saved.picture, isNotNull);
  });

  group('the budget', () {
    late ModelBudget budget;
    final said = <String>[];
    ModelShare share(String name) =>
        budget.share(onEvicted: () => said.add('$name evicted'), onRoom: () => said.add('$name room'));

    setUp(() {
      budget = ModelBudget(1000);
      said.clear();
    });

    test('takes from the one selected before, not from one selected after', () {
      final a = share('a')..touch(), b = share('b')..touch();
      expect(a.take(600), isTrue);
      expect(b.take(600), isTrue);
      expect(said, ['a evicted']);
      expect(a.take(600), isFalse);
      expect((a.heldBytes, b.heldBytes), (0, 600));
    });

    test('Focus view takes from any, and none takes from it', () {
      final a = share('a')..isFocused = true, b = share('b')..touch();
      expect(b.take(600), isTrue);
      a.touch();
      b.touch();
      expect(a.take(600), isTrue);
      expect(said, ['b evicted']);
      expect(b.take(600), isFalse);
      expect(a.heldBytes, 600);
    });

    test('takes nothing from one with a waiting edit, in Focus view either', () {
      final a = share('a')..touch(), b = share('b')..isFocused = true;
      a.isWaiting = () => true;
      expect(a.take(600), isTrue);
      expect(b.take(600), isFalse);
      expect(a.heldBytes, 600);
      a.isWaiting = () => false;
      expect(b.take(600), isTrue);
      expect(said, ['a evicted']);
    });

    test('takes nothing away when that would not make it fit', () {
      final a = share('a')..touch(), b = share('b')..touch();
      expect(a.take(600), isTrue);
      expect(b.take(1200), isFalse);
      expect(a.heldBytes, 600);
      expect(said, isEmpty);
    });

    test('says when room comes free', () {
      final a = share('a')..touch(), b = share('b')..touch();
      a.take(600);
      a.release();
      expect(said, ['b room']);
      b.take(100);
      b.dispose();
      expect(budget.heldBytes, 0);
      expect(said.last, 'a room');
    });
  });
}
