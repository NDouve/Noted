// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Pins of a floor plan in the real window: the note module's page picker, the
// notebook's pages, and the page file.

import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_box_view.dart';
import 'package:noted_box_plan/src/ui/plan_controls.dart';
import 'package:noted_box_plan/src/ui/plan_pins.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/held_reads.dart';
import 'support/real_io.dart';
import 'support/settle_saves.dart';
import 'support/shell_world.dart';

BoxRecord _box(ShellWorld w) => w.nb.current!.page.nodes.whereType<BoxRecord>().single;
PlanData _saved(ShellWorld w) => const PlanCodec().decode(_box(w).data!.decode(), 1);
PlanBoxViewState _view(WidgetTester t) => t.state(find.byType(PlanBoxView));

Future<void> _run(WidgetTester t, ShellWorld w, String id) async {
  final command = w.canvas(t).commands[id]!;
  expect(command.enabled, isTrue, reason: id);
  command.run();
  await w.settle(t);
}

/// A plan with one wall, in Focus view.
Future<ShellWorld> _open(WidgetTester t) async {
  final w = await ShellWorld.open(t);
  w.canvas(t).commands[PlanCommandIds.insert]!.run();
  await w.settle(t);
  expect(w.nb.current!.enterFocusView(_box(w).id), isTrue);
  await w.settle(t);
  _view(t).plan!.addWall(const PlanPoint(0, 0), const PlanPoint(4, 0));
  await w.settle(t);
  return w;
}

/// Puts a pin down, which opens the page picker.
Future<void> _place(WidgetTester t, ShellWorld w) async {
  await _run(t, w, PlanCommandIds.tool(PlanTool.pin));
  final at = t.getTopLeft(find.byKey(planSurfaceKey)) + _view(t).frame!.viewport.toScreen(const PlanPoint(2, 1));
  await t.tapAt(at, kind: PointerDeviceKind.mouse);
  await w.settle(t);
  expect(find.text('Link to page'), findsOneWidget);
}

Finder _page(String id) => find.byKey(ValueKey('link-picker-item-$id'));

