// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Random keys, changes from another device, Undo, Redo and saves, in one or
// several frames, in every editor of plain text. Nothing the user typed or
// another device wrote may go without being in the page (a recorded version
// counts), in the text file, in a notice, or in reach of Redo.
//
// More seeds: --dart-define=TYPED_SEEDS=400. One: --dart-define=TYPED_SEED=7.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

// ignore: depend_on_referenced_packages
import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/math_blocks.dart';
import 'package:noted_box_steward/noted_box_steward.dart';
import 'package:noted_box_template/noted_box_template.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
// ignore: depend_on_referenced_packages
import 'package:re_editor/re_editor.dart';

const int _seeds = int.fromEnvironment('TYPED_SEEDS', defaultValue: 12);
const int _onlySeed = int.fromEnvironment('TYPED_SEED', defaultValue: -1);
const String _onlyKind = String.fromEnvironment('TYPED_KIND');

const _device = 'here';

/// A page folder in memory.
class _Folder extends ChangeNotifier implements PageFolderAttachmentStore {
  final Map<String, Uint8List> files = {};

  @override
  final Directory cacheDirectory = Directory.systemTemp;
  @override
  AttachmentStorage get storage => AttachmentStorage.folder;
  @override
  Listenable get changes => this;

  @override
  Future<StoredAttachment> put(Uint8List bytes, {required String extension, AttachmentStorage? storage}) async {
    final hash = contentHash(bytes);
    final name = attachmentFileName(hash, extension);
    files.putIfAbsent(name, () => bytes);
    return StoredAttachment(hash: hash, fileName: name);
  }

  @override
  Future<StoredAttachment> putInPageFolder(Uint8List bytes, {required String extension, AttachmentStorage? storage}) =>
      put(bytes, extension: extension);

  @override
  Future<Uint8List?> read(String fileName) async => files[fileName];
  @override
  bool exists(String fileName) => files.containsKey(fileName);
  @override
  Future<VerifiedAttachment> readVerified(String fileName, {required int size}) async =>
      VerifiedAttachment(AttachmentState.ok, bytes: files[fileName]);
  @override
  Future<VerifiedAttachment> verify(String fileName, {required int size}) async =>
      const VerifiedAttachment(AttachmentState.ok);
  @override
  Future<VerifiedAttachment> verifyInPageFolder(String fileName, {required int size}) => verify(fileName, size: size);
  @override
  void notify(String message) {}
  @override
  Future<void> open(String name, {String? fileName, Uint8List? bytes}) async {}
  @override
  Future<List<IncomingFile>> pick({required bool imagesOnly}) async => const [];
}

Map<String, Object?> _document(String text) => {
  'document': {
    'type': 'page',
    'children': [
      {
        'type': 'paragraph',
        'data': {
          'delta': [
            {'insert': text},
          ],
        },
      },
    ],
  },
};

final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

enum _Kind { note, ai, equation, code, textFile, altText, label, rules }

/// One box on a page, typed in at random. Every word typed or written is new, so
/// that the page says which are there.
class _Run {
  _Run(this.t, this.kind, int seed) : random = Random(seed * 7919 + kind.index);

  final WidgetTester t;
  final _Kind kind;
  final Random random;
  final _Folder folder = _Folder();
  final List<String> trace = [];
  late final CanvasController c;

  int _words = 0;
  // Words the user typed, and those of them an undo took away since the last
  // edit: a Redo must be able to bring them back.
  final Set<String> typed = {}, undone = {};
  Set<String> here = {};
  // What another device took out of the box: it had seen that.
  final Set<String> takenOut = {};
  // Words the user deleted or pasted over: Undo brings them back, and Redo may take
  // them away again.
  final Set<String> deleted = {};
  // Where the box is: only another device moves it here.
  (double, double) place = (60, 60);
  bool isDialogOpen = false;
  // Whether a frame has shown the last change from another device. Until then all
  // keys are one step, which gives that change back.
  bool isShown = true;

  BoxRecord get live => c.page.node('x')! as BoxRecord;

  BoxCodec<Object?> get codec => c.modules.codecs.codecFor(live.typeId)!;

  Object? data(String text) => switch (kind) {
    _Kind.note => NoteData(_document(text)),
    _Kind.ai => AiBoxData(_document(text)),
    _Kind.equation => NoteData({
      'document': {
        'type': 'page',
        'children': [
          ...(_document('line')['document']! as Map)['children'] as List,
          {
            'type': 'math_equation',
            'data': {'formula': text},
          },
        ],
      },
    }),
    _Kind.code => CodeData(text: text),
    _Kind.textFile => TextFileData(file: _fileOf(text), preview: textFilePreview(text)),
    _Kind.altText => ImageData(ref: _imageRef, width: 1, height: 1, alt: text),
    _Kind.label => const StickyLabelCodec().create().copyWith(text: text),
    _Kind.rules => const StewardBoxCodec().create().withRules(stewardRulesFromText(text)),
  };

