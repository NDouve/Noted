// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The letter keys that pick a tool, and how the toolbar shows the picked tool.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

class _Codec extends BoxCodec<String> {
  const _Codec();
  @override
  String get typeId => 'test.text';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  String create() => '';
  @override
  String decode(Object? json, int storedVersion) => json! as String;
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => data;
  @override
  AiExposure aiExposure(String data) => AiText(data);
}

class _Tool extends CanvasTool {
  @override
  String get id => 'test.tool';
  @override
  String get label => 'Record';
  @override
  IconData get icon => Icons.edit;
  @override
  LogicalKeyboardKey? get shortcut => LogicalKeyboardKey.keyR;
  @override
  ToolSession? start(ToolContext context, ToolPointer pointer) => null;
}

class _OtherTool extends _Tool {
  @override
  String get id => 'test.other';
  @override
  String get label => 'Other';
  @override
  LogicalKeyboardKey? get shortcut => LogicalKeyboardKey.keyO;
}

class _Module extends BoxModule<String> {
  _Module(this.tool, this.other);
  final CanvasTool tool, other;
  @override
  BoxCodec<String> get codec => const _Codec();
  @override
  List<CanvasTool> get tools => [tool, other];
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) => Text(box.data);
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => Text(box.data);
}

const _tabs = TabbedToolbarLayout(
  tabs: [
    ToolbarTab(
      id: 'home',
      label: 'Home',
      groups: [
        [CanvasCommands.undo],
      ],
    ),
    ToolbarTab(
      id: 'draw',
      label: 'Draw',
      groups: [
        [CanvasCommands.select, 'test.tool'],
      ],
    ),
  ],
);

const _contextual = ContextualToolbarLayout(
  leading: [
    [CanvasCommands.select, 'test.tool'],
  ],
  sections: [],
  trailing: [],
);

