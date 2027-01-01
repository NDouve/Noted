// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/math_blocks.dart' show showMathDialog;
import 'package:noted_box_note/src/note_link.dart' show showLinkDialog;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

/// A note box whose editor hands copy and cut to [copied].
final class _CopyModule extends BoxModule<NoteData> {
  _CopyModule(this.copied, {this.result = true});

  final List<String> copied;
  final bool result;

  @override
  BoxCodec<NoteData> get codec => const NoteCodec();

  @override
  Widget buildEditor(BuildContext context, BoxContext<NoteData> box) => NoteEditorView(
    box: box,
    editable: true,
    options: NoteEditorOptions(
      copyHandler: (text) {
        copied.add(text);
        return result;
      },
    ),
  );

  @override
  Widget buildView(BuildContext context, BoxContext<NoteData> box) =>
      NoteEditorView(box: box, editable: false);
}

BoxRecord _note(String text) {
  const codec = NoteCodec();
  final data = NoteData({
    'document': {
      'type': 'page',
      'children': [
        {
          'type': 'paragraph',
          'data': {
            'delta': [
              {'insert': text},
            ],
          },
        },
      ],
    },
  });
  return BoxRecord.create(
    id: 'n',
    typeId: NoteCodec.id,
    dataVersion: 1,
    bounds: const Bounds(100, 100, 300, 40),
    data: RawJson.encode(codec.encode(data)),
    snapshotText: codec.snapshotText(data),
    rev: 'r',
  );
}

void main() {
  late List<String> copied;
  late List<MethodCall> platform;
  var handlerResult = true;

  setUp(() {
    copied = [];
    handlerResult = true;
    platform = [];
  });

  Future<(CanvasController, EditorState)> pump(WidgetTester t) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      platform.add(call);
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final modules = ModuleRegistry()..register(_CopyModule(copied, result: handlerResult), alwaysOn: true, isDefault: true);
    var page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
    page = page.insertNode(_note('hello world'));
    final c = CanvasController(page, modules);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(controller: c)),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.textContaining('hello world', findRichText: true));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    final editor = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
    editor.selection = Selection(
      start: Position(path: [0]),
      end: Position(path: [0], offset: 5),
    );
    await t.pump();
    return (c, editor);
  }

  Future<void> press(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(key);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
  }

  bool wroteClipboard() => platform.any((c) => c.method == 'Clipboard.setData');

  testWidgets('copy goes to the handler, never to the clipboard', (t) async {
    final (c, _) = await pump(t);
    await press(t, LogicalKeyboardKey.keyC);
    expect(copied, ['hello']);
    expect(wroteClipboard(), isFalse);
    expect((c.page.node('n')! as BoxRecord).snapshotText, 'hello world');
  });

  testWidgets('cut goes to the handler and deletes the selection', (t) async {
    final (c, _) = await pump(t);
    await press(t, LogicalKeyboardKey.keyX);
    expect(copied, ['hello']);
    expect(wroteClipboard(), isFalse);
    expect((c.page.node('n')! as BoxRecord).snapshotText, ' world');
  });

  testWidgets('cut keeps the selection when the handler reports no copy', (t) async {
    handlerResult = false;
    final (c, editor) = await pump(t);
    await press(t, LogicalKeyboardKey.keyX);
    expect(copied, ['hello']);
    expect(editor.getNodeAtPath([0])!.delta!.toPlainText(), 'hello world');
    expect((c.page.node('n')! as BoxRecord).snapshotText, 'hello world');
  });

  group('the keyboard learns nothing from a dialog field of an encrypted box (N8)', () {
    EditableText field(WidgetTester t, String key) =>
        t.widget<EditableText>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(EditableText)));

    void expectSecure(EditableText f, {required bool secure}) {
      expect(f.enableIMEPersonalizedLearning, !secure);
      expect(f.enableSuggestions, !secure);
      expect(f.autocorrect, !secure);
    }

    Future<BuildContext> bare(WidgetTester t) async {
      await t.pumpWidget(
        MaterialApp(
          localizationsDelegates: noteLocalizationsDelegates,
          home: const Scaffold(body: SizedBox()),
        ),
      );
      return t.element(find.byType(Scaffold));
    }

    testWidgets('the math dialog, with the editor of an encrypted box', (t) async {
      final (_, editor) = await pump(t);
      unawaited(showMathDialog(t.element(find.byType(AppFlowyEditor)), initial: '', block: true, editor: editor));
      await t.pumpAndSettle();
      expectSecure(field(t, 'math-source'), secure: true);
    });

    testWidgets('the math dialog of a plain note box is unchanged', (t) async {
      final context = await bare(t);
      unawaited(showMathDialog(context, initial: '', block: true));
      await t.pumpAndSettle();
      expectSecure(field(t, 'math-source'), secure: false);
    });

    testWidgets('the link dialog, with a copy handler', (t) async {
      final context = await bare(t);
      unawaited(showLinkDialog(context, initial: '', canRemove: false, copyHandler: (_) => true));
      await t.pumpAndSettle();
      expectSecure(field(t, 'link-address'), secure: true);
    });

    for (final secure in [false, true]) {
      testWidgets('the read-only link dialog shows the whole address, ${secure ? 'also of an encrypted box' : 'wrapped'}', (t) async {
        t.view.physicalSize = const Size(390, 844);
        t.view.devicePixelRatio = 1;
        t.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(t.view.reset);
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        final context = await bare(t);
        final address = 'https://example.com/${'a/very/long/way/' * 20}end';
        unawaited(showLinkDialog(context, initial: address, canRemove: false, linkActions: true, readOnly: true, copyHandler: secure ? (_) => true : null));
        await t.pumpAndSettle();
        final editable = t.state<EditableTextState>(find.byType(EditableText));
        final lines = editable.renderEditable.getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: address.length));
        expect(lines.map((b) => b.top).toSet().length, greaterThan(3), reason: 'wrapped');
        expect(editable.widget.controller.selection.textInside(address), address, reason: 'still all selected');
        // Its start is on screen, and so are the buttons.
        expect(t.getTopLeft(find.byType(EditableText)).dy, greaterThan(0));
        expect(t.getBottomLeft(find.text('Close')).dy, lessThanOrEqualTo(844));
        expect(t.takeException(), isNull);
        expectSecure(field(t, 'link-address'), secure: secure);
      });
    }

    testWidgets('the link dialog that can be edited keeps the address on one line', (t) async {
      final context = await bare(t);
      unawaited(showLinkDialog(context, initial: 'https://example.com', canRemove: true));
      await t.pumpAndSettle();
      expect(field(t, 'link-address').maxLines, 1);
    });

    testWidgets('the link dialog of a plain note box is unchanged', (t) async {
      final context = await bare(t);
      unawaited(showLinkDialog(context, initial: '', canRemove: false));
      await t.pumpAndSettle();
      expectSecure(field(t, 'link-address'), secure: false);
    });
  });
}
