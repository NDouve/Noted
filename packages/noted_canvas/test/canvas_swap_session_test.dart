// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A tool session that is cut short because the canvas gets another controller
// ends on the controller that opened it, with its mark (undo after an outside
// change, run 2026-11-30-01).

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

/// Like the eraser: empties box `b` as it starts, and at the end deletes it
/// with an undo that puts back what it was.
class _EmptyingTool extends CanvasTool {
  @override
  String get id => 'test.tool';
  @override
  String get label => 'Empty';
  @override
  IconData get icon => Icons.edit;
  @override
  LogicalKeyboardKey? get shortcut => LogicalKeyboardKey.keyR;

  @override
  ToolSession? start(ToolContext context, ToolPointer pointer) {
    final before = context.controller.page.node('b')! as BoxRecord;
    context.controller.editBox('b', '');
    return _Session(context, before);
  }
}

class _Session extends ToolSession {
  _Session(this.context, this.before);
  final ToolContext context;
  final BoxRecord before;

  void _finish() => context.controller.delete('b', undoTo: before);

  @override
  void update(ToolPointer pointer) {}
  @override
  void end() => _finish();
  @override
  void cancel() => _finish();
  @override
  void paint(Canvas canvas, double scale) {}
}

class _Module extends BoxModule<String> {
  _Module(this.tool);
  final CanvasTool tool;
  @override
  BoxCodec<String> get codec => const _Codec();
  @override
  List<CanvasTool> get tools => [tool];
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) =>
      Text(box.data);
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) =>
      Text(box.data);
}

void main() {
  for (final disposeFirst in [false, true]) {
    testWidgets(
      'a controller swapped in mid-drag leaves the session to the one that opened it'
      '${disposeFirst ? ' (already disposed: nothing is deleted)' : ''}',
      (t) async {
        t.view.physicalSize = const Size(1200, 800);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final modules = ModuleRegistry()
          ..register(_Module(_EmptyingTool()), isDefault: true);
        CanvasController make() => CanvasController(
          NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0))
              .insertNode(
                BoxRecord.create(
                  id: 'b',
                  typeId: 'test.text',
                  dataVersion: 1,
                  bounds: const Bounds(0, 0, 200, 100),
                  data: RawJson.encode('box'),
                  snapshotText: 'box',
                  rev: 'r',
                ),
              ),
          modules,
        );
        final first = make();
        final second = make();
        final current = ValueNotifier<CanvasController>(first);
        final selection = CanvasToolSelection();
        addTearDown(selection.dispose);
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ValueListenableBuilder<CanvasController>(
                valueListenable: current,
                builder: (context, c, _) => PageCanvas(
                  controller: c,
                  tools: selection,
                  toolbar: const ContextualToolbarLayout(
                    leading: [],
                    sections: [],
                    trailing: [
                      [CanvasCommands.select, 'test.tool'],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        selection.select(selection.active ?? _toolOf(modules));
        await t.pump();
        final state = t.state<PageCanvasState>(find.byType(PageCanvas));
        final at =
            state.view!.toScreen(const Offset(50, 50)) +
            const Offset(0, CommandToolbar.height);
        final g = await t.startGesture(at, kind: PointerDeviceKind.mouse);
        await g.moveBy(const Offset(5, 5));
        expect(first.isInteracting, isTrue);

        // The page is switched under the drag: its session is cancelled. The
        // app disposes the old controller before the canvas rebuilds.
        if (disposeFirst) first.dispose();
        current.value = second;
        await t.pump();
        if (disposeFirst) {
          expect(
            first.page.node('b'),
            isNotNull,
            reason: 'a disposed controller deletes nothing',
          );
        } else {
          expect(
            first.page.node('b'),
            isNull,
            reason: 'the session ended on the controller that opened it',
          );
          expect(first.isInteracting, isFalse);
        }
        expect(
          second.page.node('b'),
          isNotNull,
          reason: 'the new controller is untouched',
        );
        expect(t.takeException(), isNull);
        await g.up();
      },
    );
  }
}

CanvasTool _toolOf(ModuleRegistry modules) => modules.tools.first;