void main() {
  late _Tool tool, other;
  late CanvasToolSelection selection;
  late ModuleRegistry modules;

  setUp(() {
    tool = _Tool();
    other = _OtherTool();
    modules = ModuleRegistry()..register(_Module(tool, other), isDefault: true);
    selection = CanvasToolSelection();
    addTearDown(selection.dispose);
  });

  CanvasController page(String id) {
    BoxRecord box(String id, double x) => BoxRecord.create(
      id: id,
      typeId: 'test.text',
      dataVersion: 1,
      bounds: Bounds(x, 0, 200, 100),
      data: RawJson.encode('box'),
      snapshotText: 'box',
      rev: 'r',
    );
    return CanvasController(
      NotedPage.create(PageMeta.create(id: id, title: '', order: 0)).insertNode(box('b', 0)).insertNode(box('d', 300)),
      modules,
    );
  }

  Future<void> pump(
    WidgetTester t,
    CanvasController c, {
    ToolbarArrangement toolbar = _contextual,
    double width = 1200,
    bool readOnly = false,
    bool used = true,
  }) async {
    t.view.physicalSize = Size(width, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PageCanvas(controller: c, tools: selection, toolbar: toolbar, readOnly: readOnly),
        ),
      ),
    );
    await t.pump();
    // The letters wait for a press on the page. The middle button does nothing else.
    if (used) await t.tapAt(t.getCenter(find.byKey(PageCanvas.overlayKey)), kind: PointerDeviceKind.mouse, buttons: kMiddleMouseButton);
    await t.pump();
  }

  Future<void> press(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyEvent(key);
    await t.pump();
  }

  final shown = find.byKey(CommandToolbar.activeToolKey);

  group('A tool letter', () {
    testWidgets('picks the tool with nothing selected', (t) async {
      await pump(t, page('p'));
      await press(t, LogicalKeyboardKey.keyR);
      expect(selection.active, tool);
    });

    testWidgets('picks nothing on a page just opened, until Tab reaches a box or a tool is picked', (t) async {
      final c = page('p');
      await pump(t, c, used: false);
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'PageCanvas');
      await press(t, LogicalKeyboardKey.keyR);
      expect(selection.active, isNull);
      await t.tap(find.byTooltip('Record (R)'));
      await press(t, LogicalKeyboardKey.keyO);
      expect(selection.active, other);

      selection.select(null);
      await pump(t, page('q'), used: false);
      await press(t, LogicalKeyboardKey.keyR);
      expect(selection.active, isNull);
      for (var i = 0; i < 5 && FocusManager.instance.primaryFocus?.debugLabel != 'BoxHost chrome'; i++) {
        await press(t, LogicalKeyboardKey.tab);
      }
      await press(t, LogicalKeyboardKey.keyR);
      expect(selection.active, tool);
    });

    testWidgets('works after an inserted box, which the keyboard is handed to, is let go', (t) async {
      final c = page('p');
      await pump(t, c);
      c.insertBox(
        BoxRecord.create(
          id: 'new',
          typeId: 'test.text',
          dataVersion: 1,
          bounds: const Bounds(0, 200, 200, 100),
          data: RawJson.encode('box'),
          snapshotText: 'box',
          rev: 'r',
        ),
      );
      c.select('new');
      await t.pumpAndSettle();
      expect(c.selectedId, 'new');
      await press(t, LogicalKeyboardKey.escape);
      expect(c.selectedId, isNull);
      await press(t, LogicalKeyboardKey.keyR);
      expect(selection.active, tool);
    });

    testWidgets('typed at a selected box picks nothing', (t) async {
      final c = page('p');
      await pump(t, c);
      c.select('b');
      await t.pump();
      await press(t, LogicalKeyboardKey.keyR);
      expect(selection.active, isNull);
      expect(c.selectedId, 'b');
    });

    testWidgets('typed at a multi-selection picks nothing', (t) async {
      final c = page('p');
      await pump(t, c);
      c.toggleMulti('b');
      c.toggleMulti('d');
      await t.pump();
      expect(c.multiSelection, hasLength(2));
      await press(t, LogicalKeyboardKey.keyR);
      expect(selection.active, isNull);
      expect(c.multiSelection, hasLength(2));
    });

    testWidgets('V puts a tool away with a box selected', (t) async {
      final c = page('p');
      await pump(t, c);
      selection.select(tool);
      c.select('b');
      await t.pump();
      await press(t, LogicalKeyboardKey.keyV);
      expect(selection.active, isNull);
    });

    testWidgets('works after a tool was picked in the toolbar at a selected box', (t) async {
      final c = page('p');
      await pump(t, c);
      c.select('b');
      await t.pump();
      await t.tap(find.byTooltip('Record (R)'));
      await t.pump();
      expect(selection.active, tool);
      expect(c.selectedId, isNull);
      await press(t, LogicalKeyboardKey.keyO);
      expect(selection.active, other);
      await press(t, LogicalKeyboardKey.keyR);
      expect(selection.active, tool);
      await press(t, LogicalKeyboardKey.keyV);
      expect(selection.active, isNull);
      await press(t, LogicalKeyboardKey.keyO);
      expect(selection.active, other);
    });

    testWidgets('switches the active tool, also at a box selected since', (t) async {
      final c = page('p');
      await pump(t, c);
      selection.select(tool);
      c.select('b');
      await t.pump();
      await press(t, LogicalKeyboardKey.keyO);
      expect(selection.active, other);
    });

    testWidgets("picks the shown box's own tool in Focus view", (t) async {
      final c = page('p');
      await pump(t, c);
      c.enterFocusView('b');
      await t.pump();
      expect(c.focusViewId, 'b');
      await press(t, LogicalKeyboardKey.keyR);
      expect(selection.active, tool);
    });
  });

  group('The toolbar shows the picked tool', () {
    testWidgets('Tabs: on every tab, and the button puts it away', (t) async {
      await pump(t, page('p'), toolbar: _tabs);
      expect(shown, findsNothing);
      await press(t, LogicalKeyboardKey.keyR);
      expect(find.descendant(of: shown, matching: find.text('Record')), findsOneWidget);

      // The Draw tab has the tool's own button, checked.
      await t.tap(find.byKey(CommandToolbar.tabKey('draw')));
      await t.pump();
      expect(shown, findsNothing);
      expect(find.byTooltip('Record (R)'), findsOneWidget);

      await t.tap(find.byKey(CommandToolbar.tabKey('home')));
      await t.pump();
      await t.tap(shown);
      await t.pump();
      expect(selection.active, isNull);
      expect(shown, findsNothing);
    });

    testWidgets('Tabs: on a phone-width window', (t) async {
      await pump(t, page('p'), toolbar: _tabs, width: 360);
      await press(t, LogicalKeyboardKey.keyR);
      expect(t.getRect(shown).right, lessThanOrEqualTo(360));
      expect(t.takeException(), isNull);
    });

    testWidgets('Contextual: its own button, checked', (t) async {
      await pump(t, page('p'));
      await press(t, LogicalKeyboardKey.keyR);
      expect(shown, findsNothing);
      final button = find.ancestor(of: find.byTooltip('Record (R)'), matching: find.byType(IconButton));
      expect(t.widget<IconButton>(button).isSelected, isTrue);
    });

    testWidgets('Contextual: also a tool the layout does not name', (t) async {
      await pump(t, page('p'), toolbar: const ContextualToolbarLayout(leading: [], sections: [], trailing: []));
      await press(t, LogicalKeyboardKey.keyR);
      expect(shown, findsOneWidget);
    });

    testWidgets('and keeps it when another page opens', (t) async {
      await pump(t, page('p'), toolbar: _tabs);
      await press(t, LogicalKeyboardKey.keyR);
      await pump(t, page('q'), toolbar: _tabs);
      await t.pump();
      expect(selection.active, tool);
      expect(shown, findsOneWidget);
    });

    testWidgets('but not on a read-only page, where it does nothing', (t) async {
      await pump(t, page('p'), toolbar: _tabs, readOnly: true);
      selection.select(tool);
      await t.pump();
      expect(shown, findsNothing);
    });
  });
}
