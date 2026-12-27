// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:re_editor/re_editor.dart';

const codec = CodeCodec();

/// Expects [now], a box that a step was undone in, to be [was] byte for byte but for
/// its stamps: a new revision, made from the version undone, [over], and as late as
/// the later of the two (0315).
void expectBoxBack(BoxRecord now, BoxRecord was, {required BoxRecord over}) {
  expect(now.rev, isNot(anyOf(isNull, was.rev, over.rev)));
  expect(now.baseRev, over.rev);
  final times = [?was.editedAt, ?over.editedAt]..sort();
  expect(now.editedAt, times.lastOrNull);
  var noted = was.noted.set('rev', now.noted['rev']!).set('baseRev', now.noted['baseRev']!);
  if (now.noted['at'] case final at?) noted = noted.set('at', at);
  expect(now.toRaw().text, was.fields.set('noted', noted.toRaw()).toRaw().text);
}

/// A page canvas with one code block holding [data], opened for editing.
final class CodeHarness {
  CodeHarness._(this.c, this.id, this.pages);

  final CanvasController c;
  final String id;

  /// The pages given to be saved, the newest last.
  final List<NotedPage> pages;

  static Future<CodeHarness> pump(WidgetTester t, {CodeData data = const CodeData(), bool autofocus = false}) async {
    t.view.physicalSize = const Size(1000, 700);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final box = commitBox(createBox(codec, const Bounds(40, 40, 480, 240)), codec, data);
    final pages = <NotedPage>[];
    final c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
      ModuleRegistry()..register(const CodeModule()),
      onChanged: pages.add,
    );
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c))));
    await t.pump();
    return CodeHarness._(c, box.id, pages);
  }

  /// The page's data for the box.
  CodeData get saved => codec.decode((c.page.node(id)! as BoxRecord).data!.decode(), 1);

  /// The editor's own controller.
  CodeLineEditingController controllerIn(WidgetTester t) => t.widget<CodeEditor>(find.byType(CodeEditor)).controller!;

  CodeEditorBoxState<CodeData> editor(WidgetTester t) => t.state<CodeEditorBoxState<CodeData>>(find.byType(CodeEditorBox<CodeData>));

  /// Puts focus in the editor, as a tap does.
  Future<void> focusEditor(WidgetTester t) async {
    await t.tap(find.byType(CodeEditor));
    await t.pump();
  }

  /// Types [text] at the caret, as the editor's input does.
  Future<void> type(WidgetTester t, String text) async {
    controllerIn(t).replaceSelection(text);
    await t.pump();
  }

  /// Takes focus out of the editor, as a click elsewhere does.
  Future<void> blur(WidgetTester t) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pump();
  }
}

/// Goldens are made on Linux; other platforms render text differently.
final bool goldenSkip = !Platform.isLinux;

/// A widget test that takes the page down at its end: the editor's cursor
/// blinks on timers that must be gone before a test finishes.
void codeTest(String description, Future<void> Function(WidgetTester t) body, {bool skip = false}) {
  testWidgets(description, skip: skip, (t) async {
    // The desktop keyboard: on the test default (Android) the editor has no
    // shortcuts, no Tab among them.
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await body(t);
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pump(const Duration(seconds: 1));
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 1));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

Future<void> sendCtrl(WidgetTester t, LogicalKeyboardKey key) async {
  await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await t.sendKeyEvent(key);
  await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await t.pump();
}

/// Ctrl+Shift+Z.
Future<void> sendRedo(WidgetTester t) async {
  await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await sendCtrl(t, LogicalKeyboardKey.keyZ);
  await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
}
