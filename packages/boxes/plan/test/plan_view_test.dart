// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_painter.dart';
import 'package:noted_box_plan/src/ui/plan_scene.dart';
import 'package:noted_box_plan/src/ui/plan_summary.dart';

import 'plan_test_support.dart';
import 'plan_ui_support.dart';

final PlanData _room = planOf(
  more: {'scaled': true},
  walls: rectangle(0, 0, 4, 3),
  openings: [door('d', 's', 1, 0.9)],
  rooms: [
    room('r', 'Kitchen', ['s', 'e', 'n', 'w']),
  ],
);

final PlanData _larger = planOf(walls: rectangle(0, 0, 40, 30));

void main() {
  group('on the page', () {
    testWidgets('a click selects the box and the plan takes no keyboard', (t) async {
      final w = PlanWorld(t, _room);
      await w.pump();
      await w.click(w.middle);
      expect(w.c.selectedId, w.id);
      expect(w.c.editingId, isNull);
      expect(w.c.focusViewId, isNull);
      await w.key(LogicalKeyboardKey.delete);
      expect(w.record, isNull);
    });

    testWidgets('a drag of the grip moves the box, and nothing is worked out for it', (t) async {
      final w = PlanWorld(t, _room);
      await w.pump();
      final before = w.record!.bounds, built = PlanScene.built;
      final grip = t.getTopLeft(find.byType(PlanBoxView)) + const Offset(200, -6);
      await t.dragFrom(grip, const Offset(60, 40), kind: PointerDeviceKind.mouse);
      await w.settle();
      expect(w.record!.bounds.x, closeTo(before.x + 60, 1));
      expect(w.record!.bounds.y, closeTo(before.y + 40, 1));
      expect(PlanScene.built, built);
    });

    testWidgets('Edit plan enters Focus view', (t) async {
      final w = PlanWorld(t, _room);
      await w.pump();
      await w.click(t.getCenter(find.byKey(planEditButtonKey)));
      expect(w.c.focusViewId, w.id);
      expect(w.hasFocus, isTrue);
      expect(find.byKey(planEditButtonKey), findsNothing);
    });

    testWidgets('a double click enters Focus view', (t) async {
      final w = PlanWorld(t, _room);
      await w.pump();
      await t.tapAt(w.middle, kind: PointerDeviceKind.mouse);
      await t.pump(const Duration(milliseconds: 60));
      await t.tapAt(w.middle, kind: PointerDeviceKind.mouse);
      await t.pump(const Duration(milliseconds: 400));
      await w.settle();
      expect(w.c.focusViewId, w.id);
      expect(w.hasFocus, isTrue);
    });

    testWidgets('Tab doesn\'t get into the box, which would count as edited', (t) async {
      final w = PlanWorld(t, _room);
      await w.pump();
      for (var i = 0; i < 30; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
        expect(w.c.editingId, isNull);
      }
    });

    testWidgets('the wheel is the canvas\'s', (t) async {
      final w = PlanWorld(t, _room);
      await w.pump();
      final before = w.viewport, top = t.getTopLeft(w.surface);
      await w.wheel(w.middle, 30);
      expect(w.viewport, before);
      expect(t.getTopLeft(w.surface).dy, lessThan(top.dy));
    });

    testWidgets('an outside change is shown whole', (t) async {
      final w = PlanWorld(t, _room);
      await w.pump();
      final scale = w.viewport.scale;
      w.outside(_larger);
      await w.settle();
      expect(w.state.frame!.scene.data, _larger);
      expect(w.viewport.scale, lessThan(scale / 5));
    });

    testWidgets('the same plan read again isn\'t worked out again', (t) async {
      final w = PlanWorld(t, _room);
      await w.pump();
      final built = PlanScene.built;
      w.outside(reread(_room));
      await w.settle();
      expect(PlanScene.built, built);
    });

    testWidgets('an empty plan says so', (t) async {
      final w = PlanWorld(t, PlanData.empty());
      await w.pump();
      expect(find.text('Nothing is drawn yet. Select Edit plan to draw.'), findsOneWidget);
      w.c.readOnly = true;
      await w.settle();
      expect(find.text('Nothing is drawn yet'), findsOneWidget);
      w.c.readOnly = false;
      w.outside(
        planOf(
          walls: [wall('w', 0, 0, 1, 0)],
          more: {
            'layers': {
              'structure': {'visible': false},
            },
          },
        ),
      );
      await w.settle();
      expect(find.text('All layers with items are hidden.'), findsOneWidget);
      w.outside(planOf(openings: [door('d', 'gone', 0, 0.9)]));
      await w.settle();
      expect(find.text('The items of this plan have no place on the drawing. Details lists them.'), findsOneWidget);
      w.outside(
        planOf(
          openings: [door('d', 'gone', 0, 0.9)],
          symbols: [symbol('c', 'chair', 'furniture', 1, 1)],
          more: {
            'layers': {
              'furniture': {'visible': false},
            },
          },
        ),
      );
      await w.settle();
      expect(find.textContaining('Some items are on hidden layers, and the others'), findsOneWidget);
      w.outside(PlanData.empty());
      await w.settle();
      await w.enter();
      expect(find.text('Pick the Wall tool, then click where a wall starts.'), findsOneWidget);
      await w.key(LogicalKeyboardKey.keyW);
      expect(find.textContaining('where a wall starts'), findsNothing);
    });
  });

  group('read-only', () {
    testWidgets('a page has no way to edit, and its Focus view pans', (t) async {
      final w = PlanWorld(t, _room);
      w.c.readOnly = true;
      await w.pump();
      expect(find.byKey(planEditButtonKey), findsNothing);
      await t.tapAt(w.middle, kind: PointerDeviceKind.mouse);
      await t.pump(const Duration(milliseconds: 60));
      await t.tapAt(w.middle, kind: PointerDeviceKind.mouse);
      await t.pump(const Duration(milliseconds: 400));
      expect(w.c.focusViewId, isNull);

      await w.enter();
      final at = w.middle, under = w.under(at);
      await t.dragFrom(at, const Offset(50, 20), kind: PointerDeviceKind.mouse);
      await w.settle();
      expectPoint(w.under(at + const Offset(50, 20)), under.x, under.y);
    });

    testWidgets('a page that turns read-only in Focus view keeps the view', (t) async {
      final w = PlanWorld(t, _room);
      await w.pump();
      await w.enter();
      await w.wheel(w.middle, -200);
      final before = w.viewport;
      w.c.readOnly = true;
      await w.settle();
      expect(w.state.widget.editing, isFalse);
      expect(w.viewport, before);
    });

    testWidgets('a sealed box in Focus view isn\'t deleted by Delete', (t) async {
      final w = PlanWorld(t, _room, sealed: true);
      await w.pump();
      expect(find.byKey(planEditButtonKey), findsNothing);
      await w.enter();
      expect(w.hasFocus, isTrue);
      await w.key(LogicalKeyboardKey.delete);
      expect(w.record, isNotNull);
    });

    testWidgets('a type the page disallows shows its text, in Focus view too', (t) async {
      final w = PlanWorld(t, _room);
      await w.pump();
      await w.enter();
      w.c.disallowedTypes = {PlanCodec.id};
      await w.settle();
      expect(w.c.focusViewId, isNull);
      expect(find.byType(PlanBoxView), findsNothing);
      expect(find.textContaining('Kitchen: 12.00 m²'), findsOneWidget);
    });

    testWidgets('without a page there is the drawing and no control', (t) async {
      final state = await pumpView(t, _room);
      expect(state.frame!.shapes, isNotEmpty);
      expect(find.byKey(planStatusKey), findsOneWidget);
      expect(find.byKey(planEditButtonKey), findsNothing);
      expect(find.byKey(planFitButtonKey), findsNothing);
      expect(find.byType(GestureDetector), findsNothing);
    });
  });

  group('Focus view', () {
    for (final key in [LogicalKeyboardKey.delete, LogicalKeyboardKey.backspace]) {
      testWidgets('has the keyboard, so ${key.keyLabel} doesn\'t delete the box', (t) async {
        final w = PlanWorld(t, _room);
        await w.pump();
        await w.click(w.middle);
        await w.key(LogicalKeyboardKey.f11);
        expect(w.c.focusViewId, w.id);
        expect(w.hasFocus, isTrue);
        await w.key(key);
        expect(w.record, isNotNull);
      });
    }

    testWidgets('has the keyboard when it is entered from the box\'s menu', (t) async {
      final w = PlanWorld(t, _room);
      await w.pump();
      await w.click(w.middle, buttons: kSecondaryButton);
      await t.tap(find.text('Focus view').last);
      await t.pumpAndSettle();
      expect(w.c.focusViewId, w.id);
      expect(w.hasFocus, isTrue);
    });

    testWidgets('takes the keyboard back with a press', (t) async {
      final w = PlanWorld(t, _room);
      await w.pump();
      await w.enter();
      await t.tap(find.byKey(outsideKey));
      await w.settle();
      expect(w.hasFocus, isFalse);
      await w.click(w.middle);
      expect(w.hasFocus, isTrue);
    });

    testWidgets('gives the keyboard back to the canvas when it is left', (t) async {
      for (final fromButton in [false, true]) {
        final w = PlanWorld(t, _room);
        await w.pump();
        await w.enter();
        if (fromButton) {
          Focus.of(t.element(find.descendant(of: find.byKey(planFitButtonKey), matching: find.byType(Icon))))
              .requestFocus();
          await w.settle();
          expect(w.hasFocus, isFalse);
        }
        await w.key(LogicalKeyboardKey.escape);
        expect(w.c.focusViewId, isNull);
        expect(w.c.editingId, isNull);
        expect(w.c.selectedId, w.id);
        await w.key(LogicalKeyboardKey.delete);
        expect(w.record, isNull);
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('gives the keyboard to the canvas when a field beside it had it before', (t) async {
      final w = PlanWorld(t, _room);
      await w.pump();
      await t.tap(find.byKey(outsideKey));
      await w.settle();
      await w.enter();
      expect(w.hasFocus, isTrue);
      w.c.leaveFocusView();
      await w.settle();
      expect(FocusManager.instance.primaryFocus!.debugLabel, 'PageCanvas');
      expect(w.c.editingId, isNull);
    });

    testWidgets('an outside change shows where the user is', (t) async {
      final w = PlanWorld(t, _room);
      await w.pump();
      await w.enter();
      final before = w.viewport;
      w.outside(_larger);
      await w.settle();
      expect(w.state.frame!.scene.data, _larger);
      expect(w.viewport, before);
      expect(w.hasFocus, isTrue);
    });

    testWidgets('a box deleted elsewhere takes it down', (t) async {
      final w = PlanWorld(t, _room);
      await w.pump();
      await w.enter();
      await t.sendKeyDownEvent(LogicalKeyboardKey.space);
      w.c.applyExternal(w.c.page.removeNode(w.id), save: false);
      await w.settle();
      expect(find.byType(PlanBoxView), findsNothing);
      // Nothing of it listens any longer.
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.sendKeyUpEvent(LogicalKeyboardKey.space);
      expect(t.takeException(), isNull);
    });

    testWidgets('Space is let go when the keyboard or the window is left', (t) async {
      final w = PlanWorld(t, _room);
      await w.pump();
      await w.enter();
      MouseCursor cursor() =>
          t.widget<MouseRegion>(find.ancestor(of: w.surface, matching: find.byType(MouseRegion)).first).cursor;
      await t.sendKeyDownEvent(LogicalKeyboardKey.space);
      await w.settle();
      expect(cursor(), SystemMouseCursors.grab);
      await t.tap(find.byKey(outsideKey));
      await w.settle();
      expect(w.hasFocus, isFalse);
      expect(cursor(), MouseCursor.defer);
      await t.sendKeyUpEvent(LogicalKeyboardKey.space);

      await w.click(w.middle);
      await t.sendKeyDownEvent(LogicalKeyboardKey.space);
      await w.settle();
      expect(cursor(), SystemMouseCursors.grab);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await w.settle();
      expect(w.hasFocus, isTrue, reason: 'the focus alone doesn\'t tell');
      expect(cursor(), MouseCursor.defer);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.sendKeyUpEvent(LogicalKeyboardKey.space);
    });

    testWidgets('Space goes nowhere else', (t) async {
      final w = PlanWorld(t, _room);
      await w.pump();
      await w.enter();
      final heard = <KeyEvent>[];
      // The plan's own node sets its handler again with each frame.
      w.state.surfaceFocus.parent!.parent!.onKeyEvent = (_, event) {
        heard.add(event);
        return KeyEventResult.ignored;
      };
      await w.key(LogicalKeyboardKey.space);
      expect(heard, isEmpty);
      await w.key(LogicalKeyboardKey.keyQ);
      expect(heard, isNotEmpty);
    });
  });

  group('the status line', () {
    testWidgets('has the units, or that there is no scale', (t) async {
      for (final (more, text) in [
        (const <String, Object?>{}, 'Unscaled'),
        (const {'units': 'imperial'}, 'Unscaled'),
        (const {'scaled': true}, 'Metric'),
        (const {'units': 'imperial', 'scaled': true}, 'Imperial'),
      ]) {
        await pumpView(t, planOf(more: more, walls: [wall('w', 0, 0, 4, 0)]));
        expect(_status(t), text);
      }
    });

    testWidgets('begins with the tool, on a phone and on a wide window', (t) async {
      final semantics = t.ensureSemantics();
      final said = announced(t);
      for (final width in [390.0, 1200.0]) {
        final w = PlanWorld(t, _room);
        await w.pump(window: Size(width, 800), touch: width < 900);
        await w.enter();
        expect(w.status, startsWith('Metric'));
        for (final (run, text, words) in [
          (() => w.plan.setTool(PlanTool.room), 'Room name', 'Room name tool'),
          (() => w.plan.setTool(PlanTool.symbol), 'Symbol: Table', 'Symbol: Table'),
          (() => w.plan.setSymbol(SymbolKind.chair), 'Symbol: Chair', 'Symbol: Chair'),
        ]) {
          said.clear();
          run();
          await w.settle();
          expect(w.status, startsWith('$text · Metric'), reason: '$width');
          expect(find.bySemanticsLabel(RegExp('^$text · Metric')), findsOneWidget);
          expect(said.where((said) => said.contains(text)), [words]);
        }
        w.plan.setTool(PlanTool.select);
        await w.settle();
        expect(w.status, startsWith('Metric'));
        await t.pumpWidget(const SizedBox());
      }
      semantics.dispose();
    });

    test('drops the tool after all but the count of repairs', () {
      const parts = <PlanStatus>[
        (text: 'Wall', kind: PlanStatusKind.tool),
        (text: 'Metric', kind: PlanStatusKind.fact),
        (text: 'unsaved', kind: PlanStatusKind.problem),
        (text: 'repair', kind: PlanStatusKind.repair),
        (text: 'areas', kind: PlanStatusKind.fact),
      ];
      List<String> of(int count, [Iterable<PlanStatus> from = parts]) => [
        for (final part in partsThatFit(from.toList(), (shown) => shown.length <= count)) part.text,
      ];
      expect(of(5), hasLength(5));
      expect(of(4), ['Wall', 'Metric', 'unsaved', 'repair']);
      expect(of(3), ['Wall', 'unsaved', 'repair']);
      expect(of(2), ['Wall', 'repair']);
      expect(of(1), ['repair']);
      expect(of(1, parts.take(3)), ['Wall']);
      expect(of(0), isEmpty);
      // What to do next stays with the tool, and the line breaks for them.
      final next = [parts[0], (text: 'scale', kind: PlanStatusKind.step), ...parts.skip(2)];
      expect(of(4, next), ['Wall', 'scale', 'unsaved', 'repair']);
      expect(of(3, next), ['Wall', 'scale', 'repair']);
      expect([of(2, next), of(0, next)], everyElement(['Wall', 'scale']));
      expect(of(0, next.skip(1)), ['scale']);
    });

    testWidgets('counts what needs repair', (t) async {
      await pumpView(t, planOf(walls: [wall('a', 0, 0, 4, 0), wall('b', 1, 0, 5, 0)]));
      expect(_status(t), 'Unscaled · 2 items need repair');
      await pumpView(t, planOf(walls: [wall('a', 0, 0, 4, 0)], openings: [door('d', 'a', 3.5, 1)]));
      expect(_status(t), 'Unscaled · 1 item needs repair');
    });

    testWidgets('counts what can\'t be saved', (t) async {
      PlanData read(Map<String, Object?> json) => codec.decode({'v': 1, 'units': 'metric', ...json}, 1);
      final kept = {...wall('w', 0, 0, 4, 0), 'x': double.infinity};
      await pumpView(
        t,
        read({
          'walls': [kept],
        }),
      );
      expect(_status(t), 'Unscaled · 1 item can\'t be saved');
      await pumpView(
        t,
        read({
          'walls': [wall('w', 0, 0, 4, 0)],
          'x': double.infinity,
        }),
      );
      expect(_status(t), 'Unscaled · This plan can\'t be saved');
    });

    testWidgets('says when a plan is too large to check', (t) async {
      await pumpView(t, planOf(walls: [for (var i = 0; i < 1001; i++) wall('w$i', 0, i, 4, i)]));
      expect(_status(t), startsWith('Unscaled · Too large to check'));
    });

    testWidgets('counts the labels without room, and names the kind of area', (t) async {
      final state = await pumpView(t, _room);
      expect(_status(t), 'Metric · Centerline areas');
      expect(state.frame!.hiddenLabels, 0);
      await pumpView(
        t,
        planOf(walls: [wall('long', 0, 0, 100, 0), for (var i = 0; i < 3; i++) wall('w$i', i, 5, i, 5.5)]),
      );
      expect(_status(t), 'Unscaled · 3 labels hidden');
    });

    testWidgets('drops whole parts, and problems last', (t) async {
      final data = planOf(
        more: {'scaled': true},
        walls: [...rectangle(0, 0, 4, 3), wall('a', 6, 0, 9, 0), wall('b', 7, 0, 10, 0)],
        rooms: [
          room('r', 'Kitchen', ['s', 'e', 'n', 'w']),
        ],
      );
      t.view.physicalSize = const Size(1000, 600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final seen = <String>{};
      final semantics = t.ensureSemantics();
      for (var width = 900.0; width >= 120; width -= 4) {
        await pumpView(t, data, size: Size(width, 300));
        seen.add(_status(t).replaceAll(RegExp(r'\d+ labels? hidden'), 'N hidden'));
        final line = t.widget<Text>(find.byKey(planStatusKey));
        final painter = TextPainter(text: line.textSpan, textDirection: TextDirection.ltr)..layout();
        expect(painter.width, lessThanOrEqualTo(t.getSize(find.byKey(planStatusKey)).width), reason: '$width');
        painter.dispose();
        final full = t.widget<Tooltip>(find.byType(Tooltip)).message!;
        expect(full, startsWith('Metric · 2 items need repair · '));
        expect(full, endsWith('Centerline areas'));
        expect(find.bySemanticsLabel(full), findsOneWidget);
        expect(
          find.byIcon(Icons.warning_rounded),
          _status(t).contains('repair') ? findsNothing : findsOneWidget,
          reason: '$width',
        );
      }
      semantics.dispose();
      expect(seen.toList(), [
        'Metric · 2 items need repair · N hidden · Centerline areas',
        'Metric · 2 items need repair · N hidden',
        'Metric · 2 items need repair',
        '2 items need repair',
        '',
      ]);
    });

    testWidgets('leaves a small box to the plan', (t) async {
      final state = await pumpView(t, _room, size: const Size(90, 60));
      expect(find.byKey(planStatusKey), findsNothing);
      expect(state.frame!.viewport.size, const Size(90, 60));
    });
  });

  testWidgets('a box of any size, at any text size, throws nothing', (t) async {
    for (final size in const [Size.zero, Size(0, 200), Size(200, 0), Size(1, 1), Size(121, 109), Size(3000, 40)]) {
      await pumpView(t, _room, size: size);
      expect(t.takeException(), isNull, reason: '$size');
    }
    final w = PlanWorld(t, _room, size: const Size(260, 220));
    await w.pump(textScale: 3);
    expect(t.takeException(), isNull);
    await w.enter();
    expect(t.takeException(), isNull);
  });

  testWidgets('half a character in a name or a label is shown as one that is missing', (t) async {
    final data = planOf(
      walls: rectangle(0, 0, 8, 6),
      rooms: [
        room('r', 'A\ud800', ['s', 'e', 'n', 'w']),
      ],
      symbols: [
        {...symbol('y', 'table', 'furniture', 2, 2), 'label': '\udc00'},
        {...symbol('z', 'table', 'furniture', 6, 2), 'label': 'Lamp \u{1f4a1}'},
      ],
    );
    final state = await pumpView(t, data);
    expect(t.takeException(), isNull);
    expect([
      for (final label in state.frame!.labels) label.lines.first.text!.toPlainText(),
    ], containsAll(['A\ufffd', '\ufffd', 'Lamp \u{1f4a1}']));
    expect(state.frame!.scene.summary, contains('A\ufffd'));
    expect(codec.snapshotText(data), allOf(contains('A\ufffd: '), contains('Table: \ufffd')));
    expect(data.rooms.single.name, 'A\ud800');
    expect(data.symbols.first.label, '\udc00');
  });

  testWidgets('the drawing is one node with the plan\'s summary, and the buttons have labels', (t) async {
    final semantics = t.ensureSemantics();
    final w = PlanWorld(t, _room);
    await w.pump();
    const summary = 'Floor plan, metric. 4 walls, 1 door. Kitchen, centerline area 12.00 m²';
    expect(find.bySemanticsLabel(summary), findsOneWidget);
    expect(
      t.getSemantics(find.byKey(planEditButtonKey)),
      isSemantics(label: 'Edit plan', isButton: true, hasTapAction: true),
    );
    await w.enter();
    final node = t.getSemantics(find.bySemanticsLabel(summary));
    expect(node.childrenCount, 0);
    expect(node, isSemantics(label: summary, isFocusable: true, isFocused: true));
    expect(
      t.getSemantics(find.byKey(planFitButtonKey)),
      isSemantics(tooltip: 'Show the whole plan', isButton: true, hasTapAction: true),
    );
    semantics.dispose();
  });

  group('a summary leaves out what is on a hidden layer:', () {
    final data = planOf(
      walls: rectangle(1, 1, 4, 3),
      openings: [door('d', 's', 1, 0.9), window('o', 'n', 1, 1)],
      rooms: [
        room('r', 'Office', ['s', 'e', 'n', 'w'], 3, 2),
      ],
      symbols: [for (final layer in PlanLayer.values.skip(1)) symbol(layer.name, 'chair', layer.name, 2, 2)],
      pins: [pin('p', 2, 3)],
      more: {'scaled': true},
    );
    String summaryOf(PlanData data) => PlanScene(data).summary;
    PlanData hiding(Iterable<PlanLayer> layers) =>
        layers.fold(data, (data, layer) => changed(data, edit(data).setLayer(layer, visible: false)).data);

    test('all of it shows', () {
      expect(
        summaryOf(data),
        'Floor plan, metric. 4 walls, 1 door, 1 window, 3 symbols, 1 pin. '
        'Office, centerline area 12.00 m\u00b2',
      );
    });

    for (final layer in PlanLayer.values) {
      test(layer.name, () {
        final hidden = hiding([layer]);
        expect(
          summaryOf(hidden),
          layer == PlanLayer.structure
              ? 'Floor plan, metric. 3 symbols'
              : 'Floor plan, metric. 4 walls, 1 door, 1 window, 2 symbols, 1 pin. '
                    'Office, centerline area 12.00 m\u00b2',
        );
        // The box's text has it all, and says that the layer is hidden.
        List<String> linesOf(PlanData data) => const PlanCodec().snapshotText(data).split('\n');
        expect(linesOf(hidden)..remove('Layer ${layer.name}: hidden'), linesOf(data));
      });
    }

    test('every layer', () => expect(summaryOf(hiding(PlanLayer.values)), 'Floor plan, metric'));
  });

  test('a summary says what needs attention, and names ten rooms', () {
    final summary = PlanScene(
      planOf(
        walls: [wall('w', 0, 0, 4, 0)],
        openings: [window('o', 'w', 3.5, 1)],
        rooms: [
          for (var i = 0; i < 12; i++) room('r$i', 'Room $i', ['x$i']),
        ],
      ),
    ).summary;
    expect(summary, startsWith('Floor plan, unscaled. 1 wall, 1 window. Room 0, not in a closed room. '));
    expect(summary, endsWith('Room 9, not in a closed room. 2 more rooms. 1 item needs repair'));
    expect(PlanScene(PlanData.empty()).summary, 'Floor plan, empty');
  });

  testWidgets('the grid is in Focus view only', (t) async {
    final w = PlanWorld(t, _room);
    await w.pump();
    PlanPainter painter() => t.widget<CustomPaint>(w.surface).painter! as PlanPainter;
    expect(painter().showGrid, isFalse);
    await w.enter();
    expect(painter().showGrid, isTrue);
  });
}

String _status(WidgetTester t) => t.widget<Text>(find.byKey(planStatusKey)).textSpan!.toPlainText();
