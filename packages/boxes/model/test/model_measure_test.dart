// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Measuring: two clicks, the snap shown before them, and a list in the panel.

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/noted_box_model.dart';
import 'package:noted_box_model/src/ui/model_measure.dart';
import 'package:noted_core/noted_core.dart';

import 'model_ui_support.dart';

const ModelHit _corner = ModelHit(point: (x: 0, y: 0, z: 0), part: 0, triangle: 0, vertex: 0);
const ModelHit _other = ModelHit(point: (x: 30, y: 40, z: 0), part: 0, triangle: 1, vertex: 5);
const ModelHit _face = ModelHit(point: (x: 1, y: 2, z: 3), part: 0, triangle: 2);

Future<ModelWorld> _open(
  WidgetTester t, {
  FakeRenderers? fake,
  Map<String, Object?> more = const {},
  bool measuring = true,
}) async {
  final folder = ModelFolder();
  final w = ModelWorld(
    t,
    folder: folder,
    fake: fake,
    data: modelData(folder, partsStl(), more: more),
  );
  await w.pump(window: const Size(1100, 1500));
  await w.enter();
  if (measuring) await w.key(LogicalKeyboardKey.keyM, character: 'm');
  return w;
}

/// A click at [at] of the drawing that finds [hit].
Future<void> _click(ModelWorld w, ModelHit? hit, [Offset at = Offset.zero]) async {
  w.fake.hit = hit;
  await w.t.tapAt(w.middle + at);
  await w.t.pump(const Duration(milliseconds: 400));
  await w.settle();
}

/// What is painted over the frame.
Finder get _over => find.byWidgetPredicate(
  (widget) => widget is CustomPaint && '${widget.foregroundPainter.runtimeType}' == '_MeasurePainter',
);

