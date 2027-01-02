// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';
import 'roadmap_layout_test.dart' show roadmapFlow;

// An unsubmitted draft in any of the flow box's inline editors is put in the
// page when the host asks the canvas to commit its open editors (a keyboard
// page switch, a close, an exit), and is a no-op when no editor is open.
void main() {
  const codec = FlowCodec();

  Future<(CanvasController, String)> pump(WidgetTester t, FlowData data) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final module = FlowModule(
      clock: FixedFlowClock(DateTime(2026, 12, 6, 12)),
      weekStart: DateTime.monday,
    );
    final box = commitBox(
      createBox(codec, const Bounds(0, 0, 1000, 500)),
      codec,
      data,
    );
    final c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0))
          .insertNode(box),
      ModuleRegistry()..register(module),
    );
    addTearDown(c.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (_, _) => PageCanvas(controller: c, disallowedTypes: c.disallowedTypes),
          ),
        ),
      ),
    );
    await t.pump();
    return (c, box.id);
  }

  FlowData saved(CanvasController c, String id) =>
      codec.decode((c.page.node(id)! as BoxRecord).data!.decode(), 1);

  Future<void> doubleTap(WidgetTester t, Offset at) async {
    await t.tapAt(at);
    await t.pump(const Duration(milliseconds: 50));
    await t.tapAt(at);
    await t.pump(const Duration(milliseconds: 400));
  }

  testWidgets('a timeline cell draft is committed once', (t) async {
    final (c, id) = await pump(t, sampleFlow());
    await doubleTap(
      t,
      t.getCenter(find.byKey(const ValueKey('flow-cell-a-title'))),
    );
    await t.enterText(
      find.byKey(const ValueKey('flow-cell-editor')),
      'Typed draft',
    );
    expect(saved(c, id).itemsById['a']!.title, 'Design');
    c.commitOpenEditors();
    await t.pump();
    expect(saved(c, id).itemsById['a']!.title, 'Typed draft');
    expect(find.byKey(const ValueKey('flow-cell-editor')), findsNothing);
    final undoable = c.canUndo;
    c.commitOpenEditors();
    expect(c.canUndo, undoable, reason: 'nothing is left to commit');
    c.undo();
    await t.pump();
    expect(
      saved(c, id).itemsById['a']!.title,
      'Design',
      reason: 'the draft is one undo step',
    );
  });

  testWidgets('a flowchart title draft is committed', (t) async {
    final (c, id) = await pump(t, sampleFlow().withTop({'view': 'flow'}));
    final s = t.state<FlowBoxViewState>(find.byType(FlowBoxView));
    final chart = t.renderObject<RenderBox>(
      find.byKey(const ValueKey('flow-flowchart')),
    );
    final at = chart.localToGlobal(
      s.flowchart.nodes['a']!.center - s.flowchartScroll,
    );
    await doubleTap(t, at);
    await t.enterText(
      find.byKey(const ValueKey('flow-node-editor')),
      'Typed node',
    );
    c.commitOpenEditors();
    await t.pump();
    expect(saved(c, id).itemsById['a']!.title, 'Typed node');
    expect(find.byKey(const ValueKey('flow-node-editor')), findsNothing);
  });

  testWidgets('a roadmap step draft is committed, and no next step opens', (
    t,
  ) async {
    final (c, id) = await pump(t, roadmapFlow());
    final s = t.state<RoadmapViewState>(find.byType(RoadmapView));
    final chart = t.renderObject<RenderBox>(
      find.byKey(const ValueKey('flow-roadmap')),
    );
    await t.tapAt(
      chart.localToGlobal(
        s.contentToLocal(s.layout.byPhase['p2']!.addRow.center),
      ),
    );
    await t.pump(const Duration(milliseconds: 400));
    await t.enterText(
      find.byKey(const ValueKey('flow-roadmap-editor')),
      'Review',
    );
    c.commitOpenEditors();
    await t.pump();
    expect(
      saved(c, id).items.where((i) => i.title == 'Review' && i.parent == 'p2'),
      hasLength(1),
    );
    expect(find.byKey(const ValueKey('flow-roadmap-editor')), findsNothing);
  });

  // A widget outside the canvas that rebuilds on every notification, as the
  // toolbar does: a notification while the tree unmounts asserts.
  Widget withListener(CanvasController c, {required bool canvas}) => MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          ListenableBuilder(listenable: c, builder: (_, _) => const SizedBox.shrink()),
          if (canvas) Expanded(child: PageCanvas(controller: c)),
        ],
      ),
    ),
  );

  testWidgets('closing the page with a draft open notifies nobody while the tree unmounts (Box API 0.24)', (
    t,
  ) async {
    final (c, _) = await pump(t, sampleFlow());
    await t.pumpWidget(withListener(c, canvas: true));
    await t.pump();
    await doubleTap(
      t,
      t.getCenter(find.byKey(const ValueKey('flow-cell-a-title'))),
    );
    await t.enterText(
      find.byKey(const ValueKey('flow-cell-editor')),
      'Typed draft',
    );
    expect(c.hasOpenEditorCommits, isTrue);
    // The view's dispose unregisters its commit while the tree unmounts.
    await t.pumpWidget(withListener(c, canvas: false));
    await t.pump();
    expect(t.takeException(), isNull);
    expect(c.hasOpenEditorCommits, isFalse);
  });

  Command cmd(WidgetTester t, String id) =>
      t.state<PageCanvasState>(find.byType(PageCanvas)).commands[id]!;

  testWidgets('Undo with a cell draft open undoes the draft; Redo brings it back', (t) async {
    final (c, id) = await pump(t, sampleFlow());
    await doubleTap(
      t,
      t.getCenter(find.byKey(const ValueKey('flow-cell-a-title'))),
    );
    await t.enterText(
      find.byKey(const ValueKey('flow-cell-editor')),
      'Typed draft',
    );
    expect(c.canUndo, isFalse);
    expect(cmd(t, CanvasCommands.undo).enabled, isTrue);
    expect(cmd(t, CanvasCommands.redo).enabled, isFalse);
    await cmd(t, CanvasCommands.undo).run();
    await t.pump();
    expect(saved(c, id).itemsById['a']!.title, 'Design');
    expect(cmd(t, CanvasCommands.redo).enabled, isTrue);
    await cmd(t, CanvasCommands.redo).run();
    await t.pump();
    expect(saved(c, id).itemsById['a']!.title, 'Typed draft');
  });

  testWidgets('Redo is disabled while a flow editor is open and the redo history survives', (t) async {
    final (c, id) = await pump(t, sampleFlow());
    await doubleTap(
      t,
      t.getCenter(find.byKey(const ValueKey('flow-cell-a-title'))),
    );
    await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'First');
    c.commitOpenEditors();
    await t.pump();
    await cmd(t, CanvasCommands.undo).run();
    await t.pump();
    expect(cmd(t, CanvasCommands.redo).enabled, isTrue);
    await doubleTap(
      t,
      t.getCenter(find.byKey(const ValueKey('flow-cell-b-title'))),
    );
    await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'Second');
    expect(c.hasOpenEditorCommits, isTrue);
    expect(cmd(t, CanvasCommands.redo).enabled, isFalse);
    expect(await cmd(t, CanvasCommands.redo).run(), isFalse);
    expect(c.canRedo, isTrue);
    expect(saved(c, id).itemsById['a']!.title, 'Design');
  });

  testWidgets('a page that turns read-only gets it first, as one undo step (0285), and nothing after', (t) async {
    final (c, id) = await pump(t, sampleFlow());
    await doubleTap(
      t,
      t.getCenter(find.byKey(const ValueKey('flow-cell-a-title'))),
    );
    await t.enterText(
      find.byKey(const ValueKey('flow-cell-editor')),
      'Typed draft',
    );
    c.readOnly = true;
    final page = c.page;
    expect(saved(c, id).itemsById['a']!.title, 'Typed draft');
    c.commitOpenEditors();
    await t.pump();
    expect(c.page, same(page));
    c.readOnly = false;
    c.undo();
    expect(saved(c, id).itemsById['a']!.title, 'Design');
    expect(c.canUndo, isFalse);
  });

  group('a box that goes from outside, on the page, gets it first:', () {
    // The data that shows each editor of the box, and what opens it and types.
    final drafts = <String, (FlowData Function(), Future<void> Function(WidgetTester))>{
      'a timeline cell': (
        sampleFlow,
        (t) async {
          await doubleTap(t, t.getCenter(find.byKey(const ValueKey('flow-cell-a-title'))));
          await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'Typed');
        },
      ),
      'a flowchart title': (
        () => sampleFlow().withTop({'view': 'flow'}),
        (t) async {
          final s = t.state<FlowBoxViewState>(find.byType(FlowBoxView));
          final chart = t.renderObject<RenderBox>(find.byKey(const ValueKey('flow-flowchart')));
          await doubleTap(t, chart.localToGlobal(s.flowchart.nodes['a']!.center - s.flowchartScroll));
          await t.enterText(find.byKey(const ValueKey('flow-node-editor')), 'Typed');
        },
      ),
      'a roadmap step': (
        roadmapFlow,
        (t) async {
          final s = t.state<RoadmapViewState>(find.byType(RoadmapView));
          final chart = t.renderObject<RenderBox>(find.byKey(const ValueKey('flow-roadmap')));
          await t.tapAt(chart.localToGlobal(s.contentToLocal(s.layout.byPhase['p2']!.addRow.center)));
          await t.pump(const Duration(milliseconds: 400));
          await t.enterText(find.byKey(const ValueKey('flow-roadmap-editor')), 'Typed');
        },
      ),
    };
    Iterable<String> titles(CanvasController c, String id) => saved(c, id).items.map((i) => i.title);

    // The last item, which none of the editors is on.
    String other(CanvasController c, String id) => saved(c, id).items.last.id;

    // The box as another device saved it, with [item] renamed.
    BoxRecord renamed(CanvasController c, String id, String item, String title) {
      final r = applyFlowOps(saved(c, id), [FlowWireOp.updateItem(item, {'title': title})]) as FlowOpsApplied;
      return commitBox(c.page.node(id)! as BoxRecord, codec, r.data, device: 'other', at: 1900000000000);
    }

    drafts.forEach((name, draft) {
      final (data, open) = draft;

      testWidgets('$name, and the box is deleted', (t) async {
        final (c, id) = await pump(t, data());
        await open(t);
        expect((c.focusViewId, titles(c, id).contains('Typed')), (null, false));
        c.applyExternal(c.page.removeNode(id), save: false);
        expect(c.page.node(id), isNotNull, reason: 'the draft wins over the delete');
        expect(titles(c, id), contains('Typed'));
        expect((c.page.node(id)! as BoxRecord).conflicts.single.deleted, isTrue);
        await t.pump();
      });

      testWidgets('$name, and its type is disallowed', (t) async {
        final (c, id) = await pump(t, data());
        await open(t);
        c.disallowedTypes = {codec.typeId};
        expect(titles(c, id), contains('Typed'));
        await t.pump();
      });

      testWidgets('$name, and a page that changes another item disallows the type', (t) async {
        final (c, id) = await pump(t, data());
        await open(t);
        final theirs = renamed(c, id, other(c, id), 'Theirs');
        c.applyExternal(
          c.page.withMeta(c.page.meta.withBoxType(codec.typeId, false)).replaceNode(theirs),
          save: false,
        );
        c.disallowedTypes = {codec.typeId};
        await t.pump();
        final kept = c.page.node(id)! as BoxRecord;
        expect(titles(c, id), contains('Typed'));
        expect(kept.conflicts.single.node, theirs.toRaw(), reason: 'the other device\'s version is kept beside it');
      });

      testWidgets('$name, and another item is changed: both are there', (t) async {
        final (c, id) = await pump(t, data());
        await open(t);
        c.applyExternal(c.page.replaceNode(renamed(c, id, other(c, id), 'Theirs')), save: false);
        // Before the next frame, so the view still has the older data.
        c.commitOpenEditors();
        expect(titles(c, id), containsAll(<String>['Typed', 'Theirs']));
        expect(c.hasConflicts, isFalse);
        await t.pump();
        c.undo();
        expect(titles(c, id), allOf(contains('Theirs'), isNot(contains('Typed'))), reason: 'undo takes back the draft alone');
        await t.pump();
      });
    });

    for (final (name, frame) in [('before the next frame', false), ('after it', true)]) {
      testWidgets('a cell that is changed too, committed $name: the other text is kept as a conflict', (t) async {
        final (c, id) = await pump(t, sampleFlow());
        await drafts['a timeline cell']!.$2(t);
        final theirs = renamed(c, id, 'a', 'Theirs');
        c.applyExternal(c.page.replaceNode(theirs), save: false);
        if (frame) await t.pump();
        c.commitOpenEditors();
        await t.pump();
        final kept = c.page.node(id)! as BoxRecord;
        expect(titles(c, id), contains('Typed'));
        expect(kept.conflicts.single.node, theirs.toRaw());
        expect(find.byKey(const ValueKey('flow-cell-editor')), findsNothing);
      });
    }

    drafts.forEach((name, draft) {
      final (data, open) = draft;
      testWidgets('$name whose item is deleted in the box', (t) async {
        final (c, id) = await pump(t, data());
        await open(t);
        final gone = name == 'a roadmap step' ? 'p2' : 'a';
        final r = applyFlowOps(saved(c, id), [FlowWireOp.removeItem(gone)]) as FlowOpsApplied;
        final theirs = commitBox(c.page.node(id)! as BoxRecord, codec, r.data, device: 'other', at: 1900000000000);
        c.applyExternal(c.page.replaceNode(theirs), save: false);
        await t.pump();
        await t.pump();
        final kept = c.page.node(id)! as BoxRecord;
        expect(titles(c, id), contains('Typed'));
        expect(kept.conflicts.single.node, theirs.toRaw());
      });
    });

    testWidgets('an item deleted while another is renamed: the rest of the change stays, and undo takes back the draft', (t) async {
      final (c, id) = await pump(t, sampleFlow());
      await drafts['a timeline cell']!.$2(t);
      final r =
          applyFlowOps(saved(c, id), [
                FlowWireOp.removeItem('a'),
                FlowWireOp.updateItem('b', {'title': 'Theirs'}),
              ])
              as FlowOpsApplied;
      final theirs = commitBox(c.page.node(id)! as BoxRecord, codec, r.data, device: 'other', at: 1900000000000);
      c.applyExternal(c.page.replaceNode(theirs), save: false);
      await t.pump();
      await t.pump();
      expect(titles(c, id), containsAll(<String>['Typed', 'Theirs']));
      expect((c.page.node(id)! as BoxRecord).conflicts.single.node, theirs.toRaw());
      c.undo();
      expect((c.page.node(id)! as BoxRecord).toRaw(), theirs.toRaw());
      await t.pump();
    });

    testWidgets('a change to another item leaves the editor open', (t) async {
      final (c, id) = await pump(t, sampleFlow());
      await drafts['a timeline cell']!.$2(t);
      c.applyExternal(c.page.replaceNode(renamed(c, id, 'b', 'Theirs')), save: false);
      await t.pump();
      expect(find.byKey(const ValueKey('flow-cell-editor')), findsOneWidget);
      c.commitOpenEditors();
      expect(titles(c, id), containsAll(<String>['Typed', 'Theirs']));
      await t.pump();
    });

    testWidgets('a view that is switched keeps what the page has now', (t) async {
      final (c, id) = await pump(t, sampleFlow());
      c.applyExternal(c.page.replaceNode(renamed(c, id, 'b', 'Theirs')), save: false);
      t.state<FlowBoxViewState>(find.byType(FlowBoxView)).setView(FlowView.flowchart);
      expect((titles(c, id).contains('Theirs'), saved(c, id).top['view']), (true, 'flow'));
      await t.pump();
    });

    for (final (from, to) in [
      (FlowLayoutMode.auto, FlowLayoutMode.manual),
      (FlowLayoutMode.manual, FlowLayoutMode.auto),
    ]) {
      testWidgets('a layout that is switched to ${to.value} keeps what the page has now', (t) async {
        final (c, id) = await pump(t, sampleFlow().withTop({'view': 'flow', 'layout': from.value}));
        c.applyExternal(c.page.replaceNode(renamed(c, id, 'b', 'Theirs')), save: false);
        t.state<FlowBoxViewState>(find.byType(FlowBoxView)).setLayoutMode(to);
        expect((titles(c, id).contains('Theirs'), saved(c, id).layoutMode), (true, to));
        await t.pump();
      });

      testWidgets('a layout that is ${to.value} on the page already is not written again', (t) async {
        final (c, id) = await pump(t, sampleFlow().withTop({'view': 'flow', 'layout': from.value}));
        final theirs = commitBox(
          c.page.node(id)! as BoxRecord,
          codec,
          saved(c, id).withTop({'layout': to.value}),
          device: 'other',
          at: 1900000000000,
        );
        c.applyExternal(c.page.replaceNode(theirs), save: false);
        t.state<FlowBoxViewState>(find.byType(FlowBoxView)).setLayoutMode(to);
        expect((c.page.node(id)! as BoxRecord).toRaw(), theirs.toRaw());
        await t.pump();
      });
    }

    group('one this version can\'t read stays byte for byte:', () {
      // The box as sync brings it: from a newer Noted, or damaged.
      final unreadable = <String, BoxRecord Function(BoxRecord)>{
        'a newer version': (box) => box.withContent(
          device: 'other',
          at: 1900000000000,
          data: RawJson.encode({'items': 'x', 'more': 1}),
          dataVersion: codec.dataVersion + 1,
          snapshotText: 'theirs',
          newRev: newId(),
        ),
        'unreadable': (box) => box.withContent(
          device: 'other',
          at: 1900000000000,
          data: RawJson.encode({'items': 'x'}),
          dataVersion: codec.dataVersion,
          snapshotText: 'theirs',
          newRev: newId(),
        ),
        for (final key in ['encrypted', 'cipher'])
          'marked $key': (box) =>
              readNode(RawJson.trusted(box.toRaw().text.replaceFirst('"noted":{', '"noted":{"$key":true,')), fallbackId: box.id)
                  as BoxRecord,
      };

      BoxRecord arrive(CanvasController c, String id, BoxRecord Function(BoxRecord) change) {
        final theirs = change(c.page.node(id)! as BoxRecord);
        c.applyExternal(c.page.replaceNode(theirs), save: false);
        return theirs;
      }

      // The draft ends, then the frame takes the view away.
      Future<void> taken(WidgetTester t) async {
        await t.idle();
        FocusManager.instance.primaryFocus?.unfocus();
        await t.idle();
        await t.pump();
        await t.pump();
      }

      // The titles in the boxes other than [id].
      List<String> beside(CanvasController c, String id) => [
        for (final n in c.page.nodes)
          if (n.id != id) ...titles(c, n.id),
      ];

      unreadable.forEach((what, change) {
        drafts.forEach((name, draft) {
          final (data, open) = draft;
          for (final (frame, commit) in [('before the next frame', true), ('by the next frame', false)]) {
            // The canvas takes the text before a newer version arrives (0051).
            if (what == 'a newer version') {
              testWidgets('$what, $name committed $frame: both are kept', (t) async {
                final (c, id) = await pump(t, data());
                await open(t);
                final theirs = arrive(c, id, change);
                if (commit) c.commitOpenEditors();
                await taken(t);
                expect(c.page.nodes, hasLength(1));
                expect(titles(c, id), contains('Typed'));
                expect((c.page.node(id)! as BoxRecord).conflicts.single.node, theirs.toRaw());
              });
              continue;
            }
            testWidgets('$what, $name committed $frame: the text goes to a new box below it', (t) async {
              final (c, id) = await pump(t, data());
              await open(t);
              final theirs = arrive(c, id, change);
              if (commit) c.commitOpenEditors();
              await taken(t);
              final now = c.page.node(id)! as BoxRecord;
              expect(now.toRaw(), theirs.toRaw());
              expect(beside(c, id), ['Typed']);
              expect(c.page.nodes.last.bounds!.y, greaterThan(now.bounds.bottom));
              c.undo();
              expect((c.page.nodes.length, (c.page.node(id)! as BoxRecord).toRaw()), (1, theirs.toRaw()));
              await t.pump();
            });
          }
        });

        testWidgets('$what, with text its column doesn\'t take: that is kept too', (t) async {
          final (c, id) = await pump(t, sampleFlow());
          await doubleTap(t, t.getCenter(find.byKey(const ValueKey('flow-cell-a-progress'))));
          await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'half');
          final theirs = arrive(c, id, change);
          await taken(t);
          expect((c.page.node(id)! as BoxRecord).toRaw(), theirs.toRaw());
          expect(beside(c, id), ['half']);
          await t.pump(const Duration(seconds: 1));
          expect(find.textContaining("isn't saved"), findsNothing);
        });

        drafts.forEach((name, draft) {
          testWidgets('$what, $name over the limit: the whole text is kept too', (t) async {
            final (data, open) = draft;
            final (c, id) = await pump(t, data());
            await open(t);
            final long = 'Typed ' * FlowLimits.title;
            await t.enterText(find.byType(EditableText), long);
            final theirs = arrive(c, id, change);
            await taken(t);
            expect((c.page.node(id)! as BoxRecord).toRaw(), theirs.toRaw());
            expect(beside(c, id), [long]);
          });
        });

        testWidgets('$what, with a draft that changed nothing: no box is added', (t) async {
          final (c, id) = await pump(t, sampleFlow());
          await doubleTap(t, t.getCenter(find.byKey(const ValueKey('flow-cell-a-title'))));
          final theirs = arrive(c, id, change);
          await taken(t);
          expect((c.page.nodes.length, (c.page.node(id)! as BoxRecord).toRaw()), (1, theirs.toRaw()));
        });

        final settings = <String, (FlowData Function(), void Function(FlowBoxViewState))>{
          'a view': (sampleFlow, (s) => s.setView(FlowView.flowchart)),
          'Manual': (() => sampleFlow().withTop({'view': 'flow', 'layout': 'auto'}), (s) => s.setLayoutMode(FlowLayoutMode.manual)),
          'Auto': (
            () => sampleFlow().withTop({'view': 'flow', 'layout': 'manual'}),
            (s) => s.setLayoutMode(FlowLayoutMode.auto),
          ),
          'a status, which is no text': (sampleFlow, (s) => s.apply([FlowWireOp.setStatus(['a'], 'done')])),
        };
        settings.forEach((name, setting) {
          final (data, set) = setting;
          testWidgets('$what, $name picked before the next frame: nothing is written', (t) async {
            final (c, id) = await pump(t, data());
            final theirs = arrive(c, id, change);
            set(t.state<FlowBoxViewState>(find.byType(FlowBoxView)));
            expect((c.page.nodes.length, (c.page.node(id)! as BoxRecord).toRaw()), (1, theirs.toRaw()));
            await t.pump();
          });
        });
      });
    });
  });

  testWidgets('another device deletes the box while a cell draft is open: the box is kept with it', (t) async {
    final (c, id) = await pump(t, sampleFlow());
    await doubleTap(
      t,
      t.getCenter(find.byKey(const ValueKey('flow-cell-a-title'))),
    );
    await t.enterText(
      find.byKey(const ValueKey('flow-cell-editor')),
      'Typed draft',
    );
    c.applyExternal(c.page.removeNode(id), save: false);
    await t.pump();
    expect((c.page.node(id)! as BoxRecord).conflicts.single.deleted, isTrue);
    expect(saved(c, id).itemsById['a']!.title, 'Typed draft');
  });

  // Another device applies [ops] to the box.
  Future<void> outside(WidgetTester t, CanvasController c, String id, List<FlowOp> ops) async {
    final r = applyFlowOps(saved(c, id), ops) as FlowOpsApplied;
    c.applyExternal(c.page.replaceNode(commitBox(c.page.node(id)! as BoxRecord, codec, r.data)), save: false);
    await t.pump();
    await t.pump();
  }

  group('another device deletes the item while a draft is open in it:', () {
    Future<(CanvasController, String)> typeCell(WidgetTester t, String cell, String text) async {
      final (c, id) = await pump(t, sampleFlow());
      await doubleTap(t, t.getCenter(find.byKey(ValueKey('flow-cell-$cell'))));
      await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), text);
      return (c, id);
    }

    testWidgets('a timeline title: the item is back with it, its other fields kept, as one undo step', (t) async {
      final (c, id) = await typeCell(t, 'a-title', 'Typed draft');
      await outside(t, c, id, [FlowWireOp.removeItem('a')]);
      expect(saved(c, id).itemsById['a']!.fields, {...sampleFlow().itemsById['a']!.fields, 'title': 'Typed draft'});
      expect(find.byKey(const ValueKey('flow-cell-editor')), findsNothing);
      expect(c.hasOpenEditorCommits, isFalse);
      c.undo();
      expect(saved(c, id).itemsById.containsKey('a'), isFalse);
    });

    testWidgets('an unchanged title: the item stays deleted', (t) async {
      final (c, id) = await typeCell(t, 'a-title', 'Design');
      await outside(t, c, id, [FlowWireOp.removeItem('a')]);
      expect(saved(c, id).itemsById.containsKey('a'), isFalse);
      expect(c.hasOpenEditorCommits, isFalse);
    });

    testWidgets('its status is deleted too: a new item with the title goes where it was', (t) async {
      final (c, id) = await typeCell(t, 'b-title', 'Typed draft');
      await outside(t, c, id, [
        FlowWireOp.removeItem('b'),
        FlowWireOp('updateItem', {'id': 'c', 'fields': {'status': 'doing'}}),
        FlowWireOp('removeStatus', {'id': 'todo', 'reassignTo': 'doing'}),
      ]);
      final d = saved(c, id);
      expect(d.itemsById.containsKey('b'), isFalse);
      expect([for (final i in d.items) i.title], ['Design', 'Typed draft', 'Review']);
    });

    testWidgets('a value the column can not take: said with the item, until it is copied whole', (t) async {
      String? copied;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      final typed = 'half ' * 200;
      final (c, id) = await typeCell(t, 'a-progress', typed);
      await outside(t, c, id, [FlowWireOp.removeItem('a')]);
      expect(saved(c, id).itemsById.containsKey('a'), isFalse);
      t.view.physicalSize = const Size(390, 844);
      await t.pump(const Duration(minutes: 5));
      await t.pumpAndSettle();
      expect(find.textContaining('"Design" was deleted elsewhere, so what you typed in it isn\'t saved. ').hitTestable(), findsOneWidget);
      final shown = find.textContaining('half half');
      expect(t.widget<Text>(shown).data!.length, lessThan(typed.length));
      expect(t.getRect(find.byType(SnackBar)).height, lessThan(400));
      await t.tap(find.text('Copy'));
      await t.pumpAndSettle();
      expect((copied, find.byType(SnackBar).evaluate().length), (typed, 0));
    });

    testWidgets('why it is not saved is said without the name of the op', (t) async {
      final (c, id) = await typeCell(t, 'a-start', 'soon');
      await outside(t, c, id, [FlowWireOp.removeItem('a')]);
      expect(find.text('"Design" was deleted elsewhere, so what you typed in it isn\'t saved. "start" is not a date (yyyy-mm-dd).'), findsOneWidget);
    });

    testWidgets('a flowchart title: the item is back with it', (t) async {
      final (c, id) = await pump(t, sampleFlow().withTop({'view': 'flow'}));
      final s = t.state<FlowBoxViewState>(find.byType(FlowBoxView));
      final chart = t.renderObject<RenderBox>(find.byKey(const ValueKey('flow-flowchart')));
      await doubleTap(t, chart.localToGlobal(s.flowchart.nodes['a']!.center - s.flowchartScroll));
      await t.enterText(find.byKey(const ValueKey('flow-node-editor')), 'Typed node');
      await outside(t, c, id, [FlowWireOp.removeItem('a')]);
      expect(saved(c, id).itemsById['a']!.title, 'Typed node');
      expect(c.hasOpenEditorCommits, isFalse);
    });

    Future<(CanvasController, String, RoadmapViewState)> roadmap(WidgetTester t, Offset Function(RoadmapViewState s) at, {bool twice = false}) async {
      final (c, id) = await pump(t, roadmapFlow());
      final s = t.state<RoadmapViewState>(find.byType(RoadmapView));
      final chart = t.renderObject<RenderBox>(find.byKey(const ValueKey('flow-roadmap')));
      final p = chart.localToGlobal(s.contentToLocal(at(s)));
      await (twice ? doubleTap(t, p) : t.tapAt(p));
      await t.pump(const Duration(milliseconds: 400));
      await t.enterText(find.byKey(const ValueKey('flow-roadmap-editor')), 'Typed step');
      return (c, id, s);
    }

    testWidgets('a Roadmap title: the step is back with it', (t) async {
      final (c, id, _) = await roadmap(t, (s) => s.layout.byRow['s3']!.$2.rect.center, twice: true);
      await outside(t, c, id, [FlowWireOp.removeItem('s3')]);
      expect((saved(c, id).itemsById['s3']!.title, saved(c, id).itemsById['s3']!.parent), ('Typed step', 'p2'));
      expect(c.hasOpenEditorCommits, isFalse);
    });

    testWidgets('a Roadmap step typed in a phase that is deleted: the phase is back with it', (t) async {
      final (c, id, _) = await roadmap(t, (s) => s.layout.byPhase['p2']!.addRow.center);
      await outside(t, c, id, [FlowWireOp.removeItem('s3'), FlowWireOp.removeItem('p2')]);
      expect(saved(c, id).itemsById['p2']!.title, 'Steward');
      expect([for (final i in saved(c, id).items) if (i.parent == 'p2') i.title], ['Typed step']);
      expect(c.hasOpenEditorCommits, isFalse);
    });
  });

  group('a refused edit is said until it is closed, with what was typed:', () {
    Future<void> expectKept(WidgetTester t, String reason, String text) async {
      await t.pump(const Duration(minutes: 5));
      await t.pumpAndSettle();
      expect(find.text("What you typed isn't saved. $reason"), findsOneWidget);
      String? copied;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      await t.tap(find.text('Copy'));
      await t.pumpAndSettle();
      expect(copied, text);
    }

    const date = '"start" is not a date (yyyy-mm-dd).';
    const long = '"title" is longer than ${FlowLimits.title} characters.';
    final title = 'Typed ' * FlowLimits.title;

    testWidgets('a timeline cell', (t) async {
      final (c, _) = await pump(t, sampleFlow());
      await doubleTap(t, t.getCenter(find.byKey(const ValueKey('flow-cell-a-start'))));
      await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'soon');
      c.commitOpenEditors();
      await expectKept(t, date, 'soon');
    });

    testWidgets('a timeline cell whose view is taken away', (t) async {
      await pump(t, sampleFlow());
      await doubleTap(t, t.getCenter(find.byKey(const ValueKey('flow-cell-a-start'))));
      await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'soon');
      await t.pumpWidget(const MaterialApp(home: Scaffold()));
      await expectKept(t, date, 'soon');
    });

    testWidgets('a flowchart title', (t) async {
      final (c, _) = await pump(t, sampleFlow().withTop({'view': 'flow'}));
      final s = t.state<FlowBoxViewState>(find.byType(FlowBoxView));
      final chart = t.renderObject<RenderBox>(find.byKey(const ValueKey('flow-flowchart')));
      await doubleTap(t, chart.localToGlobal(s.flowchart.nodes['a']!.center - s.flowchartScroll));
      await t.enterText(find.byKey(const ValueKey('flow-node-editor')), title);
      c.commitOpenEditors();
      await expectKept(t, long, title);
    });

    for (final what in ['title', 'step', 'phase']) {
      testWidgets('a Roadmap $what', (t) async {
        final (c, _) = await pump(t, roadmapFlow());
        final s = t.state<RoadmapViewState>(find.byType(RoadmapView));
        final chart = t.renderObject<RenderBox>(find.byKey(const ValueKey('flow-roadmap')));
        final at = switch (what) {
          'title' => s.layout.byRow['s3']!.$2.rect.center,
          'step' => s.layout.byPhase['p2']!.addRow.center,
          _ => s.layout.addPhase.center,
        };
        final p = chart.localToGlobal(s.contentToLocal(at));
        await (what == 'title' ? doubleTap(t, p) : t.tapAt(p));
        await t.pump(const Duration(milliseconds: 400));
        await t.enterText(find.byKey(const ValueKey('flow-roadmap-editor')), title);
        c.commitOpenEditors();
        await expectKept(t, long, title);
      });
    }
  });

  group('typed in the frame of a change made elsewhere:', () {
    BoxRecord record(CanvasController c, String id) => c.page.node(id)! as BoxRecord;

    // A title typed in item 'a', and [theirs] arriving before it is committed.
    Future<(CanvasController, String)> typed(WidgetTester t, BoxRecord Function(BoxRecord box, FlowData data) theirs) async {
      final (c, id) = await pump(t, sampleFlow());
      await doubleTap(t, t.getCenter(find.byKey(const ValueKey('flow-cell-a-title'))));
      await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'Typed');
      c.applyExternal(c.page.replaceNode(theirs(record(c, id), saved(c, id))), save: false);
      c.commitOpenEditors();
      return (c, id);
    }

    FlowData renamed(FlowData d, String id) => (applyFlowOps(d, [FlowWireOp.updateItem(id, {'title': 'Theirs'})]) as FlowOpsApplied).data;

    testWidgets('another item changed: both are kept, and shown', (t) async {
      final (c, id) = await typed(t, (box, d) => commitBox(box, codec, renamed(d, 'b')));
      void both() {
        final items = saved(c, id).itemsById;
        expect((items['a']!.title, items['b']!.title), ('Typed', 'Theirs'));
      }

      both();
      // The next edit, still in the frame, is made from both.
      final view = t.state<FlowBoxViewState>(find.byType(FlowBoxView));
      expect(view.commitDraftOps([FlowWireOp.updateItem('a', {'title': 'Typed'}), FlowWireOp.updateItem('c', {'title': 'Again'})]), isNull);
      both();
      await t.pumpAndSettle();
      expect(find.text('Theirs'), findsWidgets);
      expect(record(c, id).isConflicted, isFalse);
      expect(t.takeException(), isNull);
    });

    testWidgets('the same title changed: both versions are in the box', (t) async {
      final (c, id) = await typed(t, (box, d) => commitBox(box, codec, renamed(d, 'a')));
      expect(record(c, id).toRaw().text, allOf(contains('Typed'), contains('Theirs')));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    });

    testWidgets('sealed: it stays as certified, with the typed version recorded', (t) async {
      final (c, id) = await typed(t, (box, d) => box.withSeal(BoxSeal(rev: box.rev, at: 5, by: 'steward')));
      expect(record(c, id).isCertifiedSeal, isTrue);
      expect(saved(c, id).itemsById['a']!.title, 'Design');
      expect(record(c, id).conflicts.single.node!.text, contains('Typed'));
      await t.pumpAndSettle();
      expect(find.text('Typed'), findsNothing);
      expect(t.takeException(), isNull);
    });
  });
}