void main() {
  testWidgets('a pin is placed, saved, read again, undone, and opens its page', (t) async {
    final w = await _open(t);
    final before = _box(w).data!.text;
    await _place(t, w);
    await t.tap(find.text('Cancel'));
    await w.settle(t);
    expect(_box(w).data!.text, before);

    await _place(t, w);
    await t.tap(_page(w.second));
    await w.settle(t);
    final added = _saved(w).pins.single;
    expect((added.at, added.href), (const PlanPoint(2, 1), notedPageLink(w.second)));
    expect(find.descendant(of: find.byKey(planPinPageKey), matching: find.text('Beta')), findsOneWidget);
    final text = _box(w).data!.text;
    _view(t).plan!.undo();
    await w.settle(t);
    expect(_box(w).data!.text, before);
    _view(t).plan!.redo();
    await w.settle(t);
    expect(_box(w).data!.text, text);

    await settleSaves(t, w.nb);
    late Notebook again;
    late String file;
    await t.runAsync(() async {
      final folder = Directory('${w.dir.path}/pages');
      file = await File('${folder.path}/${w.first}.canvas').readAsString();
      again = Notebook(PageStore(folder), buildModules(), saveDelay: Duration.zero);
      await again.load();
      await again.open(w.first);
    });
    final read = again.current!.page.nodes.whereType<BoxRecord>().single;
    expect((read.data!.text, read.snapshotText), (text, _box(w).snapshotText));
    expect(file, contains(notedPageLink(w.second)));
    expect(file, isNot(contains('Beta')));
    again.dispose();

    // With a name open, which goes with the page.
    final plan = _view(t).plan!..select([added.id]);
    plan.addWall(const PlanPoint(4, 0), const PlanPoint(4, 3));
    plan.addWall(const PlanPoint(4, 3), const PlanPoint(0, 0));
    plan.nameRoomAt(const PlanPoint(3, 1));
    await w.settle(t);
    await t.enterText(find.byKey(planTextKey), 'Kitchen');
    await _run(t, w, PlanCommandIds.openLink);
    // Leaving waits for the page's save with a limit on the test's clock
    // (Notebook.leaveSaveLimit), so real time passes here and that clock barely
    // moves: a slow disk must not spend the limit. A page that couldn't be read
    // ends the wait.
    final refused = find.text(ActivePlan.linkNotice);
    for (var i = 0; i < 2000 && w.nb.currentId != w.second; i++) {
      expect(refused, findsNothing, reason: 'the page could not be opened');
      await t.runAsync(() => realIoPause(10));
      await t.pump(const Duration(milliseconds: 1));
    }
    await settleSaves(t, w.nb);
    await w.settle(t);
    expect(w.nb.currentId, w.second);
    expect(find.byType(PlanBoxView), findsNothing);
    expect(find.text(ActivePlan.linkNotice), findsNothing);
    await w.openPage(t, w.first);
    expect(_saved(w).rooms.single.name, 'Kitchen');
    expect(t.takeException(), isNull);
    await w.close(t);
  });

  testWidgets('a pin opens its page after a slow save of the plan, with the name being typed', (t) async {
    final w = await _open(t);
    await _place(t, w);
    await t.tap(_page(w.second));
    await w.settle(t);
    final pin = _saved(w).pins.single.id;
    final plan = _view(t).plan!..select([pin]);
    plan.addWall(const PlanPoint(4, 0), const PlanPoint(4, 3));
    plan.addWall(const PlanPoint(4, 3), const PlanPoint(0, 0));
    plan.nameRoomAt(const PlanPoint(3, 1));
    await w.settle(t);
    await settleSaves(t, w.nb);
    await t.enterText(find.byKey(planTextKey), 'Kitchen');
    // The save as the page is left reads its file; the answer takes 3 s.
    final slow = HeldReads.install().hold('${w.dir.path}/pages/${w.first}.canvas');
    w.canvas(t).commands[PlanCommandIds.openLink]!.run();
    await t.runAsync(() async => unawaited(Future<void>.delayed(const Duration(seconds: 3), slow.end)));
    await w.untilOpen(t, w.second);
    expect(slow.asked, isTrue);
    await settleSaves(t, w.nb);
    await w.openPage(t, w.first);
    expect(_saved(w).rooms.single.name, 'Kitchen');
    expect(t.takeException(), isNull);
    await w.close(t);
  });

  testWidgets('a pin whose page is deleted opens nothing and says only that', (t) async {
    final w = await _open(t);
    await _place(t, w);
    await t.tap(_page(w.second));
    await w.settle(t);
    await w.run(t, () => w.nb.delete(w.second));
    await w.settle(t);
    // The wall and back: the title is read again.
    final plan = _view(t).plan!, id = _saved(w).pins.single.id;
    plan.select([_saved(w).walls.single.id]);
    await w.settle(t);
    plan.select([id]);
    await w.settle(t);
    expect(find.descendant(of: find.byKey(planPinPageKey), matching: find.text('Page not available')), findsOneWidget);
    await t.tap(find.byKey(planOpenLinkKey));
    await w.settle(t);
    expect(find.text(ActivePlan.linkNotice), findsOneWidget);
    expect(find.text(pageGoneNotice), findsNothing);
    expect((w.nb.currentId, w.nb.current!.focusViewId), (w.first, _box(w).id));
    await w.close(t);
  });

  testWidgets('a page picked after another page was opened goes on neither', (t) async {
    final w = await _open(t);
    await _place(t, w);
    final text = _box(w).data!.text;
    await w.openPage(t, w.second);
    await settleSaves(t, w.nb);
    expect(_page(w.second), findsOneWidget, reason: 'the picker still shows');
    final other = w.nb.current!.page;
    await t.tap(_page(w.second));
    await w.settle(t);
    expect(w.nb.current!.page, same(other));
    await w.openPage(t, w.first);
    expect(_box(w).data!.text, text);
    expect(t.takeException(), isNull);
    await w.close(t);
  });
}
