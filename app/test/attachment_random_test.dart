// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Random sequences over one page with two attachments: any page file, two to
// four kept entries (each box embedded, in the folder, damaged or deleted in
// each version), folder files that are right, wrong or missing, then restarts,
// edits, types switched off and on, and a folder that stops answering. Then the
// app crashes at some moment of a keep, three times.
//
// What must hold after every step: a file that something still refers to, and
// that was somewhere, still is; an edit the user made stays. At the end: the
// page can be edited, and another start changes no file.
//
// A few fixed seeds run by default. More, from a seed up to another:
//   flutter test test/attachment_random_test.dart --dart-define=ATTACHMENT_SEEDS=1000-1200
// A failure names its seed and its steps; ATTACHMENT_LOG=true prints each state.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_core/noted_core.dart';

import 'support/io_trace.dart' show IoTrace, TracingFile;
import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/trouble_world.dart' show FailStore, accessDenied, untilStopped;

const String _range = String.fromEnvironment('ATTACHMENT_SEEDS');
const bool _log = bool.fromEnvironment('ATTACHMENT_LOG');
// Each but the last two failed before the fixes it was written with.
const List<int> _fixed = [0, 5, 26, 30, 38, 57, 59, 74, 1117, 1163];

void main() {
  final [from, to] = _range.isEmpty ? [0, 0] : [for (final s in _range.split('-')) int.parse(s)];
  for (final seed in _range.isEmpty ? _fixed : [for (var i = from; i < to; i++) i]) {
    test('seed $seed', () async {
      final root = await Directory.systemTemp.createTemp('noted_attachment_random');
      final io = _SlowFolder();
      final run = _Run(root, Random(seed), io);
      try {
        await IOOverrides.runWithIOOverrides(run.go, io);
      } on _Broken catch (e) {
        fail('$e\n  steps: ${run.steps.join('; ')}');
      } finally {
        io.slow = false;
        await run.close();
        await deleteTestFolder(root);
      }
    }, timeout: const Timeout(Duration(minutes: 2)));
  }
}

class _Broken implements Exception {
  _Broken(this.what);
  final String what;
  @override
  String toString() => what;
}

/// One attachment: its box, its bytes and the name of its folder file.
class _Attached {
  _Attached(this.type, String text, String ext, this.at) : bytes = utf8.encode(text), id = 'box-$text'.replaceAll(' ', '-') {
    hash = contentHash(bytes);
    file = '$hash.$ext';
  }
  final String type;
  final String id;
  final Uint8List bytes;
  final double at;
  late final String hash;
  late final String file;

  /// [form]: e embedded, f in the folder, d damaged (it names the folder's file
  /// and holds data that is none).
  BoxRecord box(String form) {
    final ref = {
      'name': file,
      'size': bytes.length,
      'hash': hash,
      if (form != 'e') 'file': file,
      if (form != 'f') 'data': form == 'e' ? base64Encode(bytes) : 'no file',
    };
    final plan = type == PlanCodec().typeId;
    final data = plan
        ? {
            ...PlanCodec().encode(PlanData.empty())! as Map<String, Object?>,
            'image': {
              'file': ref,
              'width': 3,
              'height': 2,
              'at': [0, 0],
              'metersPerPixel': 1,
            },
          }
        : {'file': ref};
    return BoxRecord.create(
      id: id,
      typeId: type,
      dataVersion: 1,
      bounds: Bounds(10, at, 200, 80),
      data: RawJson.encode(data),
      snapshotText: '[$file]',
      rev: newId(),
    );
  }

  /// The form of this box on [p]: as in [box], or x, deleted.
  String on(NotedPage p) {
    final n = p.node(id);
    if (n is! BoxRecord) return 'x';
    var data = n.data!.decode()! as Map;
    if (data['image'] case final Map<Object?, Object?> i) data = i;
    final ref = data['file'] as Map;
    final form = ref['data'] == null ? 'f' : (ref['data'] == 'no file' ? 'd' : 'e');
    return n.conflicts.isEmpty ? form : '$form+${n.conflicts.length}';
  }
}

class _Run {
  _Run(this.root, this.r, this.io)
    : pages = Directory('${root.path}/pages')..createSync(),
      rec = Directory('${root.path}/rec'),
      both = [
        _Attached(FileCodec.id, 'the first file', 'txt', 10),
        r.nextBool() ? _Attached(FileCodec.id, 'the second file', 'txt', 200) : _Attached(PlanCodec().typeId, 'the picture of a plan', 'png', 200),
      ];

