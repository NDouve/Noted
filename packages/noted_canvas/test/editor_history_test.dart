// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The slot for the history of the editor the user is in (Box API 0.35).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

class _History implements EditorHistory {
  int steps = 0;
  int undone = 0;

  @override
  bool get canUndo => steps > 0;
  @override
  bool get canRedo => undone > 0;
  @override
  void undo() {
    steps--;
    undone++;
  }

  @override
  void redo() {
    steps++;
    undone--;
  }
}

/// Detaches [history] when it leaves the tree, as an editor does.
class _Detaches extends StatefulWidget {
  const _Detaches(this.slot, this.history);
  final EditorHistorySlot slot;
  final EditorHistory history;

  @override
  State<_Detaches> createState() => _DetachesState();
}

class _DetachesState extends State<_Detaches> {
  @override
  void dispose() {
    widget.slot.detach(widget.history);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox();
}

void main() {
  testWidgets('the Undo and Redo commands use the attached history before the page', (t) async {
    final c = CanvasController(NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)), ModuleRegistry());
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c))));
    await t.pump();
    final commands = t.state<PageCanvasState>(find.byType(PageCanvas)).commands;
    final undo = commands[CanvasCommands.undo]!, redo = commands[CanvasCommands.redo]!;
    c.setBackground(PageBackground.graph);
    final h = _History()..steps = 1;
    var told = 0;
    redo.addListener(() => told++);
    c.editorHistory.attach(h);

    await commands.invoke(CanvasCommands.undo);
    c.editorHistory.changed();
    expect((h.steps, h.undone, c.page.meta.background), (0, 1, PageBackground.graph));
    expect((redo.enabled, told), (true, 1), reason: 'the toolbar is told');
    await commands.invoke(CanvasCommands.undo);
    expect(c.page.meta.background, PageBackground.plain, reason: 'then the page');
    await commands.invoke(CanvasCommands.redo);
    expect((h.steps, c.page.meta.background), (1, PageBackground.plain));

    c.editorHistory.detach(h);
    expect(undo.enabled, isFalse);
    await commands.invoke(CanvasCommands.redo);
    expect(c.page.meta.background, PageBackground.graph);
  });

  test('a detach by an editor that no longer has the slot does nothing', () {
    final slot = EditorHistorySlot();
    final a = _History()..steps = 1, b = _History()..steps = 1;
    slot
      ..attach(a)
      ..attach(b)
      ..detach(a);
    expect(slot.canUndo, isTrue);
    slot.detach(b);
    expect(slot.canUndo, isFalse);
    slot
      ..dispose()
      ..attach(a)
      ..changed();
    expect(slot.canUndo, isFalse, reason: 'a disposed slot holds nothing');
  });

  testWidgets('listeners are told after the frame that unmounts the editor', (t) async {
    final slot = EditorHistorySlot();
    addTearDown(slot.dispose);
    final h = _History()..steps = 1;
    slot.attach(h);
    Widget tree({required bool editor}) => Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        children: [
          ListenableBuilder(listenable: slot, builder: (_, _) => Text('undo ${slot.canUndo}')),
          if (editor) _Detaches(slot, h),
        ],
      ),
    );
    await t.pumpWidget(tree(editor: true));
    await t.pumpWidget(tree(editor: false));
    expect(t.takeException(), isNull);
    await t.pump();
    expect(find.text('undo false'), findsOneWidget);
  });
}
