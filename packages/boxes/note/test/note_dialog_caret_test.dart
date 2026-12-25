// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// After a dialog or an insert command the note has its caret and typing goes on.

import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/math_blocks.dart' show editMathBlock, editMathInline, mathBlockNode;
import 'package:noted_box_note/src/note_editor_state.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'note_editor_support.dart';

/// The menu an item of the slash menu is called from.
final class _Menu implements SelectionMenuService {
  @override
  Alignment get alignment => Alignment.topLeft;
  @override
  Offset get offset => Offset.zero;
  @override
  SelectionMenuStyle get style => SelectionMenuStyle.light;
  @override
  void dismiss() {}
  @override
  Future<void> show() async {}
  @override
  (double?, double?, double?, double?) getPosition() => (100, 100, null, null);
}

void main() {
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);

  final ways = <String, (Future<void> Function(WidgetTester t), bool given)>{
    'Done': ((t) async => t.tap(find.text('Done')), true),
    'Cancel': ((t) async => t.tap(find.text('Cancel')), false),
    'Escape': ((t) async => t.sendKeyEvent(LogicalKeyboardKey.escape), false),
    'a tap outside': ((t) async => t.tapAt(const Offset(5, 5)), false),
  };

  /// Types into the note as the platform does.
  Future<void> type(WidgetTester t, NotePage p, String text) async {
    expect(p.editor.selection, isNotNull, reason: 'the caret is in the note');
    expect(t.testTextInput.hasAnyClients, isTrue, reason: 'typing goes to the note');
    await LateEngine(t).type(text);
    await p.frames();
  }

  ways.forEach((how, way) {
    final (close, given) = way;
    Future<void> answer(WidgetTester t, NotePage p, String formula) async {
      await t.enterText(find.byType(TextField), formula);
      await close(t);
      await p.frames(12);
      expect(find.byType(AlertDialog), findsNothing);
    }

    testWidgets('an equation is inserted and typing goes on below it ($how)', (t) async {
      final p = NotePage(t);
      await p.pumpLines(['Area is ', 'after']);
      await p.edit([0], 8);
      await p.command(NoteCommands.insertEquation);
      await answer(t, p, 'a^2');
      if (given) expect(p.blocks[1].attributes['formula'], 'a^2');
      await type(t, p, 'so');
      expect([for (final n in p.blocks) n.delta?.toPlainText()], ['Area is ', null, 'so', 'after']);
      // Undo and Redo keep the caret too.
      for (final k in [LogicalKeyboardKey.keyZ, LogicalKeyboardKey.keyZ, LogicalKeyboardKey.keyY]) {
        await p.key(k, ctrl: true);
        expect(p.editor.selection, isNotNull);
      }
    }, variant: windows);

    testWidgets('an equation block is edited and the caret is where it was ($how)', (t) async {
      final p = NotePage(t);
      await p.pump([
        block('paragraph', text: 'one'),
        block('math_equation', data: {'formula': 'a'}),
      ]);
      final e = await p.edit([0], 2);
      unawaited(editMathBlock(t.element(find.byType(PageCanvas)), e, p.blocks[1]));
      await p.frames();
      await answer(t, p, 'b');
      expect(p.blocks[1].attributes['formula'], given ? 'b' : 'a');
      await type(t, p, 'X');
      expect(p.blocks.first.delta!.toPlainText(), 'onXe');
    }, variant: windows);

    testWidgets('an inline equation is edited, or emptied, and typing goes on ($how)', (t) async {
      for (final formula in ['b', '']) {
        final p = NotePage(t);
        await p.pumpLines(['xyz']);
        final e = await p.edit([0], 1);
        await e.apply(e.transaction..insertText(p.blocks.first, 1, r'$', attributes: {'formula': 'a'}));
        await p.caret([0], 4);
        unawaited(editMathInline(t.element(find.byType(PageCanvas)), e, p.blocks.first, 1));
        await p.frames();
        await answer(t, p, formula);
        await type(t, p, 'E');
        // An equation that is emptied is gone: the caret is where it was.
        final gone = given && formula.isEmpty;
        expect(p.blocks.first.delta!.toPlainText(), gone ? 'xEyz' : endsWith('yzE'), reason: '"$formula"');
        await t.pumpWidget(const Tooltip(message: ''));
        await p.frames(1);
      }
    }, variant: windows);
  });

  for (final how in ['the box locked', 'the page turned read-only']) {
    testWidgets('no caret comes back if $how while the dialog was open', (t) async {
      late BuildContext context;
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) {
              context = c;
              return const Scaffold();
            },
          ),
        ),
      );
      final lock = ChangeNotifier();
      addTearDown(lock.dispose);
      final editor = NoteEditorState(
        document: Document.blank()..insert([0], [mathBlockNode('a'), paragraphNode()]),
        options: NoteEditorOptions(lockSignal: lock),
      );
      addTearDown(editor.dispose);
      final done = editMathBlock(context, editor, editor.document.root.children.first);
      await t.pumpAndSettle();
      if (how == 'the box locked') {
        // ignore: invalid_use_of_visible_for_testing_member, invalid_use_of_protected_member
        lock.notifyListeners();
      } else {
        editor.editable = false;
        await t.tap(find.text('Cancel'));
      }
      await t.pumpAndSettle();
      await done;
      expect(find.byType(AlertDialog), findsNothing);
      expect(editor.selection, isNull);
    });
  }

  for (final (command, text) in [
    (NoteCommands.insertTable, ['Area is ', null, '']),
    (NoteCommands.insertDateTime, null),
  ]) {
    testWidgets('$command leaves the caret in the note', (t) async {
      final p = NotePage(t);
      await p.pumpLines(['Area is ']);
      await p.edit([0], 8);
      await p.command(command);
      await p.frames(12);
      await type(t, p, 'so');
      final shown = [for (final n in p.blocks) n.delta?.toPlainText()];
      text == null ? expect(shown.single, endsWith('so')) : expect(p.text, contains('so'));
    }, variant: windows);
  }

  for (final (how, url) in [('an address', 'https://example.com/a.png'), ('a click elsewhere', null)]) {
    testWidgets('the image menu gives the caret back ($how)', (t) async {
      final p = NotePage(t);
      await p.pumpLines(['Area is ']);
      final e = await p.edit([0], 8);
      final item = standardSelectionMenuItems.firstWhere((i) => i.keywords.contains('image'));
      item.handler(e, _Menu(), t.element(find.byType(AppFlowyEditor)));
      await p.frames();
      final menu = t.widget<UploadImageMenu>(find.byType(UploadImageMenu));
      url == null ? await t.tapAt(const Offset(1150, 780)) : menu.onSubmitted(url);
      await p.frames(12);
      expect(find.byType(UploadImageMenu), findsNothing);
      await type(t, p, 'so');
      expect(p.text, contains('so'));
      t.takeException(); // the picture isn't there
    }, variant: windows);
  }
}
