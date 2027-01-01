// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The page follows the caret of a note that is larger than the window.

import 'dart:convert';
import 'dart:ui' show PointerDeviceKind;

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/vertical_caret.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'note_editor_support.dart';

void main() {
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);

  PageCanvasState canvas(WidgetTester t) => t.state<PageCanvasState>(find.byType(PageCanvas));

  Rect caret(NotePage p) => caretOnScreen(p.editor, p.editor.selection!.end)!.$1;

  void expectSeen(WidgetTester t, NotePage p, {String? reason}) {
    final r = caret(p);
    expect(r.top, greaterThanOrEqualTo(CommandToolbar.height), reason: reason);
    expect(r.bottom, lessThanOrEqualTo(800), reason: reason);
    expect(r.left, inInclusiveRange(0, 1200), reason: reason);
  }

  Future<NotePage> long(WidgetTester t, {int lines = 60}) async {
    final p = NotePage(t);
    await p.pumpLines([for (var i = 0; i < lines; i++) 'row $i']);
    await p.edit();
    return p;
  }

  /// Turns the wheel over the page.
  Future<void> wheel(WidgetTester t, NotePage p, double dy) async {
    final mouse = TestPointer(9, PointerDeviceKind.mouse)..hover(const Offset(900, 400));
    await t.sendEventToBinding(mouse.scroll(Offset(0, dy)));
    await p.frames();
  }

  for (final zoom in [0.6, 1.0, 2.0]) {
    testWidgets('the page follows what is typed past the bottom, at zoom $zoom', (t) async {
      final p = NotePage(t);
      await p.pumpLines(['x']);
      await p.edit([0], 1);
      canvas(t).zoomTo(zoom);
      await p.frames();
      final engine = LateEngine(t);
      for (var i = 0; i < 45 / zoom; i++) {
        await engine.type('\nrow');
        await t.pump(const Duration(milliseconds: 20));
        await t.pump(const Duration(milliseconds: 20));
        await t.pump(const Duration(milliseconds: 20));
        expectSeen(t, p, reason: 'line $i');
      }
      expect(canvas(t).view!.scale, zoom);
    }, variant: windows);
  }

  testWidgets('a caret key brings the caret in, just enough', (t) async {
    final p = await long(t);
    final start = canvas(t).view!;
    await p.key(LogicalKeyboardKey.end, ctrl: true);
    expect(p.editor.selection!.end.path, [59]);
    expectSeen(t, p);
    expect(caret(p).bottom, closeTo(800 - 16, 1), reason: 'at the edge, not in the middle');
    expect(canvas(t).view!.offset.dx, start.offset.dx);
    final low = canvas(t).view!;
    await p.key(LogicalKeyboardKey.arrowUp);
    expect(canvas(t).view, low, reason: 'the line above is in view: nothing moves');
    await p.key(LogicalKeyboardKey.home, ctrl: true);
    expectSeen(t, p);
    for (var i = 0; i < 59; i++) {
      await p.key(LogicalKeyboardKey.arrowDown, shift: true);
      expectSeen(t, p, reason: 'Shift+Down $i');
    }
  }, variant: windows);

  testWidgets('the page follows a paste and an undo', (t) async {
    final p = NotePage(t);
    await p.pumpLines(['x', 'end']);
    await p.edit([0], 1);
    await t.runAsync(() => p.paste([for (var i = 0; i < 60; i++) 'row $i'].join('\n')));
    await p.frames();
    expect(p.blocks.length, greaterThan(50));
    expectSeen(t, p, reason: 'after the paste');
    await p.key(LogicalKeyboardKey.keyZ, ctrl: true);
    expect(p.blocks, hasLength(2));
    expectSeen(t, p, reason: 'after the undo');
  }, variant: windows);

  testWidgets('a note with a height of its own scrolls, and the page follows', (t) async {
    final p = await long(t);
    p.c.beginGesture('n');
    p.c.updateGesture('n', const Bounds(100, 500, 400, 600), setsHeight: true);
    p.c.endGesture('n');
    await p.frames();
    expect(p.c.isAutoHeight(p.c.page.node('n')! as BoxRecord), isFalse);
    await p.key(LogicalKeyboardKey.end, ctrl: true);
    expectSeen(t, p);
  }, variant: windows);

  testWidgets('scrolling away stays, until the next key', (t) async {
    final p = await long(t);
    await wheel(t, p, 700);
    final away = canvas(t).view!;
    expect(caret(p).bottom, lessThan(0));
    await p.frames();
    expect(canvas(t).view, away);
    await LateEngine(t).type('a');
    await p.frames();
    expectSeen(t, p, reason: 'typing');
    await wheel(t, p, 700);
    await p.key(LogicalKeyboardKey.delete);
    expectSeen(t, p, reason: 'Delete, which moves no caret');
  }, variant: windows);

  testWidgets('nothing moves while the user pans', (t) async {
    final p = await long(t);
    for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.trackpad]) {
      await p.caret([0], 0);
      final hand = await t.createGesture(kind: kind, pointer: kind.index + 20);
      kind == PointerDeviceKind.trackpad
          ? await hand.panZoomStart(const Offset(900, 400))
          : await hand.down(const Offset(900, 400));
      await p.frames(1);
      final view = canvas(t).view;
      await p.key(LogicalKeyboardKey.end, ctrl: true);
      expect(p.editor.selection!.end.path, [59]);
      expect(canvas(t).view, view, reason: '$kind');
      kind == PointerDeviceKind.trackpad ? await hand.panZoomEnd() : await hand.cancel();
      await p.frames();
    }
    await p.key(LogicalKeyboardKey.arrowUp);
    expectSeen(t, p, reason: 'the next key after it');
  }, variant: windows);

  testWidgets('a click, Select all and a ticked box move nothing', (t) async {
    final p = NotePage(t);
    await p.pump([
      block('todo_list', text: 'task', data: {'checked': false}),
      for (var i = 0; i < 60; i++) block('paragraph', text: 'row $i'),
    ]);
    await p.edit([1], 0);
    var view = canvas(t).view;
    await p.key(LogicalKeyboardKey.keyA, ctrl: true);
    expect(p.editor.selection!.isCollapsed, isFalse);
    expect(canvas(t).view, view, reason: 'Select all');
    // The caret at the end, the page back at the start.
    await p.key(LogicalKeyboardKey.end, ctrl: true);
    await wheel(t, p, -5000);
    view = canvas(t).view;
    expect(caret(p).top, greaterThan(800));
    await t.tap(find.byType(TodoListBlockComponentWidget).first, warnIfMissed: false);
    await p.frames();
    expect(canvas(t).view, view, reason: 'a click');
  }, variant: windows);

  testWidgets('a change from outside moves nothing', (t) async {
    final p = await long(t);
    await p.key(LogicalKeyboardKey.end, ctrl: true);
    await wheel(t, p, -5000);
    final view = canvas(t).view;
    final box = p.c.page.node('n')! as BoxRecord;
    const codec = NoteCodec();
    final json = jsonDecode(p.stored) as Map<String, dynamic>;
    final children = (json['document'] as Map)['children'] as List;
    children.insertAll(0, [for (var i = 0; i < 5; i++) block('paragraph', text: 'theirs $i')]);
    p.c.applyExternal(p.c.page.replaceNode(commitBox(box, codec, codec.decode(json, 1), device: 'other')));
    await p.frames(12);
    expect(p.blocks.first.delta!.toPlainText(), 'theirs 0');
    expect(p.editor.selection, isNotNull);
    expect(canvas(t).view, view);
  }, variant: windows);

  testWidgets('a composition goes on when the page moves, and its window follows', (t) async {
    final p = await long(t);
    await p.caret([59], 6);
    await wheel(t, p, -5000);
    expect(caret(p).top, greaterThan(800));
    final engine = LateEngine(t);
    final before = t.testTextInput.log.length;
    await engine.compose('k');
    await p.frames();
    expectSeen(t, p);
    final sent = t.testTextInput.log.skip(before).map((m) => m.method).toList();
    expect(sent, isNot(contains('TextInput.clearClient')), reason: 'the input is not closed');
    final place = t.testTextInput.log.lastWhere((m) => m.method == 'TextInput.setEditableSizeAndTransform');
    final transform = Matrix4.fromList(((place.arguments as Map)['transform'] as List).cast<double>());
    final at = p.blocks.last.renderBox!.getTransformTo(null);
    expect(transform.getTranslation().y, closeTo(at.getTranslation().y, 0.5), reason: 'where the line is now');
    await engine.compose('ka');
    await engine.compose('か', commit: true);
    await p.frames();
    expect(p.blocks.last.delta!.toPlainText(), 'row 59か');
  }, variant: windows);

  testWidgets('a key in view measures the caret once and leaves the page alone', (t) async {
    final p = await long(t);
    final engine = LateEngine(t);
    await engine.type('a');
    await p.frames();
    final view = canvas(t).view;
    for (final key in ['b', 'c']) {
      caretMeasures = 0;
      await engine.type(key);
      await p.frames();
      expect(caretMeasures, 1);
      expect(identical(canvas(t).view, view), isTrue);
    }
    // A new line: the box grows, so its caret is measured again.
    caretMeasures = 0;
    await engine.type('\n');
    await p.frames();
    expect(caretMeasures, lessThanOrEqualTo(2));
  }, variant: windows);
}