  static final AttachmentRef _imageRef = AttachmentRef(
    name: 'a.png',
    size: _png.length,
    hash: contentHash(_png),
    file: attachmentFileName(contentHash(_png), 'png'),
  );

  AttachmentRef _fileOf(String text) {
    final bytes = utf8.encode(text);
    final hash = contentHash(bytes), name = attachmentFileName(hash, 'txt');
    folder.files[name] = bytes;
    return AttachmentRef(name: 'a.txt', size: bytes.length, hash: hash, file: name);
  }

  String word(String by) => '$by${_words++}q';

  // Everything there is to read: the page with its recorded versions, the text
  // files it refers to, the notices and an open dialog.
  Set<String> found() {
    var shown = c.page;
    // With a draft, the box's own file and preview are what the text was before.
    if (kind == _Kind.textFile) {
      final draft = (codec.decode(live.data!.decode(), 1)! as TextFileData).draft;
      if (draft != null) {
        shown = shown.replaceNode(commitBox(live, codec, TextFileData(file: _imageRef, preview: '', draft: draft)));
      }
    }
    final page = writePage(shown);
    final all = StringBuffer(page);
    folder.files.forEach((name, bytes) {
      if (name.endsWith('.txt') && page.contains(name)) all.write(utf8.decode(bytes));
    });
    for (final e in find.byKey(const ValueKey('typed-text-shown')).evaluate()) {
      all.write((e.widget as Text).data);
    }
    if (isDialogOpen) all.write(t.widget<TextField>(_source).controller!.text);
    return {for (final m in RegExp('[uo][0-9]+q').allMatches('$all')) m[0]!};
  }

  static final Finder _source = find.byKey(const ValueKey('math-source'));

  Never fail_(String what, Iterable<String> words) => fail('$what: ${words.join(' ')}\n${trace.join('\n')}');

  void check(String op, {Set<String> mayGo = const {}}) {
    final now = found();
    trace.add('$op -> ${now.join(' ')}');
    final gone = here.difference(now).difference(takenOut).difference(mayGo);
    if (gone.isNotEmpty) fail_('$op lost', gone);
    here = now;
    undone.removeAll(now);
    expect((live.bounds.x, live.bounds.y), place, reason: '$op moved it\n${trace.join('\n')}');
  }

