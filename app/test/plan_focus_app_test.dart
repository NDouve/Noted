// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Tab through a box in Focus view, in the whole app window: something always
// has the keyboard, and Escape and F11 leave Focus view wherever it is.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/menu_bar.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_photos/noted_box_photos.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_box_view.dart';
import 'package:noted_box_report/noted_box_report.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart';

const _plan = {
  'v': 1,
  'units': 'metric',
  'scaled': true,
  'walls': [
    {
      'id': 's',
      'a': [0, 0],
      'b': [4, 0],
    },
    {
      'id': 'e',
      'a': [4, 0],
      'b': [4, 3],
    },
  ],
};

// The desktop keyboard: the test default is Android's.
final _desktop = TargetPlatformVariant.only(TargetPlatform.windows);

void main() {
  final close = find.byTooltip('Close details');

  Future<(ShellWorld, CanvasController)> show<T>(
    WidgetTester t,
    BoxCodec<T> codec, {
    T? data,
    double width = 1280,
  }) async {
    final w = await ShellWorld.open(t, size: Size(width, 800));
    var box = createBox(codec, const Bounds(100, 100, 700, 400));
    if (data != null) box = commitBox(box, codec, data);
    final c = w.nb.current!..insertBox(box);
    expect(c.enterFocusView(box.id), isTrue);
    await w.settle(t);
    return (w, c);
  }

  Future<(ShellWorld, CanvasController, PlanBoxViewState)> showPlan(
    WidgetTester t, {
    double width = 1280,
    List<String> selected = const [],
  }) async {
    const codec = PlanCodec();
    final (w, c) = await show(t, codec, data: codec.decode(_plan, 1), width: width);
    final view = t.state<PlanBoxViewState>(find.byType(PlanBoxView));
    view.plan!
      ..showsDetails = true
      ..select(selected);
    await w.settle(t);
    expect(close, findsOneWidget);
    expect(view.surfaceFocus.hasPrimaryFocus, isTrue);
    return (w, c, view);
  }

  Future<void> tab(WidgetTester t, {bool back = false}) async {
    if (back) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    if (back) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pump();
    await t.pump();
  }

  /// A control has the keyboard, not a scope with nothing in it, and it is one
  /// of the page: its keys reach the canvas.
  void expectFocused(WidgetTester t, String step) {
    final now = FocusManager.instance.primaryFocus;
    expect(now, isNotNull, reason: step);
    expect(now, isNot(isA<FocusScopeNode>()), reason: step);
    expect(now!.context?.findAncestorStateOfType<PageCanvasState>(), isNotNull, reason: step);
  }

  bool onClose(WidgetTester t) =>
      Focus.of(t.element(find.descendant(of: close, matching: find.byType(Icon)))).hasPrimaryFocus;

  Future<void> toClose(WidgetTester t) async {
    for (var i = 0; i < 40 && !onClose(t); i++) {
      await tab(t);
    }
    expect(onClose(t), isTrue);
  }

  for (final width in [1280.0, 400.0]) {
    for (final (name, selected) in [
      ('nothing', <String>[]),
      ('a wall', ['s']),
    ]) {
      testWidgets('Tab goes round a plan in Focus view and back, $name selected, $width wide', variant: _desktop, (
        t,
      ) async {
        final (w, _, view) = await showPlan(t, width: width, selected: selected);
        for (final back in [false, true]) {
          var wasOnClose = false, left = false, isRound = false;
          for (var i = 0; i < 40 && !isRound; i++) {
            await tab(t, back: back);
            expectFocused(t, '${back ? 'Shift+Tab' : 'Tab'} ${i + 1}');
            wasOnClose |= onClose(t);
            left |= !view.surfaceFocus.hasPrimaryFocus;
            isRound = left && view.surfaceFocus.hasPrimaryFocus;
          }
          expect(wasOnClose, isTrue);
          expect(isRound, isTrue, reason: 'back on the drawing');
        }
        await w.close(t);
      });

      testWidgets('past the close button the keys still work, $name selected, $width wide', variant: _desktop, (
        t,
      ) async {
        final (w, c, view) = await showPlan(t, width: width, selected: selected);
        await toClose(t);
        await tab(t);
        await t.sendKeyEvent(LogicalKeyboardKey.keyW);
        await t.pump();
        expect(view.plan!.tool, PlanTool.wall);
        await t.sendKeyEvent(LogicalKeyboardKey.keyV);
        await t.pump();
        await toClose(t);
        await tab(t);
        await t.sendKeyEvent(LogicalKeyboardKey.f11);
        await t.pump();
        expect(c.focusViewId, isNull);
        await w.close(t);
      });

      testWidgets('past the close button Escape leaves Focus view, $name selected, $width wide', variant: _desktop, (
        t,
      ) async {
        final (w, c, view) = await showPlan(t, width: width, selected: selected);
        await toClose(t);
        await tab(t);
        // On the drawing it first lets go of what is selected there.
        final hadSelection = !view.plan!.selection.isEmpty;
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pump();
        if (hadSelection) {
          expect(view.plan!.selection.isEmpty, isTrue);
          await t.sendKeyEvent(LogicalKeyboardKey.escape);
          await t.pump();
        }
        expect(c.focusViewId, isNull);
        await w.close(t);
      });
    }
  }

  // The same in the other boxes with a Focus view, whether Tab is theirs or not.
  Future<void> goRound<T>(WidgetTester t, BoxCodec<T> codec, {required bool back}) async {
    final (w, c) = await show(t, codec);
    for (var i = 0; i < 40; i++) {
      await tab(t, back: back);
      expectFocused(t, '${i + 1}');
    }
    await t.sendKeyEvent(LogicalKeyboardKey.f11);
    await t.pump();
    expect(c.focusViewId, isNull);
    // The text file's caret must have stopped blinking before the window goes.
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 1));
    await w.close(t);
  }

  for (final back in [false, true]) {
    final keys = back ? 'Shift+Tab' : 'Tab';
    testWidgets('$keys in a sheet in Focus view', variant: _desktop, (t) => goRound(t, const SheetCodec(), back: back));
    testWidgets('$keys in a flow in Focus view', variant: _desktop, (t) => goRound(t, const FlowCodec(), back: back));
    testWidgets(
      '$keys in a text file in Focus view',
      variant: _desktop,
      (t) => goRound(t, const TextFileCodec(), back: back),
    );
    testWidgets('$keys in a note in Focus view', variant: _desktop, (t) => goRound(t, const NoteCodec(), back: back));
    testWidgets('$keys in a photo box in Focus view', variant: _desktop, (t) => goRound(t, const PhotosCodec(), back: back));
    testWidgets('$keys in a chart in Focus view', variant: _desktop, (t) => goRound(t, const VisualCodec(), back: back));
    testWidgets('$keys in a map in Focus view', variant: _desktop, (t) => goRound(t, const MapCodec(), back: back));
    testWidgets('$keys in a model in Focus view', variant: _desktop, (t) => goRound(t, const ModelCodec(), back: back));
  }

  testWidgets('F10 still gives the menu bar the keyboard, and Escape gives it back', variant: _desktop, (t) async {
    final (w, _, view) = await showPlan(t);
    await t.sendKeyEvent(LogicalKeyboardKey.f10);
    await t.pump();
    await t.pump();
    expect(t.state<AppMenuBarState>(find.byType(AppMenuBar)).hasFocus, isTrue);
    expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    await t.pump();
    expect(view.surfaceFocus.hasPrimaryFocus, isTrue);
    await w.close(t);
  });
}
