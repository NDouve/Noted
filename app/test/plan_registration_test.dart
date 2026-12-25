// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Plan box is registered in the app: its settings entry, its Insert
// command, its tools in both toolbars, and the whole way through the real
// window, from inserting a plan to opening the saved page again.

import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/settings_panel.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_box_view.dart';
import 'package:noted_box_plan/src/ui/plan_detail_controls.dart';
import 'package:noted_box_plan/src/ui/plan_details.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/settle_saves.dart';
import 'support/shell_world.dart';

BoxRecord _box(ShellWorld w) => w.nb.current!.page.nodes.whereType<BoxRecord>().single;
PlanData _saved(ShellWorld w) => const PlanCodec().decode(_box(w).data!.decode(), 1);

/// Inserts a plan in the open page and opens it in Focus view.
Future<void> _insert(WidgetTester t, ShellWorld w) async {
  w.canvas(t).commands[PlanCommandIds.insert]!.run();
  await w.settle(t);
  expect(w.nb.current!.enterFocusView(_box(w).id), isTrue);
  await w.settle(t);
}

/// Opens [page] in the window, in the test's own zone: a save that began there
/// can't end while `runAsync` waits for the open (`settle_saves.dart`).
Future<void> _open(WidgetTester t, ShellWorld w, String page) async {
  await settleSaves(t, w.nb);
  var isOpen = false;
  unawaited(w.nb.open(page).whenComplete(() => isOpen = true));
  for (var i = 0; i < 100 && !isOpen; i++) {
    await w.settle(t);
  }
  expect((isOpen, w.nb.currentId), (true, page));
  await settleSaves(t, w.nb);
}

/// Draws a room of 4 by 3 meters with the Wall tool, by pointer.
Future<void> _draw(WidgetTester t, ShellWorld w) async {
  w.canvas(t).commands[PlanCommandIds.tool(PlanTool.wall)]!.run();
  await w.settle(t);
  for (final (x, y) in const [(-2.0, -1.0), (2.0, -1.0), (2.0, 2.0), (-2.0, 2.0), (-2.0, -1.0)]) {
    final state = t.state<PlanBoxViewState>(find.byType(PlanBoxView));
    final at = t.getTopLeft(find.byKey(planSurfaceKey)) + state.frame!.viewport.toScreen(PlanPoint(x, y));
    await t.tapAt(at, kind: PointerDeviceKind.mouse);
    await w.settle(t);
  }
}

