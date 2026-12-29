// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A note is saved while someone types on in it: the caret, what an input method
// composes and the steps of Undo are as they would be without that save.

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'support/real_io.dart';
import 'support/shell_world.dart';

void main() {
  TextEditingValue shown(WidgetTester t) =>
      TextEditingValue.fromJSON(t.testTextInput.editingState!.cast<String, dynamic>());

  // A key each 200 ms for 7 s in a note that holds 'old', the last word still composed
  // with [ime]. [halfway] runs after 2 s. What the editor told the keyboard and where
  // its caret was after each key, what Undo goes back through, and how many times the
  // file changed meanwhile.
  Future<({List<String> seen, List<String> undone, int saves})> typeOn(
    WidgetTester t, {
    required bool ime,
    Duration longestSaveWait = const Duration(seconds: 3),
    void Function(File page)? halfway,
    void Function(NotedPage inFile)? atEnd,
  }) async {
    final w = await ShellWorld.open(
      t,
      saveDelay: const Duration(milliseconds: 500),
      longestSaveWait: longestSaveWait,
    );
    await w.addNote(t, 'n', 'old');
    await t.runAsync(w.nb.flush);
    await w.settle(t);
    await w.editNote(t, 'n');
    final c = w.nb.current!;
    final page = File('${w.dir.path}/pages/${w.first}.canvas');
    String text() => (c.page.node('n') as BoxRecord?)?.snapshotText ?? 'no note';

    final seen = <String>[];
    var saves = 0, last = page.readAsStringSync();
    var value = shown(t);
    for (var i = 0; i < 35; i++) {
      if (i == 10) {
        halfway?.call(page);
        if (halfway != null) last = page.readAsStringSync();
      }
      // In the middle of the text, where a caret that is set again would show.
      final at = value.selection.extentOffset;
      final key = i % 6 == 5 ? ' ' : String.fromCharCode(97 + i % 26);
      final typed = value.text.replaceRange(at, at, key);
      final word = typed.lastIndexOf(' ', at) + 1;
      value = TextEditingValue(
        text: typed,
        selection: TextSelection.collapsed(offset: at + 1),
        composing: ime && word < at + 1 ? TextRange(start: word, end: at + 1) : TextRange.empty,
      );
      t.testTextInput.log.clear();
      t.testTextInput.updateEditingValue(value);
      for (var k = 0; k < 4; k++) {
        await t.pump(const Duration(milliseconds: 50));
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      }
      expect(text(), contains(typed.trim()));
      seen.add(
        '$i: ${noteSelection(t)} ${[
          for (final call in t.testTextInput.log)
            if (call.method == 'TextInput.setEditingState' || call.method == 'TextInput.clearClient') '${call.method} ${call.arguments}',
        ]}',
      );
      expect(w.nb.current, same(c));
      final String now;
      try {
        now = page.readAsStringSync();
      } on FileSystemException {
        continue; // a save has it aside
      }
      if (now != last) saves++;
      last = now;
    }
    expect(text(), contains(value.text.trim()));
    // The end of the word, and a pause.
    t.testTextInput.updateEditingValue(value.copyWith(composing: TextRange.empty));
    await t.pump(const Duration(milliseconds: 600));
    await w.settle(t);
    final saved = Polled(() => page.readAsStringSync().contains(value.text.trim()));
    for (final going = inRealTime(); !saved.holds();) {
      expect(going(), isTrue, reason: 'the last save');
      await pumpIoRound(t);
    }
    atEnd?.call(readPage(page.readAsStringSync()));

    final undone = [text()];
    final dynamic editor = t.widget(noteEditorFinder);
    while (undone.length < 60) {
      // ignore: avoid_dynamic_calls
      editor.editorState.undoManager.undo();
      await t.pump(const Duration(milliseconds: 50));
      if (text() == undone.last) break;
      undone.add(text());
    }
    await w.settle(t);
    await w.close(t);
    return (seen: seen, undone: undone, saves: saves);
  }

  for (final ime in [false, true]) {
    testWidgets('${ime ? 'a word is composed' : 'typing'} while the page is saved: caret, composition and Undo stay as they are', (t) async {
      final without = await typeOn(t, ime: ime, longestSaveWait: const Duration(minutes: 1));
      final saved = await typeOn(t, ime: ime);
      expect(without.saves, 0, reason: 'set-up');
      expect(saved.saves, greaterThanOrEqualTo(1));
      expect(saved.seen, without.seen);
      expect(saved.undone, without.undone);
      expect(saved.undone.length, greaterThan(2));
    });
  }

  testWidgets('another device adds a box meanwhile: the save takes it in under the word being composed', (t) async {
    final alone = await typeOn(t, ime: true, longestSaveWait: const Duration(minutes: 1));
    final both = await typeOn(
      t,
      ime: true,
      halfway: (page) => page.writeAsStringSync(
        writePage(readPage(page.readAsStringSync()).insertNode(shellNote('theirs', 'from elsewhere', at: const Bounds(100, 400, 300, 40)))),
      ),
      atEnd: (page) {
        expect((page.node('theirs')! as BoxRecord).snapshotText, contains('from elsewhere'));
        expect((page.node('n')! as BoxRecord).isConflicted, isFalse);
      },
    );
    expect(both.saves, greaterThanOrEqualTo(1));
    expect(both.seen, alone.seen);
  });
}