  Future<void> open() async {
    folder.files[_imageRef.file!] = _png;
    c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)),
      ModuleRegistry()
        ..register(const NoteModule(), alwaysOn: true, isDefault: true)
        ..register(AiModule(access: NoAiBoxAccess()))
        ..register(const CodeModule())
        ..register(TextFileModule(draftOwner: () => _device))
        ..register(const ImageModule())
        ..register(const StickyLabelModule())
        ..register(const StewardBoxModule()),
      deviceName: _device,
    );
    final codec = c.modules.codecs.codecFor(switch (kind) {
      _Kind.note || _Kind.equation => const NoteCodec().typeId,
      _Kind.ai => const AiCodec().typeId,
      _Kind.code => CodeCodec.id,
      _Kind.textFile => TextFileCodec.id,
      _Kind.altText => ImageCodec.id,
      _Kind.label => StickyLabelCodec.id,
      _Kind.rules => const StewardBoxCodec().typeId,
    })!;
    c.applyExternal(
      c.page.insertNode(commitBox(createBox(codec, const Bounds(60, 60, 500, 300)), codec, data('start')).withId('x')),
      save: false,
    );
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(controller: c, attachments: folder)),
      ),
    );
    await frames(4);
    await focus();
    here = found();
  }

  Future<void> focus() async {
    await t.tap(switch (kind) {
      _Kind.note || _Kind.ai => find.byType(AppFlowyEditor).evaluate().isEmpty
          ? find.textContaining('start', findRichText: true).last
          : find.byType(AppFlowyEditor),
      _Kind.equation => find.textContaining('line', findRichText: true).last,
      _Kind.code || _Kind.textFile => find.byType(CodeEditor),
      _Kind.altText || _Kind.label || _Kind.rules => _field,
    });
    await frames(4);
  }

  Finder get _field => find.byKey(
    ValueKey(switch (kind) {
      _Kind.label => 'sticky-label-field',
      _Kind.rules => 'steward-rules',
      _ => 'image-alt-text',
    }),
  );

  // The text file's editor goes while another file is read.
  bool get isFocused =>
      kind != _Kind.textFile ||
      (find.byType(CodeEditor).evaluate().isNotEmpty &&
          t.widget<CodeEditor>(find.byType(CodeEditor)).focusNode!.hasFocus);

  Future<void> frames(int count) async {
    for (var i = 0; i < count; i++) {
      if (kind == _Kind.textFile || kind == _Kind.altText) {
        await t.runAsync(() => Future<void>.delayed(Duration.zero));
      }
      await t.pump(const Duration(milliseconds: 40));
      isShown = true;
    }
  }

  EditorState get editor => t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;

  Future<void> type() async {
    if (!isFocused) {
      while (find.byType(CodeEditor).evaluate().isEmpty) {
        await frames(1);
      }
      await focus();
    }
    final w = word('u');
    typed.add(w);
    switch (kind) {
      case _Kind.note || _Kind.ai:
        final node = editor.document.root.children.first;
        final at = node.delta!.length;
        final change = editor.transaction..insertText(node, at, ' $w');
        change.afterSelection = Selection.collapsed(Position(path: node.path, offset: at + w.length + 1));
        await editor.apply(change);
      case _Kind.equation:
        if (!isDialogOpen) {
          final node = editor.document.root.children.where((n) => n.type == 'math_equation').firstOrNull;
          if (node == null) return;
          unawaited(editMathBlock(t.element(find.byType(AppFlowyEditor)), editor, node));
          await frames(6);
          isDialogOpen = true;
        }
        final field = t.widget<TextField>(_source).controller!;
        await t.enterText(_source, '${field.text} $w');
      case _Kind.code || _Kind.textFile:
        final field = t.widget<CodeEditor>(find.byType(CodeEditor)).controller!;
        field
          ..moveCursorToPageEnd()
          ..replaceSelection(' $w');
      case _Kind.altText || _Kind.label || _Kind.rules:
        final field = t.widget<TextField>(_field).controller!;
        t.testTextInput.enterText('${field.text} $w');
    }
    // What was undone is given up by typing on, as in every editor.
    undone.clear();
    check('type $w');
    if (!here.contains(w)) fail_('typed and nowhere', [w]);
  }

  // The last word the user typed, if it is the last thing in the editor.
  RegExpMatch? _last(String text) => RegExp(r' u[0-9]+q$').firstMatch(text);

  // Marks the last word as a phone's keyboard does when it is tapped.
  Future<void> mark() async {
    final value = t.widget<TextField>(_field).controller!.value;
    final last = _last(value.text);
    if (last == null) return;
    t.testTextInput.updateEditingValue(
      value.copyWith(
        selection: TextSelection.collapsed(offset: last.end),
        composing: TextRange(start: last.start + 1, end: last.end),
      ),
    );
    check('a tap marks${last[0]}');
  }

  // Deletes the last word, or pastes a new one over it.
  Future<void> replace({required bool paste}) async {
    if (!isFocused || isDialogOpen || kind == _Kind.equation) return;
    final String text;
    switch (kind) {
      case _Kind.note || _Kind.ai:
        text = editor.document.root.children.first.delta!.toPlainText();
      case _Kind.code || _Kind.textFile:
        text = t.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text;
      default:
        text = t.widget<TextField>(_field).controller!.text;
    }
    final last = _last(text);
    if (last == null) return;
    final old = last[0]!.trim();
    final w = paste ? word('u') : null;
    if (w != null) typed.add(w);
    switch (kind) {
      case _Kind.note || _Kind.ai:
        final node = editor.document.root.children.first;
        await editor.apply(editor.transaction..replaceText(node, last.start, last[0]!.length, w == null ? '' : ' $w'));
      case _Kind.code || _Kind.textFile:
        final field = t.widget<CodeEditor>(find.byType(CodeEditor)).controller!..moveCursorToPageEnd();
        final end = field.selection.extentOffset, line = field.selection.extentIndex;
        field
          ..selection = CodeLineSelection(baseIndex: line, baseOffset: end - last[0]!.length, extentIndex: line, extentOffset: end)
          ..replaceSelection(w == null ? '' : ' $w');
      default:
        t.testTextInput.enterText('${text.substring(0, last.start)}${w == null ? '' : ' $w'}');
    }
    undone.clear();
    deleted.add(old);
    check(w == null ? 'delete $old' : 'paste $w over $old', mayGo: {old});
    if (w != null && !here.contains(w)) fail_('pasted and nowhere', [w]);
    // A field's own history: what was just taken out comes back.
    if (isShown && {_Kind.altText, _Kind.label, _Kind.rules}.contains(kind) && random.nextBool()) {
      await history(redo: false);
      if (!here.contains(old)) fail_('deleted, and Undo doesn\'t bring it back', [old]);
    }
  }

  void outside() {
    final w = word('o');
    final now = live;
    final String what;
    final before = _wordsOf(now);
    BoxRecord next;
    switch (random.nextInt(4)) {
      case 0:
        what = 'moves it';
        next = now.withBounds(Bounds(now.bounds.x + 10, now.bounds.y + 10, now.bounds.width, now.bounds.height));
      case 1:
        what = 'moves it and records $w';
        final other = commitBox(now.withoutConflicts(), codec, data(w), device: 'there');
        next = now
            .withConflict(BoxConflict.other(node: other.toRaw(), at: 5, device: 'there'))
            .withBounds(Bounds(now.bounds.x, now.bounds.y + 10, now.bounds.width, now.bounds.height));
      case 2:
        what = 'adds $w';
        next = commitBox(now, codec, data([...before, w].join(' ')), device: 'there');
      default:
        what = 'writes $w';
        next = commitBox(now, codec, data(w), device: 'there');
    }
    c.applyExternal(c.page.replaceNode(next), save: false);
    isShown = false;
    // An undone step can't be redone over it (0204).
    undone.clear();
    place = (next.bounds.x, next.bounds.y);
    takenOut.addAll(before.toSet().difference(_wordsOf(next).toSet()));
    check('another device $what');
  }

  // The words in the box itself, without the recorded versions.
  List<String> _wordsOf(BoxRecord box) {
    final raw = box.data!.text;
    final file = kind == _Kind.textFile ? folder.files[(codec.decode(box.data!.decode(), 1)! as TextFileData).file.file] : null;
    return {
      for (final m in RegExp('[uo][0-9]+q').allMatches('$raw ${file == null ? '' : utf8.decode(file)}')) m[0]!,
    }.toList();
  }

  Future<void> history({required bool redo}) async {
    if (isDialogOpen) return;
    final before = here;
    if (!isFocused) {
      redo ? c.redo() : c.undo(); // the page's shortcut
      return _afterHistory(before, redo: redo);
    }
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (redo) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    if (redo) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    _afterHistory(before, redo: redo);
  }

  void _afterHistory(Set<String> before, {required bool redo}) {
    check(redo ? 'Redo' : 'Undo', mayGo: redo ? deleted : typed);
    if (!redo) undone.addAll(before.difference(here).difference(takenOut));
  }

  Future<void> closeDialog() async {
    if (!isDialogOpen) return;
    await t.tap(find.text('Done'));
    isDialogOpen = false;
    await frames(8);
    if (_source.evaluate().isNotEmpty) isDialogOpen = true; // refused: the text stays in it
    check('Done');
  }

  Future<void> step() async {
    switch (random.nextInt(21)) {
      case < 6:
        await type();
      case < 10:
        outside();
      case < 13:
        final before = here;
        await history(redo: false);
        // What it took away comes back at once.
        final want = before.difference(here).difference(takenOut);
        if (want.isNotEmpty && random.nextBool()) {
          await history(redo: true);
          want.removeAll(here);
          if (want.isNotEmpty) fail_('Redo right after Undo doesn\'t bring it back', want);
        }
      case < 15:
        await history(redo: true);
      case 15:
        c.commitOpenEditors();
        check('save');
        if (kind == _Kind.textFile) {
          await frames(3);
          check('the file is written');
        }
      case 16:
        await closeDialog();
      case 17:
        await t.pump(const Duration(seconds: 1));
        isShown = true;
        check('a second');
      case 18:
        await replace(paste: random.nextBool());
      case 19:
        if ({_Kind.altText, _Kind.label, _Kind.rules}.contains(kind)) await mark();
        if (random.nextBool()) await replace(paste: random.nextBool());
      default:
        await frames(1 + random.nextInt(3));
        check('frames');
    }
  }

  Future<void> run() async {
    await open();
    for (var i = 4 + random.nextInt(12); i > 0; i--) {
      await step();
    }
    await frames(6);
    check('the end');
    await closeDialog();
    // Everything undone is in reach of Redo.
    final want = {...undone};
    for (var i = 0; i < 20 && want.isNotEmpty; i++) {
      await history(redo: true);
      await frames(4);
      check('frames');
      want.removeAll(here);
    }
    if (want.isNotEmpty) fail_('undone, and Redo doesn\'t bring it back', want);
    expect(t.takeException(), isNull);
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
    c.dispose();
  }
}

void main() {
  for (final kind in _Kind.values) {
    if (_onlyKind.isNotEmpty && _onlyKind != kind.name) continue;
    for (var seed = 0; seed < _seeds; seed++) {
      if (_onlySeed >= 0 && seed != _onlySeed) continue;
      testWidgets('${kind.name}, seed $seed', (t) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        t.view.physicalSize = const Size(1200, 900);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        try {
          await _Run(t, kind, seed).run();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  }
}
