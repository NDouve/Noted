// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// After the title of a page or a binder is done with, the window's shortcuts
// still work, and a picture inserted from there answers to the keys.

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'support/shell_world.dart';

void main() {
  Future<void> ctrlN(WidgetTester t, ShellWorld w) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyN);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    // The new page is written and opened in real time.
    for (var i = 0; i < 15 && w.nb.currentId == w.first; i++) {
      await w.settle(t);
    }
  }

  final title = find.byKey(const ValueKey('page-title-field'));

  testWidgets('Ctrl+N works while the title is edited (control)', (t) async {
    final w = await ShellWorld.open(t);
    await t.tap(title);
    await t.pump();
    await ctrlN(t, w);
    final open = w.nb.currentId;
    await w.close(t);
    expect(open, isNot(w.first));
  });

  testWidgets('Ctrl+N works after Enter in the page title', (t) async {
    final w = await ShellWorld.open(t);
    await t.tap(title);
    await t.enterText(title, 'Named');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle(t);
    await ctrlN(t, w);
    final open = w.nb.currentId;
    await w.close(t);
    expect(open, isNot(w.first), reason: 'Ctrl+N made a new page');
  });

  testWidgets('Ctrl+N works after a click on a toolbar tab from the title', (t) async {
    final w = await ShellWorld.open(t);
    await t.tap(title);
    await t.pump();
    await t.tap(find.text('Insert').first, kind: PointerDeviceKind.mouse);
    await w.settle(t);
    await ctrlN(t, w);
    final open = w.nb.currentId;
    await w.close(t);
    expect(open, isNot(w.first), reason: 'Ctrl+N made a new page');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('Delete and Ctrl+Z reach a box selected from the toolbar after the title', (t) async {
    final w = await ShellWorld.open(t);
    await w.addNote(t, 'a', 'note text');
    await t.tap(title);
    await t.pump();
    await t.tap(find.text('Insert').first, kind: PointerDeviceKind.mouse);
    await w.settle(t);
    // As an inserted picture is: selected, without a click on the page.
    final c = w.canvas(t).controller..select('a');
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.delete);
    await t.pump();
    final deleted = c.page.node('a') == null;
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump();
    final back = c.page.node('a') != null;
    await w.close(t);
    expect((deleted, back), (true, true));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  for (final field in ['cover-title', 'cover-owner']) {
    testWidgets('Ctrl+N works after Enter in the $field of a binder', (t) async {
      final w = await ShellWorld.open(t);
      final binder = await w.addBinderWithPage(t, 'Plans');
      w.nb.showCover(binder.path);
      await w.settle(t);
      expect(w.nb.cover, isNotNull);
      expect(find.byType(PageCanvas), findsNothing);
      final at = find.byKey(ValueKey(field));
      await t.ensureVisible(at);
      await t.tap(at);
      await t.enterText(at, 'Named');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle(t);
      await ctrlN(t, w);
      for (var i = 0; i < 15 && w.nb.cover != null; i++) {
        await w.settle(t);
      }
      final cover = w.nb.cover;
      await w.close(t);
      expect(cover, isNull, reason: 'Ctrl+N opened a new page');
    });
  }

  testWidgets('a dialog keeps the focus it has', (t) async {
    final w = await ShellWorld.open(t);
    await t.tap(title);
    await t.pump();
    final context = t.element(title);
    unawaited(showDialog<void>(context: context, builder: (_) => const Dialog(child: TextField(autofocus: true))));
    await w.settle(t);
    FocusManager.instance.primaryFocus!.unfocus();
    await t.pump();
    final scope = FocusManager.instance.primaryFocus!;
    final inDialog = ModalRoute.of(scope.context!)?.isCurrent;
    Navigator.of(t.element(find.byType(Dialog))).pop();
    await w.settle(t);
    await w.close(t);
    expect(inDialog, isTrue);
  });

  // Types [word] as keys, as someone who starts writing does.
  Future<void> type(WidgetTester t, String word) async {
    for (final unit in word.codeUnits) {
      await t.sendKeyEvent(LogicalKeyboardKey(unit), character: String.fromCharCode(unit));
    }
    await t.pump();
  }

  testWidgets('W-1: words typed after Enter in the page title pick no drawing tool', (t) async {
    final w = await ShellWorld.open(t);
    await t.tap(title);
    await t.enterText(title, 'Named');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle(t);
    await type(t, 'the pave');
    final typed = w.canvas(t).tools.active?.id;
    // A press on the page: the letters are the tools' again.
    await t.tapAt(w.canvasOrigin(t) + const Offset(400, 400), kind: PointerDeviceKind.mouse, buttons: kMiddleMouseButton);
    await t.pump();
    await type(t, 'p');
    final pressed = w.canvas(t).tools.active?.id;
    // The pen is still picked; the title and Enter end that press's effect.
    await t.tap(title);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle(t);
    await type(t, 'leave');
    final kept = w.canvas(t).tools.active?.id;
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    final escaped = w.canvas(t).tools.active?.id;
    await type(t, 'pe');
    final after = w.canvas(t).tools.active?.id;
    await w.close(t);
    expect(typed, isNull);
    expect(pressed, 'noted.drawing.pen');
    expect(kept, 'noted.drawing.pen');
    expect(escaped, isNull);
    expect(after, isNull);
  });

  testWidgets('W-1: words typed after a menu was closed pick no tool; Tab and Escape to the canvas bring the letters back', (t) async {
    final w = await ShellWorld.open(t);
    await w.addNote(t, 'a', 'note text');
    await t.tapAt(w.canvasOrigin(t) + const Offset(400, 400), kind: PointerDeviceKind.mouse, buttons: kMiddleMouseButton);
    w.canvas(t).focusCanvas();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.f10);
    await w.settle(t);
    final inMenu = FocusManager.instance.primaryFocus?.debugLabel;
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await w.settle(t);
    final back = FocusManager.instance.primaryFocus?.debugLabel;
    await type(t, 'pe');
    final menu = w.canvas(t).tools.active?.id;
    for (var i = 0; i < 40 && FocusManager.instance.primaryFocus?.debugLabel != 'BoxHost chrome'; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
    }
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await w.settle(t);
    final editing = w.nb.current!.editingId;
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await w.settle(t);
    w.nb.current!.select(null);
    await type(t, 'p');
    final keyboard = w.canvas(t).tools.active?.id;
    await w.close(t);
    expect(inMenu, isNot('PageCanvas'));
    expect(back, 'PageCanvas');
    expect(menu, isNull);
    expect(editing, 'a');
    expect(keyboard, 'noted.drawing.pen');
  });
}
