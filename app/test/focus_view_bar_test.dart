// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The strip above a box in Focus view on a small phone with large text: it
// fits, and the way back stays in reach, as its icon alone if its label can't.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/settings_panel.dart';
import 'package:noted_box_model/noted_box_model.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart';

const _label = 'Leave Focus view';

void main() {
  late CanvasController c;

  Future<void> open(WidgetTester t, String kind, Size size, double scale) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    c = CanvasController(NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)), buildModules());
    addTearDown(c.dispose);
    final key = GlobalKey<PageCanvasState>();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PageCanvas(key: key, controller: c, boxTypeName: boxTypeSingularName),
        ),
      ),
    );
    switch (kind) {
      case 'note':
        c.insertBox(shellNote('a', 'alpha'));
      case 'sheet':
        key.currentState!.commands[SheetCommandIds.insert]!.run();
      case 'model':
        key.currentState!.commands[ModelCommandIds.insert]!.run();
    }
    await t.pump();
    expect(c.enterFocusView(c.page.nodes.whereType<BoxRecord>().single.id), isTrue);
    await t.pump();
    await t.pump();
  }

  final leave = find.byKey(const ValueKey('leave-focus-view'));

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
  }

  for (final kind in ['note', 'sheet', 'model']) {
    for (final size in const [Size(360, 640), Size(320, 640)]) {
      testWidgets('a $kind box at ${size.width.round()} px with 200% text', (t) async {
        final semantics = t.ensureSemantics();
        await open(t, kind, size, 2);
        expect(t.takeException(), isNull);
        final strip = t.getRect(find.byKey(PageCanvas.focusStripKey));
        final button = t.getRect(leave);
        expect(button.left, greaterThanOrEqualTo(strip.left));
        expect(button.right, lessThanOrEqualTo(strip.right));
        expect(button.width, greaterThanOrEqualTo(40));
        // The test font is too wide for the label, so the icon stands alone.
        expect(find.descendant(of: leave, matching: find.text(_label)), findsNothing);
        expect(find.byTooltip(_label), findsOneWidget);
        expect(find.bySemanticsLabel(_label), findsOneWidget);
        await t.tap(leave);
        await t.pump();
        expect(c.focusViewId, isNull);
        semantics.dispose();
        await close(t);
      });
    }

    testWidgets('a $kind box in a desktop window keeps the labelled button', (t) async {
      await open(t, kind, const Size(1280, 800), 1);
      expect(find.descendant(of: leave, matching: find.text(_label)), findsOneWidget);
      expect(find.byTooltip(_label), findsNothing);
      await close(t);
    });
  }
}