  final Directory root, pages, rec;
  final Random r;
  final _SlowFolder io;
  final List<_Attached> both;
  final List<String> steps = [];
  static const page = 'page-1';

  Notebook? nb;
  late final FailStore store = FailStore(pages);
  String? title;
  final Set<_Attached> deleted = {};
  Set<_Attached> had = {};

  File get pageFile => File('${pages.path}/$page.canvas');
  File asset(_Attached a) => File('${pages.path}/$page.assets/${a.file}');
  List<File> get entries => rec.existsSync() ? (rec.listSync().whereType<File>().toList()..sort((a, b) => a.path.compareTo(b.path))) : [];

  // The folder file is there and right.
  bool inFolder(_Attached a) => asset(a).existsSync() && contentHash(asset(a).readAsBytesSync()) == a.hash;

  bool somewhere(_Attached a) =>
      inFolder(a) ||
      root.listSync(recursive: true).whereType<File>().any(
        (f) => !f.path.contains(RegExp(r'[/\\]cache[/\\]')) && !f.path.contains('.assets') && utf8.decode(f.readAsBytesSync(), allowMalformed: true).contains(base64Encode(a.bytes)),
      );

  // By the page, or by a kept entry that is still to land in it. A kept copy
  // (its page is its own base) lands nowhere, nor does one marked done: what it
  // alone refers to is of a box the user deleted.
  bool referred(_Attached a) =>
      pageFile.readAsStringSync().contains(a.hash) ||
      entries.any((f) {
        final text = f.readAsStringSync();
        if (!text.contains(a.hash)) return false;
        final e = jsonDecode(text) as Map<String, Object?>;
        return e['page'] != e['base'] && (e['landed'] as Map?)?['done'] != true;
      });

  NotedPage get saved => readPage(pageFile.readAsStringSync());

  void put(_Attached a, List<int> bytes) => asset(a)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(bytes);

  Future<void> go() async {
    final empty = NotedPage.create(PageMeta.create(id: page, title: 'Page', order: 0).withAttachmentStorage(AttachmentStorage.embedded));
    final embedded = [for (final a in both) a.box('e')]; // the same revision wherever it is embedded
    NotedPage version(void Function(String forms) name) {
      var p = empty;
      var forms = '';
      for (final (i, a) in both.indexed) {
        final form = const ['e', 'e', 'f', 'f', 'f', 'd', 'x'][r.nextInt(7)];
        forms += form;
        if (form != 'x') p = p.insertNode(form == 'e' ? embedded[i] : a.box(form));
      }
      name(forms);
      return p;
    }

    pageFile.writeAsStringSync(writePage(version((f) => steps.add('page $f'))));
    for (var i = 0, n = 2 + r.nextInt(3); i < n; i++) {
      var forms = '';
      final p = version((f) => forms = f);
      final base = r.nextInt(3) == 0 ? null : version((f) => forms += ' over $f');
      final done = r.nextInt(8) == 0;
      await RecoveryStore(rec).write(
        folder: pages.path,
        page: p,
        baseText: base == null ? null : writePage(base),
        time: DateTime.utc(2026).add(Duration(minutes: i)),
        freshSlot: true,
        landed: done ? const RecoveryLanded.done() : null,
      );
      steps.add('entry $forms${done ? ' done' : ''}');
    }
    for (final (i, a) in both.indexed) {
      final k = r.nextInt(3);
      if (k < 2) put(a, k == 0 ? a.bytes : List.filled(a.bytes.length, 0x41));
      steps.add('folder file $i ${const ['right', 'wrong', 'missing'][k]}');
    }
    had = {...both.where(somewhere)};

    await start('start');
    await start('second start');
    for (var i = 0; i < 7; i++) {
      await step(i);
    }

    for (var i = 0; i < 3; i++) {
      await crash(i);
    }

    io.slow = false;
    await start('end');
    await start('end, again');
    final was = files();
    await start('last start');
    final now = files();
    if (was.join('\n') != now.join('\n')) {
      throw _Broken('a start changed files: ${{...now}.difference({...was}).map((l) => l.substring(0, l.length.clamp(0, 300)))}');
    }
    if (nb!.current!.readOnly) throw _Broken('the page stays read-only: ${nb!.readOnlyReason}');
  }

