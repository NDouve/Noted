// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A phone may stop the app at any time once it is off the screen: what was typed
// is on disk by then, without the autosave's wait.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_flow/noted_box_flow.dart' show FlowCodec;
import 'package:noted_canvas/noted_canvas.dart' show CanvasController;
import 'package:noted_core/noted_core.dart';

import 'support/settle_saves.dart';
import 'support/real_io.dart';
import 'support/trouble_world.dart';

void main() {
  late TroubleWorld w;
  late Notebook nb;
  late CanvasController c;

  // As the platform says it: the states in between are passed (a paused app was
  // hidden first). Then waits, in real time, for the save it started.
  Future<void> goes(WidgetTester t, AppLifecycleState state) => t.runAsync(() async {
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/lifecycle',
      const StringCodec().encodeMessage('$state'),
      (_) {},
    );
    for (var i = 0; i < 30; i++) {
      await realIoPause(10);
    }
  });

  // The app with a page open, whose autosave waits an hour.
  Future<void> open(WidgetTester t) async {
    t.view.physicalSize = const Size(1600, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      w = TroubleWorld();
      await w.init();
      nb = w.make();
      await nb.load();
      await nb.flush();
    });
    await goes(t, AppLifecycleState.resumed);
    await t.pumpWidget(NotedApp(notebook: nb, settings: AppSettings(null)));
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 100));
      await t.runAsync(() => realIoPause(20));
    }
    c = nb.current!;
  }

  // A box with content (an empty one goes as it loses the focus).
  void type(double x) => c.insertBox(createBox(const FlowCodec(), Bounds(x, x, 900, 200)));

  Future<void> close(WidgetTester t) async {
    await goes(t, AppLifecycleState.resumed);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
    await t.runAsync(w.dispose);
  }

  for (final state in [AppLifecycleState.hidden, AppLifecycleState.paused]) {
    testWidgets('${state.name}: the open draft and the pending edit are there after a kill', (t) async {
      await open(t);
      final id = c.page.id;
      final file = w.pageFile(id);
      final before = c.page.nodes.length;
      type(40);
      late final VoidCallback draft;
      draft = () {
        c.removeEditorCommit(draft);
        type(300);
      };
      c.addEditorCommit(draft);
      await t.pump();
      await goes(t, state);
      // The kill comes once that save has ended, however slow the disk is.
      await t.runAsync(() => realIoUntil(() => readPage(file.readAsStringSync()).nodes.length != before, 'the save'));
      expect(readPage(file.readAsStringSync()).nodes, hasLength(before + 2));
      await close(t);
    });
  }

  testWidgets('what can not be saved then is in recovery, and lands at the next start', (t) async {
    await open(t);
    final id = c.page.id;
    final before = c.page.nodes.length;
    w.storeFor(w.pages).failWith = accessDenied();
    late final VoidCallback draft;
    draft = () {
      c.removeEditorCommit(draft);
      type(300);
    };
    c.addEditorCommit(draft);
    await goes(t, AppLifecycleState.paused);
    await t.runAsync(() => realIoUntil(() => w.recFiles().isNotEmpty, 'the kept edits'));
    expect(w.recFiles(), hasLength(1));
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() async {
      w.crash(nb);
      w.storeFor(w.pages).failWith = null;
      await loadAndReplay(w.make());
    });
    expect(readPage(w.pageFile(id).readAsStringSync()).nodes, hasLength(before + 1));
    await close(t);
  });
}
