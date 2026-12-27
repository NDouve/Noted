// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Focus view: the moves, the keys, the panel and the commands. Nothing is saved
// by looking.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/noted_box_model.dart';
import 'package:noted_box_model/src/ui/model_viewport.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'model_ui_support.dart';

Future<ModelWorld> _open(
  WidgetTester t, {
  FakeRenderers? fake,
  Map<String, Object?> more = const {},
  Size window = const Size(1100, 800),
}) async {
  final folder = ModelFolder();
  final w = ModelWorld(
    t,
    folder: folder,
    fake: fake,
    data: modelData(folder, partsStl(), name: 'box.stl', more: more),
  );
  await w.pump(window: window);
  await w.enter();
  return w;
}

/// Scrolls the panel until [finder] is built.
Future<void> _scroll(WidgetTester t, ModelWorld w, Finder finder) async {
  await t.scrollUntilVisible(
    finder,
    120,
    scrollable: find.descendant(of: find.byKey(modelPanelKey), matching: find.byType(Scrollable)).first,
  );
  await w.settle();
}

ModelCamera _camera(ModelWorld w) => w.control.viewport.camera!;

void _close(ModelPoint a, ModelPoint b) {
  expect(a.x, closeTo(b.x, 1e-6));
  expect(a.y, closeTo(b.y, 1e-6));
  expect(a.z, closeTo(b.z, 1e-6));
}

