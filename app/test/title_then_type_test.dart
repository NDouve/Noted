// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Decision 0318: after Enter in the page title, typing starts a note.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart';

void main() {
  final title = find.byKey(const ValueKey('page-title-field'));

  Future<ShellWorld> named(WidgetTester t) async {
    final w = await ShellWorld.open(t);
    await t.tap(title);
    await t.enterText(title, 'Named');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle(t);
    return w;
  }

  // What the input method or keyboard sends: the whole text so far.
  void send(WidgetTester t, String text, {TextRange composing = TextRange.empty}) {
    t.testTextInput.updateEditingValue(
      TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length), composing: composing),
    );
  }

  List<String> notes(ShellWorld w) => [
    for (final n in w.nb.current!.page.nodes) (n as BoxRecord).snapshotText.trim(),
  ];

  Future<void> ctrl(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(key);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump();
  }

  // Types on in the editor that has the keyboard now.
  Future<void> typeOn(WidgetTester t, ShellWorld w, String more) async {
    final now = t.testTextInput.editingState!;
    final text = '${now['text']}$more';
    send(t, text);
    await w.settle(t);
  }

  testWidgets('one character makes a note and goes into it', (t) async {
    final w = await named(t);
    final before = w.nb.current!.page.nodes.length;
    send(t, 'h');
    await w.settle(t);
    final editing = w.nb.current!.editingId;
    await typeOn(t, w, 'i');
    final text = notes(w);
    await w.close(t);
    expect(before, 0);
    expect(editing, isNotNull);
    expect(text, ['hi']);
  });

  testWidgets('a burst of five keys with no frame between them loses and doubles nothing', (t) async {
    final w = await named(t);
    for (final value in ['h', 'he', 'hel', 'hell', 'hello']) {
      send(t, value);
    }
    await w.settle(t);
    await typeOn(t, w, '!');
    final text = notes(w);
    await w.close(t);
    expect(text, ['hello!']);
  });

  testWidgets('lines typed before the editor has the keyboard are kept', (t) async {
    final w = await named(t);
    send(t, 'a');
    send(t, 'ab\ncd');
    await w.settle(t);
    await typeOn(t, w, 'e');
    final text = notes(w);
    await w.close(t);
    expect(text, ['ab\ncde']);
  });

  testWidgets('composed text makes the note when it is committed', (t) async {
    final w = await named(t);
    send(t, 'n', composing: const TextRange(start: 0, end: 1));
    await t.pump();
    send(t, 'ni', composing: const TextRange(start: 0, end: 2));
    await w.settle(t);
    final during = w.nb.current!.page.nodes.length;
    final shown = find.textContaining('ni', findRichText: true).evaluate().length;
    send(t, '\u4f60');
    await w.settle(t);
    final text = notes(w);
    await w.close(t);
    expect(during, 0);
    expect(shown, 1);
    expect(text, ['\u4f60']);
  });

  testWidgets('a dead key composes with the next letter', (t) async {
    final w = await named(t);
    send(t, '\u00b4', composing: const TextRange(start: 0, end: 1));
    await w.settle(t);
    final during = w.nb.current!.page.nodes.length;
    send(t, '\u00e9');
    await w.settle(t);
    final text = notes(w);
    await w.close(t);
    expect(during, 0);
    expect(text, ['\u00e9']);
  });

  testWidgets('keys that are not text make no note; letters pick no tool and AltGr is text', (t) async {
    final w = await named(t);
    for (final key in [
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.f8,
      LogicalKeyboardKey.delete,
      LogicalKeyboardKey.enter,
    ]) {
      await t.sendKeyEvent(key);
    }
    send(t, '\n');
    final letter = await t.sendKeyEvent(LogicalKeyboardKey.keyP, character: 'p');
    await w.settle(t);
    final tool = w.canvas(t).tools.active?.id;
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyDownEvent(LogicalKeyboardKey.altRight);
    final altGr = await t.sendKeyEvent(LogicalKeyboardKey.keyE, character: '\u20ac');
    await t.sendKeyUpEvent(LogicalKeyboardKey.altRight);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await w.settle(t);
    final boxes = w.nb.current!.page.nodes.length;
    // Still ready: the text the system then sends makes the note.
    send(t, '\u20ac');
    await w.settle(t);
    final text = notes(w);
    await w.close(t);
    expect((letter, altGr), (false, false), reason: 'left to the text input');
    expect(tool, isNull);
    expect(boxes, 0);
    expect(text, ['\u20ac']);
  });

  testWidgets('Ctrl+N is still a shortcut and makes no note', (t) async {
    final w = await named(t);
    await ctrl(t, LogicalKeyboardKey.keyN);
    for (var i = 0; i < 100 && w.nb.currentId == w.first; i++) {
      await w.settle(t);
    }
    final open = w.nb.currentId;
    await w.openPage(t, w.first);
    final boxes = w.nb.current!.page.nodes.length;
    await w.close(t);
    expect(open, isNot(w.first));
    expect(boxes, 0);
  });

  testWidgets('nothing typed: the page stays empty and nothing more is saved', (t) async {
    final w = await named(t);
    final page = w.nb.current!.page;
    await w.settle(t);
    final same = identical(page, w.nb.current!.page);
    final unsaved = w.nb.current!.canUndo;
    await w.close(t);
    expect(page.nodes, isEmpty);
    expect((same, unsaved), (true, false));
    expect(t.testTextInput.hasAnyClients, isFalse);
  });

  testWidgets('one undo takes the note away', (t) async {
    final w = await named(t);
    send(t, 'h');
    await w.settle(t);
    await typeOn(t, w, 'ello');
    w.canvas(t).focusCanvas();
    await w.settle(t);
    w.nb.current!.select(null);
    await ctrl(t, LogicalKeyboardKey.keyZ);
    await w.settle(t);
    final after = w.nb.current!.page.nodes.length;
    await ctrl(t, LogicalKeyboardKey.keyY);
    await w.settle(t);
    final again = notes(w);
    await w.close(t);
    expect(after, 0);
    expect(again, ['hello']);
  });

  testWidgets('a later edit of that note is its own undo step', (t) async {
    final w = await named(t);
    send(t, 'h');
    await w.settle(t);
    w.canvas(t).focusCanvas();
    await w.settle(t);
    await w.editNote(t, w.nb.current!.page.nodes.single.id);
    await typeOn(t, w, 'i');
    w.canvas(t).focusCanvas();
    await w.settle(t);
    w.nb.current!.select(null);
    await ctrl(t, LogicalKeyboardKey.keyZ);
    await w.settle(t);
    final left = w.nb.current!.page.nodes.length;
    await w.close(t);
    expect(left, 1);
  });

  testWidgets('on a page with a box in the middle the note goes to a free place', (t) async {
    final w = await ShellWorld.open(t);
    // Wide boxes from the middle of the view down: the free place is below the view.
    final view = w.canvas(t).view!;
    final area = t.getSize(find.byKey(PageCanvas.overlayKey));
    final middle = view.toWorld(area.center(Offset.zero));
    for (var i = 0; i < 16; i++) {
      await w.addNote(t, 'a$i', 'note text', at: Bounds(middle.dx - 1000, middle.dy - 40 + i * 50, 2000, 40));
    }
    await t.tap(title);
    await t.enterText(title, 'Named');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle(t);
    send(t, 'x');
    await w.settle(t);
    final boxes = [for (final n in w.nb.current!.page.nodes) n.bounds!.rect];
    final shown = (Offset.zero & area).contains(w.canvas(t).view!.toScreen(boxes.last.topLeft));
    await w.close(t);
    expect(boxes, hasLength(17));
    expect(boxes.take(16).where(boxes.last.overlaps), isEmpty);
    expect(shown, isTrue, reason: 'scrolled into view');
  });

  // The engine's side of a composition of 'ni'.
  Future<void> compose(WidgetTester t, ShellWorld w) async {
    send(t, 'ni', composing: const TextRange(start: 0, end: 2));
    await w.settle(t);
  }

  // A key [frames] after the first characters, then what it left to the engine.
  // Those without a red run pin behaviour that no single guard gives.
  for (final frames in [0, 1, 2]) {
    for (final what in ['Backspace', 'Delete', 'more letters', 'Enter']) {
      testWidgets('$what, $frames frames after the first character', (t) async {
        final w = await named(t);
        send(t, 'he');
        for (var i = 0; i < frames; i++) {
          await t.pump();
        }
        // Until the editor has the keyboard, the text is still ours.
        final early = frames == 0;
        var value = 'he';
        var want = 'he';
        switch (what) {
          case 'Backspace':
            await t.sendKeyEvent(LogicalKeyboardKey.backspace);
            want = 'h';
            if (early) value = 'h';
          case 'Delete':
            await t.sendKeyEvent(LogicalKeyboardKey.delete);
          case 'more letters':
            want = 'heyo';
            if (early) {
              send(t, value = 'heyo');
            } else {
              await typeOn(t, w, 'yo');
            }
          case 'Enter':
            await t.sendKeyEvent(LogicalKeyboardKey.enter);
            // The engine puts the new line in the text.
            early ? send(t, value = 'he\n') : await typeOn(t, w, '\n');
            want = 'he\nz';
        }
        await w.settle(t);
        if (what == 'Enter') await typeOn(t, w, 'z');
        if (early && what == 'Backspace') expect(value, 'h');
        final text = notes(w);
        await w.close(t);
        expect(text, [want]);
      });
    }
  }

  testWidgets('one undo right after typing takes the text', (t) async {
    final w = await named(t);
    send(t, 'h');
    await t.pump();
    // The rest goes into the editor, without a pause.
    send(t, '${t.testTextInput.editingState!['text']}ello');
    await t.pump();
    await ctrl(t, LogicalKeyboardKey.keyZ);
    await w.settle(t);
    final left = notes(w).join();
    await w.close(t);
    expect(left, '');
  });

  testWidgets('a note typed, emptied and left can be undone back', (t) async {
    final w = await named(t);
    send(t, 'hi');
    await w.settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.backspace);
    await t.sendKeyEvent(LogicalKeyboardKey.backspace);
    await w.settle(t);
    w.canvas(t).focusCanvas();
    await w.settle(t);
    final gone = w.nb.current!.page.nodes.length;
    w.nb.current!.select(null);
    await ctrl(t, LogicalKeyboardKey.keyZ);
    await w.settle(t);
    final back = notes(w);
    await w.close(t);
    expect(gone, 0);
    expect(back, ['hi']);
  });

  testWidgets('a second composition before the editor connects is not cut', (t) async {
    final w = await named(t);
    send(t, 'a');
    send(t, 'an', composing: const TextRange(start: 1, end: 2));
    await w.settle(t);
    send(t, 'ani', composing: const TextRange(start: 1, end: 3));
    await w.settle(t);
    final during = notes(w);
    // The editor has not the keyboard: it would cut the composition.
    final editing = w.nb.current!.editingId;
    send(t, 'a\u4f60');
    await w.settle(t);
    await typeOn(t, w, '!');
    final text = notes(w);
    await w.close(t);
    expect(during, ['ani']);
    expect(editing, isNull);
    expect(text, ['a\u4f60!']);
  });

  // The first character stays where it was composed.
  Offset firstLetter(WidgetTester t) {
    final paragraph = t
        .renderObjectList<RenderParagraph>(find.byType(RichText))
        .singleWhere((p) => p.text.toPlainText().startsWith('ni'));
    final box = paragraph.getBoxesForSelection(const TextSelection(baseOffset: 0, extentOffset: 1)).first;
    return paragraph.localToGlobal(Offset(box.left, box.top));
  }

  // Ways of leaving a composition: each but Escape keeps it as a note.
  final leaves = <String, Future<void> Function(WidgetTester, ShellWorld)>{
    'a click on empty page': (t, w) => t.tapAt(w.canvasOrigin(t) + const Offset(600, 500), kind: PointerDeviceKind.mouse),
    'a click on another note': (t, w) => t.tapAt(
      w.canvasOrigin(t) + w.canvas(t).view!.toScreen(const Offset(120, 114)),
      kind: PointerDeviceKind.mouse,
    ),
    'a click on the title': (t, w) => t.tap(title),
    'Tab': (t, w) => t.sendKeyEvent(LogicalKeyboardKey.tab),
    'a tool': (t, w) async => w.canvas(t).commands.invoke('noted.drawing.pen'),
    'a selection': (t, w) async => w.nb.current!.select('a'),
    'a window that loses the focus': (t, w) async => t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive),
    'Escape': (t, w) => t.sendKeyEvent(LogicalKeyboardKey.escape),
  };
  for (final MapEntry(key: what, value: leave) in leaves.entries) {
    testWidgets('a composition left by $what', (t) async {
      final w = await ShellWorld.open(t);
      await w.addNote(t, 'a', 'note text');
      await t.tap(title);
      await t.enterText(title, 'Named');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle(t);
      await compose(t, w);
      await leave(t, w);
      await w.settle(t);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final made = notes(w);
      // One undo takes it.
      w.canvas(t).focusCanvas();
      await w.settle(t);
      w.nb.current!.select(null);
      await ctrl(t, LogicalKeyboardKey.keyZ);
      await w.settle(t);
      final after = notes(w);
      await w.close(t);
      if (what == 'Escape') {
        expect(made, ['note text']);
      } else {
        expect(made, ['note text', 'ni']);
        expect(after, ['note text']);
      }
    });
  }

  for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.touch]) {
    testWidgets('a ${kind.name} click on the composing preview opens the note', (t) async {
      final w = await named(t);
      await compose(t, w);
      await t.tapAt(firstLetter(t) + const Offset(2, 4), kind: kind);
      await w.settle(t);
      await typeOn(t, w, 'x');
      final text = notes(w);
      await w.close(t);
      expect(text, ['nix']);
    });
  }

  testWidgets('a composition left by a page switch is saved on its page', (t) async {
    final w = await named(t);
    await compose(t, w);
    await w.openPage(t, w.second);
    final there = w.nb.current!.page.nodes.length;
    await w.openPage(t, w.first);
    final text = notes(w);
    await w.close(t);
    expect(there, 0);
    expect(text, ['ni']);
  });

  testWidgets('an edit long after a dropped first session is its own step', (t) async {
    final w = await named(t);
    send(t, 'h');
    await w.settle(t);
    // Another writer changes the note under the session: it is dropped.
    final c = w.nb.current!;
    final id = c.page.nodes.single.id;
    c.commit(id, const NoteCodec().decode(shellNote('x', 'from outside').data!.decode(), 1));
    await w.settle(t);
    w.canvas(t).focusCanvas();
    await w.settle(t);
    await w.editNote(t, id);
    await typeOn(t, w, '?');
    w.canvas(t).focusCanvas();
    await w.settle(t);
    c.select(null);
    await ctrl(t, LogicalKeyboardKey.keyZ);
    await w.settle(t);
    final left = c.page.nodes.length;
    await w.close(t);
    expect(left, 1);
  });

  // Zoomed in, the note is wider than the view: its left edge, where the text
  // starts, is what shows.
  for (final composing in [false, true]) {
    testWidgets('a note wider than the view shows its start${composing ? ', composed' : ''}', (t) async {
      final w = await ShellWorld.open(t);
      w.canvas(t).zoomTo(3);
      await t.pump();
      await t.tap(title);
      await t.enterText(title, 'Named');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle(t);
      composing ? await compose(t, w) : send(t, 'ni');
      await w.settle(t);
      final letter = firstLetter(t);
      final area = t.getRect(find.byKey(PageCanvas.overlayKey));
      await w.close(t);
      expect(letter.dx, inInclusiveRange(area.left, area.left + 100), reason: '$letter in $area');
    });
  }

  // Where the input method is told the caret is, on the screen.
  Offset caret(WidgetTester t) {
    Map<dynamic, dynamic> last(String method) =>
        t.testTextInput.log.lastWhere((c) => c.method == method).arguments as Map<dynamic, dynamic>;
    final at = last('TextInput.setCaretRect');
    final transform = (last('TextInput.setEditableSizeAndTransform')['transform'] as List).cast<double>();
    final matrix = Matrix4.fromList(transform);
    return MatrixUtils.transformPoint(matrix, Offset(at['x'] as double, at['y'] as double));
  }

  testWidgets("the input method's caret follows a zoom and a scroll", (t) async {
    final w = await named(t);
    await compose(t, w);
    final off = <Offset>[];
    for (final move in [() {}, () => w.canvas(t).zoomTo(0.5), () => w.canvas(t).zoomTo(1.5)]) {
      move();
      await w.settle(t);
      off.add((caret(t) - firstLetter(t)) / w.canvas(t).view!.scale);
    }
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await w.close(t);
    for (final d in off) {
      expect((d - off.first).distance, lessThanOrEqualTo(12), reason: '$off');
    }
    expect(off.first.distance, lessThanOrEqualTo(60), reason: '$off');
  });

  for (final (what, zoom, size, scale, crowded) in [
    ('50% zoom', 0.5, const Size(1280, 800), 1.0, false),
    ('100% zoom', 1.0, const Size(1280, 800), 1.0, false),
    ('200% zoom', 2.0, const Size(1280, 800), 1.0, false),
    ('a crowded view', 1.0, const Size(1280, 800), 1.0, true),
    ('390 wide with text twice the size', 1.0, const Size(390, 800), 2.0, false),
  ]) {
    testWidgets('composing at $what shows the note where it will be', (t) async {
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      // At that size the window around the page overflows, with or without this.
      final report = FlutterError.onError!;
      if (scale > 1) {
        FlutterError.onError = (d) {
          if (!d.exceptionAsString().contains('overflowed')) report(d);
        };
      }
      final w = await ShellWorld.open(t, size: size);
      w.canvas(t).zoomTo(zoom);
      await t.pump();
      if (crowded) {
        final view = w.canvas(t).view!;
        final area = t.getSize(find.byKey(PageCanvas.overlayKey));
        final middle = view.toWorld(area.center(Offset.zero));
        for (var i = 0; i < 16; i++) {
          await w.addNote(t, 'a$i', 'note text', at: Bounds(middle.dx - 1000, middle.dy - 40 + i * 50, 2000, 40));
        }
      }
      await t.tap(title);
      await t.enterText(title, 'Named');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle(t);
      await compose(t, w);
      final composed = firstLetter(t);
      final area = t.getRect(find.byKey(PageCanvas.overlayKey));
      send(t, 'ni');
      await w.settle(t);
      final typed = firstLetter(t);
      await w.close(t);
      FlutterError.onError = report;
      expect(area.contains(composed), isTrue, reason: '$composed in $area');
      expect((typed - composed).distance, lessThanOrEqualTo(1), reason: '$composed then $typed');
    });
  }

  // What ends the state: after each, typed text makes no note.
  final ends = <String, Future<void> Function(WidgetTester, ShellWorld)>{
    'a click on the page': (t, w) => t.tapAt(
      w.canvasOrigin(t) + const Offset(400, 400),
      kind: PointerDeviceKind.mouse,
      buttons: kMiddleMouseButton,
    ),
    'a selection': (t, w) async => w.nb.current!.select('a'),
    'a tool': (t, w) async => w.canvas(t).commands.invoke('noted.drawing.pen'),
    'the title': (t, w) => t.tap(title),
    'a click beside the title': (t, w) => t.tap(find.byKey(const ValueKey('breadcrumb')), warnIfMissed: false),
    'Escape': (t, w) => t.sendKeyEvent(LogicalKeyboardKey.escape),
    'Tab': (t, w) => t.sendKeyEvent(LogicalKeyboardKey.tab),
    'a toolbar click': (t, w) => t.tap(find.text('Insert').first, kind: PointerDeviceKind.mouse),
  };
  for (final MapEntry(key: what, value: act) in ends.entries) {
    testWidgets('$what ends it', (t) async {
      final w = await ShellWorld.open(t);
      await w.addNote(t, 'a', 'note text');
      await t.tap(title);
      await t.enterText(title, 'Named');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle(t);
      final ready = t.testTextInput.hasAnyClients;
      await act(t, w);
      await w.settle(t);
      if (t.testTextInput.hasAnyClients) send(t, 'Named x');
      await w.settle(t);
      final count = w.nb.current!.page.nodes.length;
      await w.close(t);
      expect(ready, isTrue);
      expect(count, 1);
    });
  }

  testWidgets('a selected box keeps the letter: the tool is not picked and no note is made', (t) async {
    final w = await ShellWorld.open(t);
    await w.addNote(t, 'a', 'note text');
    await t.tap(title);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle(t);
    w.nb.current!.select('a');
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.keyP, character: 'p');
    await w.settle(t);
    final tool = w.canvas(t).tools.active?.id;
    final ready = t.testTextInput.hasAnyClients;
    final count = w.nb.current!.page.nodes.length;
    await w.close(t);
    expect(tool, isNull);
    expect(ready, isFalse);
    expect(count, 1);
  });

  testWidgets('another page ends it', (t) async {
    final w = await named(t);
    await w.openPage(t, w.second);
    await w.settle(t);
    final ready = t.testTextInput.hasAnyClients;
    final count = w.nb.current!.page.nodes.length;
    await w.openPage(t, w.first);
    final first = w.nb.current!.page.nodes.length;
    await w.close(t);
    expect((ready, count, first), (false, 0, 0));
  });

  testWidgets('a read-only page takes no typing', (t) async {
    final w = await ShellWorld.open(t);
    w.nb.current!.readOnly = true;
    await w.settle(t);
    w.canvas(t).typeToStart();
    await w.settle(t);
    final ready = t.testTextInput.hasAnyClients;
    await w.close(t);
    expect(ready, isFalse);
  });
}