void main() {
  testWidgets('two clicks add a measurement between what they hit, as one step, listed with its length', (t) async {
    final w = await _open(t);
    expect(w.control.measure.isOn, isTrue);
    await _click(w, _corner);
    expect(w.control.measure.first, _corner.point);
    expect(w.saved.measurements, isEmpty);
    await _click(w, _other, const Offset(40, 0));
    final made = w.saved.measurements.single;
    expect((made.a, made.b), (_corner.point, _other.point));
    expect(find.text('50 mm'), findsOneWidget);
    expect(w.control.measure.first, isNull);
    w.c.undo();
    await w.settle();
    expect(w.saved.measurements, isEmpty);
    expect(w.c.canUndo, isFalse);
  });

  testWidgets('the length follows the unit, and the file\'s unit', (t) async {
    final w = await _open(
      t,
      more: const {
        'units': 'in',
        'fileUnit': 'cm',
        'measurements': [
          {
            'id': 'one',
            'a': [0, 0, 0],
            'b': [2.54, 0, 0],
          },
        ],
      },
    );
    expect(find.text('1 in'), findsOneWidget);
    w.control.setUnits(ModelUnits.mm);
    await w.settle();
    expect(find.text('25.4 mm'), findsOneWidget);
  });

  testWidgets('a corner is looked for within 12 pixels, 24 for a finger, and shown before the click', (t) async {
    final w = await _open(t);
    w.fake.hit = _corner;
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(w.middle);
    await w.settle();
    expect(w.fake.last.picked.last.snapWithin, 12);
    expect(w.control.measure.hover?.vertex, 0);
    expect(w.control.measure.first, isNull);
    expect(
      _over,
      paints
        ..rect()
        ..rect(),
    );
    w.fake.hit = _face;
    await mouse.moveTo(w.middle + const Offset(5, 0));
    await w.settle();
    expect(
      _over,
      paints
        ..circle()
        ..circle(),
    );
    await t.tap(find.byKey(modelSurfaceKey), kind: PointerDeviceKind.touch);
    await w.settle();
    expect(w.fake.last.picked.last.snapWithin, 24);
  });

  testWidgets('a hidden part is never asked for, by hover, click, finger or keyboard', (t) async {
    final w = await _open(
      t,
      more: const {
        'hidden': ['1'],
      },
    );
    w.fake.hit = _corner;
    Set<String> last() => w.fake.last.picked.last.hidden;
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(w.middle);
    await w.settle();
    expect(w.fake.last.picked.last.snapWithin, 12);
    expect(last(), {'1'}, reason: 'hover');
    var asked = w.fake.last.picked.length;
    await _click(w, _corner);
    expect(w.fake.last.picked.length, greaterThan(asked), reason: 'click');
    expect(last(), {'1'}, reason: 'click');
    asked = w.fake.last.picked.length;
    await t.tap(find.byKey(modelSurfaceKey), kind: PointerDeviceKind.touch);
    await w.settle();
    expect(w.fake.last.picked.length, greaterThan(asked), reason: 'finger');
    expect(last(), {'1'}, reason: 'finger');
    asked = w.fake.last.picked.length;
    await w.key(LogicalKeyboardKey.enter);
    expect(w.fake.last.picked.length, greaterThan(asked), reason: 'keyboard');
    expect(last(), {'1'}, reason: 'keyboard');
  });

  testWidgets('a finger sees what it would take before it lifts', (t) async {
    final w = await _open(t);
    w.fake.hit = _corner;
    final finger = await t.startGesture(w.middle, kind: PointerDeviceKind.touch);
    await w.settle();
    expect(w.control.measure.hover?.vertex, 0);
    expect(w.fake.last.picked.single.snapWithin, 24);
    expect(w.control.measure.first, isNull, reason: 'not placed yet');
    expect(
      _over,
      paints
        ..rect()
        ..rect(),
    );
    await finger.up();
    await w.settle();
    expect(w.control.measure.first, _corner.point);
  });

  test('what was looked for on a file that was replaced is neither shown nor placed', () async {
    var file = 'old';
    final picks = <Completer<ModelHit?>>[], added = <String>[];
    final measure = ModelMeasure(
      pick: (at, within) => (picks..add(Completer())).last.future,
      file: () => file,
      add: (a, b, of) => added.add(of),
      onToggled: () {},
    )..toggle();
    addTearDown(measure.dispose);

    var click = measure.place(Offset.zero, PointerDeviceKind.mouse);
    await pumpEventQueue();
    file = 'new';
    picks.last.complete(_corner);
    await click;
    expect((measure.first, added.length), (null, 0), reason: 'a first point');

    file = 'old';
    click = measure.place(Offset.zero, PointerDeviceKind.mouse);
    await pumpEventQueue();
    picks.last.complete(_corner);
    await click;
    click = measure.place(Offset.zero, PointerDeviceKind.mouse);
    await pumpEventQueue();
    file = 'new';
    picks.last.complete(_other);
    await click;
    expect(added, isEmpty, reason: 'a second point');

    final hover = measure.hoverAt(Offset.zero, PointerDeviceKind.mouse);
    file = 'third';
    picks.last.complete(_face);
    await hover;
    expect(measure.hover, isNull, reason: 'a hover');
  });

  testWidgets('one place is looked for at a time, and only the last of those asked meanwhile', (t) async {
    final w = await _open(t);
    w.fake.holdsPicking = true;
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    for (var i = 0; i < 5; i++) {
      await mouse.moveTo(w.middle + Offset(i * 10, 0));
      await t.pump();
    }
    expect(w.fake.picks, hasLength(1));
    w.fake.picks.first.complete(null);
    await w.settle();
    expect(w.fake.picks, hasLength(2));
    final last = w.fake.last.picked.last;
    expect(last.x, closeTo(t.getSize(w.surface).width / 2 + 40, 1));
  });

  testWidgets('turning between the clicks works, and a drag places no point', (t) async {
    final w = await _open(t);
    await _click(w, _corner);
    final turn = w.control.viewport.camera!.turn;
    w.fake.hit = _other;
    await w.drag(const Offset(80, 0));
    expect(w.control.viewport.camera!.turn, isNot(turn));
    expect(w.control.measure.first, _corner.point);
    expect(w.saved.measurements, isEmpty);
    await _click(w, _other);
    expect(w.saved.measurements, hasLength(1));
  });

  // Where a place was last looked for, from the drawing's middle.
  Offset looked(ModelWorld w) {
    final camera = w.control.viewport.camera!, asked = w.fake.last.picked.last;
    return Offset(asked.x - camera.width / 2, asked.y - camera.height / 2);
  }

  Future<TestGesture> finger(ModelWorld w, Offset at) =>
      w.t.startGesture(w.middle + at, kind: PointerDeviceKind.touch);

  Future<void> pen(ModelWorld w, ModelHit hit, Offset at) async {
    w.fake.hit = hit;
    await w.t.tapAt(w.middle + at, kind: PointerDeviceKind.stylus);
    await w.t.pump(const Duration(milliseconds: 400));
    await w.settle();
  }

  testWidgets('a resting palm places nothing, the pen does, and a finger works again after both', (t) async {
    final w = await _open(t);
    final palm = await finger(w, const Offset(-100, 80));
    await pen(w, _corner, const Offset(40, 0));
    expect(w.control.measure.first, _corner.point);
    await palm.up();
    await w.settle();
    expect(looked(w), const Offset(40, 0), reason: 'the palm was not looked at when it lifted');
    expect(w.saved.measurements, isEmpty);
    await _click(w, _other, const Offset(-40, 0));
    expect(w.saved.measurements, hasLength(1), reason: 'a finger, afterwards');
  });

  testWidgets('a finger that comes down while the pen is does nothing', (t) async {
    final w = await _open(t);
    w.fake.hit = _corner;
    final stylus = await t.startGesture(w.middle + const Offset(40, 0), kind: PointerDeviceKind.stylus);
    final palm = await finger(w, const Offset(-100, 80));
    final other = await finger(w, const Offset(100, 80));
    await palm.up();
    await w.settle();
    expect(w.control.measure.first, isNull);
    await other.up();
    await stylus.up();
    await w.settle();
    expect(w.control.measure.first, _corner.point);
    expect(looked(w), const Offset(40, 0));
    expect(w.saved.measurements, isEmpty);
  });

  testWidgets('the pen takes turning over from resting fingers, which then move nothing', (t) async {
    final w = await _open(t, measuring: false);
    final first = await finger(w, const Offset(-100, 80));
    final second = await finger(w, const Offset(100, 80));
    final stylus = await t.startGesture(w.middle, kind: PointerDeviceKind.stylus);
    final before = w.control.viewport.camera!;
    await first.moveBy(const Offset(-60, 0));
    await second.moveBy(const Offset(60, 0));
    expect(w.control.viewport.camera, before, reason: 'no pinch');
    await stylus.moveBy(const Offset(60, 0));
    await stylus.moveBy(const Offset(20, 0));
    final turned = w.control.viewport.camera!;
    expect(turned.turn, isNot(before.turn));
    expect(turned.span, before.span);
    await stylus.up();
    await first.moveBy(const Offset(0, -60));
    expect(w.control.viewport.camera, turned);
    // Also while the hand still rests.
    await w.drag(const Offset(0, 60), kind: PointerDeviceKind.touch);
    expect(w.control.viewport.camera!.turn, isNot(turned.turn), reason: 'a finger, afterwards');
    await first.up();
    await second.up();
  });

  testWidgets('Escape drops the first point, then the tool', (t) async {
    final w = await _open(t);
    await _click(w, _corner);
    await w.key(LogicalKeyboardKey.escape);
    expect((w.control.measure.isOn, w.control.measure.first), (true, null));
    await w.key(LogicalKeyboardKey.escape);
    expect(w.control.measure.isOn, isFalse);
    expect(w.c.focusViewId, w.id);
    await _click(w, _corner);
    await _click(w, _other);
    expect(w.saved.measurements, isEmpty);
  });

  testWidgets('by keyboard: M takes the tool, Enter places the middle of the view', (t) async {
    final w = await _open(t);
    w.fake.hit = _corner;
    await w.key(LogicalKeyboardKey.enter);
    expect(w.control.measure.first, _corner.point);
    final size = t.getSize(w.surface);
    expect((w.fake.last.picked.last.x, w.fake.last.picked.last.y), (size.width / 2, size.height / 2));
    w.fake.hit = _other;
    await w.key(LogicalKeyboardKey.arrowLeft);
    expect(w.control.measure.hover, isNotNull, reason: 'shown before it is taken');
    await w.key(LogicalKeyboardKey.enter);
    expect(w.saved.measurements, hasLength(1));
    await w.key(LogicalKeyboardKey.keyM, character: 'm');
    expect(w.control.measure.isOn, isFalse);
  });

  testWidgets('a measurement is removed in the panel, and a hidden part keeps it', (t) async {
    final w = await _open(t);
    await _click(w, _corner);
    await _click(w, _other);
    w.control.setHidden(['0'], hidden: true);
    await w.settle();
    expect(w.saved.measurements, hasLength(1));
    await w.tap(find.byTooltip('Remove measurement 1'));
    expect(w.saved.measurements, isEmpty);
    w.c.undo();
    await w.settle();
    expect(w.saved.measurements, hasLength(1));
  });

  testWidgets('two clicks on one point measure nothing', (t) async {
    final w = await _open(t);
    await _click(w, _corner);
    await _click(w, _corner, const Offset(40, 0));
    expect(w.saved.measurements, isEmpty);
    expect(w.control.measure.first, _corner.point);
  });

  testWidgets('a model that holds all the measurements it can says so', (t) async {
    final w = await _open(
      t,
      more: {
        'measurements': [
          for (var i = 0; i < 200; i++)
            {
              'id': 'm$i',
              'a': [0, 0, 0],
              'b': [1, 0, 0],
            },
        ],
      },
    );
    await _click(w, _corner);
    await _click(w, _other, const Offset(40, 0));
    expect(w.saved.measurements, hasLength(200));
    expect(find.text('A model holds 200 measurements.'), findsOneWidget);
  });

  Future<void> replace(ModelWorld w) async {
    final other = modelData(w.folder, rackStl(), name: 'other.stl');
    w.c.applyExternal(w.c.page.replaceNode(commitBox(w.record, w.module.codec, other)), save: false);
    await w.settle();
  }

  testWidgets('a point on a file that was replaced is not used on the new one', (t) async {
    final w = await _open(t);
    await _click(w, _corner);
    await replace(w);
    expect(w.control.measure.first, isNull);
    await _click(w, _other, const Offset(40, 0));
    expect(w.saved.measurements, isEmpty);
    expect(w.control.measure.first, _other.point);
  });

  testWidgets('a measurement that waits behind a picture is dropped when the file is replaced', (t) async {
    final fake = FakeRenderers();
    final w = await _open(t, fake: fake);
    fake.holdsPictures = true;
    w.control.setHidden(['1'], hidden: true);
    await w.settle();
    await _click(w, _corner);
    await _click(w, _other, const Offset(40, 0));
    expect(w.saved.measurements, isEmpty, reason: 'it waits its turn');
    await replace(w);
    w.c.commitOpenEditors();
    await w.settle();
    expect(w.saved.measurements, isEmpty);
    expect(w.folder.notices, contains('A change to a model was dropped: its file was replaced.'));
  });

  testWidgets('the command takes the tool in Focus view only, and leaving puts it away', (t) async {
    final w = await _open(t, measuring: false);
    final command = w.canvas.currentState!.commands[ModelCommandIds.measure]!;
    expect((command.enabled, command.checked), (true, false));
    command.run();
    await w.settle();
    expect((command.checked, w.control.measure.isOn), (true, true));
    await w.leave();
    expect((command.enabled, w.control.measure.isOn), (false, false));
  });

  testWidgets('a read-only page shows measurements and takes no tool', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, data: modelData(folder, partsStl()));
    w.c.readOnly = true;
    await w.pump(window: const Size(1100, 1500));
    await w.enter();
    expect(w.canvas.currentState!.commands[ModelCommandIds.measure]!.enabled, isFalse);
    await w.key(LogicalKeyboardKey.keyM, character: 'm');
    expect(w.control.measure.isOn, isFalse);
  });

  testWidgets('the selected box on the page draws them; a deselected one shows the picture', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(
      t,
      folder: folder,
      data: modelData(
        folder,
        partsStl(),
        more: const {
          'measurements': [
            {
              'id': 'one',
              'a': [0, 0, 0],
              'b': [40, 0, 0],
            },
          ],
        },
      ),
    );
    await w.pump();
    expect(_over, findsNothing);
    await w.select();
    expect(
      _over,
      paints
        ..line()
        ..line()
        ..circle()
        ..circle()
        ..circle()
        ..circle()
        ..rrect(),
    );
    await w.deselect();
    expect(_over, findsNothing);
  });

  testWidgets('with corners at both ends the length is between the stored corners', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, data: modelData(folder, rackStl()), isReal: true);
    await w.pump(window: const Size(1100, 900));
    await w.enter();
    await w.key(LogicalKeyboardKey.digit5, character: '5');
    await w.key(LogicalKeyboardKey.keyM, character: 'm');
    final camera = w.control.viewport.camera!, start = t.getTopLeft(w.surface);
    for (final (corner, off) in [
      ((x: 0.0, y: 0.0, z: 180.0), const Offset(5, -4)),
      ((x: 450.0, y: 600.0, z: 180.0), const Offset(-6, 3)),
    ]) {
      final at = camera.toScreen(corner);
      await t.tapAt(start + Offset(at.x, at.y) + off);
      await t.pump(const Duration(milliseconds: 400));
      await w.settle();
    }
    final made = w.saved.measurements.single;
    expect((made.a, made.b), ((x: 0.0, y: 0.0, z: 180.0), (x: 450.0, y: 600.0, z: 180.0)));
    expect(find.text('750 mm'), findsOneWidget);
  });
}
