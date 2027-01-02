// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Every way a page or a box leaves Noted, while something is still typed: the
// export of a box in each of its formats, the binder .zip, Copy page text and
// Save a copy elsewhere. What was typed is in it, or the user is told first.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/binder_zip/binder_zip_flow.dart';
import 'package:noted/src/export/export_flow.dart';
import 'package:noted/src/export/export_write.dart';
import 'package:noted/src/import/import_limits.dart';
import 'package:noted/src/import/zip_reader.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_box_view.dart';
import 'package:noted_box_plan/src/ui/plan_controls.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_box_template/noted_box_template.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/shell_world.dart';

final Uint8List _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==');

const _cellKey = ValueKey('sheet-cell-editor');

final Map<String, Object?> _plan = {
  'v': 1,
  'units': 'metric',
  'scaled': true,
  'walls': [
    for (final (id, a, b) in [('s', [0, 0], [4, 0]), ('e', [4, 0], [4, 3]), ('n', [4, 3], [0, 3]), ('w', [0, 3], [0, 0])]) {'id': id, 'a': a, 'b': b},
  ],
};

BoxRecord _box(BoxCodec<Object?> codec, Object? json, Bounds at) {
  final box = createBox(codec, at).withId('b');
  return json == null ? box : commitBox(box, codec, codec.decode(json, codec.dataVersion));
}

/// An editor of a box: [box] holds it and [type] opens it, if it is not open, and
/// leaves [text] in it as typed, with the last characters still composed when
/// [ime]. [shows]: the exports that hold a text as it is.
class _Editor {
  const _Editor(this.name, this.box, this.type, {this.shows = const {}, this.inPageText = true});

  final String name;
  final BoxRecord Function() box;
  final Future<void> Function(WidgetTester t, ShellWorld w, String text, bool ime) type;
  final Set<String> shows;

  /// Whether Copy page text has it at all.
  final bool inPageText;
}

Future<void> _into(WidgetTester t, Finder field, String text, bool ime) async {
  await t.showKeyboard(field);
  await t.pump();
  t.testTextInput.updateEditingValue(
    TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
      composing: ime ? TextRange(start: text.length - 3, end: text.length) : TextRange.empty,
    ),
  );
  await t.pump();
}

