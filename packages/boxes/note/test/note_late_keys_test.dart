// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Keys that are still on their way when the editor itself changes the line
// (a list shortcut, Enter, a paste, undo): the platform's text input took them
// with the old line, and they belong in the new one.

import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/ime/engine_edit.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/ime/non_delta_input_service.dart';
import 'package:flutter/material.dart' show FocusManager, Tooltip;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/src/note_commands.dart' show NoteCommandFocus;

import 'note_editor_support.dart';

void main() {
  tearDown(() => NonDeltaTextInputService.debugPlatform = null);

  List<String> lines(NotePage p) => [
    for (final n in p.blocks) '${n.type}: ${n.delta?.toPlainText()}',
  ];

  // The order of messages of the finding.
  testWidgets('keys typed while a list shortcut converts the line are kept', (t) async {
    final p = NotePage(t);
    await p.pumpLines(['']);
    await p.edit();
    Future<void> send(String s) async {
      t.testTextInput.updateEditingValue(
        TextEditingValue(text: s, selection: TextSelection.collapsed(offset: s.length)),
      );
      await t.idle();
    }

    await send(' -');
    await send(' - '); // The editor converts the line and sends the new, empty one.
    expect(p.blocks.first.type, 'bulleted_list');
    final empty = t.testTextInput.editingState!['text'] as String;
    expect(empty.trim(), '');
    await send(' - o'); // Typed before the engine had read that.
    await send('${empty}r'); // The engine now has the empty line; the next keys.
    await send('${empty}rd');
    await p.frames();
    expect(lines(p), ['bulleted_list: ord']);
  }, variant: onWindows);

  const typed = {
    'bulleted list': ('- order tiles', ['bulleted_list: order tiles']),
    'numbered list': ('1. order tiles', ['numbered_list: order tiles']),
    'checkbox': ('[] order tiles', ['todo_list: order tiles']),
    'heading': ('## Bookings', ['heading: Bookings']),
    'quote': ('" said', ['quote: said']),
    'Enter': ('one\ntwo\n\nthree', ['paragraph: one', 'paragraph: two', 'paragraph: ', 'paragraph: three']),
    'list items': (
      '- aa\naab\n\nba',
      ['bulleted_list: aa', 'bulleted_list: aab', 'paragraph: ba'],
    ),
    'bold': ('a **bb** bc', ['paragraph: a bb bc']),
    'inline code': ('a `bb`bc', ['paragraph: a bbbc']),
    'inline equation': (r'a $x^2$xx', ['paragraph: a \u{FFFC}xx']),
    'divider': ('---next', ['divider: null', 'paragraph: next']),
  };
  for (final platform in [TargetPlatform.windows, TargetPlatform.linux]) {
    for (final MapEntry(key: what, value: (keys, want)) in typed.entries) {
      testWidgets('typing through $what, however late the engine reads (${platform.name})', (t) async {
        NonDeltaTextInputService.debugPlatform = platform;
        for (final lag in [0, 1, 2, 3, 5, 8]) {
          final p = NotePage(t);
          await p.pumpLines(['']);
          await p.edit();
          final engine = LateEngine(t, lag: lag);
          await engine.type(keys);
          await engine.settle();
          await p.frames();
          expect(lines(p), want, reason: '$lag keys late');
          // Both hold the same line, so the next key is an ordinary one.
          expect(engine.value.text.substring(1), p.editor.getNodeAtPath(p.editor.selection!.end.path)!.delta!.toPlainText());
          await t.pumpWidget(const Tooltip(message: ''));
          await p.frames();
        }
      });
    }
  }

  testWidgets('keys typed while Ctrl+Z is on its way go in at the caret it leaves', (t) async {
    final p = NotePage(t);
    await p.pumpLines(['']);
    final e = await p.edit();
    final engine = LateEngine(t);
    await engine.type('one');
    await t.pump(const Duration(seconds: 1)); // seals the undo step
    await engine.type(' two');
    engine.lag = 2;
    await p.key(LogicalKeyboardKey.keyZ, ctrl: true);
    expect(e.document.root.children.first.delta!.toPlainText(), 'one');
    engine.lag = 0;
    // The engine still has "one two".
    engine.value = const TextEditingValue(text: ' one two', selection: TextSelection.collapsed(offset: 8));
    await engine.type('s');
    expect(lines(p), ['paragraph: ones']);
  }, variant: onWindows);

  testWidgets('a paste and an app insert keep the keys around them', (t) async {
    final p = NotePage(t);
    await p.pumpLines(['']);
    await p.edit();
    final engine = LateEngine(t, lag: 3);
    await engine.type('ab');
    await p.paste('PASTED');
    await engine.type('cdefgh');
    await engine.settle();
    expect(lines(p), ['paragraph: abPASTEDcdefgh']);
    await NoteCommandFocus.active.value!.commandEditor!.insertTextAtCurrentSelection(' 2026 ');
    await engine.type('ijklm');
    expect(lines(p), ['paragraph: abPASTEDcdefgh 2026 ijklm']);
  }, variant: onWindows);

  testWidgets('a Backspace on its way after Enter joins the lines again (android)', (t) async {
    // Its keyboard deletes by itself; on the desktop the editor does.
    NonDeltaTextInputService.debugPlatform = TargetPlatform.android;
    final p = NotePage(t);
    await p.pumpLines(['']);
    await p.edit();
    final engine = LateEngine(t, lag: 9);
    await engine.type('one\n');
    await p.frames();
    engine.value = const TextEditingValue(text: ' one\n', selection: TextSelection.collapsed(offset: 5));
    await engine.backspace();
    await p.frames();
    await engine.type('s');
    await p.frames();
    expect(lines(p), ['paragraph: ones']);
  });

  for (final platform in [TargetPlatform.windows, TargetPlatform.linux]) {
    testWidgets('a composition goes on through a list shortcut (${platform.name})', (t) async {
      NonDeltaTextInputService.debugPlatform = platform;
      for (final lag in [0, 1, 2, 3, 6]) {
        final p = NotePage(t);
        await p.pumpLines(['']);
        await p.edit();
        final engine = LateEngine(t, lag: lag);
        await engine.type('- ');
        await engine.compose('ㅎ');
        await engine.compose('하');
        await engine.compose('한', commit: true);
        await engine.compose('ㄱ');
        await engine.compose('글');
        await engine.compose('글', commit: true);
        await engine.type('!');
        await engine.settle();
        await p.frames();
        expect(lines(p), ['bulleted_list: 한글!'], reason: '$lag keys late');
        await t.pumpWidget(const Tooltip(message: ''));
        await p.frames();
      }
    });
  }

  // The engine read a step of a composition that was over, and the next one
  // replaced that step.
  test('a new composition goes in at the caret, also before the same letter', () {
    TextEditingValue value(String text, int from, int to) => TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: to),
      composing: from == to ? TextRange.empty : TextRange(start: from, end: to),
    );
    expect(
      rebaseEngineEdit(
        base: value(' béhe', 2, 3),
        value: value(' bhhe', 2, 3),
        onto: value(' ahe', 2, 2),
        compositionLasts: true,
      ),
      value(' ahhe', 2, 3),
    );
  });

  // A phone's keyboard is heard after 10 ms, so a busy app gets many keys at
  // once.
  for (final MapEntry(key: what, value: (keys, want)) in typed.entries) {
    testWidgets('typing through $what in one burst (android)', (t) async {
      NonDeltaTextInputService.debugPlatform = TargetPlatform.android;
      final p = NotePage(t);
      await p.pumpLines(['']);
      await p.edit();
      final engine = LateEngine(t);
      await engine.type(keys);
      await engine.settle();
      await p.frames();
      expect(lines(p), want);
    });
  }

  testWidgets('a phone keyboard composes a word in many small steps (android)', (t) async {
    NonDeltaTextInputService.debugPlatform = TargetPlatform.android;
    final p = NotePage(t);
    await p.pumpLines(['']);
    await p.edit();
    final engine = LateEngine(t);
    await engine.type('- ');
    await engine.settle();
    for (final step in ['h', 'he', 'hel', 'help']) {
      await engine.compose(step);
      if (step == 'he') await engine.settle();
    }
    await engine.compose('hello', commit: true);
    await engine.type(' ');
    await engine.compose('w');
    await engine.compose('world', commit: true);
    await engine.settle();
    await p.frames();
    expect(lines(p), ['bulleted_list: hello world']);
  });

  // Nothing is late here: the engine has read every answer before the next key.
  for (final platform in [TargetPlatform.windows, TargetPlatform.linux]) {
    for (final word in ['letter', 'aa']) {
      testWidgets('a letter deleted with Delete can be typed again: $word (${platform.name})', (t) async {
        NonDeltaTextInputService.debugPlatform = platform;
        final p = NotePage(t);
        await p.pumpLines(['']);
        await p.edit();
        final engine = LateEngine(t);
        await engine.type(word);
        final at = word == 'aa' ? 1 : 3;
        await p.caret([0], at);
        engine.read();
        await t.sendKeyEvent(LogicalKeyboardKey.delete);
        await t.idle();
        engine.read();
        await engine.type(word[at]);
        await engine.settle();
        expect(lines(p), ['paragraph: $word']);
        expect(p.text, word);
      });
    }
  }

  testWidgets('a phone keyboard deletes after an arrow key moved the caret (android)', (t) async {
    NonDeltaTextInputService.debugPlatform = TargetPlatform.android;
    final p = NotePage(t);
    await p.pumpLines(['']);
    await p.edit();
    final engine = LateEngine(t, phone: true);
    Future<void> arrow(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await t.idle();
      await engine.settle();
    }

    await engine.type('aaa');
    await engine.settle();
    await arrow(LogicalKeyboardKey.arrowLeft);
    await engine.type('a');
    await engine.settle();
    await arrow(LogicalKeyboardKey.arrowRight);
    await engine.backspace();
    await engine.settle();
    expect(lines(p), ['paragraph: aaa']);
    expect(p.editor.selection, Selection.collapsed(Position(path: [0], offset: 3)));
    await p.frames(); // a phone scrolls to the caret 250 ms later
  });

  Future<void> tapText(NotePage p, List<int> path, int offset) {
    final node = p.editor.getNodeAtPath(path)!;
    final rect = node.selectable!.getCursorRectInPosition(Position(path: path, offset: offset))!;
    return p.t.tapAt(node.renderBox!.localToGlobal(rect.center));
  }

  // Its keys wait 10 ms. What takes the caret away before that must not take
  // them along, nor lose them.
  for (final MapEntry(key: how, value: (away, caret)) in <String, (Future<void> Function(NotePage), int?)>{
    'a tap on another line': ((p) => tapText(p, [1], 3), 3),
    'a tap in the same line': ((p) => tapText(p, [0], 1), 1),
    'an arrow key': ((p) => p.t.sendKeyEvent(LogicalKeyboardKey.arrowLeft), 2),
    'the focus is lost': ((p) async => FocusManager.instance.primaryFocus!.unfocus(), null),
  }.entries) {
    testWidgets('a key typed just before $how stays in its place (android)', (t) async {
      NonDeltaTextInputService.debugPlatform = TargetPlatform.android;
      final p = NotePage(t);
      await p.pumpLines(['one', 'other']);
      await p.edit([0], 3);
      final engine = LateEngine(t, phone: true);
      await engine.type('x');
      expect(p.text, 'one\nother', reason: 'not applied yet');
      await away(p);
      await t.idle();
      if (caret != null) expect(p.editor.selection!.end.offset, caret);
      await t.pump(const Duration(milliseconds: 20));
      await p.frames();
      expect(p.text, 'onex\nother');
      if (caret == null) return;
      expect(p.editor.selection!.end.offset, caret);

      // And the keyboard has the line the caret is in now.
      await engine.settle();
      await engine.type('y');
      await p.frames();
      expect(p.text, how.contains('another') ? 'onex\nothyer' : '${'onex'.replaceRange(caret, caret, 'y')}\nother');
    });
  }

  // The caret can get before the space the editor puts there (Home, a phone's
  // cursor keys). What is typed before the engine reads the answer is before it.
  for (final platform in [TargetPlatform.windows, TargetPlatform.linux, TargetPlatform.android]) {
    testWidgets('text typed before the space before the line leaves it out of the note (${platform.name})', (t) async {
      NonDeltaTextInputService.debugPlatform = platform;
      Future<void> send(String text, int caret) async {
        t.testTextInput.updateEditingValue(
          TextEditingValue(text: text, selection: TextSelection.collapsed(offset: caret)),
        );
        await t.idle();
        if (platform == TargetPlatform.android) await t.pump(const Duration(milliseconds: 11));
      }

      final marks = <String>{};
      // Each key of its own makes the editor send the line with another mark.
      for (var sends = 0; sends < 12; sends++) {
        for (final line in ['abc', 'a b\t\u00A0\u2002c', '', ' x']) {
          final p = NotePage(t);
          await p.pumpLines([line, 'other']);
          await p.edit([1], 0);
          for (var i = 0; i < sends; i++) {
            await p.caret([1], i.isEven ? 1 : 2);
          }
          await p.caret([0], 0);
          final sent = t.testTextInput.editingState!['text'] as String;
          expect(sent.substring(1), line);
          final mark = sent[0];
          marks.add(mark);
          await send(sent, 0);
          await send('x$sent', 1);
          await send('x $sent', 2);
          await send('x y$sent', 3);
          await p.frames();
          expect(p.blocks.first.delta!.toPlainText(), 'x y$line', reason: 'mark ${mark.codeUnits}');
          expect(p.text, 'x y$line\nother');
          // The answer was read: an ordinary key.
          final now = t.testTextInput.editingState!;
          final at = now['selectionBase'] as int;
          expect(at, 4);
          await send((now['text'] as String).replaceRange(at, at, 'z'), at + 1);
          await p.frames();
          expect(p.text, 'x yz$line\nother');
          await t.pumpWidget(const Tooltip(message: ''));
          await p.frames();
        }
      }
      expect(marks.length, greaterThan(1), reason: 'not only the ordinary space');
    });
  }

  // The keyboard's Select all also selects the space before the line.
  for (final platform in [TargetPlatform.windows, TargetPlatform.linux, TargetPlatform.android, TargetPlatform.iOS]) {
    for (final pasted in ['a\tb', 'a\u2002b', 'a b', 'abcd', 'xabc', 'b', '\tabcd']) {
      testWidgets('"$pasted" pasted over the keyboard\'s Select all is kept (${platform.name})', (t) async {
        NonDeltaTextInputService.debugPlatform = platform;
        final marks = <String>{};
        for (var sends = 0; sends < 6; sends++) {
          final p = NotePage(t);
          await p.pumpLines(['abc']);
          await p.edit([0], 3);
          for (var i = 0; i < sends; i++) {
            await p.caret([0], i.isEven ? 1 : 2);
          }
          Future<void> send(TextEditingValue v) async {
            t.testTextInput.updateEditingValue(v);
            await t.idle();
            await t.pump(const Duration(milliseconds: 11));
          }

          final sent = t.testTextInput.editingState!['text'] as String;
          marks.add(sent[0]);
          t.testTextInput.log.clear();
          await send(TextEditingValue(text: sent, selection: TextSelection(baseOffset: 0, extentOffset: sent.length)));
          final answer = t.testTextInput.editingState!;
          expect(t.testTextInput.log.map((c) => c.method), contains('TextInput.setEditingState'));
          expect([answer['selectionBase'], answer['selectionExtent']], isNot(contains(0)), reason: 'Copy would take it');
          // Pasted before that answer was read.
          await send(TextEditingValue(text: pasted, selection: TextSelection.collapsed(offset: pasted.length)));
          await p.frames();
          // What the engine would also send had it read the answer and typed a
          // letter after it: nothing tells the two apart.
          final typed = pasted != sent && pasted.startsWith(answer['text'] as String);
          if (!typed) expect(p.text, pasted, reason: 'mark ${sent.codeUnits.first}');
          await t.pumpWidget(const Tooltip(message: ''));
          await p.frames();
        }
        expect(marks, contains('\t'));
      });
    }
  }

  // The first letter is the selected one, so the text stays the same.
  for (final platform in [TargetPlatform.windows, TargetPlatform.linux, TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('a selected letter typed again ends the selection (${platform.name})', (t) async {
      NonDeltaTextInputService.debugPlatform = platform;
      for (final backwards in [true, false]) {
        final p = NotePage(t);
        await p.pumpLines(['abb']);
        await p.edit([0], backwards ? 3 : 2);
        final engine = LateEngine(t, phone: platform == TargetPlatform.android);
        await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await t.sendKeyEvent(backwards ? LogicalKeyboardKey.arrowLeft : LogicalKeyboardKey.arrowRight);
        await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await t.idle();
        engine.read();
        for (final letter in ['b', 'c', 'd']) {
          await engine.type(letter);
          await t.pump(const Duration(milliseconds: 11));
          engine.read();
        }
        expect(p.text, 'abbcd', reason: 'backwards: $backwards');
        await t.pumpWidget(const Tooltip(message: ''));
        await p.frames();
      }
    });

    testWidgets('a caret the keyboard moves in a selection of more lines is in the right one (${platform.name})', (t) async {
      NonDeltaTextInputService.debugPlatform = platform;
      final p = NotePage(t);
      await p.pumpLines(['ab', 'cdef']);
      await p.edit([1], 1);
      p.editor.selection = Selection(start: Position(path: [1], offset: 3), end: Position(path: [0], offset: 1));
      await p.frames();
      final sent = TextEditingValue.fromJSON(t.testTextInput.editingState!);
      t.testTextInput.updateEditingValue(sent.copyWith(selection: const TextSelection.collapsed(offset: 6)));
      await t.idle();
      await t.pump(const Duration(milliseconds: 11));
      await p.frames();
      expect(p.editor.selection, Selection.collapsed(Position(path: [1], offset: 2)));
      expect(t.takeException(), isNull);
      await p.frames(); // a phone scrolls to the caret 250 ms later
    });
  }

  for (final platform in [TargetPlatform.windows, TargetPlatform.linux, TargetPlatform.android]) {
    testWidgets('a composition that begins with the selected letter replaces only that (${platform.name})', (t) async {
      NonDeltaTextInputService.debugPlatform = platform;
      final p = NotePage(t);
      await p.pumpLines(['bhelo']);
      await p.edit([0], 2);
      final engine = LateEngine(t, phone: platform == TargetPlatform.android);
      p.editor
          .updateSelectionWithReason(
            Selection.single(path: [0], startOffset: 1, endOffset: 2),
            reason: SelectionUpdateReason.uiEvent,
          )
          .ignore();
      await t.idle();
      engine.read();
      for (final s in ['h', 'he', 'hel']) {
        await engine.compose(s);
        await t.pump(const Duration(milliseconds: 11));
        engine.read();
      }
      await engine.compose('hel', commit: true);
      await t.pump(const Duration(milliseconds: 11));
      expect(p.text, 'bhelelo');
      await p.frames(); // a phone scrolls to the caret 250 ms later
    });
  }

  testWidgets('a caret the keyboard moves after Backspace joined two lines and Ctrl+A changes no text (android)', (t) async {
    NonDeltaTextInputService.debugPlatform = TargetPlatform.android;
    final p = NotePage(t);
    await p.pumpLines(['helelaa', 'bta']);
    await p.edit([1], 0);
    final engine = LateEngine(t, phone: true);
    await engine.backspace(); // takes the space before the line
    await t.pump(const Duration(milliseconds: 11));
    engine.read();
    expect(p.text, 'helelaabta');
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyA);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump();
    engine.read();
    await engine.moveCaret(3);
    await t.pump(const Duration(milliseconds: 11));
    expect(p.text, 'helelaabta');
    expect(p.editor.selection, Selection.collapsed(Position(path: [0], offset: 2)));
    await p.frames(8); // a phone scrolls to the caret 250 ms later
  });

  testWidgets('Ctrl+A works right after a composition (android)', (t) async {
    NonDeltaTextInputService.debugPlatform = TargetPlatform.android;
    final p = NotePage(t);
    await p.pumpLines(['']);
    await p.edit();
    final engine = LateEngine(t, phone: true);
    for (final s in ['h', 'he']) {
      await engine.compose(s);
      await t.pump(const Duration(milliseconds: 11));
      engine.read();
    }
    await engine.compose('he', commit: true);
    await t.pump(const Duration(milliseconds: 11));
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyA);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump();
    expect(p.editor.selection, Selection.single(path: [0], startOffset: 0, endOffset: 2));
    await p.frames(); // a phone scrolls to the caret 250 ms later
  });

  // A guard: it holds without the fixes too.
  testWidgets('a space, a tab or a wide space that is typed stays', (t) async {
    for (final space in [' ', '\t', '\u00A0', '\u2002', '\u3000']) {
      final p = NotePage(t);
      await p.pumpLines(['']);
      await p.edit();
      final engine = LateEngine(t, lag: 2);
      await engine.type('a${space}b$space');
      await p.caret([0], 0);
      await engine.settle();
      await engine.type(space);
      await engine.settle();
      expect(p.blocks.first.delta!.toPlainText(), '${space}a${space}b$space', reason: '${space.codeUnits}');
      await t.pumpWidget(const Tooltip(message: ''));
      await p.frames();
    }
  }, variant: onWindows);

  testWidgets('everything the engine holds is selected and typed over: the space before it too', (t) async {
    final p = NotePage(t);
    await p.pumpLines(['abc']);
    await p.edit([0], 2);
    final sent = t.testTextInput.editingState!['text'] as String;
    t.testTextInput.updateEditingValue(
      TextEditingValue(text: sent, selection: TextSelection(baseOffset: 0, extentOffset: sent.length)),
    );
    await t.idle();
    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: 'z', selection: TextSelection.collapsed(offset: 1)),
    );
    await t.idle();
    await p.frames();
    expect(p.text, 'z');
    expect(p.editor.selection, Selection.collapsed(Position(path: [0], offset: 1)));
  }, variant: onWindows);

  for (final platform in [TargetPlatform.windows, TargetPlatform.linux, TargetPlatform.android]) {
    testWidgets('letters typed over a selection are kept, however late the engine reads (${platform.name})', (t) async {
      NonDeltaTextInputService.debugPlatform = platform;
      final phone = platform == TargetPlatform.android;
      for (final lag in [0, 1, 2, 3, 5, 8]) {
        final p = NotePage(t);
        await p.pumpLines(['abb']);
        await p.edit([0], 3);
        final engine = LateEngine(t, lag: lag, phone: phone);
        Future<void> selectLeft(int n) async {
          for (var i = 0; i < n; i++) {
            await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
            await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
            await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
            await t.idle();
            engine.pass();
          }
        }

        await selectLeft(2);
        for (final k in ['b', 'c', 'd']) {
          await engine.type(k);
          await t.pump(const Duration(milliseconds: 11));
        }
        expect(p.text, 'abcd', reason: '$lag keys late');
        await t.pumpWidget(const Tooltip(message: ''));
        await p.frames();
      }
    });
  }

  testWidgets('Backspace after letters typed over a selection takes the last one (android)', (t) async {
    NonDeltaTextInputService.debugPlatform = TargetPlatform.android;
    for (final lag in [0, 1, 2, 3, 5, 8]) {
      for (final typed in ['b', 'x', 'xy']) {
        final p = NotePage(t);
        await p.pumpLines(['abb']);
        await p.edit([0], 3);
        final engine = LateEngine(t, lag: lag, phone: true);
        for (var i = 0; i < 2; i++) {
          await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await t.idle();
          engine.pass();
        }
        await engine.type(typed);
        await t.pump(const Duration(milliseconds: 11));
        final deleted = await engine.backspace();
        await t.pump(const Duration(milliseconds: 11));
        final want = 'a$typed';
        expect(p.text, deleted ? want.substring(0, want.length - 1) : want, reason: '"$typed", $lag keys late');
        await t.pumpWidget(const Tooltip(message: ''));
        await p.frames();
      }
    }
  });

  testWidgets('a selection that is not from a tap is done at once', (t) async {
    final p = NotePage(t);
    await p.pumpLines(['abc']);
    await p.edit([0], 3);
    var done = false;
    p.editor
        .updateSelectionWithReason(Selection.collapsed(Position(path: [0], offset: 1)))
        .then((_) => done = true)
        .ignore();
    await t.idle();
    expect(done, isTrue, reason: 'what waits for it goes on');
  });

  testWidgets('a selection made backwards over two lines is typed over at its start', (t) async {
    final p = NotePage(t);
    await p.pumpLines(['het', 'one']);
    await p.edit([1], 1);
    p.editor.selection = Selection(start: Position(path: [1], offset: 1), end: Position(path: [0], offset: 2));
    await p.frames();
    final engine = LateEngine(t);
    expect(engine.value.text.substring(1), 'het\none');
    await engine.type('t');
    await engine.type('u');
    expect(lines(p), ['paragraph: hetune']);
  }, variant: onWindows);

  testWidgets('Enter right after a composition is a new line (android)', (t) async {
    NonDeltaTextInputService.debugPlatform = TargetPlatform.android;
    for (final once in [true, false]) {
      final p = NotePage(t);
      await p.pumpLines(['']);
      await p.edit();
      final engine = LateEngine(t, phone: true);
      await engine.type('- ');
      await p.frames();
      engine.read();
      await engine.compose('he');
      if (once) {
        // Committed and Enter in one event.
        engine.value = const TextEditingValue(text: ' hel\n', selection: TextSelection.collapsed(offset: 5));
        engine.value = engine.value.copyWith(
          text: engine.value.text.replaceRange(0, 1, t.testTextInput.editingState!['text'].toString()[0]),
        );
        t.testTextInput.updateEditingValue(engine.value);
        await t.idle();
      } else {
        await engine.compose('hel', commit: true);
        await engine.type('\n');
      }
      await engine.settle();
      await engine.type('b');
      await p.frames();
      expect(lines(p), ['bulleted_list: hel', 'bulleted_list: b'], reason: 'in one event: $once');
      await t.pumpWidget(const Tooltip(message: ''));
      await p.frames();
    }
  });

  testWidgets('Enter just before a tap is a new line, and the tap keeps its place (android)', (t) async {
    NonDeltaTextInputService.debugPlatform = TargetPlatform.android;
    for (final (type, path, offset, wantLines, want) in [
      ('paragraph', [1], 3, ['paragraph: on', 'paragraph: e', 'paragraph: other'], ([2], 3)),
      ('paragraph', [0], 1, ['paragraph: on', 'paragraph: e', 'paragraph: other'], ([0], 1)),
      ('paragraph', [0], 3, ['paragraph: on', 'paragraph: e', 'paragraph: other'], ([1], 1)),
      ('todo_list', [1], 0, ['todo_list: on', 'todo_list: e', 'paragraph: other'], ([2], 0)),
      ('heading', [1], 0, ['heading: on', 'paragraph: e', 'paragraph: other'], ([2], 0)),
    ]) {
      final p = NotePage(t);
      await p.pump([
        block(type, text: 'one', data: {if (type == 'todo_list') 'checked': true, if (type == 'heading') 'level': 1}),
        block('paragraph', text: 'other'),
      ]);
      await p.edit([0], 2);
      final engine = LateEngine(t, phone: true);
      await engine.type('\n');
      await tapText(p, path, offset);
      await t.pump(const Duration(milliseconds: 20));
      await p.frames();
      expect(lines(p), wantLines);
      expect(p.editor.selection, Selection.collapsed(Position(path: want.$1, offset: want.$2)), reason: '$type $path');
      if (type == 'todo_list') expect(p.blocks[1].attributes['checked'], false);
      p.editor.undoManager.undo();
      await p.frames();
      expect(lines(p), ['$type: one', 'paragraph: other']);
      await t.pumpWidget(const Tooltip(message: ''));
      await p.frames();
    }
  });

  // What takes the caret away before the keys of a phone are applied.
  final leaves = <String, (Future<void> Function(NotePage), bool)>{
    // Clear of the handle at the end of the selection.
    'a tap on another line': ((p) => tapText(p, [p.blocks.length - 1], 12), true),
    'the focus is lost': ((p) async => FocusManager.instance.primaryFocus!.unfocus(), false),
  };

  // As saved: without the focus the note is no longer edited.
  List<String> savedBlocks(NotePage p) => [
        for (final block in ((jsonDecode(p.stored) as Map)['document'] as Map)['children'] as List)
          switch (((block as Map)['data'] as Map?)?['delta']) {
            final List<dynamic> delta => delta.map((e) => (e as Map)['insert']).join(),
            _ => block['type'] as String,
          },
      ];

  for (final MapEntry(key: what, value: json) in {
    'divider': block('divider'),
    'equation': block('math_equation', data: {'formula': 'x^2'}),
    'image': block('image', data: {'url': '', 'width': 40.0, 'height': 20.0, 'align': 'left'}),
    'table': tableBlock([
      ['Tap', 'Sink'],
    ]),
  }.entries) {
    for (final MapEntry(key: how, value: (away, tapped)) in leaves.entries) {
      testWidgets('keys typed on a selected $what just before $how go on a line below it (android)', (t) async {
        NonDeltaTextInputService.debugPlatform = TargetPlatform.android;
        for (final (keys, want) in [
          ('new', ['new']),
          ('\n', ['']),
          ('a\nb', ['a', 'b']),
          ('\nb', ['b']),
        ]) {
          final p = NotePage(t);
          await p.pump([
            block('paragraph', text: 'above'),
            json,
            block('paragraph', text: 'below'),
            block('paragraph', text: 'some way below'),
          ]);
          await p.edit();
          p.editor.selection = Selection(start: Position(path: [1]), end: Position(path: [1], offset: 1));
          await p.frames();
          await LateEngine(t, phone: true).type(keys);
          expect(p.blocks, hasLength(4), reason: 'not applied yet');
          await away(p);
          await t.pump(const Duration(milliseconds: 20));
          await p.frames();
          expect(savedBlocks(p), ['above', json['type'], ...want, 'below', 'some way below']);
          if (tapped) {
            final caret = Position(path: [p.blocks.length - 1], offset: 12);
            expect(p.editor.selection, Selection.collapsed(caret));
          }
          await t.pumpWidget(const Tooltip(message: ''));
          await p.frames();
        }
      });
    }
  }

  for (final MapEntry(key: how, value: (away, tapped)) in {
    ...leaves,
    'a tap before the selection': ((NotePage p) => tapText(p, [0], 0), true),
    'a tap after the selection': ((NotePage p) => tapText(p, [2], 12), true),
  }.entries) {
    testWidgets('keys typed over a selection of lines just before $how replace it (android)', (t) async {
      NonDeltaTextInputService.debugPlatform = TargetPlatform.android;
      for (final backwards in [false, true]) {
        for (final (keys, want) in [
          ('x', ['oxree']),
          ('xy', ['oxyree']),
          ('n', ['onree']),
          ('\n', ['o', 'ree']),
          ('x\ny', ['ox', 'yree']),
          (null, ['oree']),
        ]) {
          final p = NotePage(t);
          await p.pumpLines(['one', 'two', 'three and more', 'the line at the end']);
          await p.edit();
          final start = Position(path: [0], offset: 1);
          final end = Position(path: [2], offset: 2);
          p.editor.selection = backwards ? Selection(start: end, end: start) : Selection(start: start, end: end);
          await p.frames();
          final engine = LateEngine(t, phone: true);
          keys == null ? await engine.backspace() : await engine.type(keys);
          expect(p.text, 'one\ntwo\nthree and more\nthe line at the end', reason: 'not applied yet');
          await away(p);
          await t.pump(const Duration(milliseconds: 20));
          await p.frames();
          final reason = '"$keys", backwards: $backwards';
          expect(p.text, '${want.join('\n')} and more\nthe line at the end', reason: reason);
          if (tapped) {
            final last = want.length - 1;
            final caret = switch (how) {
              'a tap on another line' => Position(path: [last + 1], offset: 12),
              'a tap before the selection' => Position(path: [0]),
              // Two letters of "three" were replaced.
              _ => Position(path: [last], offset: want.last.length + 7),
            };
            expect(p.editor.selection, Selection.collapsed(caret), reason: reason);
          }
          await t.pumpWidget(const Tooltip(message: ''));
          await p.frames();
        }
      }
    });
  }

  testWidgets('a dead key and a replaced word are what the engine says (no edit of the app)', (t) async {
    final p = NotePage(t);
    await p.pumpLines(['']);
    await p.edit();
    final engine = LateEngine(t);
    await engine.type('caf');
    await engine.compose('´');
    await engine.compose('é', commit: true);
    await engine.type(' teh');
    // Autocorrect: the word is replaced as the space comes.
    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: ' café the ', selection: TextSelection.collapsed(offset: 10)),
    );
    await t.idle();
    expect(lines(p), ['paragraph: café the ']);
  }, variant: onWindows);
}
