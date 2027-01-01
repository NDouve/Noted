// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'model_test_support.dart';
import 'sheet_ui_support.dart';

/// Keys that arrive before the cell's field has the keyboard: none of the sends
/// here pumps, so the grid still has it.
extension on WidgetTester {
  Future<void> send(LogicalKeyboardKey key, [String? character]) => sendKeyEvent(key, character: character);

  Future<void> typeFast(String text) async {
    for (final character in text.split('')) {
      await send(LogicalKeyboardKey.digit1, character);
    }
  }

  Future<void> held(LogicalKeyboardKey modifier, LogicalKeyboardKey key, [String? character]) async {
    await sendKeyDownEvent(modifier);
    await send(key, character);
    await sendKeyUpEvent(modifier);
  }
}

Future<SheetWorld> world(WidgetTester t, {String? a1}) async {
  final w = SheetWorld(
    t,
    box(
      a1 == null
          ? [1]
          : [
              [a1],
            ],
    ),
  );
  await w.pump();
  await w.click('A1');
  return w;
}

Future<void> settle(WidgetTester t) async {
  await t.pump();
  await t.pump();
}

TextEditingController textOf(WidgetTester t) => t.widget<TextField>(find.byKey(sheetCellEditorKey)).controller!;

/// The draft is [text] with nothing selected and the caret at [caret], or at the
/// end.
void expectDraft(WidgetTester t, String text, {int? caret}) {
  expect(textOf(t).text, text);
  expect(textOf(t).selection, TextSelection.collapsed(offset: caret ?? text.length));
}

