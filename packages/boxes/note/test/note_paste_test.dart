// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

/// Stands in for the image box: takes .png files, keeps nothing.
final class _Images extends BoxModule<String> {
  @override
  BoxCodec<String> get codec => const _ImageCodec();
  @override
  int fileAffinity(IncomingFile file) => file.extension == 'png' ? 10 : 0;
  @override
  Future<(String, Size)?> createFromFile(IncomingFile file, AttachmentStore store) async =>
      (file.name, const Size(80, 60));
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) => Text(box.data);
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => Text(box.data);
}

final class _ImageCodec extends BoxCodec<String> {
  const _ImageCodec();
  @override
  String get typeId => 'test.image';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  String create() => '';
  @override
  String decode(Object? json, int storedVersion) => json is String ? json : '';
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => data;
  @override
  bool isEmpty(String data) => false;
  @override
  AiExposure aiExposure(String data) => AiText(data);
  @override
  MergeResult<String> merge(String base, String mine, String theirs) => Merged(mine);
}

class _Store extends ChangeNotifier implements AttachmentStore {
  @override
  AttachmentStorage get storage => AttachmentStorage.folder;
  @override
  Listenable get changes => this;
  @override
  Directory get cacheDirectory => Directory.systemTemp;
  @override
  Future<StoredAttachment> put(Uint8List bytes, {required String extension, AttachmentStorage? storage}) async =>
      StoredAttachment(hash: contentHash(bytes), fileName: attachmentFileName(contentHash(bytes), extension));
  @override
  Future<Uint8List?> read(String fileName) async => null;
  @override
  bool exists(String fileName) => false;
  @override
  void notify(String message) {}
  @override
  Future<void> open(String name, {String? fileName, Uint8List? bytes}) async {}
  @override
  Future<List<IncomingFile>> pick({required bool imagesOnly}) async => const [];
}

