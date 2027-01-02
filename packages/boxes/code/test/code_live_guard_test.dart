// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The live-record guard on the code editor (run-diff-2 R-1, R-2): a write is
// never made over a record that changed under the editor: what the user just
// typed is merged with it, so both are kept (0051), and anything else is dropped. The guard's cost: ordinary typing decodes
// nothing.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:re_editor/re_editor.dart';

import 'code_test_support.dart';

/// The code codec, counting what the host and the guard decode.
final class _SpyCodec extends BoxCodec<CodeData> {
  const _SpyCodec();

  static int decodes = 0;

  @override
  String get typeId => CodeCodec.id;
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  CodeData create() => const CodeData();
  @override
  CodeData decode(Object? json, int storedVersion) {
    decodes++;
    return const CodeCodec().decode(json, storedVersion);
  }

  @override
  Object? encode(CodeData data) => const CodeCodec().encode(data);
  @override
  String snapshotText(CodeData data) => const CodeCodec().snapshotText(data);
  @override
  AiExposure aiExposure(CodeData data) => const CodeCodec().aiExposure(data);
}

final class _SpyModule extends BoxModule<CodeData> {
  const _SpyModule();

  @override
  BoxCodec<CodeData> get codec => const _SpyCodec();

  @override
  Widget buildEditor(BuildContext context, BoxContext<CodeData> box) => CodeEditorBox<CodeData>(
    box: box,
    codec: codec,
    textOf: (d) => d.text,
    withText: (d, text) => d.copyWith(text: text),
    undoFor: CodeEdit.new,
    maxBytes: codeBlockMaxBytes,
    capNotice: codeBlockCapNotice,
  );

  @override
  Widget buildView(BuildContext context, BoxContext<CodeData> box) => Text(box.data.text);
}

BoxRecord _box(BoxCodec<Object?> c, Bounds at, CodeData data) => commitBox(createBox(c, at), c, data);

/// Two code boxes on a page with the spy module; the first is edited.
Future<(CanvasController, String, String)> _pumpSpy(WidgetTester t) async {
  t.view.physicalSize = const Size(1000, 700);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  const spy = _SpyCodec();
  final first = _box(spy, const Bounds(40, 40, 480, 240), const CodeData(text: 'one'));
  final second = _box(spy, const Bounds(40, 320, 480, 240), const CodeData(text: 'two'));
  final c = CanvasController(
    NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(first).insertNode(second),
    ModuleRegistry()..register(const _SpyModule()),
  );
  await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c))));
  await t.pump();
  return (c, first.id, second.id);
}

CodeLineEditingController _firstController(WidgetTester t) =>
    t.widget<CodeEditor>(find.byType(CodeEditor).first).controller!;

Future<void> _typeFirst(WidgetTester t, String text) async {
  _firstController(t).replaceSelection(text);
  await t.pump();
}

CodeData _dataOf(CanvasController c, String id) =>
    const CodeCodec().decode((c.page.node(id)! as BoxRecord).data!.decode(), 1);

/// The page with box [id] holding [data], as another device's version.
NotedPage _withData(CanvasController c, String id, CodeData data) =>
    c.page.replaceNode(commitBox(c.page.node(id)! as BoxRecord, const CodeCodec(), data));

/// The text of the one other version recorded in box [id].
String _recorded(CanvasController c, String id) {
  final raw = (c.page.node(id)! as BoxRecord).conflicts.single.node!;
  return const CodeCodec().decode((readNode(raw, fallbackId: id) as BoxRecord).data!.decode(), 1).text;
}