final _editors = <_Editor>[
  _Editor('a note', () => shellNote('b', 'old'), (t, w, text, ime) async {
    if (noteEditorFinder.evaluate().isEmpty) await w.editNote(t, 'b');
    final now = t.testTextInput.editingState!;
    final all = '${now['text']}$text';
    t.testTextInput.updateEditingValue(
      TextEditingValue(
        text: all,
        selection: TextSelection.collapsed(offset: all.length),
        composing: ime ? TextRange(start: all.length - 3, end: all.length) : TextRange.empty,
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
  }, shows: {'text', 'markdown', 'html'}),
  _Editor('a sheet cell', () => _box(const SheetCodec(), null, const Bounds(60, 60, 640, 360)), (t, w, text, ime) async {
    if (find.byKey(_cellKey).evaluate().isEmpty) {
      await t.tapAt(t.getTopLeft(find.byKey(const ValueKey('sheet-grid'))) + const Offset(120, 60), kind: PointerDeviceKind.mouse);
      await t.pump(const Duration(milliseconds: 400));
      await t.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'a');
      await t.pump();
      await t.pump();
    }
    await _into(t, find.byKey(_cellKey), text, ime);
  }, shows: {'csv'}),
  _Editor('a sheet name', () => _box(const SheetCodec(), null, const Bounds(60, 60, 640, 360)), (t, w, text, ime) async {
    final field = find.byKey(const ValueKey('sheet-name-field'));
    if (field.evaluate().isEmpty) {
      await t.tapAt(t.getTopLeft(find.byKey(const ValueKey('sheet-grid'))) + const Offset(120, 60), kind: PointerDeviceKind.mouse);
      await t.pump(const Duration(milliseconds: 400));
      w.canvas(t).commands['noted.sheet.renameSheet']!.run();
      await t.pump();
      await t.pump();
    }
    await _into(t, field, text, ime);
  }, inPageText: false),
  _Editor('a code box', () => _box(const CodeCodec(), null, const Bounds(60, 60, 480, 240)), (t, w, text, ime) async {
    // The app has no dependency on the editor's package.
    final dynamic editor = t.widget(find.byWidgetPredicate((e) => '${e.runtimeType}' == 'CodeEditor'));
    // ignore: avoid_dynamic_calls
    editor.controller.text = text;
    await t.pump();
  }, shows: {'text'}),
  _Editor('the alt text of an image', () {
    final ref = AttachmentRef(name: 'dot.png', size: _png.length, hash: contentHash(_png)).embedded(_png);
    return _box(const ImageCodec(), const ImageCodec().encode(ImageData(ref: ref, width: 1, height: 1)), const Bounds(60, 60, 240, 200));
  }, (t, w, text, ime) async {
    await _into(t, find.byKey(const ValueKey('image-alt-text')), text, ime);
  }),
  _Editor('a room name', () => _box(const PlanCodec(), _plan, const Bounds(60, 60, 480, 360)), (t, w, text, ime) async {
    if (w.nb.current!.focusViewId != 'b') {
      expect(w.nb.current!.enterFocusView('b'), isTrue);
      await w.settle(t);
    }
    final PlanBoxViewState view = t.state(find.byType(PlanBoxView));
    if (view.plan!.text == null) {
      view.plan!.nameRoomAt(const PlanPoint(2, 1.5));
      await w.settle(t);
    }
    await _into(t, find.byKey(planTextKey), text, ime);
  }),
  _Editor('a sticky label', () => _box(const StickyLabelCodec(), null, const Bounds(60, 60, 240, 160)), (t, w, text, ime) async {
    await _into(t, find.byKey(const ValueKey('sticky-label-field')), text, ime);
  }, shows: {'text'}),
  _Editor('an item of a flow', () => _flow(), (t, w, text, ime) async {
    if (find.byKey(flowCellEditorKey).evaluate().isEmpty) {
      final at = t.getCenter(find.byKey(const ValueKey('flow-cell-a-title')));
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 50));
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 400));
    }
    await _into(t, find.byKey(flowCellEditorKey), text, ime);
  }, shows: {'csv', 'json', 'text'}),
];

BoxRecord _flow() {
  const codec = FlowCodec();
  final box = createBox(codec, const Bounds(20, 20, 1000, 400)).withId('b');
  final r = applyFlowOps(codec.decode(box.data!.decode(), 1), [
    FlowWireOp.addItem({'id': 'a', 'title': 'Design', 'start': '2026-12-01', 'end': '2026-12-05'}),
  ]);
  return commitBox(box, codec, (r as FlowOpsApplied).data);
}