void main() {
  late CanvasController c;

  tearDown(() {
    FileClipboard.read = () async => const [];
    AppFlowyClipboard.mockSetData(null);
  });

  Future<void> frames(WidgetTester t, [int n = 6]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<EditorState> newNote(WidgetTester t, String text) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(_Images());
    c = CanvasController(NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)), modules);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(controller: c, attachments: _Store())),
      ),
    );
    await t.pump();
    final canvas = t.state<PageCanvasState>(find.byType(PageCanvas));
    await t.tapAt(canvas.view!.toScreen(const Offset(100, 100)) + const Offset(0, CommandToolbar.height));
    await frames(t);
    final editor = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
    await editor.insertTextAtCurrentSelection(text);
    await t.pump();
    return editor;
  }

  Future<void> ctrlV(WidgetTester t) async {
    await t.runAsync(() async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyV);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await frames(t, 4);
  }

  String text(EditorState e) => e.document.root.children.first.delta!.toPlainText();

  testWidgets('an image on the clipboard becomes a box beside the note, not inline', (t) async {
    FileClipboard.read = () async => [IncomingFile('Pasted image.png', Uint8List.fromList([1, 2, 3]))];
    final editor = await newNote(t, 'caption');
    final note = c.editingId!;
    await ctrlV(t);
    final image = c.page.nodes.whereType<BoxRecord>().singleWhere((b) => b.typeId == 'test.image');
    final n = c.page.node(note)!.bounds!;
    expect(image.bounds.x, greaterThan(n.x + n.width));
    expect(image.bounds.y, n.y, reason: 'top-aligned with the note');
    expect(text(editor), 'caption', reason: 'nothing pasted inline');
  });

  testWidgets('an image that arrives after the note stopped being edited is dropped', (t) async {
    final gate = Completer<void>();
    FileClipboard.read = () async {
      await gate.future;
      return [IncomingFile('Pasted image.png', Uint8List.fromList([1, 2, 3]))];
    };
    final lines = <String>[];
    final original = linkLog;
    linkLog = lines.add;
    addTearDown(() => linkLog = original);
    // A clipboard with the picture only: its text is read too.
    AppFlowyClipboard.mockSetData(const AppFlowyClipboardData());
    await newNote(t, 'caption');
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyV);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await frames(t);
    // The note's editor goes (no garbage collection in between), then the
    // answer comes.
    c.readOnly = true;
    await frames(t);
    await t.runAsync(() async {
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await frames(t, 4);
    expect(c.page.nodes.whereType<BoxRecord>().where((b) => b.typeId == 'test.image'), isEmpty);
    expect(lines.where((l) => l.startsWith('paste image skipped')), hasLength(1));
  });

  testWidgets('text on the clipboard is pasted into the note as before', (t) async {
    AppFlowyClipboard.mockSetData(const AppFlowyClipboardData(text: ' pasted'));
    final editor = await newNote(t, 'caption');
    await ctrlV(t);
    expect(text(editor), 'caption pasted');
    expect(c.page.nodes.whereType<BoxRecord>().where((b) => b.typeId == 'test.image'), isEmpty);
  });

  testWidgets('a non-image file on the clipboard is pasted as text, not as a box', (t) async {
    FileClipboard.read = () async => [IncomingFile('notes.pdf', Uint8List.fromList([1]))];
    AppFlowyClipboard.mockSetData(const AppFlowyClipboardData(text: '!'));
    final editor = await newNote(t, 'caption');
    await ctrlV(t);
    expect(text(editor), 'caption!');
  });

  // [lines] in the place of the note's one line, with the caret at [offset] of
  // the first.
  Future<EditorState> noteOf(WidgetTester t, List<Node> lines, int offset) async {
    final e = await newNote(t, 'x');
    final line = e.document.root.children.first;
    await e.apply(
      e.transaction
        ..insertNodes([1], lines)
        ..deleteNode(line)
        ..afterSelection = Selection.collapsed(Position(path: [0], offset: offset)),
    );
    await frames(t);
    return e;
  }

  String shape(Node n) {
    final data = {...n.attributes}..removeWhere((k, v) => k == 'delta' || v == null);
    return '${n.type}${data.isEmpty ? '' : ' $data'}: ${n.delta?.toPlainText()}'
        '${n.children.isEmpty ? '' : ' [${n.children.map(shape).join(', ')}]'}';
  }

  List<String> shapes(EditorState e) => e.document.root.children.map(shape).toList();

  final windows = TargetPlatformVariant.only(TargetPlatform.windows);

  for (final (offset, before, last) in [(0, '', 'outer'), (2, 'ou', 'ter'), (5, 'outer', '')]) {
    testWidgets('undoing a paste into a list item brings its sub-items back (caret at $offset)', (t) async {
      final e = await noteOf(t, [
        bulletedListNode(
          delta: Delta()..insert('outer'),
          children: [
            bulletedListNode(
              delta: Delta()..insert('inner one'),
              children: [bulletedListNode(delta: Delta()..insert('deep'))],
            ),
            bulletedListNode(delta: Delta()..insert('inner two')),
          ],
        ),
      ], offset);
      final was = shapes(e);
      AppFlowyClipboard.mockSetData(const AppFlowyClipboardData(text: 'aa\nbb'));
      await ctrlV(t);
      final pasted = shapes(e);
      expect(text(e), '${before}aa');
      expect(pasted.skip(1), [
        'paragraph: bb$last [bulleted_list: inner one [bulleted_list: deep], bulleted_list: inner two]',
      ]);
      final caret = e.selection;
      for (var i = 0; i < 2; i++) {
        e.undoManager.undo();
        await frames(t);
        expect(shapes(e), was);
        e.undoManager.redo();
        await frames(t);
        expect(shapes(e), pasted);
      }
      expect(caret, Selection.collapsed(Position(path: [1], offset: 2)), reason: 'after what was pasted');
    }, variant: windows);
  }

  for (final (line, want) in [
    (bulletedListNode(delta: Delta()..insert('task')), 'bulleted_list'),
    (todoListNode(checked: true, delta: Delta()..insert('task')), 'todo_list {checked: true}'),
    (numberedListNode(delta: Delta()..insert('task')), 'numbered_list'),
    (headingNode(level: 2, delta: Delta()..insert('task')), 'heading {level: 2}'),
    (quoteNode(delta: Delta()..insert('task')), 'quote'),
    (paragraphNode(delta: Delta()..insert('task')), 'paragraph'),
  ]) {
    testWidgets('lines pasted into a ${line.type} leave the first one what it was', (t) async {
      final e = await noteOf(t, [line], 4);
      final was = shapes(e);
      expect(was, ['$want: task']);
      AppFlowyClipboard.mockSetData(const AppFlowyClipboardData(text: ' one\ntwo\nthree'));
      await ctrlV(t);
      expect(shapes(e), ['$want: task one', 'paragraph: two', 'paragraph: three']);
      e.undoManager.undo();
      await frames(t);
      expect(shapes(e), was);
    }, variant: windows);
  }

  // Every other command that puts a line with sub-items in another's place.
  final commands = <String, (int, Future<void> Function(WidgetTester t, EditorState e))>{
    'Enter': (2, (t, e) => e.insertNewLine()),
    '#': (0, (t, e) async => formatSignToHeading.execute(e)),
    '"': (0, (t, e) async => formatDoubleQuoteToQuote.execute(e)),
  };
  commands.forEach((what, command) {
    testWidgets('undoing $what on a line with sub-items brings them back', (t) async {
      final (offset, run) = command;
      final sign = what.length == 1 ? what : '';
      final e = await noteOf(t, [
        paragraphNode(
          delta: Delta()..insert('${sign}outer'),
          children: [
            bulletedListNode(
              delta: Delta()..insert('inner'),
              children: [bulletedListNode(delta: Delta()..insert('deep'))],
            ),
          ],
        ),
      ], sign.length + offset);
      final was = shapes(e);
      await t.runAsync(() async {
        await run(t, e);
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await frames(t);
      final now = shapes(e);
      expect(now, isNot(was));
      expect(now.join(), stringContainsInOrder(['inner', 'deep']));
      for (var i = 0; i < 2; i++) {
        e.undoManager.undo();
        await frames(t);
        expect(shapes(e), was);
        e.undoManager.redo();
        await frames(t);
        expect(shapes(e), now);
      }
    }, variant: windows);
  });
}
