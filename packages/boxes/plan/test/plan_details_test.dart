// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_controls.dart';
import 'package:noted_box_plan/src/ui/plan_detail_controls.dart';
import 'package:noted_box_plan/src/ui/plan_details.dart';
import 'package:noted_box_plan/src/ui/plan_item_list.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'plan_rig.dart' show PlanRig, furnished;
import 'plan_test_support.dart';
import 'plan_ui_support.dart';

Future<PlanWorld> _open(
  WidgetTester t, {
  PlanData? data,
  Size window = const Size(1200, 800),
  bool touch = false,
  double textScale = 1,
  List<String> select = const [],
}) async {
  final w = PlanWorld(t, data ?? furnished, details: true);
  await w.pump(window: window, touch: touch, textScale: textScale);
  await w.enter();
  if (select.isNotEmpty) w.plan.select(select);
  await w.settle();
  return w;
}

Future<void> _type(PlanWorld w, String field, String text) async {
  await w.t.tap(find.byKey(planFieldKey(field)));
  await w.settle();
  await w.t.enterText(find.byKey(planFieldKey(field)), text);
  await w.settle();
}

Future<void> _enter(PlanWorld w) async {
  await w.t.testTextInput.receiveAction(TextInputAction.done);
  await w.settle();
}

String _shown(PlanWorld w, String field) => w.t.widget<TextField>(find.byKey(planFieldKey(field))).controller!.text;

int _steps(PlanWorld w) {
  var steps = 0;
  while (w.c.canUndo) {
    w.c.undo();
    steps++;
  }
  return steps;
}

/// A press on the drawing, on the wall opposite the selected one.
enum _Press {
  tap('tap'),
  drag('drag'),
  hold('long press');

  const _Press(this.words);

  final String words;

  Future<void> on(PlanWorld w) async {
    final t = w.t, at = w.place(const PlanPoint(2, 3));
    expect(t.getRect(w.surface).contains(at), isTrue);
    final finger = await t.createGesture();
    // Apart, so that two are no double tap.
    final now = Duration(seconds: _seconds += 5);
    await finger.down(at, timeStamp: now);
    if (this == drag) await finger.moveBy(const Offset(0, 60), timeStamp: now + const Duration(milliseconds: 50));
    final held = Duration(milliseconds: this == hold ? 700 : 100);
    await t.pump(held);
    await finger.up(timeStamp: now + held);
    await w.settle();
  }

  static int _seconds = 0;
}

bool _hasKeyboard(WidgetTester t, String field) =>
    t.widget<TextField>(find.byKey(planFieldKey(field))).focusNode!.hasPrimaryFocus;

/// A plan with "abc" refused in a field that is out of view on a phone, and has
/// no keyboard any more.
Future<PlanWorld> _refused(WidgetTester t, {required Size window, required double keyboard}) async {
  final w = await _open(t, window: window, touch: keyboard > 0, data: _named, select: ['s']);
  w.plan.showsDetails = true;
  await w.settle();
  t.view.viewInsets = FakeViewPadding(bottom: keyboard);
  await w.settle();
  await t.ensureVisible(find.byKey(planFieldKey('y')));
  await _type(w, 'y', 'abc');
  FocusManager.instance.primaryFocus!.unfocus();
  await w.settle();
  await t.ensureVisible(find.byKey(planFieldKey('length')));
  await w.settle();
  expect(w.plan.text!.problem, isNotNull);
  expect(_hasKeyboard(t, 'y'), isFalse);
  return w;
}

/// The field has the keyboard and shows why, which was said once, and nothing
/// else happened.
void _expectRecalled(PlanWorld w, List<String> said) {
  final t = w.t, problem = w.plan.text!.problem!;
  expect((_shown(w, 'y'), _hasKeyboard(t, 'y')), ('abc', true));
  expect(said.where((text) => text == problem), hasLength(1));
  final message = t.getRect(find.text(problem)), panel = t.getRect(find.byKey(planDetailsKey));
  expect(message.top >= panel.top && message.bottom <= panel.bottom, isTrue, reason: '$message in $panel');
  expect(w.plan.selection.selected, {'s'});
  expect(w.c.canUndo, isFalse);
}

