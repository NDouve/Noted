// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The box on the page: what it shows, when it reads its file, what a drag does,
// and when it lets go.

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

import 'package:noted_core/noted_core.dart';

import 'model_ui_support.dart';

void main() {
  testWidgets('before it is selected it shows the saved picture, name and size, and reads nothing', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, data: modelData(folder, rackStl()));
    await w.pump();
    expect(find.byKey(modelPictureKey), findsOneWidget);
    expect(find.byKey(modelFrameKey), findsNothing);
    expect(w.status, 'rack.stl · 450 x 600 x 180 mm');
    expect(folder.asked, isEmpty);
    expect(w.fake.made, isEmpty);
  });

  testWidgets('selected, it asks the length, reads once, loads and draws', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, data: modelData(folder, rackStl()));
    await w.pump();
    await w.select();
    expect([for (final ask in folder.asked) ask.split(' ').first], ['length', 'read']);
    expect(w.fake.made, hasLength(1));
    expect(find.byKey(modelFrameKey), findsOneWidget);
    expect(find.byKey(modelPictureKey), findsNothing);
  });

  testWidgets('a drag inside turns the model; nothing is saved and the box stays', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, data: modelData(folder, rackStl()));
    await w.pump();
    await w.select();
    final record = w.record, before = w.fake.last.drawn.last.camera;
    await w.drag(const Offset(60, 20));
    expect(w.fake.last.drawn.last.camera.turn, isNot(before.turn));
    expect(identical(w.record, record), isTrue);
    expect(w.c.canUndo, isFalse);
    expect(w.fake.last.drawn.any((draw) => draw.moving), isTrue);
    expect(w.fake.last.drawn.last.moving, isFalse, reason: 'drawn in full at rest');
  });

  testWidgets('deselected, the model is let go of and the picture is back', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, data: modelData(folder, rackStl()));
    await w.pump();
    await w.select();
    expect((w.fake.live, w.module.budget.heldBytes), (1, 1000));
    await w.deselect();
    expect((w.fake.live, w.module.budget.heldBytes), (0, 0));
    expect(find.byKey(modelFrameKey), findsNothing);
    expect(find.byKey(modelPictureKey), findsOneWidget);
    await w.select();
    expect(w.fake.made, hasLength(2));
  });

  testWidgets('off the screen it is let go of, and nothing is drawn', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, data: modelData(folder, rackStl()));
    await w.pump();
    await w.select();
    expect(w.state().isOnScreen, isTrue);
    // The page pans the box out of the window.
    for (var i = 0; i < 4; i++) {
      await t.sendEventToBinding(const PointerScrollEvent(position: Offset(900, 600), scrollDelta: Offset(0, 2000)));
      await w.settle();
    }
    w.c.applyExternal(w.c.page.replaceNode(w.record.withBounds(const Bounds(40, 9000, 480, 360))), save: false);
    await w.settle();
    expect(w.state().isOnScreen, isFalse);
    expect((w.fake.live, w.module.budget.heldBytes), (0, 0));
    final draws = w.fake.draws;
    await w.settle();
    expect(w.fake.draws, draws);
  });

  testWidgets('nothing is drawn when nothing changes', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, data: modelData(folder, rackStl()));
    await w.pump();
    await w.select();
    final draws = w.fake.draws;
    expect(draws, 1);
    w.c.updateMeta(w.c.page.meta);
    await w.settle();
    await w.settle();
    expect(w.fake.draws, draws);
  });

  testWidgets('one frame is in work; of those asked meanwhile the newest is drawn next', (t) async {
    final folder = ModelFolder(), fake = FakeRenderers()..holdsDrawing = true;
    final w = ModelWorld(t, folder: folder, fake: fake, data: modelData(folder, rackStl()));
    await w.pump();
    await w.select();
    expect(fake.draws, 1);
    for (var i = 0; i < 4; i++) {
      await w.drag(const Offset(30, 0));
    }
    // The view at rest gave way to the first move; that one is in work still.
    expect(fake.draws, 2);
    expect(fake.last.drawn.last.moving, isTrue);
    fake.last.held.last.complete(fake.last.frameFor(fake.last.drawn.last));
    await w.settle();
    expect(fake.draws, 3);
    expect(fake.last.drawn.last.camera.turn, w.control.viewport.camera!.turn);
    expect(fake.last.drawn.last.moving, isFalse);
  });

  testWidgets('loading shows progress, and deselecting stops it', (t) async {
    final folder = ModelFolder(), fake = FakeRenderers()..holdsReading = true;
    final w = ModelWorld(t, folder: folder, fake: fake, data: modelData(folder, rackStl()));
    await w.pump();
    await w.select();
    expect(find.byKey(modelProgressKey), findsOneWidget);
    expect(find.text('Loading'), findsOneWidget);
    expect(find.byKey(modelPictureKey), findsOneWidget, reason: 'the picture stays under it');
    await w.deselect();
    expect(find.byKey(modelProgressKey), findsNothing);
    expect(fake.last.isStopped, isTrue);
    fake.last.reading!.complete(fake.last.description);
    await w.settle();
    expect((w.module.budget.heldBytes, fake.draws), (0, 0));
  });

  testWidgets('an empty box says how to add a file, with a button once selected', (t) async {
    final w = ModelWorld(t, pick: () async => null);
    await w.pump();
    expect(find.text('No file yet. Select the box to add an STL or 3MF file.'), findsOneWidget);
    expect(find.text('Add file'), findsNothing);
    await w.select();
    expect(find.text('Add an STL or 3MF file.'), findsOneWidget);
    expect(find.text('Add file'), findsOneWidget);
  });

  testWidgets('on a page that is read-only it loads and turns, and offers no file', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, data: modelData(folder, rackStl()));
    w.c.readOnly = true;
    await w.pump();
    await w.select();
    expect(find.byKey(modelFrameKey), findsOneWidget);
    final turn = w.control.viewport.camera!.turn;
    await w.drag(const Offset(50, 0));
    expect(w.control.viewport.camera!.turn, isNot(turn));
  });

  testWidgets('an empty box on a read-only page says only that it has no file', (t) async {
    final w = ModelWorld(t, pick: () async => null);
    w.c.readOnly = true;
    await w.pump();
    await w.select();
    expect(find.text('No file'), findsOneWidget);
    expect(find.text('Add file'), findsNothing);
  });

  testWidgets('a double click opens Focus view', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, data: modelData(folder, rackStl()));
    await w.pump();
    await t.tapAt(w.middle);
    await t.pump(const Duration(milliseconds: 80));
    await t.tapAt(w.middle);
    await w.settle();
    expect(w.c.focusViewId, w.id);
  });

  testWidgets('the Focus view button opens it', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, data: modelData(folder, rackStl()));
    await w.pump();
    await w.tap(find.byTooltip('Focus view'));
    expect(w.c.focusViewId, w.id);
  });

  testWidgets('a size that keeps changing is drawn as a move, then in full', (t) async {
    final folder = ModelFolder(), fake = FakeRenderers();
    final w = ModelWorld(t, folder: folder, fake: fake, data: modelData(folder, rackStl()));
    await w.pump();
    await w.enter();
    final from = fake.last.drawn.length;
    for (final width in [1000.0, 900.0]) {
      t.view.physicalSize = Size(width, 800);
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(fake.last.drawn.skip(from).map((request) => request.moving), [true, true]);
    await w.settle();
    expect(fake.last.drawn.last.moving, isFalse);
    expect(fake.last.drawn.skip(from), hasLength(3));
  });

  testWidgets('a frame dropped for another asker is asked for again', (t) async {
    final folder = ModelFolder(), fake = FakeRenderers();
    final w = ModelWorld(t, folder: folder, fake: fake, data: modelData(folder, rackStl()));
    await w.pump();
    await w.select();
    final other = ModelDrawRequest(
      camera: ModelCamera(turn: ModelTurn.left, center: const (x: 0, y: 0, z: 0), span: 10, width: 5, height: 5),
      pixelRatio: 1,
    );
    fake.holdsDrawing = true;
    w.control.viewport.fit(ModelTurn.top);
    await t.pump();
    fake.holdsDrawing = false;
    unawaited(w.control.loader.renderer!.draw(other));
    await w.settle();
    expect(fake.last.drawn.where((request) => request.camera.turn == ModelTurn.top), hasLength(2));
  });

  testWidgets('the real renderer draws the file it reads, and makes the picture of a kept view', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, isReal: true, data: modelData(folder, rackStl()));
    await w.pump();
    await w.enter();
    await w.settle();
    expect(find.byKey(modelFrameKey), findsOneWidget);
    expect(w.control.viewport.image!.width, greaterThan(100));
    final old = w.saved.pictureBytes!;
    await w.key(LogicalKeyboardKey.digit5, character: '5');
    w.control.keepView();
    await w.settle();
    await w.settle();
    expect(w.saved.view!.turn, ModelTurn.top);
    expect(w.saved.pictureBytes, isNot(old));
    expect(ModelPicture.tryOf(w.saved.pictureBytes!), isNotNull);
  });

  testWidgets('where the renderer makes no picture, one is made from a frame', (t) async {
    final folder = ModelFolder(), fake = FakeRenderers()..failsPicture = true;
    final w = ModelWorld(t, folder: folder, fake: fake, data: modelData(folder, rackStl()));
    await w.pump();
    await w.enter();
    final old = w.saved.pictureBytes!;
    w.control.fitOnPage();
    w.control.setHidden(['1'], hidden: true);
    await w.settle();
    await w.settle();
    expect(w.saved.hidden, {'1'});
    expect(w.saved.pictureBytes, isNotNull);
    expect(w.saved.pictureBytes, isNot(old));
  });

  testWidgets('its label names it with its size, and it fits at 200 % text on a phone', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, size: const Size(320, 240), data: modelData(folder, rackStl()));
    final semantics = t.ensureSemantics();
    await w.pump(window: const Size(390, 780), textScale: 2, touch: true);
    expect(find.bySemanticsLabel(RegExp(r'3D model: rack\.stl, 450 x 600 x 180 mm')), findsOneWidget);
    // The canvas's own strip over Focus view is another's (the map's test skips it too).
    final errors = <String>[], old = FlutterError.onError;
    FlutterError.onError = (details) {
      final said = details.toString();
      if (!said.contains('noted_canvas/lib/src/page_canvas.dart')) errors.add(said);
    };
    await w.select();
    await w.enter();
    FlutterError.onError = old;
    expect(errors, isEmpty);
    expect(find.byKey(modelPanelKey), findsOneWidget);
    expect(t.getTopLeft(find.byKey(modelPanelKey)).dx, t.getTopLeft(w.surface).dx, reason: 'under the drawing');
    semantics.dispose();
  });
}
