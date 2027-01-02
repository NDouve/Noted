// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What is less than the goldens let differ, in the app's font and theme: single
// pixels beside the lines over an image, the outline of a button that has the
// keyboard, and whether words fit.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_detail_controls.dart';
import 'package:noted_box_plan/src/ui/plan_details.dart';
import 'package:noted_box_plan/src/ui/plan_look.dart';
import 'package:noted_box_plan/src/ui/plan_overlay.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'fake_store.dart';
import 'plan_image_support.dart';
import 'plan_test_support.dart';
import 'plan_ui_support.dart';

const Color _black = Color(0xFF000000);

void main() {
  setUpAll(loadFonts);
  late Directory cache;
  late FakeStore store;
  setUp(() {
    cache = Directory.systemTemp.createTempSync('noted_plan_cache');
    store = FakeStore(cache: cache);
  });
  tearDown(() => cache.deleteSync(recursive: true));

  Future<PlanWorld> open(
    WidgetTester t,
    PlanData data, {
    Brightness brightness = Brightness.light,
    Size window = const Size(1200, 800),
    double textScale = 1,
    bool details = false,
    bool inFocusView = true,
  }) async {
    final w = PlanWorld(t, data, store: store, details: details);
    await w.pump(
      window: window,
      brightness: brightness,
      field: false,
      touch: window.width < 900,
      textScale: textScale,
    );
    if (inFocusView) await w.enter();
    // The canvas's Focus bar has no room for larger text on a phone.
    if (textScale > 1 && window.width < 900) t.takeException();
    await loadFiles(t);
    return w;
  }

  group('over an image at 100 %', () {
    // Two walls that cross, a symbol, and a door.
    PlanData plan(Color paper, {num opacity = 1}) => planOf(
      more: {
        'scaled': true,
        'image': tracingOf(
          pngOf(60, 60, (_, _) => paper),
          more: {'width': 60, 'height': 60, 'metersPerPixel': 0.1, 'at': [-1, 5], 'opacity': opacity},
        ),
      },
      walls: [wall('h', 0, 2, 4, 2), wall('v', 2, 0, 2, 4)],
      openings: [door('d', 'h', 0.4, 0.8)],
      symbols: [
        {
          ...symbol('t', 'table', 'furniture', 3.1, 3.1),
          'size': [1, 1],
        },
      ],
    );

    Future<ui.Image> drawing(WidgetTester t, PlanWorld w) async {
      final boundary = t.renderObject<RenderRepaintBoundary>(
        find.ancestor(of: w.surface, matching: find.byType(RepaintBoundary)).first,
      );
      final image = boundary.toImageSync();
      addTearDown(image.dispose);
      return image;
    }

    for (final (brightness, paper) in [(Brightness.light, _black), (Brightness.dark, white)]) {
      for (final inFocusView in [true, false]) {
        testWidgets('a line has a casing, ${brightness.name}, ${inFocusView ? 'in Focus view' : 'on the page'}', (t) async {
          final data = plan(paper);
          store.folder[fileNameOf(pngOf(60, 60, (_, _) => paper))] = pngOf(60, 60, (_, _) => paper);
          final w = await open(t, data, brightness: brightness, inFocusView: inFocusView);
          final image = await drawing(t, w), look = w.state.frame!.look, half = w.state.frame!.wallWidth / 2;
          final view = w.viewport;
          Future<Color> at(PlanPoint point, [Offset by = Offset.zero]) async {
            final place = view.toScreen(point) + by;
            return (await t.runAsync(() => colorAt(image, place.dx, place.dy)))!;
          }

          const beside = PlanPoint(2.3, 2);
          expect(await at(beside), nearColor(look.text), reason: 'the wall');
          for (final side in [-1, 1]) {
            expect(await at(beside, Offset(0, side * (half + 1))), nearColor(look.background, 40), reason: 'its casing');
            expect(await at(beside, Offset(0, side * (half + 4))), nearColor(paper, 60), reason: 'the image beside it');
          }
          // The casing of neither wall is on the other one.
          for (var by = -half - 3; by <= half + 3; by++) {
            expect(await at(const PlanPoint(2, 2), Offset(by, 0)), nearColor(look.text), reason: 'along h, $by');
            expect(await at(const PlanPoint(2, 2), Offset(0, by)), nearColor(look.text), reason: 'along v, $by');
          }
          // The leaf of the door stands at its hinge.
          final leaf = await at(const PlanPoint(0.4, 2.4));
          expect(leaf, nearColor(look.text, 60), reason: 'the door');
          expect(await at(const PlanPoint(0.4, 2.4), const Offset(-2, 0)), nearColor(look.background, 70));
          expect(await at(const PlanPoint(0.4, 2.4), const Offset(-6, 0)), nearColor(paper, 60));
          // The outline of the table is dotted; its casing goes round without a gap.
          for (var by = 0; by < 6; by++) {
            final corner = view.toScreen(const PlanPoint(2.6, 3.6)), x = corner.dx.floor() + 0.5;
            final place = Offset(x + 12 + by, corner.dy);
            final colors = [
              for (final off in [-1.0, 1.0]) (await t.runAsync(() => colorAt(image, place.dx, place.dy + off)))!,
            ];
            expect(colors, everyElement(isNot(nearColor(paper, 90))), reason: 'the table, $by');
          }
        });
      }

      testWidgets('what is selected or measured stands out, ${brightness.name}', (t) async {
        store.folder[fileNameOf(pngOf(60, 60, (_, _) => paper))] = pngOf(60, 60, (_, _) => paper);
        final w = await open(t, plan(paper), brightness: brightness);
        final look = w.state.frame!.look, half = w.state.frame!.wallWidth / 2;
        Future<Color> at(PlanPoint point, Offset by) async {
          final image = await drawing(t, w), place = w.viewport.toScreen(point) + by;
          return (await t.runAsync(() => colorAt(image, place.dx, place.dy)))!;
        }

        w.plan.select(['h']);
        await w.settle();
        expect(await at(const PlanPoint(3.5, 2), const Offset(0, 0)), nearColor(look.accent));
        for (final by in [half + 1, half + 3.5]) {
          expect(await at(const PlanPoint(3.5, 2), Offset(0, by)), nearColor(look.accentSoft, 10), reason: '$by');
        }

        w.plan.setTool(PlanTool.measure);
        await w.click(w.place(const PlanPoint(0.5, 0.5)));
        await w.click(w.place(const PlanPoint(1.5, 0.5)));
        final overlay = t.renderObject<RenderRepaintBoundary>(
          find.ancestor(
            of: find.byWidgetPredicate((widget) => widget is CustomPaint && widget.painter is PlanOverlayPainter),
            matching: find.byType(RepaintBoundary),
          ).first,
        ).toImageSync();
        addTearDown(overlay.dispose);
        final line = w.viewport.toScreen(const PlanPoint(1, 0.5));
        Future<Color> above(double by) async => (await t.runAsync(() => colorAt(overlay, line.dx, line.dy + by)))!;
        expect(await above(0), nearColor(look.accent, 60));
        for (final by in [-2.0, 2.0]) {
          expect(await above(by), nearColor(look.background, 60), reason: '$by');
        }
      });

      testWidgets('the grid is faint, ${brightness.name}', (t) async {
        store.folder[fileNameOf(pngOf(60, 60, (_, _) => paper))] = pngOf(60, 60, (_, _) => paper);
        final w = await open(t, plan(paper), brightness: brightness);
        final image = await drawing(t, w), look = w.state.frame!.look;
        final bytes = (await t.runAsync(() => image.toByteData(format: ui.ImageByteFormat.rawStraightRgba)))!;
        // The lines from top to bottom, on a row between two others.
        double most(double y, double from, double to, Color behind) {
          var most = 0.0;
          for (var x = from.ceil(); x < to; x++) {
            final red = bytes.getUint8((y.floor() * image.width + x) * 4);
            final by = (red - behind.r * 255).abs();
            if (by > most) most = by;
          }
          return most;
        }

        final corner = w.viewport.toScreen(const PlanPoint(-1, 4.83)), end = w.viewport.toScreen(const PlanPoint(1, 0));
        final whole = (look.grid.r - look.background.r).abs() * 255;
        expect(most(corner.dy, 0, corner.dx - 2, look.background), greaterThan(whole * 0.8), reason: 'around it');
        final over = most(corner.dy, corner.dx + 2, end.dx, paper);
        expect(over, inInclusiveRange(1, (look.grid.r - paper.r).abs() * 255 * 0.35));
      });
    }
  });

  test('the grid shows on a box, and is the paper line on the canvas', () {
    for (final brightness in Brightness.values) {
      final theme = notedThemeData(brightness);
      final box = PlanLook.from(theme, onCanvas: false, scaler: TextScaler.noScaling);
      expect(contrastRatio(box.grid, box.background), greaterThanOrEqualTo(1.25), reason: brightness.name);
      final canvas = PlanLook.from(theme, onCanvas: true, scaler: TextScaler.noScaling);
      expect(canvas.grid, NotedColors.forBrightness(brightness).paperLine, reason: brightness.name);
    }
  });

  testWidgets('what has the keyboard in the panel has an outline that shows', (t) async {
    final file = pngOf(40, 30);
    store.folder[fileNameOf(file)] = file;
    for (final brightness in Brightness.values) {
      final w = await open(
        t,
        planOf(walls: rectangle(0, 0, 4, 3), more: {'image': tracingOf(file)}),
        brightness: brightness,
        details: true,
      );
      w.plan.showDetailsTab(PlanDetailsTab.plan);
      await t.pumpAndSettle();
      final accent = Theme.of(t.element(w.surface)).colorScheme.primary;

      final menu = find.descendant(
        of: find.byWidgetPredicate((widget) => widget is PlanDetailMenu),
        matching: find.byType(Container),
      );
      for (final (name, button) in [
        ('Move image', find.widgetWithText(OutlinedButton, 'Move image')),
        ('Scale image', find.widgetWithText(OutlinedButton, 'Scale image')),
        ('Replace', find.widgetWithText(OutlinedButton, 'Replace')),
        ('Remove', find.widgetWithText(OutlinedButton, 'Remove')),
        ('Use 1 unit', find.widgetWithText(OutlinedButton, 'Use 1 unit = 1 m')),
        ('Set the scale', find.widgetWithText(OutlinedButton, 'Set the scale from a known length')),
        ('Imperial', find.widgetWithText(TextButton, 'Imperial')),
        ('Metric', find.widgetWithText(TextButton, 'Metric')),
        ('a tab', find.byKey(planDetailsTabKey(PlanDetailsTab.items))),
        ('a layer', find.byKey(const ValueKey('plan-layer-plumbing-lock'))),
        ('Close', find.byKey(planDetailsCloseKey)),
        ('Decimals', menu.first),
        for (final label in ['Show', 'Lock'])
          (label, find.descendant(of: find.widgetWithText(PlanDetailSwitch, label), matching: find.byType(Switch))),
      ]) {
        expect(await leftSideOf(t, button), everyElement(isNot(nearColor(accent, 40))), reason: '$name, ${brightness.name}');
        final inside = [
          for (final type in [Text, Icon, CustomPaint])
            ...find.descendant(of: button, matching: find.byType(type)).evaluate(),
        ];
        Focus.of(inside.first).requestFocus();
        await t.pumpAndSettle();
        expect(await leftSideOf(t, button), everyElement(nearColor(accent, 40)), reason: '$name, ${brightness.name}');
        // The pointer on it fills it too.
        final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: t.getCenter(button));
        await t.pumpAndSettle();
        expect(await leftSideOf(t, button), everyElement(nearColor(accent, 40)), reason: '$name under the pointer');
        await mouse.removePointer();
        FocusManager.instance.primaryFocus!.unfocus();
        await t.pumpAndSettle();
      }
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a switch that is off has the outline of a control', (t) async {
    final file = pngOf(40, 30);
    store.folder[fileNameOf(file)] = file;
    for (final brightness in Brightness.values) {
      final w = await open(
        t,
        planOf(more: {'image': tracingOf(file)}),
        brightness: brightness,
        details: true,
      );
      w.plan.showDetailsTab(PlanDetailsTab.plan);
      await t.pumpAndSettle();
      final lock = find.descendant(of: find.widgetWithText(PlanDetailSwitch, 'Lock'), matching: find.byType(Switch));
      await t.ensureVisible(lock);
      await t.pumpAndSettle();
      final outline = NotedColors.of(t.element(lock)).outlineControl;
      expect(lock, paints..rrect()..rrect(color: outline, style: PaintingStyle.stroke));
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('Tab goes through the whole panel, in the order it is read', (t) async {
    final file = pngOf(40, 30);
    store.folder[fileNameOf(file)] = file;
    for (final width in [1200.0, 360.0]) {
      final w = await open(
        t,
        planOf(more: {'image': tracingOf(file, more: {'locked': true})}),
        window: Size(width, 700),
        details: true,
      );
      w.plan
        ..showsDetails = true
        ..showDetailsTab(PlanDetailsTab.plan);
      await t.pumpAndSettle();
      final panel = t.element(find.byKey(planDetailsKey)).renderObject!;
      final last = find.widgetWithText(PlanDetailButton, 'Remove');
      bool isIn(FocusNode node, RenderObject of) {
        RenderObject? at = node.context?.findRenderObject();
        while (at != null && !identical(at, of)) {
          at = at.parent;
        }
        return at != null;
      }

      Focus.of(t.element(find.text('Selection'))).requestFocus();
      await t.pumpAndSettle();
      final top = t.renderObject<RenderBox>(find.text('Units'));
      final seen = <FocusNode>[FocusManager.instance.primaryFocus!];
      var before = double.negativeInfinity;
      while (seen.length < 40) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pumpAndSettle();
        final node = FocusManager.instance.primaryFocus!;
        if (!isIn(node, panel)) break;
        seen.add(node);
        // After the tabs and Close, by its place in what scrolls.
        if (seen.length > 4) {
          final y = top.globalToLocal(node.rect.center).dy;
          expect(y, greaterThan(before - 12), reason: 'stop ${seen.length}, $width wide');
          before = y;
        }
      }
      expect(isIn(seen.last, t.renderObject(last)), isTrue, reason: 'it ends with Remove, $width wide');
      expect(seen, hasLength(21));
      expect(seen.toSet(), hasLength(21));
      // From the tabs it begins at the top of what is scrolled away too.
      seen[3].requestFocus();
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, same(seen[4]), reason: 'after Close, $width wide');
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('Shift+Tab goes back through the whole panel and out of it', (t) async {
    final file = pngOf(40, 30);
    store.folder[fileNameOf(file)] = file;
    for (final width in [1200.0, 360.0]) {
      final data = planOf(more: {'image': tracingOf(file, more: {'locked': true})});
      final w = await open(t, data, window: Size(width, 700), details: true);
      w.plan
        ..showsDetails = true
        ..showDetailsTab(PlanDetailsTab.plan);
      await t.pumpAndSettle();
      bool isInPanel() =>
          FocusManager.instance.primaryFocus!.context!.findAncestorWidgetOfExactType<PlanDetailsPanel>() != null;
      Future<FocusNode> tab({bool isBack = false}) async {
        if (isBack) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        if (isBack) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await t.pumpAndSettle();
        return FocusManager.instance.primaryFocus!;
      }

      Focus.of(t.element(find.text('Selection'))).requestFocus();
      await t.pumpAndSettle();
      final forward = [FocusManager.instance.primaryFocus!];
      while (forward.length < 21) {
        forward.add(await tab());
      }
      expect(isInPanel(), isTrue);
      final back = [forward.last];
      while (back.length < 40) {
        final node = await tab(isBack: true);
        if (!isInPanel()) break;
        back.add(node);
      }
      expect(back, forward.reversed, reason: ' wide');
      expect(isInPanel(), isFalse, reason: ' wide');
      final out = FocusManager.instance.primaryFocus!;
      expect(out.debugLabel, isNot('PageCanvas'));
      expect(await tab(), same(forward.first), reason: 'and in again,  wide');
      expect((w.record != null, w.c.canUndo, encoded(w.saved)), (true, false, encoded(data)));
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('no label of the panel breaks inside a word', (t) async {
    final file = pngOf(40, 30);
    store.folder[fileNameOf(file)] = file;
    for (final (width, scale) in [(1200.0, 1.0), (1200.0, 2.0), (360.0, 2.0), (1200.0, 3.0)]) {
      final w = await open(
        t,
        planOf(
          walls: rectangle(0, 0, 4, 3),
          rooms: [
            room('r', 'Kitchen', ['s', 'e', 'n', 'w']),
          ],
          more: {'units': 'imperial', 'image': tracingOf(file)},
        ),
        window: Size(width, 800),
        textScale: scale,
        details: true,
      );
      w.plan.showsDetails = true;
      for (final open in [
        () => w.plan.showDetailsTab(PlanDetailsTab.plan),
        () => w.plan
          ..select(['r'])
          ..showDetailsTab(PlanDetailsTab.selection),
      ]) {
        open();
        await w.settle();
        final rows = find.byType(PlanDetailRow);
        expect(rows, findsAtLeastNWidgets(3));
        for (final row in t.widgetList<PlanDetailRow>(rows)) {
          final text = t.renderObject<RenderParagraph>(
            find.descendant(of: find.byWidget(row), matching: find.text(row.label, findRichText: true)).first,
          );
          var at = 0;
          for (final word in row.label.split(' ')) {
            final boxes = text.getBoxesForSelection(TextSelection(baseOffset: at, extentOffset: at + word.length));
            expect({for (final box in boxes) box.top.round()}, hasLength(1), reason: '$word at $scale, $width wide');
            at += word.length + 1;
          }
        }
      }
      t.takeException();
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a field keeps what is typed when its label goes beside it', (t) async {
    final file = pngOf(40, 30);
    store.folder[fileNameOf(file)] = file;
    final w = await open(t, planOf(more: {'image': tracingOf(file)}), textScale: 2, details: true);
    w.plan.showDetailsTab(PlanDetailsTab.plan);
    await t.pumpAndSettle();
    final field = find.byKey(planFieldKey('image-opacity')), label = find.text('Opacity');
    await t.ensureVisible(field);
    await t.enterText(field, '50');
    await t.pumpAndSettle();
    expect(t.getRect(label).bottom, lessThanOrEqualTo(t.getRect(field).top));
    t.view.physicalSize = const Size(600, 800);
    await t.pumpAndSettle();
    expect(t.getRect(label).right, lessThanOrEqualTo(t.getRect(field).left));
    expect(w.plan.text!.controller.text, '50');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect(w.saved.image!.opacity, 0.5);
  });

  for (final (size, textScale) in [
    (const Size(360, 700), 1.0),
    (const Size(360, 700), 2.0),
    (const Size(1000, 700), 1.0),
  ]) {
    testWidgets('the status line says all of the next step, ${size.width.round()} wide, text at $textScale', (t) async {
      final file = pngOf(40, 30);
      store.folder[fileNameOf(file)] = file;
      final w = await open(
        t,
        planOf(walls: rectangle(0, 0, 4, 3), more: {'image': tracingOf(file)}),
        window: size,
        textScale: textScale,
      );
      void check(String words) {
        expect(w.status, words);
        final line = find.byKey(planStatusKey);
        final text = t.renderObject<RenderParagraph>(find.descendant(of: line, matching: find.byType(RichText)));
        expect(text.getMaxIntrinsicHeight(text.size.width), lessThanOrEqualTo(text.size.height));
        for (final box in text.getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: words.length))) {
          expect(box.right, lessThanOrEqualTo(text.size.width + 0.5));
        }
        expect(t.getRect(line).bottom, lessThanOrEqualTo(size.height));
        expect(t.getRect(line).top, greaterThanOrEqualTo(t.getRect(w.surface).bottom));
      }

      check('Set the scale from a known length');
      w.plan.setTool(PlanTool.measure);
      await w.settle();
      check('Measure · Set the scale from a known length');
      w.plan.acceptScale();
      await w.settle();
      expect(w.status, isNot(contains('Set the scale')));
    });
  }
}