  // Every file of the page and of recovery, with what it holds.
  List<String> files() => [
    ...pageFile.readAsLinesSync(),
    for (final f in entries) '${f.path} ${contentHash(f.readAsBytesSync())}',
    for (final f in pages.listSync()) f.path,
  ];

  Future<void> close() async {
    final was = nb;
    nb = null;
    if (was == null) return;
    await was.flush();
    was.dispose();
  }

  Future<void> start(String name) async {
    await close();
    final n = nb = Notebook(
      store,
      buildModules(),
      saveDelay: const Duration(minutes: 5),
      leaveSaveLimit: const Duration(milliseconds: 400),
      backoffFirst: const Duration(minutes: 5),
      backoffMax: const Duration(minutes: 5),
      bindersFile: File('${root.path}/app/binders.json'),
      templatesDirectory: Directory('${root.path}/app/templates'),
      recoveryDirectory: rec,
      folderCheckInterval: Duration.zero,
      cacheDirectory: Directory('${root.path}/cache'),
    );
    await n.load();
    await n.open(page);
    await n.recoverNowForTest();
    await settle();
    await n.recoverNowForTest();
    await settle();
    check(name);
  }

  // Until nothing runs and nothing is unsaved, three looks in a row.
  Future<void> settle() async {
    final n = nb!;
    final clock = Stopwatch()..start();
    for (var quiet = 0; quiet < 3; quiet++) {
      await n.flush();
      if (n.inFlightForTest == null) continue;
      if (clock.elapsed > const Duration(seconds: 10) * realIoScale) throw _Broken('never idle: ${n.inFlightForTest}');
      quiet = -1;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  Future<void> step(int i) async {
    final n = nb!;
    final c = n.current!;
    final a = both[r.nextInt(2)];
    final index = both.indexOf(a);
    switch (r.nextInt(9)) {
      case 0:
        return start('restart');
      case 1:
        await n.recoverNowForTest();
        await done('replay');
      case 2:
        if (c.readOnly || c.page.node(a.id) == null) return;
        c.delete(a.id);
        await settle();
        if (saved.node(a.id) == null) deleted.add(a);
        check('delete box $index');
      case 3:
        if (c.readOnly) return;
        c.updateMeta(c.page.meta.withTitle('Title $i'));
        await settle();
        if (saved.meta.title == 'Title $i') title = 'Title $i';
        check('title');
      case 4:
        final there = io.pass(() => asset(a).existsSync());
        io.pass(() => there ? asset(a).deleteSync() : put(a, a.bytes));
        had = io.pass(() => {...both.where(somewhere)});
        await n.checkFolders();
        await done('folder file $index ${there ? 'removed' : 'back'}');
      case 5:
        final allow = r.nextBool();
        await n.setBoxType(page, a.type, allow ? null : false);
        await done('${a.type} ${allow ? 'allowed' : 'disallowed'}');
      case 6:
        if (c.readOnly) return;
        await n.open(await n.createPage());
        await n.recoverNowForTest();
        await n.open(page);
        await done('left and opened');
      case 7:
        await n.checkFile(pageFile.path);
        await done('page file checked');
      case 8:
        io.slow = !io.slow;
        await done(io.slow ? 'the folder stops answering' : 'the folder answers');
    }
  }

  // Two keeps while the page can't be saved, the second cut short: the recovery
  // folder is put back as it was at some moment of it. The page then has the edits
  // of the one or of the other, never some of both.
  Future<void> crash(int i) async {
    if (nb!.current!.readOnly) return;
    final n = nb!;
    final c = n.current!;
    final a = both[r.nextInt(2)];
    final there = c.page.node(a.id) != null;
    store.failWith = accessDenied();
    c.updateMeta(c.page.meta.withTitle('Kept $i'));
    final edit = r.nextInt(3); // nothing, the box deleted, or embedded anew
    if (edit > 0 && there) c.delete(a.id);
    if (edit == 2) c.insertBox(a.box('e'));
    final kept = c.page.node(a.id) != null;
    await n.flush();
    if (r.nextBool()) io.slow = !io.slow;
    c.updateMeta(c.page.meta.withTitle('Crashed $i'));
    final gone = kept && r.nextBool();
    if (gone) c.delete(a.id);

    Map<String, List<int>> now() => io.pass(() => {for (final f in entries) f.path: f.readAsBytesSync()});
    final at = r.nextInt(12);
    var count = 0;
    Map<String, List<int>>? then;
    var point = 'the end';
    n.recoveryStoreForTest!.hook = (p) async {
      if (count++ != at) return;
      then = now();
      point = p;
    };
    await n.flush();
    then ??= now();
    n.recoveryStoreForTest!.hook = null;
    nb = null;
    n.dispose();
    // It ends before the files are put back: it must not go on in those of the next start.
    await untilStopped(n);
    for (final f in entries) {
      f.deleteSync();
    }
    then!.forEach((path, bytes) => File(path).writeAsBytesSync(bytes));
    store.failWith = null;
    title = null;
    deleted.remove(a);
    steps.add('crash $i (${const ['', 'deleted, ', 'embedded, '][edit]}${there ? 'there' : 'not there'}) at $point${gone ? ', box ${both.indexOf(a)} deleted' : ''}');
    final whole = then!.entries.any((f) => f.key.endsWith('.entry') && utf8.decode(f.value).contains('Crashed $i'));
    await start('start after crash $i');
    final p = io.pass(() => saved);
    if (p.meta.title != 'Crashed $i' && (whole || p.meta.title != 'Kept $i')) throw _Broken('the title is "${p.meta.title}" after crash $i');
    final want = p.meta.title == 'Crashed $i' ? kept && !gone : kept;
    if ((p.node(a.id) != null) != want) throw _Broken('box ${both.indexOf(a)} is ${want ? 'gone' : 'back'} after crash $i');
    title = p.meta.title;
    if (!want) deleted.add(a);
  }

  Future<void> done(String name) async {
    await settle();
    check(name);
  }

  void check(String name) {
    steps.add(name);
    io.pass(() {
      if (_log) log(name);
      final now = {...both.where(somewhere)};
      for (final a in both) {
        if (had.contains(a) && !now.contains(a) && referred(a)) throw _Broken('the last copy of attachment ${both.indexOf(a)} went');
      }
      had = now;
      final p = saved;
      for (final a in deleted) {
        if (p.node(a.id) != null) throw _Broken('box ${both.indexOf(a)}, deleted, is back');
      }
      if (title != null && p.meta.title != title) throw _Broken('the title is "${p.meta.title}", not "$title"');
      if (io.blocked case final path?) throw _Broken('$path was opened on this isolate while the folder did not answer');
    });
  }

  void log(String name) {
    String forms(Object? text) => text is String ? '${both.map((a) => a.on(readPage(text))).join(',')} "${readPage(text).meta.title}"' : '-';
    final n = nb;
    debugPrint('$name: page ${forms(pageFile.readAsStringSync())}, folder ${both.map(inFolder)}, read-only ${n?.current?.readOnly}');
    for (final f in entries) {
      try {
        final e = jsonDecode(f.readAsStringSync()) as Map;
        debugPrint('    entry ${forms(e['page'])} over ${forms(e['base'])}, landed ${(e['landed'] as Map?)?.keys}');
      } on Object catch (e) {
        debugPrint('    ${f.path}: $e');
      }
    }
    for (final f in pages.listSync()) {
      if (f.path.contains('-conflict-') || f.path.contains('-recovered-')) debugPrint('    ${f.path}');
    }
  }
}

/// While [slow], no attachment file of the page's folder answers: an open never
/// ends.
base class _SlowFolder extends IOOverrides {
  bool slow = false;

  /// A file that was read on this isolate meanwhile, which would hang the app.
  String? blocked;

  /// [look], the test's own, answered.
  T pass<T>(T Function() look) {
    final was = slow;
    slow = false;
    try {
      return look();
    } finally {
      slow = was;
    }
  }

  @override
  File createFile(String path) {
    final f = super.createFile(path);
    return slow && path.contains('.assets') ? _SlowFile(f, this) : f;
  }
}

class _SlowFile extends TracingFile {
  _SlowFile(File real, this._io) : super(real, IoTrace());
  final _SlowFolder _io;

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) => Completer<RandomAccessFile>().future;

  @override
  Future<Uint8List> readAsBytes() => Completer<Uint8List>().future;

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) => _block();

  @override
  Uint8List readAsBytesSync() => _block();

  Never _block() {
    _io.blocked = path;
    throw const FileSystemException('never answers');
  }
}