void main() {
  testWidgets('a number typed before the next frame stays in the cell', (t) async {
    final w = await world(t);
    await t.typeFast('1234.5');
    await settle(t);
    expectDraft(t, '1234.5');
    expect(t.testTextInput.editingState!['text'], '1234.5');
    expect(t.testTextInput.editingState!['selectionBase'], 6);
    await w.key(LogicalKeyboardKey.enter);
    expect(w.cell('A1'), '1234.5');
  });

  testWidgets('a frame later the field takes the keys, and none twice', (t) async {
    final w = await world(t);
    await t.send(LogicalKeyboardKey.digit1, '1');
    await t.send(LogicalKeyboardKey.digit2, '2');
    await t.pump();
    // The platform types into the connection, so the key itself does nothing.
    expect(t.testTextInput.editingState!['text'], '12');
    expect(await t.sendKeyEvent(LogicalKeyboardKey.digit3, character: '3'), isFalse);
    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: '123', selection: TextSelection.collapsed(offset: 3)),
    );
    await t.pump();
    expectDraft(t, '123');
    // An input method composes on, and Enter is its own meanwhile.
    t.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '123にほ',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 3, end: 5),
      ),
    );
    await t.send(LogicalKeyboardKey.enter);
    await settle(t);
    expect(textOf(t).text, '123にほ');
    expect(w.cell('A1'), '');
  });

  testWidgets('Shift characters typed at once', (t) async {
    await world(t);
    await t.held(LogicalKeyboardKey.shiftLeft, LogicalKeyboardKey.keyA, 'A');
    await t.held(LogicalKeyboardKey.shiftLeft, LogicalKeyboardKey.keyB, 'B');
    await settle(t);
    expectDraft(t, 'AB');
  });

  testWidgets('Backspace at once erases from the draft, not the cell', (t) async {
    final w = await world(t, a1: 'old');
    await t.typeFast('12');
    await t.send(LogicalKeyboardKey.backspace);
    await t.typeFast('3');
    await settle(t);
    expectDraft(t, '13');
    expect(w.cell('A1'), 'old');
  });

  testWidgets('Enter at once writes the draft and moves down, and typing goes on', (t) async {
    final w = await world(t);
    await t.typeFast('12');
    await t.send(LogicalKeyboardKey.enter);
    await t.typeFast('34');
    await t.send(LogicalKeyboardKey.enter);
    await settle(t);
    expect(w.cell('A1'), '12');
    expect(w.cell('A2'), '34');
    expect(w.selected, 'A3');
  });

  testWidgets('Tab and an arrow at once write the draft and move', (t) async {
    final w = await world(t);
    await t.typeFast('12');
    await t.send(LogicalKeyboardKey.tab);
    await t.typeFast('34');
    await t.send(LogicalKeyboardKey.arrowDown);
    await settle(t);
    expect(w.cell('A1'), '12');
    expect(w.cell('B1'), '34');
    expect(w.selected, 'B2');
  });

  testWidgets('Escape at once drops the draft and leaves the cell', (t) async {
    final w = await world(t, a1: 'old');
    await t.typeFast('12');
    await t.send(LogicalKeyboardKey.escape);
    await settle(t);
    expect(find.byKey(sheetCellEditorKey), findsNothing);
    expect(w.cell('A1'), 'old');
    expect(w.selected, 'A1');
  });

  testWidgets('keys at once after F2 move the caret and edit, as in the field', (t) async {
    final w = await world(t, a1: 'abcd');
    await t.send(LogicalKeyboardKey.f2);
    await t.send(LogicalKeyboardKey.arrowLeft);
    await t.send(LogicalKeyboardKey.backspace);
    await t.typeFast('X');
    await t.send(LogicalKeyboardKey.home);
    await t.send(LogicalKeyboardKey.delete);
    await t.typeFast('Y');
    await t.send(LogicalKeyboardKey.arrowRight);
    await t.typeFast('Z');
    await t.send(LogicalKeyboardKey.end);
    await t.typeFast('!');
    await settle(t);
    expectDraft(t, 'YbZXd!');
    expect(w.cell('A1'), 'abcd');
  });

  testWidgets('Ctrl+A, Delete and Ctrl+Z at once stay in the draft', (t) async {
    final w = await world(t);
    await t.typeFast('old');
    await t.send(LogicalKeyboardKey.enter);
    await settle(t);
    await w.click('A1');
    await t.send(LogicalKeyboardKey.f2);
    await t.held(LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyZ);
    await t.send(LogicalKeyboardKey.delete);
    await t.held(LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyA);
    await t.typeFast('new');
    await settle(t);
    expectDraft(t, 'new');
    expect(w.cell('A1'), 'old');
    expect(w.selected, 'A1');
  });

  testWidgets('typing at once after a double click goes on from the cell text', (t) async {
    final w = await world(t, a1: 'ab');
    final at = w.place('A1');
    await t.tapAt(at, kind: PointerDeviceKind.mouse);
    await t.tapAt(at, kind: PointerDeviceKind.mouse);
    await t.typeFast('cd');
    await settle(t);
    expectDraft(t, 'abcd');
    await t.pump(const Duration(milliseconds: 400));
  });

  testWidgets('a number typed at once in Focus view', (t) async {
    final w = await world(t);
    expect(w.c.enterFocusView(w.id), isTrue);
    await settle(t);
    await t.typeFast('1234');
    await settle(t);
    expectDraft(t, '1234');
  });

  testWidgets('a draft typed at once stays with its cell', (t) async {
    final w = await world(t);
    await t.typeFast('12');
    await w.click('B3');
    expect(w.cell('A1'), '12');
    expect(w.cell('B3'), '');
  });

  testWidgets('Paste, Cut and Copy at once are the field''s, in order with Enter', (t) async {
    final w = await world(t, a1: 'ab');
    Future<void> edit(Future<void> Function() keys) async {
      // Two clicks on one cell would open it.
      await w.click('B2');
      await w.click('A1');
      await t.send(LogicalKeyboardKey.f2);
      await keys();
      await t.send(LogicalKeyboardKey.enter);
      await settle(t);
    }

    Future<void> command(LogicalKeyboardKey key) => t.held(LogicalKeyboardKey.controlLeft, key);

    w.clipboard = 'PASTED';
    await edit(() => command(LogicalKeyboardKey.keyV));
    expect((w.cell('A1'), w.selected), ('abPASTED', 'A2'));
    await edit(() async {
      await command(LogicalKeyboardKey.keyA);
      await command(LogicalKeyboardKey.keyX);
      await t.typeFast('new');
    });
    expect((w.cell('A1'), w.clipboard), ('new', 'abPASTED'));
    await edit(() async {
      await command(LogicalKeyboardKey.keyA);
      await command(LogicalKeyboardKey.keyC);
      await t.send(LogicalKeyboardKey.end);
      await command(LogicalKeyboardKey.keyV);
    });
    expect(w.cell('A1'), 'newnew');
    w.clipboardFails = true;
    await edit(() async {
      await command(LogicalKeyboardKey.keyA);
      await command(LogicalKeyboardKey.keyX);
    });
    expect(w.cell('A1'), 'newnew', reason: 'nothing is cut that the clipboard has not');
  });

  testWidgets('keys wait for a slow paste, and a draft that ended meanwhile gets none', (t) async {
    final w = await world(t, a1: 'ab');
    w.clipboard = 'PASTED';
    Future<void> paste() async {
      w.clipboardReadWait = Completer<void>();
      await t.send(LogicalKeyboardKey.f2);
      await t.held(LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyV);
      await settle(t);
    }

    await paste();
    await t.typeFast('!');
    await t.send(LogicalKeyboardKey.enter);
    await t.typeFast('next');
    await settle(t);
    expect((w.cell('A1'), w.draftText), ('ab', 'ab'));
    w.clipboardReadWait!.complete();
    await settle(t);
    expect((w.cell('A1'), w.selected, w.draftText), ('abPASTED!', 'A2', 'next'));
    await t.send(LogicalKeyboardKey.escape);
    await settle(t);

    await w.click('A1');
    await paste();
    await t.send(LogicalKeyboardKey.delete);
    await w.click('B2');
    w.clipboardReadWait!.complete();
    await settle(t);
    expect((w.cell('A1'), w.cell('B2'), w.selected), ('abPASTED!', '', 'B2'));
  });

  testWidgets('no key waits for the clipboard once its draft has ended', (t) async {
    final w = await world(t, a1: 'ab');
    w.clipboard = 'PASTED';
    final answer = w.clipboardReadWait = Completer<void>();
    await w.click('A1');
    await t.send(LogicalKeyboardKey.f2);
    await t.held(LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyV);
    await w.click('B2');
    await t.typeFast('z');
    await settle(t);
    expect(w.draftText, 'z');
    answer.complete();
    await settle(t);
    expect((w.cell('A1'), w.draftText), ('ab', 'z'));
  });

  testWidgets('a clipboard that fails in any way lets the keys go', (t) async {
    final w = await world(t, a1: 'ab');
    final answer = Completer<Object?>();
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData' ? {'text': await answer.future} : null,
    );
    await w.click('A1');
    await t.send(LogicalKeyboardKey.f2);
    final errors = <Object>[];
    // The paste's error is nobody's to catch: it is taken here.
    await runZonedGuarded(
      () => t.held(LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyV),
      (e, _) => errors.add(e),
    );
    await t.typeFast('!');
    answer.complete(5); // not a text
    await settle(t);
    expect(w.draftText, 'ab!');
    expect(errors.single, isA<TypeError>());
  });
}