void main() {
  group('the panel', () {
    testWidgets('is beside the drawing from 900 px, which gets narrower and is fitted again', (t) async {
      final w = await _open(t);
      final panel = t.getRect(find.byKey(planDetailsKey)), drawing = t.getRect(w.surface);
      expect(panel.width, 288);
      expect(drawing.right, panel.left);
      expect(w.viewport.size, drawing.size);
      expect(w.place(const PlanPoint(3, 2)).dx, closeTo(drawing.center.dx, 60));
      await t.tap(find.byKey(planDetailsCloseKey));
      await w.settle();
      expect(find.byKey(planDetailsKey), findsNothing);
      expect(t.getRect(w.surface).right, 1200);
      await t.tap(find.byKey(planDetailsButtonKey));
      await w.settle();
      expect(find.byKey(planDetailsKey), findsOneWidget);
    });

    testWidgets('keeps the center of a view that was moved', (t) async {
      final w = await _open(t);
      w.plan.showsDetails = false;
      await w.settle();
      w.state.view.panBy(const Offset(60, 30));
      await w.settle();
      final center = w.viewport.toPlan(w.viewport.size.center(Offset.zero)), scale = w.viewport.scale;
      w.plan.showsDetails = true;
      await w.settle();
      final after = w.viewport.toPlan(w.viewport.size.center(Offset.zero));
      expect(after.x, closeTo(center.x, 1e-6));
      expect(after.y, closeTo(center.y, 1e-6));
      expect(w.viewport.scale, scale);
    });

    testWidgets('is closed at first below 900 px, and open from there', (t) async {
      for (final (width, isOpen) in [(899.0, false), (900.0, true)]) {
        final w = PlanWorld(t, furnished, details: true);
        await w.pump(window: Size(width, 800));
        await w.enter();
        expect(find.byKey(planDetailsKey), isOpen ? findsOneWidget : findsNothing, reason: '$width');
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('stays when the window gets narrow while a field of it is in use', (t) async {
      Future<void> resize(PlanWorld w, double width) async {
        t.view.physicalSize = Size(width, 800);
        await w.settle();
      }

      bool hasKeyboard() => t.widget<TextField>(find.byKey(planFieldKey('length'))).focusNode!.hasPrimaryFocus;

      for (final typed in [null, '7']) {
        final w = await _open(t, select: ['s']);
        await t.tap(find.byKey(planFieldKey('length')));
        await w.settle();
        if (typed != null) {
          await t.enterText(find.byKey(planFieldKey('length')), typed);
          await w.settle();
        }
        final text = _shown(w, 'length');
        for (final width in [600.0, 1200.0, 600.0]) {
          await resize(w, width);
          expect((_shown(w, 'length'), hasKeyboard()), (text, true), reason: '$typed $width');
          final panel = t.getRect(find.byKey(planDetailsKey));
          final field = t.getRect(find.byKey(planFieldKey('length')));
          expect(panel.contains(field.center), isTrue);
        }
        await _enter(w);
        expect((w.saved['s']! as PlanWall).length, typed == null ? 4 : closeTo(7, 1e-9));
        await t.pumpWidget(const SizedBox());
      }

      // Nothing is in use: it goes, as it does on a window that opens narrow.
      final w = await _open(t, select: ['s']);
      await resize(w, 600);
      expect(find.byKey(planDetailsKey), findsNothing);
      await resize(w, 1200);
      expect(find.byKey(planDetailsKey), findsOneWidget);
    });

    testWidgets('goes back to a refused field when another tab or tool is pressed', (t) async {
      final said = announced(t);
      final w = await _open(t, window: const Size(320, 800), touch: true, data: _named, select: ['s']);
      w.plan.showsDetails = true;
      await w.settle();
      t.view.viewInsets = const FakeViewPadding(bottom: 300);
      await w.settle();
      for (final press in [
        () => t.tap(find.byKey(planDetailsTabKey(PlanDetailsTab.items))),
        () async => w.plan.setTool(PlanTool.wall),
      ]) {
        await t.ensureVisible(find.byKey(planFieldKey('y')));
        await _type(w, 'y', 'abc');
        FocusManager.instance.primaryFocus!.unfocus();
        await w.settle();
        // Out of view, with the message.
        await t.ensureVisible(find.byKey(planFieldKey('length')));
        await w.settle();
        said.clear();
        await press();
        await w.settle();
        final problem = w.plan.text!.problem!;
        expect((w.plan.detailsTab, w.plan.tool), (PlanDetailsTab.selection, PlanTool.select));
        expect(t.widget<TextField>(find.byKey(planFieldKey('y'))).focusNode!.hasPrimaryFocus, isTrue);
        expect(said.where((text) => text == problem), hasLength(1));
        final message = t.getRect(find.text(problem)), panel = t.getRect(find.byKey(planDetailsKey));
        expect(message.top >= panel.top && message.bottom <= panel.bottom, isTrue, reason: '$message in $panel');
        await w.key(LogicalKeyboardKey.escape);
      }
      await t.tap(find.byKey(planDetailsTabKey(PlanDetailsTab.items)));
      await w.settle();
      expect(w.plan.detailsTab, PlanDetailsTab.items);
    });

    group('goes back to a refused field after a press on the drawing:', () {
      for (final (where, window, keyboard) in [
        ('wide', const Size(1200, 800), 0.0),
        ('at 320 px with the keyboard up', const Size(320, 800), 300.0),
      ]) {
        for (final press in _Press.values) {
          testWidgets('a ${press.words}, $where', (t) async {
            final said = announced(t);
            final w = await _refused(t, window: window, keyboard: keyboard);
            for (var i = 0; i < 2; i++) {
              said.clear();
              await press.on(w);
              _expectRecalled(w, said);
              expect(t.takeException(), isNull);
            }
            // The way out: what is typed is dropped, then the drawing has the
            // keyboard, and the same press works.
            await w.key(LogicalKeyboardKey.escape);
            expect(w.plan.text, isNull);
            await w.key(LogicalKeyboardKey.escape);
            expect(w.hasFocus, isTrue);
            await press.on(w);
            expect(w.plan.selection.selected, isNot({'s'}));
          });
        }

        testWidgets('Close gets out, $where', (t) async {
          final w = await _refused(t, window: window, keyboard: keyboard);
          await _Press.tap.on(w);
          await t.tap(find.byKey(planDetailsCloseKey));
          await w.settle();
          expect((w.plan.showsDetails, w.plan.text), (false, null));
          expect(w.c.canUndo, isFalse);
        });

        testWidgets('a finger that stays and a second one take no focus and move the view, $where', (t) async {
          final said = announced(t);
          final w = await _refused(t, window: window, keyboard: keyboard);
          said.clear();
          final before = w.viewport, at = w.place(const PlanPoint(2, 1.5));
          final first = await t.startGesture(at - const Offset(20, 0));
          await t.pump(const Duration(seconds: 2));
          expect(_hasKeyboard(t, 'y'), isFalse);
          final second = await t.startGesture(at + const Offset(20, 0), pointer: 8);
          await second.moveBy(const Offset(40, 0));
          await w.settle();
          await first.up();
          await second.up();
          await w.settle();
          expect(w.viewport.scale, greaterThan(before.scale));
          expect(_hasKeyboard(t, 'y'), isFalse);
          expect(said, isEmpty);
          expect(_shown(w, 'y'), 'abc');
        });
      }

      testWidgets('the Pan tool and the wheel still move the view', (t) async {
        final w = await _open(t, data: _named, select: ['s']);
        w.plan
          ..setTool(PlanTool.pan)
          ..select(['s']);
        await w.settle();
        await _type(w, 'y', 'abc');
        FocusManager.instance.primaryFocus!.unfocus();
        await w.settle();
        final before = w.viewport.toScreen(const PlanPoint(0, 0));
        await t.dragFrom(w.middle, const Offset(50, 30), kind: PointerDeviceKind.mouse);
        await w.settle();
        final after = w.viewport.toScreen(const PlanPoint(0, 0));
        expect((after - before - const Offset(50, 30)).distance, lessThan(1e-6));
        final scale = w.viewport.scale;
        await w.wheel(w.middle, -100);
        expect(w.viewport.scale, greaterThan(scale));
        expect((_hasKeyboard(t, 'y'), _shown(w, 'y')), (false, 'abc'));
      });

      testWidgets('a secondary click and the eraser', (t) async {
        final said = announced(t);
        final w = await _refused(t, window: const Size(1200, 800), keyboard: 0);
        said.clear();
        final at = w.place(const PlanPoint(2, 3));
        final eraser = await t.createGesture(kind: PointerDeviceKind.invertedStylus);
        await eraser.down(at);
        await eraser.up();
        await w.settle();
        _expectRecalled(w, said);
        expect(w.plan.notice, isNull);
        FocusManager.instance.primaryFocus!.unfocus();
        await w.settle();
        said.clear();
        await w.click(at, buttons: kSecondaryButton);
        expect(w.canvas.currentState!.contextMenuOpen.value, isTrue);
        // The menu has the keyboard until it is closed.
        await w.key(LogicalKeyboardKey.escape);
        await t.pump(const Duration(milliseconds: 400));
        await w.settle();
        expect(w.canvas.currentState!.contextMenuOpen.value, isFalse);
        _expectRecalled(w, said);
      });
    });

    testWidgets('is a sheet on a phone that covers nothing, with the keyboard up too', (t) async {
      final w = await _open(t, window: const Size(390, 800), touch: true);
      w.plan
        ..showsDetails = true
        ..select(['s']);
      await w.settle();
      for (final keyboard in [0.0, 300.0]) {
        t.view.viewInsets = FakeViewPadding(bottom: keyboard);
        await w.settle();
        await _type(w, 'length', 'x');
        await _enter(w);
        w.plan.refuse('No.');
        await w.settle();
        final sheet = t.getRect(find.byKey(planDetailsKey));
        expect(sheet.bottom, 800 - keyboard);
        expect(t.getRect(find.byKey(planStatusKey)).bottom, lessThanOrEqualTo(sheet.top));
        expect(t.getRect(find.byKey(planFitButtonKey)).bottom, lessThanOrEqualTo(sheet.top));
        expect(t.getRect(find.byKey(planNoticeKey)).bottom, lessThanOrEqualTo(sheet.top));
        expect(t.getRect(find.byKey(planNoticeKey)).top, greaterThanOrEqualTo(t.getRect(w.surface).top));
        final field = t.getRect(find.byKey(planFieldKey('length')));
        expect(field.top, greaterThanOrEqualTo(sheet.top), reason: 'keyboard $keyboard');
        expect(field.bottom, lessThanOrEqualTo(sheet.bottom), reason: 'keyboard $keyboard');
        final middle = w.place(const PlanPoint(3, 1));
        expect(t.getRect(w.surface).contains(middle), isTrue, reason: 'the wall shows, keyboard $keyboard');
        w.plan
          ..dropText()
          ..dismissNotice();
      }
      expect(t.takeException(), isNull);
    });

    testWidgets('gives the name over the drawing room on a phone', (t) async {
      final w = await _open(t, window: const Size(390, 800), touch: true);
      w.plan.showsDetails = true;
      await w.settle();
      t.view.viewInsets = const FakeViewPadding(bottom: 300);
      w.plan
        ..setTool(PlanTool.room)
        ..nameRoomAt(const PlanPoint(3, 3));
      await w.settle();
      expect(t.getRect(find.byKey(planTextKey)).bottom, lessThanOrEqualTo(t.getRect(find.byKey(planDetailsKey)).top));
    });

    testWidgets('of any size, at any text size, throws nothing', (t) async {
      for (final size in const [Size(320, 480), Size(390, 800), Size(900, 500), Size(1200, 800)]) {
        // The canvas's Focus bar has no room for larger text on a phone.
        for (final scale in [1.0, if (size.width >= 900) 2.0]) {
          final w = await _open(t, window: size, textScale: scale, touch: size.width < 900);
          w.plan.showsDetails = true;
          for (final tab in PlanDetailsTab.values) {
            w.plan.showDetailsTab(tab);
            for (final ids in [
              <String>[],
              ['s'],
              ['d'],
              ['chair'],
              ['s', 'chair'],
            ]) {
              w.plan.select(ids);
              await w.settle();
              final error = t.takeException();
              expect(error is FlutterError ? error.toStringDeep() : error, isNull, reason: '$size $scale $tab $ids');
            }
          }
          await t.pumpWidget(const SizedBox());
        }
      }
    });
  });

  testWidgets('the panel alone has room for large text on a phone', (t) async {
    final rig = PlanRig(furnished);
    for (final size in const [Size(320, 160), Size(390, 360), Size(288, 700)]) {
      await t.pumpWidget(
        MaterialApp(
          theme: notedThemeData(Brightness.light, touch: true),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Center(
            child: SizedBox.fromSize(
              size: size,
              child: PlanDetailsPanel(plan: rig.plan, isBelow: true, onLeave: () {}),
            ),
          ),
        ),
      );
      for (final tab in PlanDetailsTab.values) {
        rig.plan.showDetailsTab(tab);
        for (final ids in [
          <String>[],
          ['s'],
          ['d'],
          ['chair'],
          ['s', 'chair'],
        ]) {
          rig.plan.select(ids);
          await t.pump();
          expect(t.takeException(), isNull, reason: '$size $tab $ids');
        }
      }
    }
    await t.pumpWidget(const SizedBox());
  });

  group('a field', () {
    testWidgets('writes on Enter and on losing the focus, once', (t) async {
      final w = await _open(t, select: ['s']);
      await _type(w, 'length', '7');
      expect((w.saved['s']! as PlanWall).length, isNot(closeTo(7, 1e-9)));
      await _enter(w);
      expect((w.saved['s']! as PlanWall).length, closeTo(7, 1e-9));
      await _type(w, 'length', '8');
      await t.tap(find.byKey(outsideKey));
      await w.settle();
      expect((w.saved['s']! as PlanWall).length, closeTo(8, 1e-9));
      expect(_steps(w), 2);
    });

    testWidgets('that is entered and left writes nothing', (t) async {
      // More exact than the fields show.
      final w = await _open(
        t,
        data: planOf(walls: [wall('a', 0.1234, 0.1234, 4.1239, 1.4321)]),
        select: ['a'],
      );
      for (final field in ['length', 'angle', 'x', 'y']) {
        await t.tap(find.byKey(planFieldKey(field)));
        await w.settle();
        await _enter(w);
      }
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('takes back what was typed on Escape, then gives the keyboard to the drawing', (t) async {
      final w = await _open(t, select: ['s']);
      final was = _shown(w, 'length');
      await _type(w, 'length', '9');
      await w.key(LogicalKeyboardKey.escape);
      expect((_shown(w, 'length'), w.hasFocus, w.c.canUndo), (was, false, false));
      await w.key(LogicalKeyboardKey.escape);
      expect(w.hasFocus, isTrue);
      expect(w.c.focusViewId, w.id);
    });

    testWidgets('leaves Escape and Tab to an input method that composes', (t) async {
      final w = await _open(t, data: _named, select: ['r']);
      await _type(w, 'name', 'ka');
      t.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'か',
          selection: TextSelection.collapsed(offset: 1),
          composing: TextRange(start: 0, end: 1),
        ),
      );
      await w.settle();
      for (final key in [LogicalKeyboardKey.escape, LogicalKeyboardKey.tab]) {
        await w.key(key);
        expect(_shown(w, 'name'), 'か');
        expect(w.plan.text?.controller.text, 'か');
      }
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('keeps what is invalid and says why, once', (t) async {
      final said = announced(t);
      final w = await _open(t, select: ['s']);
      for (final (field, text) in [('length', 'long'), ('angle', 'steep'), ('x', 'left')]) {
        said.clear();
        await _type(w, field, text);
        await _enter(w);
        expect(_shown(w, field), text);
        final problem = w.plan.text!.problem!;
        expect(find.text(problem), findsOneWidget);
        expect(said.where((text) => text == problem), hasLength(1), reason: field);
        expect(w.plan.notice, isNull);
        await w.key(LogicalKeyboardKey.escape);
        expect(find.text(problem), findsNothing);
      }
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('says to use a point for a comma, in the panel and over the drawing', (t) async {
      final w = await _open(t, select: ['s']);
      for (final field in ['length', 'angle', 'x']) {
        await _type(w, field, '9,5');
        await _enter(w);
        expect((_shown(w, field), w.plan.text!.problem), ('9,5', 'Use a point for decimals, such as 9.5.'));
        await w.key(LogicalKeyboardKey.escape);
      }
      w.plan.editSelection();
      await w.settle();
      await t.enterText(find.byKey(planTextKey), '9,5');
      await _enter(w);
      expect(w.plan.notice?.text, 'Use a point for decimals, such as 9.5.');
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('looks the same over the drawing with the keyboard in it', (t) async {
      final w = await _open(t, data: _named, select: ['r']);
      InputDecoration of(Key key) => t.widget<TextField>(find.byKey(key)).decoration!;
      final panel = of(planFieldKey('name'));
      w.plan.editSelection();
      await w.settle();
      final over = of(planTextKey);
      expect((over.focusedBorder, over.enabledBorder), (panel.focusedBorder, panel.enabledBorder));
      final ring = over.focusedBorder!.borderSide;
      expect((ring.width, ring.color), (2, Theme.of(t.element(w.surface)).colorScheme.primary));
    });

    testWidgets('in decimals shows a typed length as it was typed, and the drawing the chosen decimals', (t) async {
      final w = await _open(
        t,
        data: planOf(walls: [wall('a', 0, 0, 4, 0)], more: {'scaled': true}),
        select: ['a'],
      );
      await _type(w, 'length', '1234 mm');
      await _enter(w);
      expect((w.saved['a']! as PlanWall).length, 1.234);
      expect((_shown(w, 'length'), w.saved.labels.length(1.234)), ('1.234 m', '1.23 m'));
      for (final (typed, shown) in [('-1.234 m', '-1.234 m'), ('-0.001', '-0.001 m'), ('-0.00001', '0.0000 m')]) {
        await _type(w, 'x', typed);
        await _enter(w);
        expect(_shown(w, 'x'), shown);
      }
    });

    testWidgets('in decimals that is left or entered without an edit changes nothing', (t) async {
      for (final units in ['metric', 'imperial']) {
        final data = planOf(walls: [wall('a', 0.123456789, 0.2, 3.3, 1.7)], more: {'scaled': true, 'units': units});
        final w = await _open(t, data: data, select: ['a']);
        for (final field in ['length', 'angle', 'x', 'y']) {
          final shown = _shown(w, field);
          await _type(w, field, '$shown ');
          await _type(w, field, shown);
          await _enter(w);
          expect((encoded(w.saved), w.c.canUndo), (encoded(data), false), reason: '$units $field');
        }
        await t.pumpWidget(const SizedBox());
      }
    });

    group('in feet and inches', () {
      const display = {
        'scaled': true,
        'units': 'imperial',
        'display': {'feetInches': true},
      };

      testWidgets('shows a typed length as it was typed, to 1/64 in', (t) async {
        final w = await _open(
          t,
          data: planOf(walls: [wall('a', 0, 0, 4, 0)], openings: [window('o', 'a', 1, 1)], more: display),
          select: ['a'],
        );
        for (final text in ["12' 3 5/16\"", "12' 3 11/32\"", "12' 3 21/64\"", "12' 1/64\""]) {
          await _type(w, 'length', text);
          await _enter(w);
          expect(_shown(w, 'length'), text);
        }
        expect((w.saved['a']! as PlanWall).length, 3.657996875);
        await _type(w, 'x', "-1' 2 3/64\"");
        await _enter(w);
        expect(_shown(w, 'x'), "-1' 2 3/64\"");
        w.plan.select(['o']);
        await w.settle();
        for (final (field, text) in [('width', "2' 7 1/32\""), ('offset', "0' 5/64\"")]) {
          await _type(w, field, text);
          await _enter(w);
          expect(_shown(w, field), text, reason: field);
        }
      });

      testWidgets('that is left or entered without an edit changes nothing', (t) async {
        // No whole number of 1/64 in.
        final data = planOf(
          walls: [wall('a', 0.1, 0.2, 3.3, 1.7)],
          openings: [window('o', 'a', 1.0001, 0.7777)],
          symbols: [symbol('s', 'bed', 'furniture', 1.0123, 2.0456)],
          more: display,
        );
        final w = await _open(t, data: data);
        for (final (id, fields) in [
          ('a', ['length', 'angle', 'x', 'y']),
          ('o', ['width', 'offset']),
          ('s', ['x', 'y', 'width', 'height', 'angle']),
        ]) {
          w.plan.select([id]);
          await w.settle();
          for (final field in fields) {
            final shown = _shown(w, field);
            await t.ensureVisible(find.byKey(planFieldKey(field)));
            await t.tap(find.byKey(planFieldKey(field)));
            await w.settle();
            await _enter(w);
            // Typed and put back, and left.
            await _type(w, field, '$shown ');
            await _type(w, field, shown);
            await t.sendKeyEvent(LogicalKeyboardKey.tab);
            await w.settle();
            expect(w.plan.text, isNull);
            expect((encoded(w.saved), w.c.canUndo), (encoded(data), false), reason: '$id $field');
          }
        }
      });
    });

    testWidgets('that moves or turns shows its unit until one is typed', (t) async {
      for (final (more, unit) in [
        (const <String, Object?>{}, null),
        (const {'scaled': true}, 'm'),
        (const {'scaled': true, 'units': 'imperial'}, 'ft'),
      ]) {
        final w = await _open(
          t,
          data: planOf(walls: rectangle(0, 0, 4, 3), more: more),
          select: ['s', 'e'],
        );
        Finder shows(String field, String unit) =>
            find.descendant(of: find.byKey(planFieldKey(field)), matching: find.text(unit));
        for (final field in ['right', 'up']) {
          for (final other in ['m', 'ft']) {
            expect(shows(field, other), other == unit ? findsOneWidget : findsNothing, reason: '$field $unit');
          }
        }
        expect(shows('turn', '°'), findsOneWidget);
        if (unit != null) {
          await _type(w, 'right', '20');
          expect(shows('right', unit), findsOneWidget);
          await _type(w, 'right', '20 cm');
          expect(shows('right', unit), findsNothing);
        }
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('of a wall sets its angle and its start', (t) async {
      final w = await _open(
        t,
        data: planOf(walls: [wall('a', 1, 1, 4, 1)]),
        select: ['a'],
      );
      await _type(w, 'angle', '90');
      await _enter(w);
      var it = w.saved['a']! as PlanWall;
      expect(it.a, const PlanPoint(1, 1));
      expect(it.b.distanceTo(const PlanPoint(1, 4)), closeTo(0, 1e-6));
      await _type(w, 'x', '0');
      await _enter(w);
      await _type(w, 'y', '-2');
      await _enter(w);
      it = w.saved['a']! as PlanWall;
      expect(it.a.distanceTo(const PlanPoint(0, -2)), closeTo(0, 1e-6));
      expect(it.length, closeTo(3, 1e-6));
      expect(_steps(w), 3);
    });

    testWidgets('of a door sets its width and place, and its buttons the rest', (t) async {
      final w = await _open(
        t,
        data: planOf(walls: [wall('a', 0, 0, 5, 0)], openings: [door('d', 'a', 1, 0.9)]),
        select: ['d'],
      );
      await _type(w, 'width', '1.2');
      await _enter(w);
      await _type(w, 'offset', '0');
      await _enter(w);
      await t.tap(find.text('End'));
      await w.settle();
      await t.tap(find.text('Right'));
      await w.settle();
      var it = w.saved['d']! as PlanOpening;
      expect((it.width, it.offset, it.hinge, it.swing), (1.2, 0, WallEnd.b, WallSide.right));
      await t.tap(find.text('Window'));
      await w.settle();
      it = w.saved['d']! as PlanOpening;
      expect(it.kind, OpeningKind.window);
      expect(find.text('Hinge at'), findsNothing);
    });

    testWidgets('of a symbol sets its label, size, place and angle', (t) async {
      final w = await _open(
        t,
        data: planOf(symbols: [symbol('c', 'chair', 'furniture', 1, 1)]),
        select: ['c'],
      );
      for (final (field, text) in [
        ('label', 'Armchair'),
        ('x', '2'),
        ('y', '-1'),
        ('width', '0.8'),
        ('height', '0.7'),
        ('angle', '30'),
      ]) {
        await t.ensureVisible(find.byKey(planFieldKey(field)));
        await _type(w, field, text);
        await _enter(w);
      }
      final it = w.saved['c']! as PlanSymbol;
      expect((it.label, it.at.x, it.at.y, it.width, it.height, it.angle), ('Armchair', 2, -1, 0.8, 0.7, 30));
    });

    testWidgets('of several moves and turns them all', (t) async {
      final w = await _open(
        t,
        data: planOf(walls: rectangle(0, 0, 4, 3)),
        select: ['s', 'e', 'n', 'w'],
      );
      await _type(w, 'right', '1.5');
      await _enter(w);
      expect((w.saved['s']! as PlanWall).a.x, closeTo(1.5, 1e-9));
      expect(_shown(w, 'right'), '');
      await _type(w, 'up', '-1');
      await _enter(w);
      expect((w.saved['s']! as PlanWall).a.y, closeTo(-1, 1e-9));
      expect(_steps(w), 2);
    });

    testWidgets('that is refused gives way to the next one', (t) async {
      final w = await _open(t, select: ['s']);
      await _type(w, 'length', 'long');
      await _enter(w);
      await _type(w, 'angle', '10');
      expect(w.plan.text!.controller.text, '10');
      expect(_shown(w, 'length'), isNot('long'));
    });

    testWidgets('writes before a command, and holds it back while it is refused', (t) async {
      final w = await _open(t, select: ['s']);
      await _type(w, 'length', '7');
      expect(w.plan.duplicate(), isTrue);
      await w.settle();
      expect(w.saved.walls, hasLength(5));
      expect((w.saved['s']! as PlanWall).length, closeTo(7, 1e-9));
      w.plan.select(['s']);
      await w.settle();
      await _type(w, 'length', 'long');
      expect(w.plan.duplicate(), isFalse);
      expect(w.saved.walls, hasLength(5));
    });

    group('with a change elsewhere', () {
      testWidgets('keeps a number for one that is as it was, and writes it in the new plan', (t) async {
        final w = await _open(t, select: ['s']);
        await _type(w, 'x', '-3');
        final other = switch (PlanCommands(w.saved).setWallLength('s', 5)) {
          PlanChanged(:final data) => data,
          _ => throw StateError('refused'),
        };
        w.outside(other);
        await w.settle();
        expect(_shown(w, 'x'), '-3');
        expect(_shown(w, 'length'), other.labels.length(5));
        await _enter(w);
        await t.tap(find.byKey(outsideKey));
        await w.settle();
        final wall = w.saved['s']! as PlanWall;
        expect(wall.a.x, closeTo(-3, 1e-9));
        expect(wall.length, closeTo(5, 1e-9), reason: 'the other change is there');
        expect(w.record!.isConflicted, isFalse);
      });

      testWidgets('keeps a name beside the one from elsewhere', (t) async {
        final w = await _open(t, data: _named, select: ['r']);
        await _type(w, 'name', 'Library');
        w.outside(
          planOf(
            walls: rectangle(0, 0, 4, 3),
            rooms: [
              room('r', 'Studio', ['s', 'e', 'n', 'w'], 2, 1),
            ],
          ),
        );
        await w.settle();
        expect(_shown(w, 'name'), 'Library');
        expect(w.saved.rooms.single.name, 'Library');
        expect(w.record!.conflicts, hasLength(1));
      });

      testWidgets('writes a name to no other item', (t) async {
        final w = await _open(t, data: _named, select: ['r']);
        await _type(w, 'name', 'Library');
        w.outside(
          planOf(
            walls: rectangle(0, 0, 4, 3),
            rooms: [
              room('q', 'Studio', ['s', 'e', 'n', 'w'], 2, 1),
            ],
          ),
        );
        await w.settle();
        expect(w.plan.text, isNull);
        await _enter(w);
        final kept = w.saved.rooms.single;
        expect((kept.id, kept.name), ('r', 'Library'));
        expect(w.record!.conflicts, hasLength(1), reason: 'the other version is there');
      });
    });

    testWidgets('with another selection writes the first item only', (t) async {
      final w = await _open(t, select: ['s']);
      final before = (w.saved['n']! as PlanWall).length;
      await _type(w, 'length', '7');
      await w.click(w.place(const PlanPoint(2, 4)));
      expect((w.saved['s']! as PlanWall).length, closeTo(7, 1e-9));
      expect((w.saved['n']! as PlanWall).length, closeTo(before, 1e-9));
    });

    for (final (name, end) in <(String, Future<void> Function(PlanWorld))>[
      ('the panel is closed', (w) async => w.plan.showsDetails = false),
      ('Focus view is left', (w) async => w.c.leaveFocusView()),
      ('the page is saved', (w) async => w.c.commitOpenEditors()),
    ]) {
      testWidgets('writes a name when $name', (t) async {
        final w = await _open(t, data: _named, select: ['r']);
        await _type(w, 'name', 'Library');
        await end(w);
        await w.settle();
        expect(w.saved.rooms.single.name, 'Library');
        expect(t.takeException(), isNull);
      });
    }

    for (final (name, end) in <(String, Future<void> Function(PlanWorld))>[
      ('the page turns read-only', (w) async => w.c.readOnly = true),
      ('the type is disallowed', (w) async => w.c.disallowedTypes = const {PlanCodec.id}),
      ('Focus view is left', (w) async => w.c.leaveFocusView()),
    ]) {
      testWidgets('writes a name and drops a number when $name', (t) async {
        for (final (field, text) in [('name', 'Library'), ('length', '7')]) {
          final w = await _open(t, data: _named, select: [field == 'name' ? 'r' : 's']);
          await _type(w, field, text);
          await end(w);
          await w.settle();
          expect(w.saved.rooms.single.name, field == 'name' ? 'Library' : 'Office');
          expect((w.saved['s']! as PlanWall).length, 4);
          expect(t.takeException(), isNull);
          await t.pumpWidget(const SizedBox());
        }
      });
    }

    testWidgets('writes a name before an undo, which takes it back', (t) async {
      final w = await _open(t, data: _named, select: ['r']);
      await _type(w, 'name', 'Library');
      w.plan.undo();
      await w.settle();
      expect((w.saved.rooms.single.name, w.plan.text, _shown(w, 'name')), ('Office', null, 'Office'));
      w.plan.redo();
      await w.settle();
      expect((w.saved.rooms.single.name, _shown(w, 'name')), ('Library', 'Library'));
    });

    testWidgets('writes a name to a box that is deleted elsewhere, which stays', (t) async {
      final w = await _open(t, data: _named, select: ['r']);
      await _type(w, 'name', 'Library');
      w.c.applyExternal(w.c.page.removeNode(w.id), save: false);
      await w.settle();
      expect(w.saved.rooms.single.name, 'Library');
      expect(t.takeException(), isNull);
    });

    testWidgets('keeps a number typed for a wall when the plan is changed elsewhere, also in the frame of Enter', (t) async {
      for (final sameFrame in [false, true]) {
        final w = await _open(t, data: _named, select: ['s']);
        await _type(w, 'length', '7');
        w.outside((edit(_named).renameRoom('r', 'Theirs') as PlanChanged).data);
        if (!sameFrame) await w.settle();
        await _enter(w);
        expect(((w.saved['s']! as PlanWall).length, w.saved.rooms.single.name), (7, 'Theirs'));
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('keeps what is typed while the app is away', (t) async {
      final w = await _open(t, select: ['s']);
      await _type(w, 'length', '7');
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      // As the focus manager does on a desktop.
      FocusManager.instance.primaryFocus!.unfocus();
      await w.settle();
      expect((w.c.canUndo, w.plan.text?.controller.text), (false, '7'));
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await w.settle();
      expect(_shown(w, 'length'), '7');
    });
  });

  group('the plan tab', () {
    testWidgets('shows a tracing image whose place no unit can say', (t) async {
      for (final (more, shown) in [
        (const {'units': 'metric'}, '1e+308 m'),
        (const {'units': 'imperial'}, '? ft'),
        (
          const {
            'units': 'imperial',
            'display': {'feetInches': true},
          },
          '?\'',
        ),
        (const {'units': 'imperial', 'scaled': false}, '?'),
      ]) {
        final w = await _open(
          t,
          data: planOf(
            more: {
              'scaled': true,
              ...more,
              'image': tracing(more: {'at': [1e308, 0]}),
            },
          ),
        );
        await t.tap(find.byKey(planDetailsTabKey(PlanDetailsTab.plan)));
        await w.settle();
        expect(t.takeException(), isNull, reason: '$more');
        expect(_shown(w, 'image-x'), shown, reason: '$more');
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('sets units, decimals and layers', (t) async {
      final w = await _open(t);
      await t.tap(find.byKey(planDetailsTabKey(PlanDetailsTab.plan)));
      await w.settle();
      expect(find.text('Units'), findsOneWidget);
      expect(find.text('Use 1 unit = 1 m'), findsOneWidget);
      await t.tap(find.text('Imperial'));
      await w.settle();
      expect((w.saved.units, w.saved.labels.feetInches), (PlanUnits.imperial, true));
      w.c.undo();
      await w.settle();
      expect((w.saved.units, w.saved.labels.feetInches), (PlanUnits.metric, false), reason: 'one step');
      await t.tap(find.text('Imperial'));
      await w.settle();
      await t.tap(find.text('2'));
      await t.pumpAndSettle();
      await t.tap(find.text('3'));
      await t.pumpAndSettle();
      expect(w.saved.labels.decimals, 3);
      await t.ensureVisible(find.byKey(const ValueKey('plan-layer-furniture-lock')));
      await w.settle();
      await t.tap(find.byKey(const ValueKey('plan-layer-furniture-lock')));
      await w.settle();
      await t.tap(find.byKey(const ValueKey('plan-layer-furniture-show')));
      await w.settle();
      final layer = w.saved.layer(PlanLayer.furniture);
      expect((layer.visible, layer.locked), (false, true));
      expect(find.text('Furniture, hidden, locked'), findsOneWidget);
    });

    testWidgets('sets the scale from a selected wall', (t) async {
      final w = await _open(t, data: planOf(walls: [wall('a', 0, 0, 4, 0), wall('b', 0, 1, 2, 1)]));
      w.plan.showDetailsTab(PlanDetailsTab.plan);
      await w.settle();
      expect(find.text(ActivePlan.scaleHint), findsOneWidget);
      expect(w.plan.setScale('8'), isFalse);
      expect(w.plan.notice?.text, ActivePlan.scaleHint);
      w.plan
        ..select(['a'])
        ..askScale();
      await w.settle();
      t.testTextInput.enterText('8');
      await w.settle();
      await _enter(w);
      expect((w.saved['a']! as PlanWall).length, closeTo(8, 1e-9));
      expect((w.saved['b']! as PlanWall).length, closeTo(4, 1e-9));
      expect((w.saved.scaled, _steps(w)), (true, 1));
    });
  });

  testWidgets('two names on one room are said to be that, not to be on none', (t) async {
    final data = planOf(
      walls: rectangle(0, 0, 4, 3),
      rooms: [
        for (final id in ['p', 'q']) room(id, 'Room $id', ['s', 'e', 'n', 'w'], 2, 1),
      ],
    );
    final w = await _open(t, data: data, select: ['p']);
    expect(find.text('This room has two names. Delete one of them.'), findsOneWidget);
    expect(find.text('This name isn\'t on a closed room.'), findsNothing);
    w.plan.showDetailsTab(PlanDetailsTab.items);
    await w.settle();
    expect(find.text('Room p'), findsOneWidget);
    expect(find.text('no room'), findsNothing);
  });

  group('the list', () {
    Future<PlanWorld> items(WidgetTester t, PlanData data) async {
      final w = await _open(t, data: data);
      await t.tap(find.byKey(planDetailsTabKey(PlanDetailsTab.items)));
      await w.settle();
      return w;
    }

    testWidgets('makes only the rows in view of 1,000 walls', (t) async {
      final w = await items(t, planOf(walls: [for (var i = 0; i < 1000; i++) wall('w$i', 0, i, 3, i)]));
      PlanItemList.rowsMade = 0;
      w.plan.select(['w3']);
      await w.settle();
      expect(PlanItemList.rowsMade, inInclusiveRange(1, 120));
      expect(find.text('Wall 1'), findsOneWidget);
      expect(find.text('Wall 900'), findsNothing);
    });

    testWidgets('says each item, its size and its state, and selects it', (t) async {
      final semantics = t.ensureSemantics();
      final w = await items(t, _states);
      for (final label in [
        'Wall 1, 4.00 m',
        'Door without a wall, 0.90 m, needs repair',
        'Office, 12.00 m²',
        'Chair, hidden',
        'Light, locked',
        'Item that needs repair, needs repair',
      ]) {
        expect(find.bySemanticsLabel(label), findsOneWidget, reason: label);
      }
      await t.tap(find.text('Wall 1'));
      await w.settle();
      expect(w.plan.selection.selected, {'s'});
      expect(t.getSemantics(find.bySemanticsLabel('Wall 1, 4.00 m')), isSemantics(isSelected: true, isButton: true));
      // These have nothing on the drawing to press.
      await t.tap(find.text('Door without a wall'));
      await w.settle();
      expect(w.plan.selection.selected, {'lone'});
      await t.tap(find.text('Item that needs repair'));
      await w.settle();
      expect(w.plan.selection.places, {(list: PlanList.symbols, index: 2)});
      expect(w.plan.deleteSelection(), isTrue);
      expect(w.saved.itemsOf(PlanList.symbols), hasLength(2));
      semantics.dispose();
    });

    testWidgets('says why a hidden or locked item is not selected, with the way out', (t) async {
      final w = await items(t, _states);
      for (final (row, id, action) in [('Chair', 'c', 'Show'), ('Light', 'l', 'Unlock')]) {
        await t.tap(find.text(row));
        await w.settle();
        expect(w.plan.selection.isEmpty, isTrue);
        expect(w.plan.notice?.actionLabel, startsWith(action));
        await t.tap(find.byKey(planNoticeActionKey));
        await w.settle();
        await t.tap(find.text(row));
        await w.settle();
        expect(w.plan.selection.selected, {id});
        w.plan.clearSelection();
      }
    });

    testWidgets('is worked with the keyboard', (t) async {
      final w = await items(t, _states);
      Focus.of(t.element(find.byKey(planItemListKey))).requestFocus();
      await w.settle();
      await w.key(LogicalKeyboardKey.arrowDown);
      await w.key(LogicalKeyboardKey.enter);
      expect(w.plan.selection.selected, {'e'});
      await w.key(LogicalKeyboardKey.home);
      await w.key(LogicalKeyboardKey.space);
      expect(w.plan.selection.selected, {'s'});
      await w.key(LogicalKeyboardKey.end);
      await w.key(LogicalKeyboardKey.enter);
      expect(w.plan.selection.places, hasLength(1));
      await w.key(LogicalKeyboardKey.escape);
      expect(w.hasFocus, isTrue);
    });

    testWidgets('brings what is selected into view', (t) async {
      final w = await items(t, _states);
      w.state.view.panBy(const Offset(4000, 0));
      await w.settle();
      expect(w.plan.isSelectionInView, isFalse);
      await t.tap(find.text('Wall 1'));
      await w.settle();
      expect(w.plan.isSelectionInView, isTrue);
    });
  });

  testWidgets('several items show what they share', (t) async {
    final w = await _open(
      t,
      data: planOf(walls: [wall('a', 0, 0, 4, 0), wall('b', 0, 1, 4, 1), wall('c', 0, 2, 0, 5)]),
      select: ['a', 'b'],
    );
    expect(find.text('2 items selected'), findsOneWidget);
    expect(find.text(w.saved.labels.length(4)), findsOneWidget);
    w.plan.select(['a', 'c']);
    await w.settle();
    expect(find.text('Different'), findsNWidgets(2));
    expect(find.text('Structure'), findsOneWidget);
  });

  testWidgets('every control has a label', (t) async {
    final semantics = t.ensureSemantics();
    final w = await _open(t);
    for (final tab in PlanDetailsTab.values) {
      w.plan.showDetailsTab(tab);
      for (final ids in [
        ['s'],
        ['chair'],
        ['s', 'chair'],
      ]) {
        w.plan.select(ids);
        await w.settle();
        await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
      }
    }
    semantics.dispose();
  });

  testWidgets('Delete on a control of the panel deletes the items, not the box', (t) async {
    final w = await _open(
      t,
      data: planOf(walls: [wall('a', 0, 0, 4, 0), wall('b', 0, 1, 4, 1)]),
      select: ['a'],
    );
    for (final key in [LogicalKeyboardKey.delete, LogicalKeyboardKey.backspace]) {
      Focus.of(t.element(find.descendant(of: find.byKey(planDetailsCloseKey), matching: find.byType(Icon))))
          .requestFocus();
      await w.settle();
      expect(w.hasFocus, isFalse);
      await w.key(key);
      expect(w.record, isNotNull);
      expect(w.saved.walls.map((wall) => wall.id), ['b']);
    }
  });
}

final PlanData _named = planOf(
  walls: rectangle(0, 0, 4, 3),
  rooms: [
    room('r', 'Office', ['s', 'e', 'n', 'w'], 2, 1),
  ],
);

/// An item of each state the list tells.
final PlanData _states = planOf(
  more: {
    'scaled': true,
    'layers': {
      'furniture': {'visible': false, 'locked': false},
      'electrical': {'visible': true, 'locked': true},
    },
  },
  walls: rectangle(0, 0, 4, 3),
  openings: [door('lone', 'none', 0, 0.9)],
  rooms: [
    room('r', 'Office', ['s', 'e', 'n', 'w'], 2, 1),
  ],
  symbols: [
    symbol('c', 'chair', 'furniture', 1, 1),
    symbol('l', 'light', 'electrical', 3, 1),
    {...symbol('odd', 'fountain', 'plumbing', 2, 2)},
  ],
);