void main() {
  late Directory out;
  late List<String> notices;
  String? copied;
  late String? Function() picked;
  var clipboardFails = false;
  var format = ExportFormat.png;
  var offered = const <ExportFormat>[];

  setUp(() {
    out = Directory.systemTemp.createTempSync('noted_typed_out');
    notices = [];
    copied = null;
    picked = () => '${out.path}${Platform.pathSeparator}copy';
    clipboardFails = false;
    offered = const [];
    final (picker, save, zipSave) = (exportFormatPicker, exportSavePicker, binderZipSavePicker);
    exportFormatPicker = (_, _, formats) async {
      offered = formats;
      return format;
    };
    exportSavePicker = (name, format) async => '${out.path}${Platform.pathSeparator}${notices.length} $name';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData' && clipboardFails) throw PlatformException(code: 'busy');
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() async {
      exportFormatPicker = picker;
      exportSavePicker = save;
      binderZipSavePicker = zipSave;
      await deleteTestFolder(out);
    });
  });

  Future<ShellWorld> open(WidgetTester t, BoxRecord? box) async {
    final w = await ShellWorld.open(t, size: const Size(1440, 900), pickFolder: () async => picked());
    w.nb.modules.setEnabled(StickyLabelCodec.id, true);
    final sub = w.nb.attachmentNotices.listen(notices.add);
    addTearDown(sub.cancel);
    if (box != null) {
      w.nb.current!.insertBox(box);
      w.nb.current!.select(box.id);
      await w.settle(t);
    }
    return w;
  }

  Future<void> until(WidgetTester t, bool Function() done) async {
    final going = inRealTime();
    while (!done() && going()) {
      await t.pump(const Duration(milliseconds: 50));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    if (!done()) fail('waited too long');
  }

  // The bytes of the export, or null when none was made. The notices say why.
  Future<List<int>?> export(WidgetTester t, ShellWorld w, ExportFormat as) async {
    format = as;
    w.nb.current!.select('b');
    final said = notices.length;
    w.canvas(t).commands[CanvasCommands.exportBox]!.run();
    await until(t, () => notices.length > said);
    final files = out.listSync().whereType<File>().where((f) => f.uri.pathSegments.last.startsWith('$said '));
    return files.isEmpty ? null : files.single.readAsBytesSync();
  }

  Future<List<ExportFormat>> formatsOf(WidgetTester t, ShellWorld w) async {
    final id = w.nb.current!.selectedId!;
    final check = await t.runAsync(() => checkBoxForExport(w.canvas(t).captureExportTarget(), id));
    offered = (check! as ExportReady).formats;
    return offered;
  }

  String page(File zip, String id) {
    final r = ZipReader(zip.readAsBytesSync(), ImportLimits.desktop);
    return utf8.decode(r.read(r.names.singleWhere((n) => n.endsWith('$id.canvas')))!);
  }

  Future<String?> saveZip(ShellWorld w, BinderSection binder, File zip) {
    binderZipSavePicker = (_) async => zip.path;
    return saveBinderZip(
      w.nb,
      w.nb.binders.singleWhere((b) => b.path == binder.path),
      roots: () => const [],
      writer: ExportWriter(askReplace: (_) async => true, askPutBack: (_, _) async => false),
    );
  }

  for (final e in _editors) {
    for (final ime in [false, true]) {
      final how = '${e.name}${ime ? ', the last of it still composed' : ''}';
      testWidgets('typed in $how: in every export format, as after the editor is left', (t) async {
        final w = await open(t, e.box());
        final formats = await formatsOf(t, w);
        for (final (i, f) in formats.indexed) {
          final text = 'Typed$i';
          await e.type(t, w, text, ime);
          final during = await export(t, w, f);
          w.nb.current!.commitOpenEditors();
          FocusManager.instance.primaryFocus?.unfocus();
          await w.settle(t);
          final after = await export(t, w, f);
          // A zip has the time of its making.
          if (f.id != ExportFormat.xlsx.id) expect(during, after, reason: '${f.id}: the typed text is not in it');
          if (e.shows.contains(f.id)) expect(utf8.decode(during!), contains(text), reason: f.id);
        }
        await w.close(t);
      });

      testWidgets('typed in $how: in Copy page text, Save a copy and the .zip', (t) async {
        final w = await open(t, null);
        final binder = await w.addBinderWithPage(t, 'Work', open: true);
        await w.settle(t);
        w.nb.current!.insertBox(e.box());
        w.nb.current!.select('b');
        await w.settle(t);
        final id = w.nb.currentId!;

        await e.type(t, w, 'Copied', ime);
        await t.runAsync(w.nb.copyPageText);
        if (e.inPageText) expect(copied, contains('Copied'));
        await w.settle(t);

        await e.type(t, w, 'Elsewhere', ime);
        final to = Directory('${out.path}${Platform.pathSeparator}copy')..createSync();
        await w.run(t, w.nb.saveCopyElsewhere);
        expect(to.listSync().whereType<File>().single.readAsStringSync(), contains('Elsewhere'));
        await w.settle(t);

        await e.type(t, w, 'Zipped', ime);
        final zip = File('${out.path}${Platform.pathSeparator}Work.zip');
        await w.run(t, () => saveZip(w, binder, zip));
        expect(page(zip, id), contains('Zipped'));
        await w.close(t);
      });
    }
  }

  final title = find.byKey(const ValueKey('page-title-field'));

  for (final ime in [false, true]) {
    testWidgets('typed in the page title${ime ? ', the last of it still composed' : ''}: in the name of an export, Copy page text, Save a copy and the .zip', (t) async {
      final w = await open(t, null);
      final binder = await w.addBinderWithPage(t, 'Work', open: true);
      await w.settle(t);
      w.nb.current!.insertBox(shellNote('b', 'text'));
      await w.settle(t);
      final id = w.nb.currentId!;

      await _into(t, title, 'Exported', ime);
      expect(await export(t, w, ExportFormat.text), isNotNull);
      expect(out.listSync().whereType<File>().single.path, contains('Exported'));
      expect(t.widget<TextField>(title).focusNode!.hasFocus, isTrue, reason: 'it stays open');

      await _into(t, title, 'Copied', ime);
      await t.runAsync(w.nb.copyPageText);
      expect(copied, startsWith('Copied'));

      await _into(t, title, 'Elsewhere', ime);
      final to = Directory('${out.path}${Platform.pathSeparator}copy')..createSync();
      await w.run(t, w.nb.saveCopyElsewhere);
      expect(to.listSync().whereType<File>().single.readAsStringSync(), contains('Elsewhere'));

      await _into(t, title, 'Zipped', ime);
      final zip = File('${out.path}${Platform.pathSeparator}Work.zip');
      await w.run(t, () => saveZip(w, binder, zip));
      expect(page(zip, id), contains('Zipped'));
      await w.close(t);
    });
  }

  testWidgets('a title that was not typed in never takes back a rename made elsewhere', (t) async {
    final w = await open(t, shellNote('b', 'text'));
    await t.showKeyboard(title);
    await w.run(t, () => w.nb.rename(w.first, 'Renamed'));
    expect(w.nb.commitTyped(), isTrue);
    expect(w.nb.current!.page.meta.title, 'Renamed');
    await w.close(t);
  });

  testWidgets('typed in an equation: in the export', (t) async {
    final w = await open(t, shellNote('b', 'text'));
    await w.editNote(t, 'b');
    w.canvas(t).commands[NoteCommands.insertEquation]!.run();
    await w.settle(t);
    await _into(t, find.byKey(const ValueKey('math-source')), 'x^2+7', false);
    expect(utf8.decode((await export(t, w, ExportFormat.markdown))!), contains('x^2+7'));
    await w.close(t);
  });

  testWidgets('typed while the save dialog is open: in the export, or said', (t) async {
    final cell = _editors.singleWhere((e) => e.name == 'a sheet cell');
    final w = await open(t, cell.box());
    final save = exportSavePicker;
    // Exports as [as]; [type] runs while the save dialog is open.
    Future<List<int>?> during(ExportFormat as, Future<void> Function() type) async {
      final asked = Completer<void>(), answer = Completer<void>();
      exportSavePicker = (name, format) async {
        asked.complete();
        await answer.future;
        return save(name, format);
      };
      format = as;
      w.nb.current!.select('b');
      final said = notices.length;
      w.canvas(t).commands[CanvasCommands.exportBox]!.run();
      await until(t, () => asked.isCompleted);
      await type();
      answer.complete();
      await until(t, () => notices.length > said);
      final files = out.listSync().whereType<File>().where((f) => f.uri.pathSegments.last.startsWith('$said '));
      return files.isEmpty ? null : files.single.readAsBytesSync();
    }

    final csv = (await formatsOf(t, w)).singleWhere((f) => f.id == 'csv');
    expect(utf8.decode((await during(csv, () => cell.type(t, w, 'Meanwhile', false)))!), contains('Meanwhile'));
    final refused = await during(ExportFormat.png, () async => w.nb.current!.addEditorCommit(() => throw StateError('no'), boxId: 'b'));
    expect(refused, isNull);
    expect(notices.last, Notebook.typedRefusedMessage);
    await w.close(t);
  });

  // Each leaves something typed that the box doesn't take.
  final refused = <String, (BoxRecord Function(), Future<void> Function(WidgetTester t, ShellWorld w))>{
    'an editor that keeps its text': (() => shellNote('b', 'text'), (t, w) async {
      void commit() {}
      w.nb.current!.addEditorCommit(commit, boxId: 'b');
      final c = w.nb.current!;
      addTearDown(() => c.removeEditorCommit(commit));
    }),
    'a commit that throws': (() => shellNote('b', 'text'), (t, w) async {
      w.nb.current!.addEditorCommit(() => throw StateError('no'), boxId: 'b');
    }),
    'a flow cell, which closes': (_flow, (t, w) async {
      final at = t.getCenter(find.byKey(const ValueKey('flow-cell-a-progress')));
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 50));
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 400));
      await _into(t, find.byKey(flowCellEditorKey), 'half', false);
    }),
  };

  // The text that a copy is without is said once there is a copy.
  final noCopy = <String, void Function()>{
    'the folder picker is cancelled': () => picked = () => null,
    'the folder can not be made': () {
      final file = File('${out.path}${Platform.pathSeparator}file')..writeAsStringSync('');
      picked = () => '${file.path}${Platform.pathSeparator}copy';
    },
  };
  for (final MapEntry(key: why, value: arrange) in noCopy.entries) {
    testWidgets('refused, and $why: nothing is said about a copy', (t) async {
      final w = await open(t, shellNote('b', 'text'));
      final c = w.nb.current!;
      void commit() {}
      c.addEditorCommit(commit, boxId: 'b');
      addTearDown(() => c.removeEditorCommit(commit));
      arrange();
      // Cancelled: an empty answer. Not written: why.
      String? said;
      await w.run(t, () async => said = await w.nb.saveCopyElsewhere().catchError((Object e) => (e as NotebookException).message));
      await t.pump();
      expect(said, anyOf(isEmpty, startsWith("Couldn't save the copy")));
      expect(notices, isEmpty);
      await w.close(t);
    });
  }

  testWidgets('refused, and the clipboard fails: nothing is said about a copy', (t) async {
    final w = await open(t, shellNote('b', 'text'));
    final c = w.nb.current!;
    void commit() {}
    c.addEditorCommit(commit, boxId: 'b');
    addTearDown(() => c.removeEditorCommit(commit));
    clipboardFails = true;
    await t.runAsync(() => expectLater(w.nb.copyPageText(), throwsA(isA<PlatformException>())));
    await t.pump();
    expect(notices, isEmpty);
    await w.close(t);
  });

  for (final MapEntry(key: name, value: (box, type)) in refused.entries) {
    testWidgets('refused, $name: an export says so before its dialogs, and writes nothing', (t) async {
      final w = await open(t, box());
      await type(t, w);
      expect(await export(t, w, ExportFormat.png), isNull);
      expect(notices, [Notebook.typedRefusedMessage]);
      expect(offered, isEmpty, reason: 'no dialog came first');
      await w.close(t);
    });

    testWidgets('refused, $name: the .zip of its binder is not written; one of another binder is', (t) async {
      final w = await open(t, null);
      final other = await w.addBinderWithPage(t, 'Other', open: false);
      final binder = await w.addBinderWithPage(t, 'Work', open: true);
      await w.settle(t);
      w.nb.current!.insertBox(box());
      await w.settle(t);
      await type(t, w);
      final zip = File('${out.path}${Platform.pathSeparator}Work.zip');
      String? said;
      await w.run(t, () async => said = await saveZip(w, binder, zip));
      expect(said, Notebook.typedRefusedMessage);
      expect(zip.existsSync(), isFalse);
      await w.run(t, () async => said = await saveZip(w, other, File('${out.path}${Platform.pathSeparator}Other.zip')));
      expect(said, 'Saved Other.zip.');
      await w.close(t);
    });

    testWidgets('refused, $name: Copy page text and Save a copy go on, and say what is missing', (t) async {
      final w = await open(t, box());
      await type(t, w);
      await t.runAsync(w.nb.copyPageText);
      await t.pump();
      expect(copied, startsWith('Alpha'));
      expect(notices, [Notebook.typedNotInCopyMessage]);
      await w.settle(t);
      notices.clear();
      if (name.startsWith('a flow')) await type(t, w);
      final to = Directory('${out.path}${Platform.pathSeparator}copy')..createSync();
      await w.run(t, w.nb.saveCopyElsewhere);
      expect(notices, [Notebook.typedNotInCopyMessage]);
      expect(to.listSync().whereType<File>(), hasLength(1));
      await w.close(t);
    });
  }
}
