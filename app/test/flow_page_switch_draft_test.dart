// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An unsubmitted flow cell draft survives a keyboard page switch (review
// 2026-12-07 run-diff R-1): the notebook asks the open page's editors to
// commit before it captures the page for saving and closes its session.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/settle_saves.dart';

void main() {
  const codec = FlowCodec();
  late Directory root;
  late Notebook nb;
  late AppSettings settings;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_flow_switch');
  });

  Future<void> cleanup() async {
    await nb.flush();
    nb.dispose();
    settings.dispose();
    await deleteTestFolder(root);
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() => realIoPause(40));
    }
    await letWorkEnd(tester, nb);
  }

  Future<void> until(WidgetTester tester, bool Function() done) async {
    final going = inRealTime();
    while (!done() && going()) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(() => realIoPause(30));
    }
    if (!done()) fail('Gave up waiting for the condition.');
    await settle(tester);
  }

  Future<void> ctrlN(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  }

  Future<String> titleOnDisk(
    PageStore store,
    String pageId,
    String boxId,
  ) async {
    final page = await store.load(pageId);
    final data = codec.decode(
      (page.node(boxId)! as BoxRecord).data!.decode(),
      1,
    );
    return data.itemsById['a']!.title;
  }

  testWidgets('Ctrl+N during a cell edit keeps the typed text', (tester) async {
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late String pageId;
    late String boxId;
    await tester.runAsync(() async {
      settings = AppSettings(File('${root.path}/app/settings.json'));
      nb = Notebook(
        PageStore(Directory('${root.path}/pages')),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/app/binders.json'),
        settings: settings,
      );
      await nb.load();
      pageId = nb.currentId!;
      final c = nb.current!;
      final box = createBox(codec, const Bounds(20, 20, 1000, 400));
      boxId = box.id;
      c.insertBox(box);
      final data = codec.decode(
        (c.page.node(box.id)! as BoxRecord).data!.decode(),
        1,
      );
      final r = applyFlowOps(data, [
        FlowWireOp.addItem({
          'id': 'a',
          'title': 'Design',
          'start': '2026-12-01',
          'end': '2026-12-05',
        }),
      ]);
      c.editBox(box.id, (r as FlowOpsApplied).data, undo: FlowEdit(r.inverse));
      await nb.flush();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Home(notebook: nb, settings: settings),
      ),
    );
    await settle(tester);

    final cell = find.byKey(const ValueKey('flow-cell-a-title'));
    expect(cell, findsOneWidget);
    final at = tester.getCenter(cell);
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(find.byKey(flowCellEditorKey), 'Typed draft');

    await ctrlN(tester);
    await until(tester, () => nb.currentId != pageId);
    expect(nb.currentId, isNot(pageId));

    await tester.pumpWidget(const SizedBox());
    await settleNotebooks(tester: tester, notebooks: [nb]);
    await tester.runAsync(() async {
      // The old page as a reload reads it: from its file.
      expect(
        await titleOnDisk(
          PageStore(Directory('${root.path}/pages')),
          pageId,
          boxId,
        ),
        'Typed draft',
      );
    });
    await tester.runAsync(cleanup);
  });
}
