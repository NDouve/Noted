// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The save-trouble and read-only bands in Focus view: they stay above the box
// with their actions, and one that comes or goes leaves an open draft alone.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/shell_world.dart' show shellNote;
import 'support/trouble_world.dart';

void main() {
  const codec = FlowCodec();
  final strip = find.byKey(PageCanvas.focusStripKey);
  final trouble = find.byKey(const ValueKey('save-trouble-bar'));
  final readOnly = find.byKey(const ValueKey('read-only-banner'));
  final cell = find.byKey(const ValueKey('flow-cell-editor'));
  late TroubleWorld w;

  // The folders exist before the test's fake time starts.
  setUp(() async {
    w = TroubleWorld();
    await w.init();
  });
  tearDown(() => w.dispose());

  final flow = commitBox(
    createBox(codec, const Bounds(40, 40, 700, 400)).withId('f000000000000001'),
    codec,
    FlowData(
      top: const {'view': 'timeline', 'zoom': 'day'},
      statuses: FlowData.defaultStatuses(),
      groups: const [],
      items: [
        FlowItem(const {
          'id': 'a',
          'title': 'Design',
          'status': 'todo',
          'start': '2026-12-01',
          'end': '2026-12-05',
          'order': 'a',
        }),
      ],
      links: const [],
    ),
  );

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 50));
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
  }

  Future<void> show(WidgetTester t, Notebook nb, Size size) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final settings = AppSettings(
      File('${w.root.path}/settings.json'),
      profileMarker: w.settings,
    );
    await t.pumpWidget(NotedApp(notebook: nb, settings: settings));
    await settle(t);
  }

  String title(Notebook nb) => codec
      .decode((nb.current!.page.node(flow.id)! as BoxRecord).data!.decode(), 1)
      .itemsById['a']!
      .title;

  // The flow box in Focus view with 'Typed draft' in its open title cell.
  Future<EditableTextState> draftIn(WidgetTester t, Notebook nb) async {
    expect(nb.current!.enterFocusView(flow.id), isTrue);
    await settle(t);
    final at = t.getCenter(find.byKey(const ValueKey('flow-cell-a-title')));
    await t.tapAt(at);
    await t.pump(const Duration(milliseconds: 50));
    await t.tapAt(at);
    await t.pump(const Duration(milliseconds: 400));
    await t.enterText(cell, 'Typed draft');
    final field = t.state<EditableTextState>(
      find.descendant(of: cell, matching: find.byType(EditableText)),
    );
    field.widget.controller.selection = const TextSelection.collapsed(
      offset: 5,
    );
    await t.pump();
    expect(title(nb), 'Design');
    return field;
  }

  void expectDraft(WidgetTester t, Notebook nb, EditableTextState field) {
    expect(
      t.state(find.descendant(of: cell, matching: find.byType(EditableText))),
      same(field),
    );
    expect(field.currentTextEditingValue.text, 'Typed draft');
    expect(
      field.currentTextEditingValue.selection,
      const TextSelection.collapsed(offset: 5),
    );
    expect(field.widget.focusNode.hasFocus, isTrue);
    expect(title(nb), 'Design', reason: 'nothing committed the draft');
  }

  for (final (name, size) in [
    ('wide', const Size(1280, 800)),
    ('narrow', const Size(600, 900)),
  ]) {
    testWidgets(
      'a save that fails shows its bar above the box, with the draft left alone; Retry works, $name',
      (t) async {
        late Notebook nb;
        await t.runAsync(() async {
          nb = w.make(saveDelay: Duration.zero);
          await nb.load();
          nb.current!.insertBox(flow);
          await nb.flush();
        });
        await show(t, nb, size);
        final field = await draftIn(t, nb);
        final canvas = t.state(find.byType(PageCanvas));
        expect(trouble, findsNothing);

        // Another writer's change is saved while the draft is open, and fails.
        final store = w.storeFor(w.pages)..failWith = accessDenied();
        nb.current!.insertBox(shellNote('n1', 'from a steward'));
        for (final going = inRealTime(); !nb.trouble.isTrouble && going();) {
          await settle(t);
        }
        expect(nb.trouble.kind, TroubleKind.failing);
        await settle(t);
        expect(trouble, findsOneWidget);
        expect(strip, findsOneWidget);
        expect(
          t.getBottomLeft(trouble).dy,
          lessThanOrEqualTo(t.getTopLeft(strip).dy),
        );
        expect(t.getSize(trouble).width, size.width);
        expect(find.byKey(const ValueKey('breadcrumb')), findsNothing);
        expect(t.state(find.byType(PageCanvas)), same(canvas));
        expectDraft(t, nb, field);

        // It goes by itself when the next save lands.
        store.failWith = null;
        nb.current!.insertBox(shellNote('n2', 'again'));
        for (final going = inRealTime(); nb.trouble.isTrouble && going();) {
          await settle(t);
        }
        await settle(t);
        expect(trouble, findsNothing);
        expect(t.state(find.byType(PageCanvas)), same(canvas));
        expectDraft(t, nb, field);

        // Its actions work there.
        store.failWith = accessDenied();
        nb.current!.insertBox(shellNote('n3', 'once more'));
        for (final going = inRealTime(); !nb.trouble.isTrouble && going();) {
          await settle(t);
        }
        await settle(t);
        store.failWith = null;
        await t.tap(find.byKey(const ValueKey('save-trouble-retry')));
        for (final going = inRealTime(); nb.trouble.isTrouble && going();) {
          await settle(t);
        }
        await settle(t);
        expect(trouble, findsNothing);
        expect(nb.current!.focusViewId, flow.id);
        await t.pumpWidget(const SizedBox());
        await settleNotebooks(tester: t, under: w.root);
        // Two saves close together: the first lets the kept edits go in more than one
        // pass, and one that sees an entry left for the next asks for another try. That
        // hour-long wait outlives the entry, and settling doesn't count a wait.
        expect(nb.recoveryStoreForTest!.indexEntries.where(nb.isKeptEdit), isEmpty);
        nb.cancelBackoffForTest();
      },
    );

    testWidgets(
      'a page that turns read-only shows its band in Focus view, and the canvas stays, $name',
      (t) async {
        late Notebook nb;
        late File file;
      late String good;
      await t.runAsync(() async {
        nb = w.make();
        await nb.load();
        nb.current!.insertBox(flow);
        await nb.flush();
        file = w.pageFile(nb.currentId!);
        good = file.readAsStringSync();
      });
      await show(t, nb, size);
        await draftIn(t, nb);
        final canvas = t.state(find.byType(PageCanvas));
        expect(readOnly, findsNothing);

        // The page's file turns unreadable.
      await t.runAsync(() async {
        file.writeAsStringSync('not a page');
        await nb.checkFile(file.path);
      });
        expect(nb.readOnlyReason, isNotNull);
        await settle(t);
        expect(readOnly, findsOneWidget);
        expect(
          t.getBottomLeft(readOnly).dy,
          lessThanOrEqualTo(t.getTopLeft(strip).dy),
        );
        expect(t.state(find.byType(PageCanvas)), same(canvas));
        expect(nb.current!.focusViewId, flow.id);
        expect(find.byType(FlowBoxView), findsOneWidget);

        await t.runAsync(() async {
        file.writeAsStringSync(good);
        await nb.checkFile(file.path);
      });
        await settle(t);
        expect(readOnly, findsNothing);
        expect(t.state(find.byType(PageCanvas)), same(canvas));
        expect(nb.current!.focusViewId, flow.id);
        // The draft went in the page as it turned read-only; it is saved now.
        await t.runAsync(nb.flush);
        expect(file.readAsStringSync(), contains('Typed draft'));
        await t.pumpWidget(const SizedBox());
        await settleNotebooks(tester: t, under: w.root);
      },
    );
  }
}