void main() {
  group('R-1: an outside change the widget has not seen yet is never written over', () {
    codeTest('commitOpenEditors', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      await h.focusEditor(t);
      await h.type(t, 'a');
      h.c.applyExternal(_withData(h.c, h.id, const CodeData(language: 'dart', text: 'other')));
      h.c.commitOpenEditors(); // before the host rebuilds the box
      expect(h.saved.text, 'other');
      expect(h.saved.language, 'dart');
      expect(h.c.canUndo, isFalse, reason: 'no undo step for the dropped session');
      await t.pump();
      expect(h.controllerIn(t).text, 'other');
      expect(h.editor(t).data.text, 'other');
    });

    codeTest('a keystroke', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      await h.focusEditor(t);
      await h.type(t, 'a');
      h.c.applyExternal(_withData(h.c, h.id, const CodeData(text: 'other')));
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      expect((h.saved.text, _recorded(h.c, h.id)), ('starta\n', 'other'), reason: 'both versions are kept');
      await t.pump();
      expect(h.controllerIn(t).text, 'starta\n');
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      h.c.commitOpenEditors();
      expect((h.saved.text, _recorded(h.c, h.id)), ('starta\n\n', 'other'));
      h.c.undo();
      expect((h.saved.text, _recorded(h.c, h.id)), ('starta\n', 'other'), reason: 'what was typed since is one step');
      h.c.undo();
      expect((h.saved.text, (h.c.page.node(h.id)! as BoxRecord).isConflicted), ('other', false), reason: 'the merged key is one');
    });

    codeTest('a keystroke, a change back to the text before it, and another keystroke, all in one frame', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      await h.focusEditor(t);
      final before = h.c.page;
      for (final outside in [before, _withData(h.c, h.id, const CodeData(text: 'start'))]) {
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        final typed = h.saved.text;
        h.c.applyExternal(outside);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        expect((h.saved.text, _recorded(h.c, h.id)), ('$typed\n', 'start'));
        await t.pump();
      }
    });

    codeTest('a change, a keystroke and the end of the session in one frame: Undo takes back only the key', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      await h.focusEditor(t);
      h.c.applyExternal(_withData(h.c, h.id, const CodeData(text: 'other')));
      final theirs = h.c.page.node(h.id)! as BoxRecord;
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      h.c.commitOpenEditors();
      expect((h.saved.text, _recorded(h.c, h.id), h.c.canUndo), ('start\n', 'other', true));
      h.c.undo();
      expect(h.c.page.node(h.id)!.toRaw().text, theirs.toRaw().text);
      await t.pump();
      expect(h.controllerIn(t).text, 'other');
      h.c.redo();
      expect((h.saved.text, _recorded(h.c, h.id), h.c.canUndo), ('start\n', 'other', true));
      h.c.undo();
      expect(h.c.canUndo, isFalse);
    });

    for (final keys in [1, 3]) {
      codeTest('$keys keys: Ctrl+Z in the editor gives the change back, Ctrl+Shift+Z the keys', (t) async {
        final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
        await h.focusEditor(t);
        await h.type(t, 'a'); // a step of the editor from before the change
        h.c.applyExternal(_withData(h.c, h.id, const CodeData(text: 'other')), save: false);
        final theirs = h.c.page.node(h.id)! as BoxRecord;
        for (var i = 0; i < keys; i++) {
          h.controllerIn(t).replaceSelection('$i');
        }
        await t.pump();
        // The keys after the first are the editor's own steps.
        for (var i = 0; i < 3 && h.saved.text != 'other'; i++) {
          expect('${h.saved.text} ${_recorded(h.c, h.id)}', matches('^starta01?2? other\$'));
          await sendCtrl(t, LogicalKeyboardKey.keyZ);
        }
        expect(h.c.page.node(h.id)!.toRaw().text, theirs.toRaw().text);
        expect(h.controllerIn(t).text, 'other');
        await sendRedo(t);
        expect('${h.saved.text} ${_recorded(h.c, h.id)}', matches('^starta01?2? other\$'));
        expect(h.controllerIn(t).text, h.saved.text);
      });
    }

    codeTest('ordinary typing: Ctrl+Z in the editor leaves the page alone', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      h.c.requestBounds(h.id, const Bounds(40, 40, 480, 260));
      h.c.setBackground(PageBackground.values.last);
      await h.focusEditor(t);
      await h.type(t, 'a');
      for (var i = 0; i < 3; i++) {
        await sendCtrl(t, LogicalKeyboardKey.keyZ);
      }
      expect((h.saved.text, h.c.canUndo), ('start', true));
    });

    codeTest('two keystrokes and a second change, all in one frame', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      await h.focusEditor(t);
      h.c.applyExternal(_withData(h.c, h.id, const CodeData(text: 'other')));
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      expect((h.saved.text, _recorded(h.c, h.id)), ('start\n\n', 'other'));
      h.c.applyExternal(_withData(h.c, h.id, const CodeData(text: 'third')));
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(h.saved.text, 'start\n\n\n');
      final kept = [
        for (final k in (h.c.page.node(h.id)! as BoxRecord).conflicts)
          (readNode(k.node!, fallbackId: h.id) as BoxRecord).data!.text,
      ];
      expect(kept.join(), allOf(contains('other'), contains('third')));
    });

    codeTest('a language change', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      await h.focusEditor(t);
      await h.type(t, 'a');
      h.c.applyExternal(_withData(h.c, h.id, const CodeData(text: 'other')));
      h.editor(t).editData((d) => d.copyWith(language: 'dart'));
      expect((h.saved.text, h.saved.language, _recorded(h.c, h.id)), ('starta', 'dart', 'other'));
      await t.pump();
      expect((h.controllerIn(t).text, h.editor(t).data.language), ('starta', 'dart'));
    });

    codeTest('a language change with no session open', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      h.c.applyExternal(_withData(h.c, h.id, const CodeData(text: 'other')));
      h.editor(t).editData((d) => d.copyWith(language: 'dart'));
      expect((h.saved.text, h.saved.language, _recorded(h.c, h.id)), ('start', 'dart', 'other'));
    });

    codeTest('losing focus', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      await h.focusEditor(t);
      await h.type(t, 'a');
      h.c.applyExternal(_withData(h.c, h.id, const CodeData(text: 'other')));
      FocusManager.instance.primaryFocus?.unfocus();
      await t.idle(); // the focus change runs; no frame has rebuilt the box
      expect(h.saved.text, 'other');
      expect(h.c.canUndo, isFalse);
      await t.pump();
      expect(h.controllerIn(t).text, 'other');
    });

    codeTest('reload equivalence: the page saved and read again holds the same box', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      await h.focusEditor(t);
      await h.type(t, 'a');
      h.c.applyExternal(_withData(h.c, h.id, const CodeData(text: 'other')));
      h.c.commitOpenEditors();
      await t.pump();
      final before = (h.c.page.node(h.id)! as BoxRecord).data!.text;
      final reloaded = readPage(writePage(h.c.page));
      expect((reloaded.node(h.id)! as BoxRecord).data!.text, before);
      expect(writePage(reloaded), writePage(h.c.page));
    });
  });

  group('the guard costs nothing on ordinary typing (characterisation)', () {
    codeTest('another box\'s edit, a move and a label decode nothing', (t) async {
      final (c, id, other) = await _pumpSpy(t);
      await _typeFirst(t, 'a'); // the first write after a load decodes once
      expect(_dataOf(c, id).text, contains('a'));
      c.commit(other, const CodeData(text: 'two!')); // another box's edit
      var before = _SpyCodec.decodes;
      await _typeFirst(t, 'b');
      expect(_SpyCodec.decodes, before);

      final moved = (c.page.node(id)! as BoxRecord).withBounds(const Bounds(60, 60, 480, 240));
      c.applyExternal(c.page.replaceNode(moved)); // a move or a reflow keeps the data object
      await t.pump();
      before = _SpyCodec.decodes;
      await _typeFirst(t, 'c');
      expect(_SpyCodec.decodes, before);

      expect(c.setLabel(id, BoxLabel.snapshot), isTrue); // a label keeps it too
      await t.pump();
      before = _SpyCodec.decodes;
      await _typeFirst(t, 'd');
      expect(_SpyCodec.decodes, before);
      expect(_dataOf(c, id).text, allOf(contains('a'), contains('b'), contains('c'), contains('d')));
      expect(_dataOf(c, other).text, 'two!');
    });

    codeTest('the page saved and read again mid-session keeps the session: no reload, the step is recorded', (t) async {
      final (c, id, _) = await _pumpSpy(t);
      await _typeFirst(t, 'a');
      final controller = _firstController(t);
      final typed = controller.text;
      // The same records, new objects: what a sync arrival that changed nothing here gives.
      c.applyExternal(readPage(writePage(c.page)), save: false);
      await t.pump();
      expect(_firstController(t), same(controller));
      expect(_firstController(t).text, typed, reason: 'the editor was not reloaded');
      final before = _SpyCodec.decodes;
      await _typeFirst(t, 'b');
      expect(_SpyCodec.decodes, before, reason: 'the same text is the same record');
      expect(_dataOf(c, id).text, contains('b'));
      c.commitOpenEditors();
      expect(c.canUndo, isTrue, reason: 'the session still records its step');
      c.undo();
      await t.pump();
      expect(_dataOf(c, id).text, 'one');
    });
  });

  group('R-2: a record the module can\'t write is not written', () {
    codeTest('a type disallowed on the page: no write, nothing decoded, the editor is read-only', (t) async {
      final (c, id, _) = await _pumpSpy(t);
      await _typeFirst(t, 'a');
      final typed = _dataOf(c, id).text;
      c.disallowedTypes = {CodeCodec.id}; // no frame yet: the editor is still on screen
      // The session was ended before the set applied; its text was written while typing.
      final raw = (c.page.node(id)! as BoxRecord).data;
      expect(_dataOf(c, id).text, typed);
      final before = _SpyCodec.decodes;
      _firstController(t).replaceSelection('z');
      expect(identical((c.page.node(id)! as BoxRecord).data, raw), isTrue, reason: 'no write');
      expect(_SpyCodec.decodes, before, reason: 'a disallowed record is never decoded (0111)');
      expect(c.canUndo, isFalse);
      // The host now shows the type as disallowed; the tree must agree.
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(body: PageCanvas(controller: c, disallowedTypes: {CodeCodec.id})),
        ),
      );
    });

    codeTest('a record saved at a newer data version is kept as it is, beside what is typed', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      await h.focusEditor(t);
      await h.type(t, 'a');
      final old = h.c.page.node(h.id)! as BoxRecord;
      final v2 = BoxRecord.create(
        id: h.id,
        typeId: CodeCodec.id,
        dataVersion: 2,
        bounds: old.bounds,
        data: RawJson.parse('{"language":"plain","text":"from v2","later":1}'),
        snapshotText: 'from v2',
        rev: 'v2rev',
      );
      h.c.applyExternal(h.c.page.replaceNode(v2));
      h.c.commitOpenEditors();
      expect(identical(h.c.page.node(h.id), v2), isTrue, reason: 'nothing was typed since: it stays as it is');
      expect(h.c.canUndo, isFalse);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(h.saved.text, 'starta\n');
      final kept = readPage(writePage(h.c.page)).node(h.id)! as BoxRecord;
      expect(kept.conflicts.single.node!.text, v2.toRaw().text);
    });

    for (final key in ['encrypted', 'cipher']) {
      codeTest('a record marked $key is not written; the editor goes read-only', (t) async {
        final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
        await h.focusEditor(t);
        await h.type(t, 'a');
        final old = h.c.page.node(h.id)! as BoxRecord;
        final marked = readNode(
          RawJson.trusted(old.toRaw().text.replaceFirst('"noted":{', '"noted":{"$key":true,')),
          fallbackId: h.id,
        );
        h.c.applyExternal(h.c.page.replaceNode(marked));
        h.controllerIn(t).replaceSelection('z');
        expect(identical(h.c.page.node(h.id), marked), isTrue);
        expect(h.editor(t).blocked, isTrue);
      });
    }

    codeTest('a sealed record stays as certified, with what is typed recorded; the editor goes read-only', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      await h.focusEditor(t);
      await h.type(t, 'a');
      final old = h.c.page.node(h.id)! as BoxRecord;
      final sealed = old.withSeal(BoxSeal(rev: old.rev, at: 1, by: 'steward'));
      h.c.applyExternal(h.c.page.replaceNode(sealed));
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      expect((h.c.page.node(h.id)! as BoxRecord).isCertifiedSeal, isTrue);
      expect((h.saved.text, _recorded(h.c, h.id)), ('starta', 'starta\n'));
      expect(h.editor(t).blocked, isTrue);
    });
  });
}