void main() {
  testWidgets('a left drag turns about the up axis, which stays upright', (t) async {
    final w = await _open(t);
    final before = _camera(w);
    await w.drag(const Offset(90, 0));
    expect(_camera(w).turn, isNot(before.turn));
    expect(_camera(w).turn.toRight.z, closeTo(0, 1e-9));
    expect(_camera(w).center, before.center);
  });

  testWidgets('the middle button and Shift pan', (t) async {
    final w = await _open(t);
    for (final shift in [false, true]) {
      final before = _camera(w);
      if (shift) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await w.drag(const Offset(40, 30), buttons: shift ? kPrimaryButton : kMiddleMouseButton);
      if (shift) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      final after = _camera(w);
      expect(after.turn, before.turn);
      expect(after.center, isNot(before.center));
      // What was in the middle moved with the pointer.
      final moved = after.toScreen(before.center);
      expect(moved.x - after.width / 2, closeTo(40, 1e-6));
      expect(moved.y - after.height / 2, closeTo(30, 1e-6));
    }
  });

  testWidgets('the wheel zooms to the pointer', (t) async {
    final w = await _open(t);
    final before = _camera(w), at = const Offset(60, 40);
    final point = before.toModel(at.dx, at.dy);
    await t.sendEventToBinding(
      PointerScrollEvent(position: t.getTopLeft(w.surface) + at, scrollDelta: const Offset(0, -200)),
    );
    await w.settle();
    final after = _camera(w);
    expect(after.span, lessThan(before.span));
    final now = after.toScreen(point);
    expect(now.x, closeTo(at.dx, 1e-6));
    expect(now.y, closeTo(at.dy, 1e-6));
  });

  testWidgets('a trackpad pans and zooms', (t) async {
    final w = await _open(t);
    final before = _camera(w);
    final gesture = await t.createGesture(kind: PointerDeviceKind.trackpad);
    await gesture.panZoomStart(w.middle);
    await gesture.panZoomUpdate(w.middle, pan: const Offset(20, 0), scale: 2);
    await gesture.panZoomEnd();
    await w.settle();
    expect(_camera(w).span, closeTo(before.span / 2, 1e-6));
    expect(_camera(w).center, isNot(before.center));
  });

  testWidgets('one finger turns; two pan and pinch', (t) async {
    final w = await _open(t);
    var before = _camera(w);
    await w.drag(const Offset(80, 0), kind: PointerDeviceKind.touch);
    expect(_camera(w).turn, isNot(before.turn));
    before = _camera(w);
    final a = await t.startGesture(w.middle - const Offset(20, 0), pointer: 7);
    final b = await t.startGesture(w.middle + const Offset(20, 0), pointer: 8);
    await a.moveBy(const Offset(-20, 0));
    await b.moveBy(const Offset(20, 0));
    await a.up();
    await b.up();
    await w.settle();
    expect(_camera(w).turn, before.turn);
    expect(_camera(w).span, closeTo(before.span / 2, 1e-6));
  });

  testWidgets('a double click centers what is there', (t) async {
    final fake = FakeRenderers()..hit = const ModelHit(point: (x: 5, y: 6, z: 7), part: 0);
    final w = await _open(t, fake: fake);
    await t.tapAt(w.middle + const Offset(30, 10));
    await t.pump(const Duration(milliseconds: 80));
    await t.tapAt(w.middle + const Offset(30, 10));
    await w.settle();
    expect(_camera(w).center, (x: 5.0, y: 6.0, z: 7.0));
    expect(fake.last.picked, hasLength(1));
  });

  testWidgets('arrows turn, Shift with them pans, plus and minus zoom, Home fits, numbers look from a side', (t) async {
    final w = await _open(t);
    final start = _camera(w);
    await w.key(LogicalKeyboardKey.arrowLeft);
    expect(_camera(w).turn, isNot(start.turn));
    final turned = _camera(w);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await w.key(LogicalKeyboardKey.arrowRight);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(_camera(w).turn, turned.turn);
    expect(_camera(w).center, isNot(turned.center));
    await w.key(LogicalKeyboardKey.equal, character: '+');
    expect(_camera(w).span, closeTo(turned.span / 1.25, 1e-6));
    await w.key(LogicalKeyboardKey.minus, character: '-');
    expect(_camera(w).span, closeTo(turned.span, 1e-6));
    for (final (i, turn) in [
      ModelTurn.front,
      ModelTurn.back,
      ModelTurn.left,
      ModelTurn.right,
      ModelTurn.top,
      ModelTurn.bottom,
      ModelTurn.corner,
    ].indexed) {
      await w.key(LogicalKeyboardKey.digit1, character: '${i + 1}');
      expect(_camera(w).turn, turn, reason: '${i + 1}');
    }
    await w.key(LogicalKeyboardKey.equal, character: '+');
    await w.key(LogicalKeyboardKey.home);
    _close(_camera(w).center, FakeWorker.bounds.center);
    expect(_camera(w).span, closeTo(start.span, 1e-6));
  });

  testWidgets('the drawing has the keyboard with a visible ring, and Tab gets out', (t) async {
    final w = await _open(t);
    expect(w.state().surfaceFocus.hasPrimaryFocus, isTrue);
    await w.key(LogicalKeyboardKey.arrowLeft);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).border?.top.width == 2,
      ),
      findsWidgets,
    );
    await w.key(LogicalKeyboardKey.tab);
    expect(w.state().surfaceFocus.hasPrimaryFocus, isFalse);
  });

  testWidgets('looking saves nothing, and the view left in Focus view is there again', (t) async {
    final w = await _open(t);
    final record = w.record;
    await w.drag(const Offset(90, 40));
    await w.key(LogicalKeyboardKey.equal, character: '+');
    final left = _camera(w);
    await w.leave();
    await w.deselect();
    await w.select();
    expect(_camera(w).turn, ModelTurn.corner, reason: 'the page shows its own view');
    await w.enter();
    expect(_camera(w).turn, left.turn);
    expect(_camera(w).span, closeTo(left.span, 1e-6));
    expect(identical(w.record, record), isTrue);
    expect(w.c.canUndo, isFalse);
  });

  testWidgets('a box with a kept view shows it on the page', (t) async {
    final view = ModelView.tryOf(turn: ModelTurn.top, center: (x: 1, y: 2, z: 3), span: 77)!;
    final folder = ModelFolder();
    final w = ModelWorld(
      t,
      folder: folder,
      data: modelData(folder, partsStl(), more: {'view': view.toJson()}),
    );
    await w.pump();
    await w.select();
    expect((_camera(w).turn, _camera(w).center, _camera(w).span), (ModelTurn.top, view.center, 77));
  });

  testWidgets('the panel gives the sizes, and what is shown when parts are hidden, in mm or inches', (t) async {
    final w = await _open(t);
    for (final line in ['Width 40 mm', 'Depth 30 mm', 'Height 15 mm', '2 parts']) {
      expect(find.text(line), findsOneWidget, reason: line);
    }
    expect(find.textContaining('Shown:').hitTestable(), findsNothing);
    await _scroll(t, w, find.byTooltip('Hide Lid'));
    await w.tap(find.byTooltip('Hide Lid'));
    expect(w.saved.hidden, {'1'});
    await _scroll(t, w, find.text('24 triangles'));
    await t.drag(find.byKey(modelPanelKey), const Offset(0, 2000));
    await w.settle();
    expect(find.text('Shown: 40 x 30 x 10 mm'), findsOneWidget);
    await w.tap(find.widgetWithText(ChoiceChip, 'in'));
    expect(w.saved.units, ModelUnits.inch);
    await t.drag(find.byKey(modelPanelKey), const Offset(0, 2000));
    await w.settle();
    expect(find.text('Width 1.575 in'), findsOneWidget);
    await _scroll(t, w, find.text('Show all'));
    await w.tap(find.text('Show all'));
    expect(w.saved.hidden, isEmpty);
    expect(find.textContaining('Shown:').hitTestable(), findsNothing);
  });

  testWidgets('Only this hides the others as one step', (t) async {
    final w = await _open(
      t,
      more: const {
        'hidden': ['1'],
      },
    );
    await _scroll(t, w, find.byTooltip('Show only Lid'));
    await w.tap(find.byTooltip('Show only Lid'));
    expect(w.saved.hidden, {'0'});
    w.c.undo();
    await w.settle();
    expect(w.saved.hidden, {'1'});
    expect(w.c.canUndo, isFalse);
  });

  testWidgets('the panel sets an STL\'s unit, the background and the title', (t) async {
    final w = await _open(t);
    await w.tap(find.byType(DropdownButton<ModelFileUnit>));
    await w.tap(find.text('Inches').last);
    expect(w.saved.fileUnit, ModelFileUnit.inch);
    await w.tap(find.widgetWithText(ChoiceChip, 'Dark'));
    expect(w.saved.background, ModelBackground.dark);
    expect(
      t
          .widgetList<ColoredBox>(find.descendant(of: w.surface, matching: find.byType(ColoredBox)))
          .map((box) => box.color),
      contains(DesignColors.dark.surface),
    );
    await w.tap(find.widgetWithText(ChoiceChip, 'Theme'));
    expect(w.saved.background, isNull);
    await t.drag(find.byKey(modelPanelKey), const Offset(0, 2000));
    await w.settle();
    await t.enterText(find.byType(TextField), 'Bracket');
    await w.settle();
    expect(w.saved.title, isEmpty);
    w.c.commitOpenEditors();
    await w.settle();
    expect(w.saved.title, 'Bracket');
  });

  testWidgets('a title typed into a field that was never rebuilt is kept', (t) async {
    final w = await _open(t);
    w.module.panel.toggle();
    await w.settle();
    w.module.panel.toggle();
    await t.pump();
    await t.enterText(find.byType(TextField), 'Bracket');
    w.c.commitOpenEditors();
    await w.settle();
    expect(w.saved.title, 'Bracket');
  });

  testWidgets('a view saved without its picture is not Kept: keeping it again makes one', (t) async {
    final view = ModelView.tryOf(turn: ModelTurn.top, center: (x: 20, y: 15, z: 5), span: 50)!;
    final folder = ModelFolder();
    final w = ModelWorld(
      t,
      folder: folder,
      data: modelData(folder, partsStl(), more: {'view': view.toJson(), 'picture': null}),
    );
    await w.pump(window: const Size(1100, 1500));
    await w.select();
    expect(find.text('Keep this view'), findsOneWidget, reason: 'on the page');
    await w.enter();
    final button = find.descendant(of: find.byKey(modelPanelKey), matching: find.text('Keep this view'));
    expect(button, findsOneWidget);
    expect(find.text('Kept'), findsNothing);
    await w.tap(button);
    expect(w.saved.picture, isNotNull);
    expect(w.saved.view!.span, view.span);
    expect(find.text('Kept'), findsOneWidget);
  });

  testWidgets('a 3MF has no file unit to choose', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(
      t,
      folder: folder,
      data: modelData(folder, plainThreeMf(rack), name: 'rack.3mf'),
    );
    await w.pump();
    await w.enter();
    expect(find.byType(DropdownButton<ModelFileUnit>), findsNothing);
  });

  testWidgets('the panel says what was left out in plain words', (t) async {
    final fake = FakeRenderers()
      ..skipped = 3
      ..notes = [ModelNote.support, ModelNote.settings, ModelNote.trailing, 'from-later']
      ..isComplete = false;
    final w = await _open(t, fake: fake);
    await _scroll(t, w, find.text('3 triangles without an area left out.'));
    for (final line in [
      'Supports are left out.',
      'The slicer\'s settings can\'t be read, so supports may be shown.',
      'The file has extra bytes after the last triangle.',
      '3 triangles without an area left out.',
      'Some surfaces aren\'t drawn',
    ]) {
      expect(find.text(line), findsOneWidget, reason: line);
    }
    expect(find.textContaining('from-later'), findsNothing);
  });

  testWidgets('a stored value that can\'t be used can be deleted', (t) async {
    final w = await _open(t, more: const {'hidden': 'all'});
    await w.tap(find.text('Delete'));
    expect(w.saved.json.containsKey('hidden'), isFalse);
  });

  testWidgets('Keep this view and Fit on the page save the view and a picture', (t) async {
    final w = await _open(t);
    await w.key(LogicalKeyboardKey.digit5, character: '5');
    final old = w.saved.pictureBytes;
    await w.tap(find.text('Keep this view'));
    expect(w.saved.view!.turn, ModelTurn.top);
    expect(w.saved.pictureBytes, isNot(old));
    final kept = w.saved.pictureBytes;
    await w.tap(find.text('Fit on the page'));
    expect(w.saved.view, isNull);
    expect(w.saved.pictureBytes, isNot(kept));
  });

  testWidgets('the panel closes, and opens from the line under the drawing', (t) async {
    final w = await _open(t);
    await w.tap(find.byTooltip('Close the panel'));
    expect(find.byKey(modelPanelKey), findsNothing);
    await w.tap(find.descendant(of: find.byType(ModelDrawing), matching: find.byTooltip('Panel')));
    expect(find.byKey(modelPanelKey), findsOneWidget);
    expect(t.getTopLeft(find.byKey(modelPanelKey)).dx, greaterThan(t.getTopLeft(w.surface).dx), reason: 'beside');
  });

  for (final style in ToolbarStyle.values) {
    testWidgets('the commands are in the toolbar only in Focus view, ${style.value}', (t) async {
      final folder = ModelFolder();
      final w = ModelWorld(
        t,
        folder: folder,
        data: modelData(folder, partsStl()),
        toolbar: style,
        pick: () async => null,
      );
      await w.pump(window: const Size(1600, 900));
      final tab = find.byKey(
        style == ToolbarStyle.tabs ? CommandToolbar.tabKey('model') : CommandToolbar.sectionKey('model'),
      );
      await w.select();
      expect(tab, findsNothing);
      final commands = w.canvas.currentState!.commands;
      expect(commands[ModelCommandIds.fit]!.enabled, isFalse);
      await w.enter();
      expect(tab, findsOneWidget);
      for (final id in ModelCommandIds.toolbar.expand((group) => group)) {
        expect(commands[id], isNotNull, reason: id);
      }
      expect(commands[ModelCommandIds.fit]!.enabled, isTrue);
      expect(commands[ModelCommandIds.fitOnPage]!.enabled, isFalse, reason: 'no view is kept');
      commands[ModelCommandIds.side('top')]!.run();
      await w.settle();
      expect(_camera(w).turn, ModelTurn.top);
      commands[ModelCommandIds.keepView]!.run();
      await w.settle();
      expect(w.saved.view!.turn, ModelTurn.top);
      expect(commands[ModelCommandIds.fitOnPage]!.enabled, isTrue);
      commands[ModelCommandIds.unitsOf(ModelUnits.inch)]!.run();
      expect(w.saved.units, ModelUnits.inch);
      await w.leave();
      expect(tab, findsNothing);
    });
  }

  test('the toolbar has every command of a box in Focus view, and Insert', () {
    expect(modelTools, ModelCommandIds.toolbar);
    for (final insert in [
      tabbedToolbarLayout.tabs.firstWhere((tab) => tab.id == 'insert').groups,
      contextualToolbarLayout.sections.firstWhere((section) => section.id == 'insert').groups,
    ]) {
      expect(insert.expand((g) => g), contains(ModelCommandIds.insert));
    }
  });

  test('a turn keeps its length', () {
    var turn = ModelTurn.corner;
    for (var i = 0; i < 1000; i++) {
      turn = turnedBy(turn, 0.3, -0.2);
    }
    expect(turn.x * turn.x + turn.y * turn.y + turn.z * turn.z + turn.w * turn.w, closeTo(1, 1e-12));
  });
}
