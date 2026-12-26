// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// After the title of a page or a binder is done with, the window's shortcuts
// still work, and a picture inserted from there answers to the keys.

import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart';

void main() {
  Future<void> ctrlN(WidgetTester t, ShellWorld w) async {
    final focus = '${FocusManager.instance.primaryFocus}'.replaceAll('\n', ' ');
    final watch = Stopwatch()..start();
    final steps = <String>[];
    w.nb.syncHook = (point, path) async => steps.add('$point@${watch.elapsedMilliseconds}');
    int files() => Directory('${w.dir.path}/pages').listSync().where((f) => f.path.endsWith('.canvas')).length;
    final before = files();
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    final handled = await t.sendKeyEvent(LogicalKeyboardKey.keyN);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    // The new page is written and opened in real time, after the rename is saved:
    // about 15 turns here, more on a slow disk.
    final said = <String?>{};
    for (var i = 0; i < 100 && w.nb.currentId == w.first; i++) {
      await w.settle(t);
      for (final e in find.descendant(of: find.byType(AlertDialog), matching: find.byType(Text)).evaluate()) {
        said.add('dialog: ${(e.widget as Text).data}');
      }
      for (final e in find.descendant(of: find.byType(SnackBar), matching: find.byType(Text)).evaluate()) {
        said.add((e.widget as Text).data);
      }
    }
    w.nb.syncHook = null;
    if (w.nb.currentId != w.first) return;
    // A failure seen only on some computers: say what happened.
    printOnFailure(
      'Ctrl+N: taken $handled; focus before $focus, now ${FocusManager.instance.primaryFocus}; '
      'page files $before, now ${files()}; said $said; ${watch.elapsedMilliseconds} ms; steps $steps',
    );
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

  testWidgets('Ctrl+N pressed while the new title is being saved makes the page after it', (t) async {
    final w = await ShellWorld.open(t);
    await t.tap(title);
    final release = Completer<void>();
    late Future<void> held;
    await t.runAsync(() async {
      held = w.nb.folderLocks.run(w.nb.store.directory, () => release.future);
    });
    await t.enterText(title, 'Named');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle(t);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    final handled = await t.sendKeyEvent(LogicalKeyboardKey.keyN);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await w.settle(t);
    final during = w.nb.currentId;
    release.complete();
    await t.runAsync(() => held);
    for (var i = 0; i < 100 && w.nb.currentId == w.first; i++) {
      await w.settle(t);
    }
    final open = w.nb.currentId;
    final name = w.nb.pageTitleOf(w.first);
    await w.close(t);
    expect(handled, isTrue);
    expect(during, w.first, reason: 'the save was still held');
    expect(open, isNot(w.first), reason: 'Ctrl+N made a new page');
    expect(name, 'Named');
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
      for (var i = 0; i < 100 && w.nb.cover != null; i++) {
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

  testWidgets('W-11: Delete reaches a box added from the toolbar after a click in the page list', (t) async {
    final w = await ShellWorld.open(t);
    await w.addNote(t, 'a', 'note text');
    await t.tap(find.text('Alpha').first, kind: PointerDeviceKind.mouse);
    await w.settle(t);
    await t.tap(find.text('Insert').first, kind: PointerDeviceKind.mouse);
    await w.settle(t);
    // As an inserted picture is: selected, without a click on the page.
    final c = w.canvas(t).controller..select('a');
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.delete);
    await t.pump();
    final deleted = c.page.node('a') == null;
    await w.close(t);
    expect(deleted, isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  for (final from in ['the toolbar', 'the More menu', 'Edit > Insert']) {
    testWidgets('W-11: a plan added from $from after a click in the page list answers to the keys', (t) async {
      final w = await ShellWorld.open(t, size: Size(from == 'the More menu' ? 1000 : 1600, 800));
      final c = w.nb.current!;
      await t.tap(find.text('Alpha').first, kind: PointerDeviceKind.mouse);
      await w.settle(t);
      final before = FocusManager.instance.primaryFocus?.debugLabel;
      switch (from) {
        case 'Edit > Insert':
          await t.tap(find.byKey(const ValueKey('menu-top-Edit')), kind: PointerDeviceKind.mouse);
          await t.pumpAndSettle();
          await t.tap(find.byKey(const ValueKey('menu-sub-Insert')), kind: PointerDeviceKind.mouse);
          await t.pumpAndSettle();
          await t.tap(find.byKey(const ValueKey('menu-noted.plan.insert')), kind: PointerDeviceKind.mouse);
        case 'the More menu':
          await t.tap(find.text('Insert').first, kind: PointerDeviceKind.mouse);
          await t.pumpAndSettle();
          await t.tap(find.byKey(const ValueKey('toolbar-more')), kind: PointerDeviceKind.mouse);
          await t.pumpAndSettle();
          await t.tap(find.byKey(const ValueKey('menu-noted.plan.insert')), kind: PointerDeviceKind.mouse);
        default:
          await w.canvas(t).commands.invoke('noted.plan.insert');
      }
      await w.settle(t);
      final added = c.page.nodes.length;
      await type(t, 'pe');
      final tool = w.canvas(t).tools.active?.id;
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      await t.pump();
      final left = c.page.nodes.length;
      await w.close(t);
      expect(before, isNot('PageCanvas'));
      expect(added, 1);
      expect(tool, isNull);
      expect(left, 0);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  }

  testWidgets('W-11: a box selected elsewhere leaves the title, an open note and a dialog their focus', (t) async {
    final w = await ShellWorld.open(t);
    await w.addNote(t, 'a', 'one');
    await w.addNote(t, 'b', 'two', at: const Bounds(100, 300, 300, 40));
    final c = w.nb.current!;
    await t.tap(title);
    await t.pump();
    c.select('a');
    await w.settle(t);
    final inTitle = t.widget<TextField>(title).focusNode!.hasFocus;
    await w.editNote(t, 'a');
    final editor = FocusManager.instance.primaryFocus;
    c.insertBox(shellNote('c', 'three', at: const Bounds(100, 500, 300, 40)));
    c.select('c');
    await w.settle(t);
    final kept = identical(FocusManager.instance.primaryFocus, editor);
    w.canvas(t).focusCanvas();
    await w.settle(t);
    unawaited(showDialog<void>(context: t.element(title), builder: (_) => Dialog(child: TextButton(autofocus: true, onPressed: () {}, child: const Text('Stay')))));
    await w.settle(t);
    c.select('b');
    await w.settle(t);
    final inDialog = FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<Dialog>() != null;
    Navigator.of(t.element(find.text('Stay'))).pop();
    await w.settle(t);
    await w.close(t);
    expect((inTitle, kept, inDialog), (true, true, true));
  });

  testWidgets('W-2: Tab goes from a binder\'s Title to Description and on, Shift+Tab back', (t) async {
    final w = await ShellWorld.open(t);
    final binder = await w.addBinderWithPage(t, 'Plans');
    w.nb.showCover(binder.path);
    await w.settle(t);
    await t.tap(find.byKey(const ValueKey('cover-title')));
    await t.pump();
    String? at() {
      final field = FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<TextField>();
      return (field?.key as ValueKey<String>?)?.value;
    }

    final seen = [at()];
    for (final back in [false, false, true, true]) {
      if (back) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      if (back) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await w.settle(t);
      seen.add(at());
    }
    await w.close(t);
    expect(seen, ['cover-title', 'cover-description', 'cover-owner', 'cover-description', 'cover-title']);
  });
}
