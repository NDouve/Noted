// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Typing that never pauses is saved too: the autosave waits for a pause of
// Notebook.saveDelay, but never longer than Notebook.longestSaveWait.

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/autosave_timer.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/settle_saves.dart';
import 'support/shell_world.dart';
import 'support/trouble_world.dart';

/// Lets real file work run while the fake clock stands: until the save that runs
/// has ended, or for a moment while its store is [stalled].
Future<void> letSavesEnd(WidgetTester t, Notebook nb, {bool stalled = false}) async {
  for (var i = 0; i < 400; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await t.pump();
    final running = !stalled && (nb.unsavedDescription ?? '').contains('save of page');
    if (i >= 5 && !running) return;
  }
}

void main() {
  const pause = Duration(milliseconds: 500);
  const longest = Duration(seconds: 5);

  group('AutosaveTimer', () {
    late int due;
    AutosaveTimer make({Duration pause = pause}) =>
        AutosaveTimer(pause: pause, longest: longest, onDue: () => due++);
    setUp(() => due = 0);

    testWidgets('is due once, a pause after the latest change', (t) async {
      final timer = make();
      await t.pump(const Duration(milliseconds: 400));
      timer.changed();
      await t.pump(const Duration(milliseconds: 499));
      expect((due, timer.isActive), (0, true));
      await t.pump(const Duration(milliseconds: 1));
      expect((due, timer.isActive), (1, false));
      timer.changed();
      await t.pump(const Duration(seconds: 20));
      expect(due, 1);
    });

    testWidgets('is due at the longest wait when the changes never pause', (t) async {
      final timer = make();
      for (var i = 0; i < 16; i++) {
        await t.pump(const Duration(milliseconds: 300));
        timer.changed();
      }
      expect(due, 0); // 4.8 s
      await t.pump(const Duration(milliseconds: 200));
      expect(due, 1);
      await t.pump(const Duration(seconds: 20));
      expect(due, 1);
    });

    testWidgets('a pause longer than the longest wait is kept', (t) async {
      make(pause: const Duration(minutes: 1));
      await t.pump(const Duration(seconds: 59));
      expect(due, 0);
      await t.pump(const Duration(seconds: 1));
      expect(due, 1);
    });

    testWidgets('is never due once cancelled', (t) async {
      make().cancel();
      await t.pump(const Duration(minutes: 1));
      expect(due, 0);
    });
  });

  group('a page typed in without a pause', () {
    late TroubleWorld w;
    late Notebook nb;
    late String id;
    var typed = 0;

    Future<void> start(WidgetTester t) => t.runAsync(() async {
      typed = 0;
      w = TroubleWorld();
      await w.init();
      nb = w.make(saveDelay: pause, leaveLimit: const Duration(seconds: 5));
      await nb.load();
      id = nb.currentId!;
      await nb.flush();
      w.storeFor(w.pages).attempts = 0;
    });

    Future<void> io(WidgetTester t) => letSavesEnd(t, nb, stalled: w.storeFor(w.pages).stall != null);

    // One change every 300 ms.
    Future<void> type(WidgetTester t, Duration time) async {
      for (var i = 0; i < time.inMilliseconds ~/ 300; i++) {
        nb.current!.createBoxAt(Bounds(40, 40.0 + typed++, 0, 0));
        await t.pump(const Duration(milliseconds: 300));
        await io(t);
      }
    }

    int onDisk() => boxCount(readPage(w.pageFile(id).readAsStringSync()));

    Future<void> end(WidgetTester t) async {
      await settleSaves(t, nb);
      await t.runAsync(w.dispose);
    }

    testWidgets('reaches the disk every few seconds', (t) async {
      await start(t);
      for (var i = 0; i < 5; i++) {
        await type(t, const Duration(seconds: 6));
        // The longest wait, and the change made as it ran out.
        expect(typed - onDisk(), lessThanOrEqualTo(18));
      }
      expect(w.storeFor(w.pages).attempts, inInclusiveRange(4, 6), reason: '30 s: not a save for each change');
      await settleSaves(t, nb);
      expect(onDisk(), typed);
      await end(t);
    });

    testWidgets('piles up no saves while one is slow, and the next one holds it all', (t) async {
      await start(t);
      final store = w.storeFor(w.pages);
      final gate = store.stall = Completer<void>();
      await type(t, const Duration(seconds: 30));
      expect(store.attempts, 1);
      // Only the running save is queued; the rest is one page waiting its turn.
      expect(RegExp('save of page').allMatches(nb.unsavedDescription!), hasLength(1));
      store.stall = null;
      gate.complete();
      await io(t);
      await t.pump(longest);
      await io(t);
      expect(onDisk(), typed);
      expect(store.attempts, lessThanOrEqualTo(3));
      await end(t);
    });

    testWidgets('is kept in recovery while its saves fail', (t) async {
      await start(t);
      w.storeFor(w.pages).failWith = accessDenied();
      await type(t, const Duration(seconds: 12));
      expect(w.recFiles(), isNotEmpty);
      expect(nb.trouble.isTrouble, isTrue);
      w.storeFor(w.pages).failWith = null;
      await end(t);
    });

    testWidgets('left while its save is waiting for a slow one is saved, and the next page is not mixed up', (t) async {
      await start(t);
      final store = w.storeFor(w.pages);
      final gate = store.stall = Completer<void>();
      await type(t, const Duration(seconds: 12));
      late String next;
      final leaving = nb.createPage().then((p) => next = p);
      await io(t);
      store.stall = null;
      gate.complete();
      for (var i = 0; i < 20; i++) {
        await io(t);
      }
      await leaving;
      expect(nb.currentId, next);
      expect(onDisk(), typed);
      await end(t);
      expect(boxCount(nb.current!.page), 0);
    });

    testWidgets('and discarded while its save is waiting does not come back', (t) async {
      await start(t);
      final store = w.storeFor(w.pages)..failWith = accessDenied();
      await type(t, const Duration(seconds: 6));
      expect(nb.trouble.isTrouble, isTrue);
      final gate = store.stall = Completer<void>();
      await type(t, const Duration(seconds: 12));
      // Refused while a save doesn't return: it could still land.
      await expectLater(nb.discardChanges(), throwsA(isA<NotebookException>()));
      store.stall = null;
      gate.complete();
      for (var i = 0; i < 20; i++) {
        await io(t);
      }
      final discarding = nb.discardChanges();
      for (var i = 0; i < 20; i++) {
        await io(t);
      }
      await discarding;
      store.failWith = null;
      await t.pump(const Duration(seconds: 10));
      await io(t);
      expect(boxCount(nb.current!.page), 0);
      expect(w.pageFile(id).existsSync() ? onDisk() : 0, 0);
      expect(w.recFiles(), isEmpty);
      await end(t);
    });
  });

  testWidgets('a save while text is being composed leaves the caret, the composing text and Undo alone', (t) async {
    final w = await ShellWorld.open(t, saveDelay: pause);
    await w.addNote(t, '00000000000000a1', 'start');
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pump(const Duration(seconds: 1));
    await w.settle(t);
    await w.editNote(t, '00000000000000a1');
    expect(noteSelection(t), isNotNull);
    final file = File('${w.dir.path}/pages/${w.first}.canvas');

    // What the editor gives the input method starts with one more character,
    // which comes back as it was sent.
    var text = t.testTextInput.editingState!['text'] as String;
    expect(text.substring(1), 'start');
    // The caret goes to the end first (the note was opened by a click in the word):
    // an input method composes where its caret is.
    t.testTextInput.updateEditingValue(
      TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length)),
    );
    await t.pump(const Duration(milliseconds: 300));
    text = t.testTextInput.editingState!['text'] as String;
    expect(noteSelection(t), contains('offset = 5'));
    void compose() {
      text = '${text}k';
      t.testTextInput.updateEditingValue(
        TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
          composing: TextRange(start: 6, end: text.length),
        ),
      );
    }

    compose();
    await t.pump(const Duration(milliseconds: 300));
    t.testTextInput.log.clear();
    String? savedAt;
    for (var i = 0; i < 25; i++) {
      compose();
      await t.pump(const Duration(milliseconds: 300));
      final caret = noteSelection(t);
      await letSavesEnd(t, w.nb);
      expect(noteSelection(t), caret);
      if (file.readAsStringSync().contains('startkkk')) savedAt ??= text;
    }
    expect(savedAt, isNotNull, reason: 'saved while the text was composed');
    expect(savedAt, isNot(text), reason: 'and typing went on after it');
    expect(noteSelection(t), contains('offset = ${text.length - 1}'));
    expect(
      t.testTextInput.log.map((c) => c.method),
      isNot(anyOf(contains('TextInput.setEditingState'), contains('TextInput.clearClient'))),
      reason: 'the input method was not interrupted',
    );

    t.testTextInput.updateEditingValue(
      TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length)),
    );
    await t.pump(const Duration(milliseconds: 300));
    // Undo takes back what was typed before the save too.
    String note() => (w.nb.current!.page.node('00000000000000a1')! as BoxRecord).snapshotText;
    expect(note(), contains('startkkk'));
    for (var i = 0; i < 40 && note() != 'start'; i++) {
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(note().trim(), 'start');
    await w.close(t);
  });
}
