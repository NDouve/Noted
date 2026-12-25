// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Typing in the steward's rules when another device's version of the box arrives in the frame of
// a key, or in the frame before or after it: nothing is lost, and Ctrl+Z never
// puts text from before that version over it (0051).

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_steward/noted_box_steward.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

final Finder _field = find.byKey(const ValueKey('steward-rules'));

const _codec = StewardBoxCodec();

ModuleRegistry _modules() => ModuleRegistry()..register(const StewardBoxModule());

BoxRecord _box(String text, [BoxRecord? before]) =>
    commitBox(before ?? createBox(_codec, const Bounds(50, 50, 300, 300)).withId('x'), _codec, _codec.create().withRules(stewardRulesFromText(text)));

String _text(BoxRecord r) => stewardRulesText(_codec.decode(r.data!.decode(), 1));

void main() {
  late CanvasController c;

  BoxRecord live() => c.page.node('x')! as BoxRecord;
  TextEditingController controller(WidgetTester t) => t.widget<TextField>(_field).controller!;
  List<String> others() => [for (final k in live().conflicts) _text(readNode(k.node!, fallbackId: 'x') as BoxRecord)];

  Future<void> open(WidgetTester t) async {
    c = CanvasController(NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(_box('base')), _modules());
    addTearDown(c.dispose);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c))));
    await t.tap(_field);
    await t.pump(const Duration(seconds: 1)); // the field's own history has the text shown
  }

  void outside(String text) => c.applyExternal(c.page.replaceNode(_box(text, live())), save: false);

  Future<void> press(WidgetTester t, {bool redo = false}) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (redo) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    if (redo) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump();
  }

  // A keyboard on a phone marks the word that a tap is in.
  Future<void> marked(WidgetTester t, String text, TextRange word) async {
    t.testTextInput.updateEditingValue(
      TextEditingValue(text: text, selection: TextSelection.collapsed(offset: word.end), composing: word),
    );
    await t.pump(const Duration(seconds: 1));
  }

  testWidgets('a word that a tap marked, deleted: Ctrl+Z brings it back', (t) async {
    await open(t);
    t.testTextInput.enterText('base one');
    await t.pump(const Duration(seconds: 1));
    await marked(t, 'base one', const TextRange(start: 5, end: 8));
    t.testTextInput.enterText('base');
    await t.pump();
    await press(t);
    expect((_text(live()), controller(t).text), ('base one', 'base one'));
    await press(t, redo: true);
    expect(_text(live()), 'base');
  });

  for (final keys in [1, 3]) {
    testWidgets('$keys keys in the frame of the change: Ctrl+Z gives the change back, redo the keys', (t) async {
      await open(t);
      outside('theirs');
      final theirs = live();
      final typed = 'base${'xyz'.substring(0, keys)}';
      for (var i = 1; i <= keys; i++) {
        t.testTextInput.enterText(typed.substring(0, 4 + i));
      }
      await t.pump(const Duration(seconds: 1));
      expect((_text(live()), others().join()), (typed, 'theirs'));
      await press(t);
      expect((live().data, live().isConflicted, controller(t).text), (theirs.data, false, 'theirs'));
      await press(t);
      expect((_text(live()), controller(t).text), ('theirs', 'theirs'), reason: 'nothing older comes back');
      await press(t, redo: true);
      expect((_text(live()), others().join(), controller(t).text), (typed, 'theirs', typed));
      await press(t);
      expect(live().data, theirs.data);
      expect(t.takeException(), isNull);
    });
  }

  for (final wait in [Duration.zero, const Duration(seconds: 1)]) {
    testWidgets('typing on in later frames is undone first (${wait.inSeconds} s)', (t) async {
      await open(t);
      outside('theirs');
      t.testTextInput.enterText('basex');
      await t.pump(wait);
      t.testTextInput.enterText('basex later');
      await t.pump(wait);
      await press(t);
      expect((_text(live()), others().join(), controller(t).text), ('basex', 'theirs', 'basex'));
      await press(t);
      expect((_text(live()), live().isConflicted), ('theirs', false));
    });

    testWidgets('a change shown, then Ctrl+Z: it stays (${wait.inSeconds} s)', (t) async {
      await open(t);
      outside('theirs');
      await t.pump(wait);
      expect(controller(t).text, 'theirs');
      final theirs = live();
      await press(t);
      expect((live().toRaw(), controller(t).text), (theirs.toRaw(), 'theirs'));
      t.testTextInput.enterText('theirs typed');
      await t.pump(wait);
      expect(_text(live()), 'theirs typed');
      await press(t);
      await press(t);
      expect((_text(live()), controller(t).text), ('theirs', 'theirs'));
    });
  }

  testWidgets('a key, then the change a frame later: the change is shown, and Ctrl+Z leaves it', (t) async {
    await open(t);
    t.testTextInput.enterText('basex');
    await t.pump();
    outside('theirs');
    await t.pump(const Duration(seconds: 1));
    await press(t);
    expect((_text(live()), controller(t).text), ('theirs', 'theirs'));
  });

  testWidgets('a second change before the undo: Undo is refused, nothing is lost', (t) async {
    await open(t);
    final refused = <bool>[];
    c.onHistoryRefused = refused.add;
    outside('theirs');
    t.testTextInput.enterText('basex');
    outside('theirs2');
    final second = live();
    await press(t);
    expect(refused, [false]);
    expect(live().toRaw(), second.toRaw());
  });

  testWidgets('a key in the frame of a deletion puts the box back with it, one in the frame of a seal is recorded', (t) async {
    await open(t);
    c.applyExternal(c.page.removeNode('x'), save: false);
    t.testTextInput.enterText('basex');
    await t.pump();
    expect((_text(live()), live().conflicts.single.deleted), ('basex', true));

    await open(t);
    c.applyExternal(c.page.replaceNode(live().withSeal(BoxSeal(rev: live().rev, at: 5, by: 'steward'))), save: false);
    t.testTextInput.enterText('basex');
    await t.pump(const Duration(seconds: 1));
    expect((_text(live()), others().join(), live().isSealed), ('base', 'basex', true));
  });

  testWidgets('ordinary typing keeps the field\'s own undo and redo', (t) async {
    await open(t);
    c.setBackground(PageBackground.graph);
    t.testTextInput.enterText('basex');
    await t.pump(const Duration(seconds: 1));
    await press(t);
    expect(_text(live()), 'base');
    await press(t, redo: true);
    expect(_text(live()), 'basex');
    await press(t);
    await press(t);
    expect((_text(live()), c.page.meta.background), ('base', PageBackground.graph));
  });
}
