// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Keys that are still on their way when the editor itself changes the line
// (a list shortcut, Enter, a paste, undo): the platform's text input took them
// with the old line, and they belong in the new one.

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
          await p.frames(1);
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
        await p.frames(1);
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