void main() {
  late CanvasController c;

  Future<CommandRegistry> pump(WidgetTester t, {Set<String> off = const {}, NotedPage? page}) async {
    c = CanvasController(page ?? NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)), buildModules());
    addTearDown(c.dispose);
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    c.disallowedTypes = off;
    final key = GlobalKey<PageCanvasState>();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PageCanvas(key: key, controller: c, disallowedTypes: off),
        ),
      ),
    );
    return key.currentState!.commands;
  }

  test('it is on and can be switched off', () {
    final modules = buildModules();
    expect(modules.moduleFor(PlanCodec.id), isA<PlanModule>());
    expect((modules.codecs.isEnabled(PlanCodec.id), modules.isSwitchable(PlanCodec.id)), (true, true));
  });

  testWidgets('the Insert command makes a box; a page that disallows the type has it off', (t) async {
    var commands = await pump(t);
    commands[PlanCommandIds.insert]!.run();
    await t.pump();
    await t.pump();
    expect((c.page.nodes.single as BoxRecord).typeId, PlanCodec.id);
    final page = c.page;
    await t.pumpWidget(const SizedBox());
    commands = await pump(t, off: {PlanCodec.id}, page: page);
    final insert = commands[PlanCommandIds.insert]!;
    expect(insert.enabled, isFalse);
    expect(insert.tooltip, contains('not allowed on this page'));
    expect(find.byType(PlanBoxView), findsNothing, reason: 'the snapshot shows');
    expect(c.page.nodes.single, page.nodes.single);
  });

  testWidgets('a box shows its snapshot, with its data as it was, when the module is off', (t) async {
    const codec = PlanCodec();
    final data = codec.decode({
      'v': 1,
      'units': 'metric',
      'walls': [
        {
          'id': 'a',
          'a': [0, 0],
          'b': [4, 0],
        },
      ],
      'other': {'kept': true},
    }, 1);
    final box = commitBox(createBox(codec, const Bounds(40, 40, 480, 360)), codec, data);
    await pump(
      t,
      page: NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)).insertNode(box),
      off: {PlanCodec.id},
    );
    await t.pump();
    expect(find.byType(PlanBoxView), findsNothing);
    expect(find.textContaining(box.snapshotText.split('\n').first), findsWidgets);
    expect((c.page.nodes.single as BoxRecord).data!.text, box.data!.text);
  });

  testWidgets('the toolbars name exactly the commands there are', (t) async {
    final commands = await pump(t);
    final plan = [
      for (final command in commands.commands)
        if (command.id.startsWith('noted.plan.')) command,
    ];
    final menus = {for (final command in plan) ...command.menu};
    expect(
      planTools.expand((g) => g).toSet(),
      {for (final command in plan) command.id}.difference({...menus, PlanCommandIds.insert}),
    );
    for (final insert in [
      tabbedToolbarLayout.tabs.firstWhere((tab) => tab.id == 'insert').groups,
      contextualToolbarLayout.sections.firstWhere((section) => section.id == 'insert').groups,
    ]) {
      expect(insert.expand((g) => g), contains(PlanCommandIds.insert));
    }
    // What the shortcut list shows: every command with a shortcut.
    expect(
      {
        for (final command in plan)
          if (command.shortcut != null) command.id,
      },
      {
        // A tracing image is moved once: its tool is in the menu only.
        for (final tool in PlanTool.values)
          if (tool != PlanTool.moveImage) PlanCommandIds.tool(tool),
        PlanCommandIds.selectAll,
        PlanCommandIds.duplicate,
        PlanCommandIds.delete,
      },
    );
  });

  group('settings', () {
    late Directory root;
    late Notebook nb;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('noted_plan_reg');
      nb = Notebook(
        PageStore(await Directory('${root.path}/pages').create()),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/binders.json'),
      );
      await nb.load();
    });

    tearDown(() async {
      await nb.flush();
      nb.dispose();
      await deleteTestFolder(root);
    });

    testWidgets('list it, for the page and for the binder', (t) async {
      t.view.physicalSize = const Size(900, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SettingsPanel.page(notebook: nb, pageId: nb.currentId!),
          ),
        ),
      );
      await t.pump();
      final row = find.byKey(const ValueKey('settings-type-noted.plan'));
      expect(find.descendant(of: row, matching: find.text('Floor plans')), findsOneWidget);
      expect(find.textContaining('names and labels of a floor plan'), findsOneWidget);
      expect((boxTypeName(PlanCodec.id), boxTypeSingularName(PlanCodec.id)), ('Floor plans', 'Floor plan'));
    });
  });

  for (final style in ToolbarStyle.values) {
    testWidgets('a plan is drawn, undone and opened again in the app, ${style.value}', (t) async {
      final w = await ShellWorld.open(t, toolbar: style);
      final page = w.nb.currentId!;
      await _insert(t, w);
      expect(find.byKey(planDetailsKey), findsOneWidget);
      await _draw(t, w);
      expect(_saved(w).walls, hasLength(4));
      expect(_saved(w).analysis.faces, hasLength(1));

      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      w.nb.current!.leaveFocusView();
      await w.settle(t);
      expect(w.nb.current!.focusViewId, isNull);
      w.canvas(t).commands['canvas.undo']!.run();
      await w.settle(t);
      expect(_saved(w).walls, hasLength(3));
      w.canvas(t).commands['canvas.redo']!.run();
      await w.settle(t);
      expect(_saved(w).walls, hasLength(4));

      final id = _box(w).id, text = _box(w).data!.text;
      await _open(t, w, w.second);
      expect(find.byType(PlanBoxView), findsNothing);
      await _open(t, w, page);
      expect((_box(w).id, _box(w).data!.text), (id, text));
      expect(find.byType(PlanBoxView), findsOneWidget);
      // From the file, by a notebook that never held it.
      late Notebook again;
      await t.runAsync(() async {
        again = Notebook(PageStore(Directory('${w.dir.path}/pages')), buildModules(), saveDelay: Duration.zero);
        await again.load();
        await again.open(page);
      });
      expect(again.current!.page.nodes.whereType<BoxRecord>().single.data!.text, text);
      again.dispose();
      expect(t.takeException(), isNull);
      await w.close(t);
    });
  }

  testWidgets('Delete and Backspace leave the box that is edited, wherever the focus is', (t) async {
    final w = await ShellWorld.open(t);
    await _insert(t, w);
    await _draw(t, w);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    final id = _box(w).id;
    final state = t.state<PlanBoxViewState>(find.byType(PlanBoxView));
    Future<void> both(String where) async {
      for (final key in [LogicalKeyboardKey.delete, LogicalKeyboardKey.backspace]) {
        await t.sendKeyEvent(key);
        await t.pump();
        await t.pump();
        expect(w.nb.current!.page.node(id), isNotNull, reason: '$where ${key.keyLabel}');
        expect(w.nb.current!.focusViewId, id, reason: where);
      }
    }

    void focus(Finder button) =>
        Focus.of(t.element(find.descendant(of: button, matching: find.byType(Icon)).first)).requestFocus();

    await both('the drawing');
    for (final (where, button) in [
      ('close', find.byKey(planDetailsCloseKey)),
      ('fit', find.byKey(planFitButtonKey)),
      ('details', find.byKey(planDetailsButtonKey)),
    ]) {
      focus(button);
      await t.pump();
      expect(state.surfaceFocus.hasPrimaryFocus, isFalse, reason: where);
      await both(where);
    }
    // After a tool of the toolbar.
    w.canvas(t).commands[PlanCommandIds.tool(PlanTool.select)]!.run();
    await t.pump();
    await both('the toolbar');
    // In a field they edit its text.
    state.plan!.select([_saved(w).walls.first.id]);
    await t.pump();
    await t.tap(find.byKey(planFieldKey('length')));
    await t.pump();
    await both('a field');
    expect(_saved(w).walls, hasLength(4));
    await w.close(t);
  });
}
