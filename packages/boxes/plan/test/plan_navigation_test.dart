// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'plan_test_support.dart';
import 'plan_ui_support.dart';

/// Each way to pan and zoom, with pointers on a real page in Focus view.
void main() {
  final plan = planOf(walls: rectangle(0, 0, 8, 5));

  Future<PlanWorld> focused(WidgetTester t, [PlanData? data]) async {
    final w = PlanWorld(t, data ?? plan);
    await w.pump();
    await w.enter();
    return w;
  }

  /// [change] leaves the point of the plan at [from] at [to].
  Future<void> expectKept(PlanWorld w, Offset from, Offset to, Future<void> Function() change) async {
    final point = w.under(from), before = w.viewport;
    await change();
    await w.settle();
    expect(w.viewport, isNot(before));
    expectPoint(w.under(to), point.x, point.y, 1e-6);
  }

  Offset off(PlanWorld w) => w.middle + const Offset(120, -70);

  testWidgets('the wheel zooms at the pointer', (t) async {
    final w = await focused(t);
    final scale = w.viewport.scale;
    await expectKept(w, off(w), off(w), () => w.wheel(off(w), -150));
    expect(w.viewport.scale, closeTo(scale * 1.6487, 0.01));
    await expectKept(w, off(w), off(w), () => w.wheel(off(w), 150));
    expect(w.viewport.scale, closeTo(scale, 0.01));
  });

  testWidgets('a trackpad that sends wheel events pans, and zooms with Ctrl', (t) async {
    final w = await focused(t);
    final scale = w.viewport.scale;
    await expectKept(
      w,
      off(w),
      off(w) - const Offset(0, 40),
      () => w.wheel(off(w), 40, kind: PointerDeviceKind.trackpad),
    );
    expect(w.viewport.scale, scale);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await expectKept(w, off(w), off(w), () => w.wheel(off(w), -90, kind: PointerDeviceKind.trackpad));
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(w.viewport.scale, greaterThan(scale));
  });

  testWidgets('a trackpad pans and pinches, and the canvas doesn\'t', (t) async {
    final w = await focused(t);
    final from = off(w), scale = w.viewport.scale;
    final pad = await t.createGesture(kind: PointerDeviceKind.trackpad, pointer: 77);
    await expectKept(w, from, from + const Offset(30, 20), () async {
      await pad.panZoomStart(from);
      expect(TrackpadClaims.isClaimed(77), isTrue);
      await pad.panZoomUpdate(from, pan: const Offset(10, 10));
      await pad.panZoomUpdate(from, pan: const Offset(30, 20), scale: 1.5);
    });
    expect(w.viewport.scale, closeTo(scale * 1.5, 1e-6));
    // Back to where it began: the scale is the gesture's, not a sum of steps.
    await pad.panZoomUpdate(from, pan: const Offset(30, 20));
    await w.settle();
    expect(w.viewport.scale, closeTo(scale, 1e-6));
    await pad.panZoomEnd();
    expect(TrackpadClaims.isClaimed(77), isFalse);
  });

  testWidgets('a drag with the middle button pans', (t) async {
    final w = await focused(t);
    await expectKept(
      w,
      off(w),
      off(w) + const Offset(-60, 35),
      () => t.dragFrom(off(w), const Offset(-60, 35), kind: PointerDeviceKind.mouse, buttons: kMiddleMouseButton),
    );
  });

  testWidgets('Space and a drag pan, and a drag alone doesn\'t', (t) async {
    final w = await focused(t);
    final before = w.viewport;
    await t.dragFrom(off(w), const Offset(50, 25), kind: PointerDeviceKind.mouse);
    await w.settle();
    expect(w.viewport, before);
    await t.sendKeyDownEvent(LogicalKeyboardKey.space);
    await t.pump();
    MouseCursor cursor() =>
        t.widget<MouseRegion>(find.ancestor(of: w.surface, matching: find.byType(MouseRegion)).first).cursor;
    expect(cursor(), SystemMouseCursors.grab);
    await expectKept(
      w,
      off(w),
      off(w) + const Offset(50, 25),
      () => t.dragFrom(off(w), const Offset(50, 25), kind: PointerDeviceKind.mouse),
    );
    await t.sendKeyUpEvent(LogicalKeyboardKey.space);
    await t.pump();
    expect(cursor(), MouseCursor.defer);
  });

  testWidgets('two fingers pan and zoom about their middle', (t) async {
    final w = await focused(t);
    final middle = off(w), scale = w.viewport.scale;
    final one = await t.startGesture(middle - const Offset(50, 0), pointer: 11);
    final before = w.viewport;
    await one.moveBy(const Offset(-10, 0));
    expect(w.viewport, before, reason: 'one finger is a tool\'s');
    final two = await t.startGesture(middle + const Offset(60, 0), pointer: 12);
    await expectKept(w, middle, middle + const Offset(0, 30), () async {
      await one.moveTo(middle + const Offset(-120, 30));
      await two.moveTo(middle + const Offset(120, 30));
    });
    expect(w.viewport.scale, closeTo(scale * 2, 1e-6));

    // The finger that is left does nothing more, until it is down again.
    await two.up();
    final after = w.viewport;
    await one.moveBy(const Offset(40, 40));
    await w.settle();
    expect(w.viewport, after);
    await one.up();
    expect(t.takeException(), isNull);
  });

  testWidgets('a third finger that takes over doesn\'t make the plan jump', (t) async {
    final w = await focused(t);
    final at = off(w);
    final one = await t.startGesture(at, pointer: 11);
    final two = await t.startGesture(at + const Offset(100, 0), pointer: 12);
    final three = await t.startGesture(at + const Offset(0, 150), pointer: 13);
    await two.moveBy(const Offset(1, 0));
    await one.up();
    await w.settle();
    final before = w.viewport;
    await three.moveBy(const Offset(0, 1));
    await w.settle();
    expect(w.viewport, isNot(before));
    expect(w.viewport.scale, closeTo(before.scale, before.scale * 0.02));
    expect((w.viewport.center - before.center).length * before.scale, lessThan(3));
    await two.up();
    await three.up();
  });

  testWidgets('leaving with a finger down doesn\'t hold the next pinch up', (t) async {
    final w = await focused(t);
    final one = await t.startGesture(off(w), pointer: 11);
    w.c.leaveFocusView();
    await w.settle();
    await w.enter();
    final before = w.viewport;
    await one.moveBy(const Offset(30, 30));
    final next = await t.startGesture(w.middle, pointer: 12);
    await next.moveBy(const Offset(30, 30));
    await w.settle();
    expect(w.viewport, before, reason: 'one finger on this view');
    await one.up();
    await next.up();
  });

  testWidgets('the scale stays from 5 to 5,000 pixels a meter', (t) async {
    final w = await focused(t);
    for (var i = 0; i < 6; i++) {
      await w.wheel(off(w), 1500);
    }
    expect(w.viewport.scale, 5);
    await expectKept(w, off(w), off(w), () async {
      for (var i = 0; i < 6; i++) {
        await w.wheel(off(w), -1500);
      }
    });
    expect(w.viewport.scale, 5000);
  });

  testWidgets('a large plan can be zoomed out to be whole', (t) async {
    final w = await focused(t, planOf(walls: [wall('w', 0, 0, 5000, 0)]));
    final fitted = w.viewport.scale;
    expect(fitted, lessThan(1));
    await w.wheel(w.middle, -1500);
    await w.wheel(w.middle, 3000);
    expect(w.viewport.scale, fitted);
  });

  testWidgets('Fit shows the whole plan again', (t) async {
    final w = await focused(t);
    final fitted = w.viewport;
    await w.wheel(off(w), -500);
    expect(w.viewport, isNot(fitted));
    await w.click(t.getCenter(find.byKey(planFitButtonKey)));
    expect(w.viewport, fitted);
  });

  testWidgets('the place is kept for the session and never saved', (t) async {
    final w = await focused(t);
    final fitted = w.viewport, saved = w.record!.data;
    await w.wheel(off(w), -200);
    final left = w.viewport;
    w.c.leaveFocusView();
    await w.settle();
    expect(w.viewport.scale, isNot(left.scale), reason: 'whole on the page');
    await w.enter();
    expect(w.viewport, left);
    expect(w.record!.data, same(saved));
    expect(w.c.canUndo, isFalse);

    // Fitted is no place.
    w.state.view.fit();
    w.c.leaveFocusView();
    await w.settle();
    await w.enter();
    expect(w.viewport, fitted);
    expect(w.module.placeOf(w.id), isNull);
  });

  testWidgets('another size of the window keeps the middle, or the whole plan', (t) async {
    final w = await focused(t);
    final fitted = w.viewport;
    t.view.physicalSize = const Size(700, 500);
    await w.settle();
    expect(w.viewport.scale, lessThan(fitted.scale));
    await w.wheel(off(w), -200);
    final moved = w.viewport;
    t.view.physicalSize = const Size(1000, 700);
    await w.settle();
    expect(w.viewport.scale, moved.scale);
    expect(w.viewport.center, moved.center);
    expect(w.viewport.size, isNot(moved.size));
  });

  testWidgets('a pan ends at the plan\'s bounds', (t) async {
    final w = await focused(t);
    w.state.view.panBy(const Offset(-1e12, 1e300));
    await w.settle();
    expect(w.viewport.center, const PlanPoint(PlanLimits.coordinate, PlanLimits.coordinate));
    final before = w.state.view.viewport;
    w.state.view.zoomBy(double.nan);
    w.state.view.zoomBy(double.infinity);
    expect(w.state.view.viewport, before);
  });
}
