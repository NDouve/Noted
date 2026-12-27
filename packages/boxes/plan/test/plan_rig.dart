// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/live_record.dart';
import 'package:noted_box_plan/src/ui/plan_keys.dart';
import 'package:noted_box_plan/src/ui/plan_look.dart';
import 'package:noted_box_plan/src/ui/plan_navigation.dart';
import 'package:noted_box_plan/src/ui/plan_preview.dart';
import 'package:noted_box_plan/src/ui/plan_viewport.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'plan_pages.dart';
import 'plan_test_support.dart';

export 'package:noted_box_plan/src/ui/live_record.dart' show LiveState;
export 'package:noted_box_plan/src/ui/plan_preview.dart';
export 'plan_pages.dart';

const PlanLook _look = PlanLook(
  background: Color(0xffffffff),
  text: Color(0xff000000),
  muted: Color(0xff666666),
  error: Color(0xffcc0000),
  accent: Color(0xff0000cc),
  accentSoft: Color(0xffddddff),
  grid: Color(0xffeeeeee),
  small: TextStyle(fontSize: 13, height: 1.4),
  scaler: TextScaler.noScaling,
);

/// A plan that is edited without any widget: 100 pixels to a meter, in a view
/// of 8 by 6 meters with the origin at its lower left.
final class PlanRig {
  /// With [raw] the page holds that text for the box, as from a file.
  PlanRig(PlanData data, {ValueListenable<bool>? pencilOnly, String? raw}) {
    const codec = PlanCodec();
    const bounds = Bounds(40, 40, 480, 360);
    final box = raw == null
        ? commitBox(createBox(codec, bounds), codec, data)
        : BoxRecord.create(
            id: '0123456789abcdef',
            typeId: codec.typeId,
            dataVersion: 1,
            bounds: bounds,
            data: RawJson.trusted(raw),
            snapshotText: '',
            rev: 'r1',
          );
    id = box.id;
    final registry = ModuleRegistry()..register(PlanModule(), isDefault: true);
    canvas = CanvasController(NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box), registry)
      ..enterFocusView(id);
    view.restart((center: const PlanPoint(4, 3), scale: 100));
    navigation = PlanNavigation(view, dragPans: (event) => plan.input.pans(event));
    plan = ActivePlan(
      boxId: id,
      codec: codec,
      data: codec.decode(box.data!.decode(), 1),
      view: view,
      navigation: navigation,
      canvas: canvas,
      pencilOnly: pencilOnly,
      onAnnounce: said.add,
      choosePage: pages.choose,
    )..look = _look;
    view.layout(const Size(800, 600), plan.scene.content);
    addTearDown(() {
      plan.dispose();
      canvas.dispose();
      view.dispose();
    });
  }

  late final String id;
  late final CanvasController canvas;
  late final ActivePlan plan;
  late final PlanNavigation navigation;
  final PlanViewController view = PlanViewController();

  final PlanPages pages = PlanPages();

  /// What assistive technology was told.
  final List<String> said = [];

  /// When the next event is.
  Duration now = const Duration(seconds: 1);
  int _pointer = 0;

  PlanMachine get input => plan.input;
  PlanData get data => plan.data;

  /// What the page holds.
  PlanData get saved => const PlanCodec().decode((canvas.page.node(id)! as BoxRecord).data!.decode(), 1);

  /// Whether the page takes an edit of the plan.
  LiveState get live => LiveRecord(const PlanCodec()).check(canvas, id, data);

  /// How many undo steps there are, which this undoes.
  int undoAll() {
    var steps = 0;
    while (canvas.canUndo && steps < 100) {
      canvas.undo();
      steps++;
    }
    return steps;
  }

  Offset at(num x, num y) => view.viewport.toScreen(PlanPoint(x.toDouble(), y.toDouble()));

  void wait(int milliseconds) => now += Duration(milliseconds: milliseconds);

  TestPointer pointer([PointerDeviceKind kind = PointerDeviceKind.mouse]) => TestPointer(++_pointer, kind);

  void down(TestPointer pointer, num x, num y, {int buttons = kPrimaryButton}) {
    wait(8);
    input.down(pointer.down(at(x, y), timeStamp: now, buttons: buttons));
  }

  void move(TestPointer pointer, num x, num y) {
    wait(8);
    input.move(pointer.move(at(x, y), timeStamp: now));
  }

  void up(TestPointer pointer) {
    wait(8);
    input.up(pointer.up(timeStamp: now));
  }

  void hover(num x, num y, {PointerDeviceKind kind = PointerDeviceKind.mouse}) {
    wait(8);
    input.hover(PointerHoverEvent(position: at(x, y), kind: kind, timeStamp: now));
  }

  /// A click or a tap, long after the last.
  void click(num x, num y, {PointerDeviceKind kind = PointerDeviceKind.mouse, int buttons = kPrimaryButton}) {
    wait(1000);
    final pointer = this.pointer(kind);
    down(pointer, x, y, buttons: buttons);
    up(pointer);
  }

  void tap(num x, num y) => click(x, y, kind: PointerDeviceKind.touch);

  void doubleClick(num x, num y) {
    click(x, y);
    wait(80);
    final again = pointer();
    down(again, x, y);
    up(again);
  }

  void drag((num, num) from, (num, num) to, {PointerDeviceKind kind = PointerDeviceKind.mouse}) {
    wait(1000);
    final pointer = this.pointer(kind);
    // A pan moves the plan under them.
    final a = at(from.$1, from.$2), b = at(to.$1, to.$2);
    down(pointer, from.$1, from.$2);
    for (final place in [(a + b) / 2, b]) {
      wait(8);
      input.move(pointer.move(place, timeStamp: now));
    }
    up(pointer);
  }

  KeyEventResult key(LogicalKeyboardKey key, {String? character, bool repeat = false}) {
    final physical = PhysicalKeyboardKey.keyA;
    wait(8);
    return planKey(
      plan,
      repeat
          ? KeyRepeatEvent(physicalKey: physical, logicalKey: key, character: character, timeStamp: now)
          : KeyDownEvent(physicalKey: physical, logicalKey: key, character: character, timeStamp: now),
    );
  }

  KeyEventResult keyUp(LogicalKeyboardKey key) {
    wait(8);
    return planKey(plan, KeyUpEvent(physicalKey: PhysicalKeyboardKey.keyA, logicalKey: key, timeStamp: now));
  }

  void type(String text) {
    for (final character in text.split('')) {
      input.type(character);
    }
  }

  /// Gives the page [data] for the box, as sync does.
  void outside(PlanData data) => canvas.applyExternal(
    canvas.page.replaceNode(
      commitBox(canvas.page.node(id)! as BoxRecord, const PlanCodec(), data, device: 'other', at: 1900000000000),
    ),
    save: false,
  );
}

/// Whether [data] has a wall between these points, either way round.
bool hasWall(PlanData data, num ax, num ay, num bx, num by) {
  bool near(PlanPoint point, num x, num y) => (point.x - x).abs() < 1e-6 && (point.y - y).abs() < 1e-6;
  return data.walls.any(
    (wall) => near(wall.a, ax, ay) && near(wall.b, bx, by) || near(wall.b, ax, ay) && near(wall.a, bx, by),
  );
}

/// The line that is previewed.
LinePreview lineOf(PlanRig rig) => rig.input.preview! as LinePreview;

/// A room of 4 by 3 meters at (1, 1), with a door, a chair and a bed.
final PlanData furnished = planOf(
  walls: rectangle(1, 1, 4, 3),
  openings: [door('d', 's', 0.5, 0.9)],
  symbols: [symbol('chair', 'chair', 'furniture', 2, 2.5), symbol('lamp', 'light', 'electrical', 4, 2.5)],
);
