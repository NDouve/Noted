// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_controls.dart';
import 'package:noted_box_plan/src/ui/plan_detail_controls.dart';
import 'package:noted_box_plan/src/ui/plan_keys.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'plan_rig.dart' show furnished;
import 'plan_test_support.dart';
import 'plan_ui_support.dart';

final class _Host implements CommandHost {
  const _Host(this.controller);

  @override
  final CanvasController controller;

  @override
  Offset? get viewCentre => null;

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<PlanWorld> _open(WidgetTester t, {PlanData? data, bool details = false, bool enter = true}) async {
  final w = PlanWorld(t, data ?? furnished, details: details);
  await w.pump(window: const Size(1400, 800));
  if (enter) await w.enter();
  return w;
}

CommandRegistry _commands(PlanWorld w) => w.canvas.currentState!.commands;

Iterable<Command> _plan(PlanWorld w) => _commands(w).commands.where((command) => command.id.startsWith('noted.plan.'));

Future<void> _run(PlanWorld w, String id) async {
  expect(_commands(w)[id]!.enabled, isTrue, reason: id);
  _commands(w)[id]!.run();
  await w.settle();
}

Future<void> _chord(PlanWorld w, LogicalKeyboardKey key) async {
  await w.t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await w.key(key);
  await w.t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
}

void main() {
  testWidgets('the commands are on only while a plan is edited', (t) async {
    final w = await _open(t, enter: false);
    expect(
      [
        for (final command in _plan(w))
          if (command.enabled) command.id,
      ],
      [PlanCommandIds.insert],
    );
    await w.enter();
    expect(_commands(w)[PlanCommandIds.tool(PlanTool.wall)]!.enabled, isTrue);
    expect(_commands(w)[PlanCommandIds.duplicate]!.enabled, isFalse, reason: 'nothing is selected');
    w.plan.select(['s']);
    expect(_commands(w)[PlanCommandIds.duplicate]!.enabled, isTrue);
    w.c.leaveFocusView();
    await w.settle();
    expect(
      [
        for (final command in _plan(w))
          if (command.enabled) command.id,
      ],
      [PlanCommandIds.insert],
    );
    w.c.readOnly = true;
    expect(_commands(w)[PlanCommandIds.insert]!.enabled, isFalse);
  });

  testWidgets('no command but Insert is on for another page, or on a read-only one', (t) async {
    final w = await _open(t);
    w.plan.select(['s']);
    final page = NotedPage.create(PageMeta.create(id: 'q', title: '', order: 1));
    final other = CanvasController(page, w.c.modules);
    addTearDown(other.dispose);
    Iterable<String> on(CanvasController canvas) => [
      for (final command in w.module.commands(_Host(canvas)))
        if (command.enabled) command.id,
    ];
    expect(on(w.c).length, greaterThan(20));
    expect(on(other), [PlanCommandIds.insert]);
    for (final command in w.module.commands(_Host(other)).skip(1)) {
      command.run();
    }
    expect((w.plan.tool, w.c.canUndo), (PlanTool.select, false));
    // At once, before the view has ended the edit.
    w.c.readOnly = true;
    expect(w.module.active.plan, isNotNull);
    expect(on(w.c), isEmpty);
  });

  testWidgets('one Symbol button has the kinds under it', (t) async {
    final w = await _open(t);
    final bar = planTools.expand((group) => group).where((id) => id.startsWith('noted.plan.symbol'));
    expect(bar, [PlanCommandIds.tool(PlanTool.symbol)]);
    final button = find.byKey(ValueKey(bar.single));
    Color? color() => t.widget<Icon>(find.descendant(of: button, matching: find.byType(Icon))).color;
    expect(color(), isNull);
    await t.tap(button);
    await t.pumpAndSettle();
    await t.tap(find.text('Symbol: Bed'));
    await t.pumpAndSettle();
    expect((w.plan.tool, w.plan.symbolKind), (PlanTool.symbol, SymbolKind.bed));
    expect(color(), Theme.of(t.element(w.surface)).colorScheme.primary);
    expect(w.hasFocus, isTrue);
    await w.click(w.place(const PlanPoint(3, 3)));
    expect(w.saved.symbols.last.kind, SymbolKind.bed);
  });

  testWidgets('the toolbars name exactly the commands there are', (t) async {
    final w = await _open(t);
    final menus = {for (final command in _plan(w)) ...command.menu};
    final bar = planTools.expand((group) => group).toList();
    expect(bar.toSet(), hasLength(bar.length));
    expect(bar.toSet(), {for (final command in _plan(w)) command.id}.difference({...menus, PlanCommandIds.insert}));
    for (final id in menus) {
      expect(_commands(w)[id], isNotNull, reason: id);
    }
    expect(boxTools.expand((group) => group), containsAll(planItemTools.expand((group) => group)));
  });

  testWidgets('a tool has the letter of the drawing, and none works in a text', (t) async {
    final w = await _open(t);
    for (final MapEntry(:key, value: tool) in planToolKeys.entries) {
      final shortcut = _commands(w)[PlanCommandIds.tool(tool)]!.shortcut!;
      expect((shortcut.trigger, shortcut.control, shortcut.shift), (key, false, false));
    }
    expect([
      for (final command in _plan(w))
        if (command.whileEditing) command.id,
    ], isEmpty);
  });

  testWidgets('a tool is picked by its command and by its key', (t) async {
    final w = await _open(t);
    for (final MapEntry(:key, value: tool) in planToolKeys.entries) {
      final other = tool == PlanTool.select ? PlanTool.wall : PlanTool.select;
      w.plan.setTool(other);
      await _run(w, PlanCommandIds.tool(tool));
      expect(w.plan.tool, tool);
      expect(_commands(w)[PlanCommandIds.tool(tool)]!.checked, isTrue);
      w.plan.setTool(other);
      await w.key(key);
      expect(w.plan.tool, tool);
    }
  });

  testWidgets('a key on the drawing does it once, as its command does', (t) async {
    for (final (key, isChord, id, count) in [
      (LogicalKeyboardKey.keyD, true, PlanCommandIds.duplicate, 5),
      (LogicalKeyboardKey.delete, false, PlanCommandIds.delete, 3),
      (LogicalKeyboardKey.backspace, false, PlanCommandIds.delete, 3),
    ]) {
      for (final byCommand in [false, true]) {
        final w = await _open(t, data: planOf(walls: rectangle(0, 0, 4, 3)));
        w.plan.select(['s']);
        await w.settle();
        expect(w.hasFocus, isTrue);
        if (byCommand) {
          await _run(w, id);
        } else {
          isChord ? await _chord(w, key) : await w.key(key);
        }
        expect(w.saved.walls, hasLength(count), reason: '$id $byCommand');
        w.c.undo();
        expect((w.saved.walls.length, w.c.canUndo), (4, false), reason: '$id $byCommand');
        await t.pumpWidget(const SizedBox());
      }
    }
  });

  testWidgets('a key beside the drawing does it once too', (t) async {
    final w = await _open(t, data: planOf(walls: rectangle(0, 0, 4, 3)));
    void focusFit() =>
        Focus.of(t.element(find.descendant(of: find.byKey(planFitButtonKey), matching: find.byType(Icon))))
            .requestFocus();
    w.plan.select(['s']);
    focusFit();
    await w.settle();
    await _chord(w, LogicalKeyboardKey.keyD);
    expect(w.saved.walls, hasLength(5));
    await _chord(w, LogicalKeyboardKey.keyZ);
    expect((w.saved.walls.length, w.c.canUndo), (4, false));
    focusFit();
    await w.settle();
    await w.key(LogicalKeyboardKey.keyV);
    expect((w.plan.tool, w.hasFocus), (PlanTool.select, true));
  });

  testWidgets('a letter typed in a field reaches no command', (t) async {
    final data = planOf(
      walls: rectangle(0, 0, 4, 3),
      rooms: [
        room('r', 'Office', ['s', 'e', 'n', 'w'], 2, 1),
      ],
    );
    final w = await _open(t, data: data, details: true);
    w.plan.select(['r']);
    await w.settle();
    Future<void> letters(String where) async {
      for (final key in [...planToolKeys.keys, LogicalKeyboardKey.delete, LogicalKeyboardKey.backspace]) {
        await w.key(key);
        expect(w.plan.tool, PlanTool.select, reason: '$where ${key.keyLabel}');
      }
      await _chord(w, LogicalKeyboardKey.keyD);
      expect((w.saved.rooms.length, w.saved.walls.length), (1, 4), reason: where);
      expect(w.record, isNotNull);
    }

    await t.tap(find.byKey(planFieldKey('name')));
    await w.settle();
    await letters('panel');
    w.plan
      ..dropText()
      ..editSelection();
    await w.settle();
    expect(find.byKey(planTextKey), findsOneWidget);
    await letters('drawing');
    w.plan.dropText();
    await w.settle();
    await t.tap(find.byKey(outsideKey));
    await w.settle();
    await letters('outside');
    _commands(w)['canvas.find']!.run();
    await w.settle();
    expect(FocusManager.instance.primaryFocus!.context!.findAncestorWidgetOfExactType<TextField>(), isNotNull);
    await letters('find');
  });

  testWidgets('each action does what it says', (t) async {
    final w = await _open(t);
    w.plan.select(['chair']);
    await _run(w, PlanCommandIds.rotateLeft);
    expect((w.saved['chair']! as PlanSymbol).angle, 90);
    await _run(w, PlanCommandIds.rotateRight);
    expect((w.saved['chair']! as PlanSymbol).angle, 0);
    await _run(w, PlanCommandIds.mirrorAcross);
    expect((w.saved['chair']! as PlanSymbol).mirrored, isTrue);
    w.plan.select(['d']);
    final before = w.saved['d']! as PlanOpening;
    await _run(w, PlanCommandIds.flipHinge);
    await _run(w, PlanCommandIds.flipSwing);
    final after = w.saved['d']! as PlanOpening;
    expect((after.hinge != before.hinge, after.swing != before.swing), (true, true));
    await _run(w, PlanCommandIds.symbolOf(SymbolKind.bed));
    expect((w.plan.tool, w.plan.symbolKind), (PlanTool.symbol, SymbolKind.bed));
    await _run(w, PlanCommandIds.details);
    expect(w.plan.showsDetails, isTrue);
    await _run(w, PlanCommandIds.snapping);
    expect(w.plan.snapping, isFalse);
    await _run(w, PlanCommandIds.selectSeveral);
    expect(w.plan.adds, isTrue);
    await _run(w, PlanCommandIds.unitsOf(PlanUnits.imperial));
    expect((w.saved.units, w.saved.labels.feetInches), (PlanUnits.imperial, true));
    await _run(w, PlanCommandIds.feetInches);
    await _run(w, PlanCommandIds.decimals(1));
    expect((w.saved.units, w.saved.labels.feetInches, w.saved.labels.decimals), (PlanUnits.imperial, false, 1));
    await _run(w, PlanCommandIds.lockLayer(PlanLayer.plumbing));
    await _run(w, PlanCommandIds.showLayer(PlanLayer.plumbing));
    expect((w.saved.layer(PlanLayer.plumbing).locked, w.saved.layer(PlanLayer.plumbing).visible), (true, false));
    final scale = w.viewport.scale;
    await _run(w, PlanCommandIds.zoomIn);
    expect(w.viewport.scale, greaterThan(scale));
    await _run(w, PlanCommandIds.zoomOut);
    await _run(w, PlanCommandIds.fit);
    expect(w.viewport.scale, closeTo(scale, 1e-6));
    await _run(w, PlanCommandIds.selectAll);
    expect(w.plan.selection.length, greaterThan(4));
    await _run(w, PlanCommandIds.delete);
    expect(w.saved.walls, isEmpty);
  });

  testWidgets('a name on no room is put on one', (t) async {
    final w = await _open(
      t,
      data: planOf(
        walls: rectangle(0, 0, 4, 3),
        rooms: [
          room('r', 'Office', ['gone'], 2, 1),
        ],
      ),
    );
    w.plan.select(['s']);
    expect(_commands(w)[PlanCommandIds.assignRoom]!.enabled, isFalse);
    w.plan.select(['r']);
    await _run(w, PlanCommandIds.assignRoom);
    await w.click(w.place(const PlanPoint(1, 2)));
    expect(w.saved.rooms.single.face.toSet(), {'s', 'e', 'n', 'w'});
  });

  for (final style in ToolbarStyle.values) {
    testWidgets('every tool can be picked by touch on a phone, ${style.value}', (t) async {
      // The Move image tool is there with an image.
      final w = PlanWorld(t, PlanData.read({...furnished.json, 'image': tracing()}), toolbar: style);
      await w.pump(window: const Size(390, 800), touch: true, field: false);
      await w.enter();
      for (final tool in PlanTool.values.reversed) {
        await t.tap(find.byKey(const ValueKey('toolbar-more')));
        await t.pumpAndSettle();
        // The kinds stand for the Symbol tool there.
        final label = tool == PlanTool.symbol
            ? _commands(w)[PlanCommandIds.symbolOf(SymbolKind.sink)]!.label
            : _commands(w)[PlanCommandIds.tool(tool)]!.label;
        if (find.text(label).evaluate().isEmpty) {
          // It is in the bar, not in the menu.
          await t.tapAt(const Offset(5, 790));
          await t.pumpAndSettle();
          final button = find.byTooltip(_commands(w)[PlanCommandIds.tool(tool)]!.tooltip);
          await t.ensureVisible(button.first);
          await t.tap(button.first);
        } else {
          await t.ensureVisible(find.text(label).last);
          await t.pumpAndSettle();
          await t.tap(find.text(label).last);
        }
        await t.pumpAndSettle();
        expect(w.plan.tool, tool, reason: label);
      }
    });
  }
}
