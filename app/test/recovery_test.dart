// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted/src/export/exclusive_create.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths, debugMarkDataless, debugUnmarkDataless;
import 'support/ended_app.dart';
import 'support/page_save.dart';
import 'support/same_path.dart';
import 'support/scripted_coordinator.dart';
import 'support/notebook_folder.dart';
import 'support/marked_file.dart';
import 'support/raw_fields.dart';
import 'support/real_io.dart';
import 'support/settle_saves.dart';
import 'support/user_move.dart';

/// A store whose saves lose the page's boxes: a recovery that goes through it
/// can't pass the check.
class _LossyStore extends PageStore {
  _LossyStore(super.directory);

  Future<void> save(NotedPage page) => savePageDirect(this, NotedPage.create(page.meta));

  @override
  Future<ReplaceResult> saveIfUnchanged(
    NotedPage page,
    String? expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore, void Function(FileStamp?)? onPublishStamp,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    bool Function()? stillAllowed,
    bool Function()? stillRedundant,
    CoordinationCheck? expect,
  }) => super.saveIfUnchanged(NotedPage.create(page.meta), expectedText, onPublishStamp: onPublishStamp, expect: expect);
}

/// A descriptor whose disk is full after one byte.
class _HalfFile implements ExclusiveFile {
  _HalfFile(this.raf);

  final RandomAccessFile raf;

  @override
  int write(Uint8List bytes, int offset) {
    if (offset > 0) throw const FileSystemException('the disk is full');
    raf.writeFromSync(bytes, 0, 1);
    return 1;
  }

  @override
  void sync() => raf.flushSync();

  @override
  void close() => raf.closeSync();
}

/// A store whose read-back throws while [fail] says so.
class _FlakyReadStore extends PageStore {
  _FlakyReadStore(super.directory, this.fail);

  final bool Function() fail;

  @override
  Future<String> readText(String pageId) {
    if (fail()) throw const FileSystemException('injected read failure');
    return super.readText(pageId);
  }
}

/// A file whose readAsBytes throws once when [fail] says so; the rest is the
/// real file.
class _FlakyFile implements File {
  _FlakyFile(this._f, this.fail);

  final File _f;
  final bool Function() fail;

  @override
  Future<Uint8List> readAsBytes() {
    if (fail()) throw const FileSystemException('injected lock');
    return _f.readAsBytes();
  }

  @override
  String get path => _f.path;

  @override
  File get absolute => _f.absolute;

  @override
  Future<bool> exists() => _f.exists();

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) => _f.delete(recursive: recursive);

  @override
  Future<File> rename(String newPath) => _f.rename(newPath);

  @override
  Directory get parent => _f.parent;

  @override
  FileStat statSync() => _f.statSync();

  @override
  Uint8List readAsBytesSync() => _f.readAsBytesSync();

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) => _f.openSync(mode: mode);

  @override
  Future<int> length() => _f.length();

  @override
  Stream<List<int>> openRead([int? start, int? end]) => _f.openRead(start, end);

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) => _f.open(mode: mode);

  @override
  Future<DateTime> lastModified() => _f.lastModified();

  @override
  Future<FileStat> stat() => _f.stat();

  @override
  void deleteSync({bool recursive = false}) => _f.deleteSync(recursive: recursive);

  @override
  Future<File> writeAsString(String contents, {FileMode mode = FileMode.write, Encoding encoding = utf8, bool flush = false}) =>
      _f.writeAsString(contents, mode: mode, encoding: encoding, flush: flush);

  @override
  Future<String> readAsString({Encoding encoding = utf8}) => _f.readAsString(encoding: encoding);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

// Its [load] ends with the replay of the kept edits, however slow the disk is.
class _WholeStart extends Notebook {
  _WholeStart(
    super.store,
    super.modules, {
    super.storeFactory,
    super.saveDelay,
    super.bindersFile,
    super.recoveryDirectory,
    super.folderCheckInterval,
  });

  @override
  Future<void> load() async {
    await super.load();
    await replayEnded(this);
  }
}

// Another program puts [arriving] at a new page's place just before it is published.
class _ArrivingStore extends PageStore {
  _ArrivingStore(super.directory);

  String? arriving;

  @override
  Future<bool> saveNewText(
    NotedPage page,
    String text, {
    Future<void> Function()? beforePublish,
    void Function(FileStamp?)? onPublishStamp,
    String? at,
    bool Function()? stillAllowed,
    CoordinationCheck? expect,
  }) {
    final file = arriving;
    if (file != null) {
      arriving = null;
      File(pathFor(page.id)).writeAsStringSync(file);
    }
    return super.saveNewText(page, text, beforePublish: beforePublish, onPublishStamp: onPublishStamp, at: at, stillAllowed: stillAllowed, expect: expect);
  }
}

/// A store that notes a scan and a compare-and-swap replace running at the
/// same time. [trigger] runs when the replace starts; the replace then waits
/// a moment, so whatever it started has time to reach a scan.
class _OverlapStore extends PageStore {
  _OverlapStore(super.directory);

  void Function()? trigger;
  var _replacing = false;
  var _scanning = false;
  var overlapped = false;
  var scans = 0;

  @override
  Future<List<PageEntry>> scan({bool createFolder = true, bool sweep = true, bool stamps = false, void Function(String path)? afterFileRead, Map<String, String> registered = const {}, CoordinationCheck? expect, bool Function()? stillAllowed,}) async {
    scans++;
    if (_replacing) overlapped = true;
    _scanning = true;
    try {
      return await super.scan(createFolder: createFolder, sweep: sweep, stamps: stamps, afterFileRead: afterFileRead, registered: registered, expect: expect, stillAllowed: stillAllowed);
    } finally {
      _scanning = false;
    }
  }

  @override
  Future<ReplaceResult> saveIfUnchanged(
    NotedPage page,
    String? expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore, void Function(FileStamp?)? onPublishStamp,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    bool Function()? stillAllowed,
    bool Function()? stillRedundant,
    CoordinationCheck? expect,
  }) async {
    if (_scanning) overlapped = true;
    _replacing = true;
    try {
      final t = trigger;
      trigger = null;
      t?.call();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return await super.saveIfUnchanged(page, expectedText, onPublishStamp: onPublishStamp, expect: expect);
    } finally {
      _replacing = false;
    }
  }
}

/// A store that runs [onPublish] just before a save, replace or new-file
/// publish: a file changing between the replay's read and its write.
class _RacingStore extends PageStore {
  _RacingStore(super.directory, this.onPublish);

  final void Function(int call) onPublish;
  int calls = 0;

  Future<void> save(NotedPage page) {
    onPublish(calls++);
    return savePageDirect(this, page);
  }

  @override
  Future<bool> saveNew(NotedPage page, {Future<void> Function()? beforePublish, void Function(FileStamp?)? onPublishStamp, String? at, bool Function()? stillAllowed, CoordinationCheck? expect,}) {
    onPublish(calls++);
    return super.saveNew(page, beforePublish: beforePublish, onPublishStamp: onPublishStamp, at: at, stillAllowed: stillAllowed, expect: expect);
  }

  @override
  Future<ReplaceResult> saveIfUnchanged(
    NotedPage page,
    String? expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore, void Function(FileStamp?)? onPublishStamp,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    bool Function()? stillAllowed,
    bool Function()? stillRedundant,
    CoordinationCheck? expect,
  }) {
    onPublish(calls++);
    return super.saveIfUnchanged(page, expectedText, onPublishStamp: onPublishStamp, expect: expect);
  }
}

/// A store whose scan can land a file and report a conflict copy at its path,
/// like a sync client writing while the folder is being read again.
class _LandingStore extends PageStore {
  _LandingStore(super.directory, this.plan);

  // Shared by every store the notebook makes for the folder.
  final _Landing plan;

  @override
  Future<List<PageEntry>> scan({bool createFolder = true, bool sweep = true, bool stamps = false, void Function(String path)? afterFileRead, Map<String, String> registered = const {}, CoordinationCheck? expect, bool Function()? stillAllowed,}) async {
    final entries = await super.scan(createFolder: createFolder, sweep: sweep, stamps: stamps, afterFileRead: afterFileRead, registered: registered, expect: expect, stillAllowed: stillAllowed);
    final p = plan.path;
    if (p == null) return entries;
    File(p).writeAsStringSync(plan.text!);
    return [...entries, ConflictCopyPage(p, plan.page!.meta, p)];
  }
}

class _Landing {
  String? path;
  String? text;
  NotedPage? page;
}

/// A store whose reads and saves can be made to fail or to lose data.
class _ToggleStore extends PageStore {
  _ToggleStore(super.directory);

  bool lossy = false;
  bool throwOnRead = false;
  bool alterRead = false;
  bool failWrite = false;

  Future<void> save(NotedPage page) => savePageDirect(this, lossy ? NotedPage.create(page.meta) : page);

  @override
  Future<ReplaceResult> saveIfUnchanged(
    NotedPage page,
    String? expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore, void Function(FileStamp?)? onPublishStamp,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    bool Function()? stillAllowed,
    bool Function()? stillRedundant,
    CoordinationCheck? expect,
  }) {
    if (failWrite) throw const FileSystemException('injected write failure');
    return super.saveIfUnchanged(
    lossy ? NotedPage.create(page.meta) : page,
    expectedText,
    beforeMoveAside: beforeMoveAside,
    afterRead: afterRead,
    beforePublish: beforePublish,
    beforeRestore: beforeRestore,
    onPublishStamp: onPublishStamp,
    beforeAsideDelete: beforeAsideDelete,
    beforeFinalCheck: beforeFinalCheck,
    afterFinalRead: afterFinalRead,
    expect: expect,
  );
  }

  @override
  Future<String> readText(String pageId) async {
    if (throwOnRead) throw const FileSystemException('injected read failure');
    final t = await super.readText(pageId);
    if (!alterRead || t.endsWith(' ')) return t;
    // Another writer's whitespace-only change, really on disk (the retirement
    // checks the file itself, not only what this store reports).
    File(pathFor(pageId)).writeAsStringSync('$t ');
    return '$t ';
  }
}

void main() {
  late Directory root;
  late Directory pages;
  late Directory extra;
  late Directory away;
  late Directory rec;
  late List<Notebook> opened;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_recovery');
    pages = await Directory('${root.path}/pages').create();
    extra = await Directory('${root.path}/Elsewhere').create();
    away = Directory('${root.path}/Elsewhere-away');
    rec = Directory('${root.path}/rec');
    opened = [];
  });

  tearDown(() async {
    for (final nb in opened) {
      await nb.flush();
      nb.dispose();
    }
    await deleteTestFolder(root);
  });

  Notebook make({PageStore? store, PageStore Function(Directory)? storeFactory}) {
    final nb = _WholeStart(
      store ?? PageStore(pages),
      buildModules(),
      storeFactory: storeFactory ?? PageStore.new,
      saveDelay: const Duration(hours: 1), // saves happen only through flush
      bindersFile: File('${root.path}/app/binders.json'),
      recoveryDirectory: rec,
      folderCheckInterval: Duration.zero,
    );
    opened.add(nb);
    return nb;
  }

  // Quitting: nothing more is written.
  void quit(Notebook nb) {
    nb.dispose();
    opened.remove(nb);
  }

  File pageFile(Directory d, String id) => File('${d.path}/$id.canvas');
  List<String> recFiles() =>
      rec.existsSync() ? [for (final f in rec.listSync()) f.path] : const [];

  // A page in the extra folder, saved with no boxes, then open with one new
  // box pending (not saved). Returns the page id and the file text before.
  Future<(Notebook, String, String)> pendingEdit() async {
    final nb = make();
    await nb.load();
    final x = await nb.createPage(folderPath: extra.path);
    await nb.flush();
    await nb.open(x);
    final before = pageFile(extra, x).readAsStringSync();
    nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    return (nb, x, before);
  }

  Future<void> vanish(Notebook nb) async {
    await userMove(extra, away.path);
    await nb.checkFolders();
  }

  Future<void> restore() async {
    await userMove(away, extra.path);
  }

  test('a pending edit is kept when the folder vanishes; nothing is written to the folder', () async {
    final (nb, x, before) = await pendingEdit();
    await vanish(nb);

    final listing = await nb.pendingRecovery();
    expect(listing.entries, hasLength(1));
    expect(listing.problems, isEmpty);
    final e = listing.entries.single;
    expect(e.pageId, x);
    // Exactly what a save would have written, and the base it would merge on.
    expect(e.pageText, writePage(nb.current!.page));
    expect(e.file.existsSync(), isTrue);
    expect(e.baseText, before);
    expect(e.page.nodes, hasLength(1));
    expect(extra.existsSync(), isFalse);
    expect(away.existsSync(), isTrue);
    expect(readPage(pageFile(away, x).readAsStringSync()).nodes, isEmpty);
    expect(recFiles().where((p) => p.endsWith('.tmp')), isEmpty);
  });

  test('edits while the folder is gone (read-only) create no entries', () async {
    final (nb, _, _) = await pendingEdit();
    await vanish(nb);
    final files = recFiles()..sort();
    final text = [for (final f in files) File(f).readAsStringSync()];
    expect(nb.current!.readOnly, isTrue);
    expect(() => nb.current!.createBoxAt(const Bounds(5, 5, 0, 0)), throwsStateError);
    await nb.flush();
    await nb.checkFolders();
    expect(recFiles()..sort(), files);
    expect([for (final f in files) File(f).readAsStringSync()], text);
    expect(extra.existsSync(), isFalse);
  });

  test('folder back while running: merged, verified, entry deleted', () async {
    final (nb, x, _) = await pendingEdit();
    await vanish(nb);
    expect(recFiles(), isNotEmpty);
    await restore();
    await nb.checkFolders();
    expect(readPage(pageFile(extra, x).readAsStringSync()).nodes, hasLength(1));
    expect(nb.current!.readOnly, isFalse);
    expect(nb.current!.page.nodes, hasLength(1));
    expect(recFiles(), isEmpty);
  });

  test('quit and relaunch: kept while the folder is missing, merged when it returns', () async {
    final (nb, x, _) = await pendingEdit();
    await vanish(nb);
    quit(nb);

    final again = make();
    await again.load();
    expect((await again.pendingRecovery()).entries, hasLength(1));
    expect(recFiles(), isNotEmpty);
    expect(extra.existsSync(), isFalse);

    await restore();
    await again.checkFolders();
    expect(readPage(pageFile(extra, x).readAsStringSync()).nodes, hasLength(1));
    expect(recFiles(), isEmpty);
    expect(again.tree[x], isNotNull);
  });

  test('relaunch with the folder already back: merged at launch', () async {
    final (nb, x, _) = await pendingEdit();
    await vanish(nb);
    quit(nb);
    await restore();

    final again = make();
    await again.load();
    expect(readPage(pageFile(extra, x).readAsStringSync()).nodes, hasLength(1));
    expect(recFiles(), isEmpty);
  });

  // Task 6, Codex run-diff 2026-12-09 R-1: a label-only change kept in
  // recovery, replayed over a file that kept the content and learned a
  // conflict record, keeps the label through retirement and reload.
  test('a label-only recovery entry over a file with a new conflict record keeps the label after retirement and reload', () async {
    final nb = make();
    await nb.load();
    final x = await nb.createPage(folderPath: extra.path);
    await nb.flush();
    await nb.open(x);
    nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    await nb.flush();
    final saved = nb.current!.page.nodes.whereType<BoxRecord>().single;
    expect(nb.current!.setLabel(saved.id, BoxLabel.digest), isTrue);
    await vanish(nb);
    expect((await nb.pendingRecovery()).entries, hasLength(1));
    quit(nb);
    // Sync delivers the original content with a conflict record it learned.
    final file = pageFile(away, x);
    final onDisk = readPage(file.readAsStringSync());
    final box = onDisk.node(saved.id)! as BoxRecord;
    final other = BoxRecord.create(
      id: box.id,
      typeId: box.typeId,
      dataVersion: box.dataVersion,
      bounds: box.bounds,
      data: box.data!,
      snapshotText: 'other',
      rev: 'r-other',
    );
    file.writeAsStringSync(writePage(onDisk.replaceNode(box.withConflict(BoxConflict.other(node: other.toRaw(), at: 5, device: 'PC-B')))));
    await restore();

    final again = make();
    await again.load();
    await again.checkFolders();
    await again.recoverNowForTest();
    expect(recFiles().where((f) => f.endsWith('.entry')), isEmpty, reason: 'the entry is retired');
    expect((readPage(pageFile(extra, x).readAsStringSync()).node(saved.id)! as BoxRecord).label, BoxLabel.digest);
    quit(again);
    final third = make();
    await third.load();
    await third.open(x);
    expect((third.current!.page.node(saved.id)! as BoxRecord).label, BoxLabel.digest, reason: 'after reload');
  });

  group('R-1 an old pair whose page is published as an entry with no base', () {
    // The name an entry's two files had before the single-file layout.
    String legacyName(String folder, String id) {
      var h = 0xcbf29ce484222325;
      for (final u in utf8.encode('${folder.replaceAll(r'\', '/').toLowerCase()}|$id')) {
        h = ((h ^ u) * 0x100000001b3) & 0x7fffffffffffffff;
      }
      return '$id-${h.toRadixString(16)}';
    }

    // A page of `pages` with two boxes, saved; returns its id and file text.
    Future<(String, String)> twoBoxes() async {
      final nb = make();
      await nb.load();
      final x = await nb.createPage(folderPath: pages.path);
      await nb.flush();
      await nb.open(x);
      nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      nb.current!.createBoxAt(const Bounds(240, 40, 0, 0));
      await nb.flush();
      final text = pageFile(pages, x).readAsStringSync();
      quit(nb);
      return (x, text);
    }

    BoxRecord edited(BoxRecord b, String tag) => b.withContent(
      data: RawJson.encode({'tag': tag}),
      dataVersion: b.dataVersion,
      snapshotText: tag,
      newRev: 'r-$tag',
    );

    Future<void> blockCompare(String p) async {
      if (p == 'legacy-compare') throw const FileSystemException('held');
    }

    // An old two-file entry: [canvas] beside the metadata of [id] (with [base]).
    void legacyPair(String id, NotedPage canvas, String? base) {
      rec.createSync(recursive: true);
      final stem = legacyName(pages.path, id);
      File('${rec.path}/$stem.canvas').writeAsStringSync(writePage(canvas));
      File('${rec.path}/$stem.json').writeAsStringSync(
        jsonEncode({'format': 1, 'folder': pages.path, 'pageId': id, 'time': DateTime.now().toUtc().toIso8601String(), 'base': base}),
      );
    }

    test('the pair adds a box, which lands once: after deleting it, a restart does not bring it back (a .canvas that can never be removed)', () async {
      final (x, baseText) = await twoBoxes();
      final base = readPage(baseText);
      final added = base.nodes.first as BoxRecord;
      // The pair's page holds the first box only; its base lacks it.
      final without = base.removeNode(added.id);
      pageFile(pages, x).writeAsStringSync(writePage(without));
      legacyPair(x, base, writePage(without));
      final first = make();
      first.recoveryStoreForTest!.hook = blockCompare;
      await first.load();
      await first.recoverNowForTest();
      expect(readPage(pageFile(pages, x).readAsStringSync()).node(added.id), isNotNull, reason: 'the added box landed');
      quit(first);
      // The user deletes it.
      pageFile(pages, x).writeAsStringSync(writePage(without));
      final again = make();
      again.recoveryStoreForTest!.hook = blockCompare;
      await again.load();
      await again.recoverNowForTest();
      expect(readPage(pageFile(pages, x).readAsStringSync()).node(added.id), isNull, reason: 'the deleted box stays deleted');
      expect(File('${rec.path}/${legacyName(pages.path, x)}.canvas').existsSync(), isTrue);
    });

    // Revision 4, test 11 (Codex's deletion case): X is in the page and in the
    // .json's base but not in the .canvas, which can never be removed.
    test('X in the page and the .json base, missing from a .canvas that can never be removed: it stays after the later entry retires and a restart', () async {
      final (x, baseText) = await twoBoxes();
      final base = readPage(baseText);
      final keep = base.nodes.first as BoxRecord;
      final other = base.nodes.last as BoxRecord;
      // E, later: the page with the other box edited.
      await RecoveryStore(rec).write(
        folder: pages.path,
        page: base.replaceNode(edited(other, 'e')),
        baseText: null,
        time: DateTime.now().add(const Duration(minutes: 1)),
      );
      // The pair (written after E, so E's write does not migrate it): its base is the
      // page, its .canvas lacks `keep` (the X of the note).
      legacyPair(x, base.removeNode(keep.id), baseText);
      final first = make();
      first.recoveryStoreForTest!.hook = blockCompare;
      await first.load();
      await first.recoverNowForTest();
      expect(readPage(pageFile(pages, x).readAsStringSync()).node(keep.id), isNotNull, reason: 'X kept after the first replay');
      quit(first);
      // E is retired by now; the restart must not convert the pair with its base.
      for (var i = 0; i < 2; i++) {
        final again = make();
        again.recoveryStoreForTest!.hook = blockCompare;
        await again.load();
        await again.recoverNowForTest();
        expect(readPage(pageFile(pages, x).readAsStringSync()).node(keep.id), isNotNull, reason: 'X kept after restart $i');
        for (final f in recFiles().where((f) => f.endsWith('.entry'))) {
          expect(jsonDecode(File(f).readAsStringSync())['base'], isNull, reason: 'no entry with the .json base');
        }
        quit(again);
      }
    });

    // Revision 5, reviewer 3, test 15: a closed save never replaces a pending
    // dup in its slot while a legacy .canvas holds the dup's text.
    test('a closed save passes over a pending base-less entry whose text a legacy .canvas holds: it is marked done, not replaced', () async {
      final (x, baseText) = await twoBoxes();
      final base = readPage(baseText);
      final bx = base.nodes.first as BoxRecord;
      final by = base.nodes.last as BoxRecord;
      final nb = make();
      nb.recoveryStoreForTest!.hook = blockCompare;
      await nb.load();
      final s = RecoveryStore(rec);
      // E in slot 1, consumed (done); the dup D pending in slot 2.
      final e = await s.write(folder: pages.path, page: base.replaceNode(edited(bx, 'e')), baseText: null, time: DateTime.now());
      await s.writeLandedMark(e, const RecoveryLanded.done());
      final dupPage = base.replaceNode(edited(by, 'dup'));
      final d = await s.write(folder: pages.path, page: dupPage, baseText: null, time: DateTime.now(), freshSlot: true);
      expect(d.file.path, isNot(e.file.path));
      File('${rec.path}/orphan-1.canvas').writeAsStringSync(writePage(dupPage)); // can never be removed
      await nb.refreshRecoveryIndexForTest();
      final mine = base.replaceNode(edited(bx, 'writer')).withMeta(base.meta.withTitle('Kept'));
      final outcome = await nb.keepClosedForTest(mine, base, pages.path);
      expect(outcome.kind, KeepKind.kept, reason: outcome.why);
      expect(d.file.existsSync(), isTrue);
      final dText = jsonDecode(d.file.readAsStringSync()) as Map;
      expect(readPage(dText['page'] as String).meta.title, dupPage.meta.title, reason: 'the dup was not replaced by the save');
      expect(dText['landed'], isNotNull, reason: 'retired as done');
      expect(File(d.file.path).readAsStringSync(), contains('"done":true'));
      final written = recFiles().where((f) => f.endsWith('.entry')).map((f) => readPage(jsonDecode(File(f).readAsStringSync())['page'] as String)).toList();
      expect(written.any((p) => p.meta.title == 'Kept'), isTrue, reason: 'the writer page is kept in another slot');
    });

    // Codex run-diff R-1: the same, for a normally converted entry that has a base.
    test('a closed save passes over a pending entry WITH a base whose text a legacy .canvas holds: marked done, not replaced; X does not come back', () async {
      final (x, baseText) = await twoBoxes();
      final base = readPage(baseText);
      final bx = base.nodes.first as BoxRecord; // X
      final nb = make();
      nb.recoveryStoreForTest!.hook = blockCompare;
      await nb.load();
      final s = RecoveryStore(rec);
      // The pending entry records adding X to a base that lacks it.
      final withoutX = base.removeNode(bx.id);
      final d = await s.write(folder: pages.path, page: base, baseText: writePage(withoutX), time: DateTime.now());
      File('${rec.path}/orphan-1.canvas').writeAsStringSync(writePage(base)); // can never be removed
      await nb.refreshRecoveryIndexForTest();
      // A closed writer whose base already includes X keeps a page without X.
      final mine = withoutX.withMeta(base.meta.withTitle('Kept'));
      final outcome = await nb.keepClosedForTest(mine, base, pages.path);
      expect(outcome.kind, KeepKind.kept, reason: outcome.why);
      expect(d.file.existsSync(), isTrue);
      expect(jsonDecode(d.file.readAsStringSync())['page'], writePage(base), reason: 'the entry was not replaced by the save');
      expect(d.file.readAsStringSync(), contains('"done":true'));
      final l = await RecoveryStore(rec, hook: blockCompare).list();
      for (final e in l.entries.where((e) => e.pageText == writePage(base))) {
        expect(e.isDone, isTrue, reason: 'no unmarked entry with the old text');
      }
    });

    test('an entry with no base replays as a conflict copy: the page keeps its other box, the version conflict is recorded, the entry is retired', () async {
      final (x, baseText) = await twoBoxes();
      final base = readPage(baseText);
      final bx = base.nodes.first as BoxRecord;
      final by = base.nodes.last as BoxRecord;
      pageFile(pages, x).writeAsStringSync(writePage(base.replaceNode(edited(bx, 'theirs')))); // the page edited the same box
      final entryPage = base.removeNode(by.id).replaceNode(edited(bx, 'mine'));
      await RecoveryStore(rec).write(folder: pages.path, page: entryPage, baseText: null, time: DateTime.now());
      final nb = make();
      await nb.load();
      await nb.recoverNowForTest();
      final p = readPage(pageFile(pages, x).readAsStringSync());
      expect(p.node(by.id), isNotNull, reason: 'the box only the page holds is kept');
      expect((p.node(bx.id)! as BoxRecord).conflicts, isNotEmpty, reason: 'the differing version is recorded');
      expect(recFiles().where((f) => f.endsWith('.entry')), isEmpty, reason: 'retired');
    });

    // Area-2 2026-12-21, R-3.
    test('a base-less entry with a recorded version this build can not read, over a page without it: nothing is written, the entry stays', () async {
      final (x, baseText) = await twoBoxes();
      final base = readPage(baseText);
      final bx = base.nodes.first as BoxRecord;
      final entryPage = base.replaceNode(withRawRecords(bx, '[$newerRecord]'));
      await RecoveryStore(rec).write(folder: pages.path, page: entryPage, baseText: null, time: DateTime.now());
      final nb = make();
      await nb.load();
      await nb.recoverNowForTest();
      await nb.recoverNowForTest();
      expect(pageFile(pages, x).readAsStringSync(), baseText);
      expect(recFiles().where((f) => f.endsWith('.entry')), hasLength(1));
      expect((await nb.pendingRecovery()).entries, hasLength(1), reason: 'offered');

      // The page shown with what is kept is the file's, and says it can't land.
      await nb.open(x);
      await nb.flush();
      expect(nb.trouble.canDiscardKept, isTrue);
      expect(pageFile(pages, x).readAsStringSync(), baseText);
      expect(recFiles().where((f) => f.endsWith('.entry')), hasLength(1));
      quit(nb);

      // The file takes the record: the entry has landed.
      pageFile(pages, x).writeAsStringSync(writePage(entryPage));
      final again = make();
      await again.load();
      await again.recoverNowForTest();
      expect(rawRecords(pageFile(pages, x), bx.id), '[$newerRecord]');
      expect(recFiles().where((f) => f.endsWith('.entry')), isEmpty);
    });

    // R-5 of the 2026-12-20 data-integrity review.
    test('a base-less entry whose merge the page reader could not read back: a refusal like any other, at replay and at a keep', () async {
      final (x, baseText) = await twoBoxes();
      final base = readPage(baseText);
      final theirs = base.insertNode(nestedBox('deep', 'r-1', depth: 1));
      final theirsText = writePage(theirs);
      pageFile(pages, x).writeAsStringSync(theirsText);
      await RecoveryStore(rec).write(folder: pages.path, page: base.insertNode(nestedBox('deep', 'r-2')), baseText: null, time: DateTime.now());
      final nb = make();
      await nb.load();
      await nb.recoverNowForTest();
      expect(nb.recoveryProblems.single, contains('did not make it into the saved page'));
      final out = await nb.keepClosedForTest(theirs.withMeta(theirs.meta.withTitle('Mine')), base, pages.path);
      expect(out.kind, KeepKind.refused);
      expect(out.why, contains('could not be read back'));
      expect(pageFile(pages, x).readAsStringSync(), theirsText);
      expect(recFiles().where((f) => f.endsWith('.entry')), hasLength(1));
    });

    test('a landed entry whose lost edit can not be recorded: the log says the page could not be read back', () async {
      final (x, baseText) = await twoBoxes();
      final base = readPage(baseText).insertNode(nestedBox('deep', 'r-0', depth: 1));
      pageFile(pages, x).writeAsStringSync(writePage(base));
      await RecoveryStore(rec).write(
        folder: pages.path,
        page: base.replaceNode(nestedBox('deep', 'r-2')),
        baseText: writePage(base),
        time: DateTime.now(),
      );
      final after = writePage(base.replaceNode(nestedBox('deep', 'r-1', depth: 2)));
      final nb = make();
      var fired = false;
      nb.syncHook = (point, path) async {
        if (point != 'recover-published' || fired) return;
        fired = true;
        File(path).writeAsStringSync(after); // another writer, right after the page landed
      };
      final log = <String>[];
      final print = debugPrint;
      debugPrint = (m, {wrapWidth}) => log.add('$m');
      addTearDown(() => debugPrint = print);
      await nb.load();
      debugPrint = print;
      expect(fired, isTrue);
      expect(log.where((l) => l.contains('not accepted')), isNotEmpty);
      expect(log.firstWhere((l) => l.contains('not accepted')), contains('could not be read back'));
      expect(pageFile(pages, x).readAsStringSync(), after);
      expect(recFiles().where((f) => f.endsWith('.entry')), hasLength(1));
    });

    // Discovery 2026-12-22 R-1 and RV-1: refused before the publish, not after.
    for (final withBase in [false, true]) {
      test('an entry ${withBase ? 'with' : 'without'} a base whose merge would drop a recorded version of the file: nothing is published, the entry stays', () async {
        final (x, baseText) = await twoBoxes();
        final base = readPage(baseText);
        final bx = base.nodes.first as BoxRecord;
        final by = base.nodes.last as BoxRecord;
        final theirs = base.replaceNode(withRawRecords(bx, '[$newerRecord]'));
        final theirsText = writePage(theirs);
        pageFile(pages, x).writeAsStringSync(theirsText);
        final entryPage = base.replaceNode(edited(bx, 'mine')).replaceNode(edited(by, 'mine'));
        await RecoveryStore(rec).write(
          folder: pages.path,
          page: entryPage,
          baseText: withBase ? baseText : null,
          time: DateTime.now(),
        );
        final nb = make();
        var published = 0;
        nb.syncHook = (point, _) async {
          if (point == 'recover-published') published++;
        };
        await nb.load();
        await nb.recoverNowForTest();
        await nb.recoverNowForTest();
        expect(published, 0);
        expect(pageFile(pages, x).readAsStringSync(), theirsText);
        expect(recFiles().where((f) => f.endsWith('.entry')), hasLength(1));
        expect(nb.recoveryProblems, isNotEmpty);

        // The preview shows the file, not a merge that can't land.
        await nb.open(x);
        await nb.flush();
        expect(rawRecordsOf(nb.current!.page, bx.id), '[$newerRecord]');
        expect(nb.trouble.canDiscardKept, isTrue);
        expect(pageFile(pages, x).readAsStringSync(), theirsText);
      });
    }

    // Codex verification of T1, round 3, R-18 and R-19: a parent shown as a
    // recovery preview holds its children as any parent whose file can't be read.
    group('a parent shown with what is kept in recovery', () {
      late String binderId;
      late String parent;
      late String child;
      late String grandchild;
      late File file;
      late String openText; // the parent's file, Open
      late String guardedText; // the same, Guarded
      late Notebook nb;

      Notebook replayStops() => make()
        ..syncHook = (point, _) async {
          if (point == 'recover-reread') throw const FileSystemException('the replay stops');
        };

      // Open binder > parent (Open) > child > grandchild, the last two inheriting.
      setUp(() async {
        nb = replayStops();
        await nb.load();
        final b = await nb.addBinder((await Directory('${root.path}/B').create()).path);
        binderId = b.binder!.id;
        await nb.setBinderAiAccess(b.path, AiAccess.open);
        parent = await nb.createPage(binderPath: b.path);
        child = await nb.createPage(parentId: parent);
        grandchild = await nb.createPage(parentId: child);
        await nb.setAiAccess(parent, AiAccess.open);
        await nb.open(grandchild);
        await nb.flush();
        file = Directory(b.path).listSync(recursive: true).whereType<File>().singleWhere((f) => f.path.endsWith('$parent.canvas'));
        openText = file.readAsStringSync();
        final p = readPage(openText);
        guardedText = writePage(p.withMeta(p.meta.withAiAccess(AiAccess.guarded)));
      });

      // The app starts with an edit of the parent kept, and shows it.
      Future<void> preview() async {
        quit(nb);
        final base = readPage(openText);
        await RecoveryStore(rec).write(
          folder: file.parent.path,
          page: base.withMeta(base.meta.withTitle('Kept')),
          baseText: openText,
          time: DateTime.now(),
        );
        nb = replayStops();
        await nb.load();
        await nb.open(parent);
        expect(nb.trouble.kind, TroubleKind.preview);
        expect(nb.aiAccessFor(child).value, AiAccess.open);
      }

      // Every step is looked at before the test fails.
      Future<void> heldAfterEach(List<(String, Future<void> Function())> steps) async {
        final loose = <String>[];
        for (final (what, step) in steps) {
          await step();
          final access = nb.aiAccessFor(child).value;
          final readable = nb.aiReadablePages(AiCodeTarget.binder(binderId)).contains(child);
          printOnFailure('$what: ${access.name}, ${readable ? 'readable' : 'not readable'}');
          if (access != AiAccess.guarded || readable) loose.add(what);
        }
        expect(loose, isEmpty, reason: 'steps that leave the child open to AI');
      }

      test('its file gone: its children are Guarded', () async {
        await preview();
        await heldAfterEach([
          ('gone, checked', () async {
            file.deleteSync();
            await nb.checkFile(file.path);
          }),
          ('checked again', () => nb.checkFile(file.path)),
          ('folder check', nb.checkFolders),
        ]);
      });

      test('its file not downloaded, then a Guarded version, checked twice: its children are Guarded', () async {
        addTearDown(() => debugDatalessPaths = null);
        await preview();
        await heldAfterEach([
          ('not downloaded, checked', () async {
            debugMarkDataless(file.path);
            await nb.checkFile(file.path);
          }),
          ('Guarded, checked', () async {
            debugUnmarkDataless(file.path);
            file.writeAsStringSync(guardedText);
            await nb.checkFile(file.path);
          }),
          ('checked again', () => nb.checkFile(file.path)),
          ('folder check', nb.checkFolders),
        ]);
      });

      // Not from the review: here the branch is looser than main.
      test('refused for a field twice while edited, closed, repaired Guarded and opened as a preview: its children are Guarded', () async {
        file.writeAsStringSync(guardedText);
        await nb.checkFile(file.path);
        await nb.open(parent);
        await nb.setAiAccess(parent, AiAccess.open); // not saved: saves wait for flush
        await heldAfterEach([
          ('a field twice, checked', () async {
            addPageField(file, '"nodes":[]');
            await nb.checkFile(file.path);
          }),
          ('closed', () => nb.open(grandchild)),
          ('repaired Guarded, opened', () async {
            file.writeAsStringSync(guardedText);
            await nb.open(parent);
            expect(nb.trouble.kind, TroubleKind.preview);
          }),
          ('folder check', nb.checkFolders),
          ('folder check again', nb.checkFolders),
        ]);
      });
    });

    // Reviewer, RV-2: a kept move is on the screen, the file (and the tree)
    // still has the page under another parent.
    test('a preview whose kept header moves the page under a page with a field twice: the restrictions of both parents count', () async {
      final (x, _) = await twoBoxes();
      final setup = make();
      await setup.load();
      final refused = await setup.createPage(folderPath: pages.path);
      final listed = await setup.createPage(folderPath: pages.path);
      await setup.setBoxType(refused, 'noted.image', false);
      await setup.setBoxType(listed, aiBoxTypeId, false);
      await setup.flush();
      quit(setup);
      addPageField(pageFile(pages, refused), '"nodes":[]');
      final start = readPage(pageFile(pages, x).readAsStringSync());
      final base = start.withMeta(start.meta.withPlacement(parentId: listed, order: 0));
      pageFile(pages, x).writeAsStringSync(writePage(base));
      await RecoveryStore(rec).write(
        folder: pages.path,
        page: base.withMeta(base.meta.withPlacement(parentId: refused, order: 0)),
        baseText: writePage(base),
        time: DateTime.now(),
      );
      final nb = make();
      nb.syncHook = (point, _) async {
        if (point == 'recover-reread') throw const FileSystemException('the replay stops');
      };
      await nb.load();
      await nb.open(x);
      expect(nb.current!.page.meta.parentId, refused, reason: 'the preview shows the kept move');
      expect(readPage(pageFile(pages, x).readAsStringSync()).meta.parentId, listed);
      expect(nb.aiAccessFor(x).value, AiAccess.guarded);
      expect(nb.disallowedBoxTypesFor(x), containsAll(['noted.image', aiBoxTypeId]));
    });

    test('a closed keep whose fold would drop a recorded version is refused, and the entry stays', () async {
      final (x, baseText) = await twoBoxes();
      final base = readPage(baseText);
      final bx = base.nodes.first as BoxRecord;
      final nb = make();
      await nb.load();
      final first = await nb.keepClosedForTest(base.replaceNode(withRawRecords(bx, '[$newerRecord]')), base, pages.path);
      expect(first.kind, KeepKind.kept, reason: first.why);
      final before = recFiles();
      final outcome = await nb.keepClosedForTest(base.replaceNode(edited(bx, 'mine')), base, pages.path);
      expect(outcome.kind, KeepKind.refused);
      expect(outcome.why, contains('a recorded version of box ${bx.id} would be lost'));
      expect(recFiles(), before);
      expect(pageFile(pages, x).readAsStringSync(), baseText);
    });

    test('a landed box whose unreadable record another writer drops before the read-back: the entry stays, the file is theirs', () async {
      final (x, baseText) = await twoBoxes();
      final base = readPage(baseText);
      final by = base.nodes.last as BoxRecord;
      final entryPage = base.replaceNode(withRawRecords(by, '[$newerRecord]'));
      pageFile(pages, x).writeAsStringSync(writePage(base.removeNode(by.id)));
      await RecoveryStore(rec).write(folder: pages.path, page: entryPage, baseText: null, time: DateTime.now());
      final nb = make();
      String? landed;
      nb.syncHook = (point, path) async {
        if (point != 'recover-published' || landed != null) return;
        landed = rawRecords(pageFile(pages, x), by.id);
        pageFile(pages, x).writeAsStringSync(baseText);
      };
      await nb.load();
      await nb.recoverNowForTest();
      await nb.recoverNowForTest();
      expect(landed, '[$newerRecord]');
      expect(pageFile(pages, x).readAsStringSync(), baseText);
      expect(recFiles().where((f) => f.endsWith('.entry')), hasLength(1));
      expect(nb.recoveryProblems, isNotEmpty);
    });

    test('with a legacy .canvas holding the entry\'s text, the replayed entry is retired as done, not deleted', () async {
      final (x, baseText) = await twoBoxes();
      final base = readPage(baseText);
      final bx = base.nodes.first as BoxRecord;
      pageFile(pages, x).writeAsStringSync(writePage(base.replaceNode(edited(bx, 'theirs'))));
      final entryPage = base.removeNode((base.nodes.last as BoxRecord).id).replaceNode(edited(bx, 'mine'));
      await RecoveryStore(rec).write(folder: pages.path, page: entryPage, baseText: null, time: DateTime.now());
      File('${rec.path}/orphan-1.canvas').writeAsStringSync(writePage(entryPage));
      final nb = make();
      nb.recoveryStoreForTest!.hook = blockCompare;
      await nb.load();
      await nb.recoverNowForTest();
      expect((readPage(pageFile(pages, x).readAsStringSync()).node(bx.id)! as BoxRecord).conflicts, isNotEmpty);
      final entries = recFiles().where((f) => f.endsWith('.entry')).toList();
      expect(entries, hasLength(1), reason: 'kept: a .canvas holds its text');
      expect(File(entries.single).readAsStringSync(), contains('"done":true'));
      expect((await nb.pendingRecovery()).entries, isEmpty, reason: 'landed, never offered or merged again');
    });

    test('a closed page\'s save to recovery is kept, not refused, while a base-less entry of it is listed', () async {
      final (x, baseText) = await twoBoxes();
      final base = readPage(baseText);
      final bx = base.nodes.first as BoxRecord;
      final by = base.nodes.last as BoxRecord;
      final entryPage = base.replaceNode(edited(bx, 'mine'));
      final nb = make();
      await nb.load();
      await RecoveryStore(rec).write(folder: pages.path, page: entryPage, baseText: null, time: DateTime.now());
      await nb.refreshRecoveryIndexForTest();
      // The closed writer deleted a box the entry holds. Over an empty base the
      // merge would bring that box back, which the old check refused; folded as
      // a conflict copy the entry's box is kept beside the writer's page.
      final mine = base.replaceNode(edited(bx, 'writer')).removeNode(by.id).withMeta(base.meta.withTitle('Kept'));
      final outcome = await nb.keepClosedForTest(mine, base, pages.path);
      expect(outcome.kind, KeepKind.kept, reason: outcome.why);
      final written = recFiles().where((f) => f.endsWith('.entry')).map((f) => readPage(jsonDecode(File(f).readAsStringSync())['page'] as String)).toList();
      final kept = written.singleWhere((p) => p.meta.title == 'Kept', orElse: () => throw TestFailure('no entry holds the writer page'));
      expect(kept.id, x);
      expect((kept.node(bx.id)! as BoxRecord).conflicts, isNotEmpty, reason: 'the entry version of the box is recorded');
    });
  });

  test('a change made elsewhere while away: both are kept', () async {
    final (nb, x, _) = await pendingEdit();
    await vanish(nb);
    quit(nb);
    final other = CanvasController(
      readPage(pageFile(away, x).readAsStringSync()),
      buildModules(),
    )..createBoxAt(const Bounds(300, 300, 0, 0));
    final theirs = other.page;
    pageFile(away, x).writeAsStringSync(writePage(theirs));
    other.dispose();
    await restore();

    final again = make();
    await again.load();
    final merged = readPage(pageFile(extra, x).readAsStringSync());
    expect(merged.nodes, hasLength(2));
    expect(merged.nodes.map((n) => n.id), containsAll(theirs.nodes.map((n) => n.id)));
    expect(recFiles(), isEmpty);
  });

  group('R-2 replay over a page file that changes while it runs', () {
    BoxRecord newerBox(String id) => BoxRecord.create(
      id: id,
      typeId: 'test.other',
      dataVersion: 1,
      bounds: const Bounds(300, 300, 100, 40),
      data: RawJson.encode({'n': 1}),
      snapshotText: 'newer',
      rev: 'r-$id',
    );

    // Adds box [id] to whatever the file holds now, as a newer generation, or
    // creates the file from [fallback] when it is absent.
    void landNewer(File f, String id, NotedPage fallback) {
      final cur = f.existsSync() ? readPage(f.readAsStringSync()) : fallback;
      f.writeAsStringSync(writePage(cur.insertNode(newerBox(id))));
    }

    Future<(Notebook, String, NotedPage, _RacingStore)> setUp1(
      void Function(int call, File f, NotedPage original) onPublish, {
      bool deleteFile = false,
    }) async {
      final (nb, x, _) = await pendingEdit();
      await vanish(nb);
      quit(nb);
      final original = readPage(pageFile(away, x).readAsStringSync());
      if (deleteFile) pageFile(away, x).deleteSync();
      await restore();
      final store = _RacingStore(extra, (call) => onPublish(call, pageFile(extra, x), original));
      return (
        make(storeFactory: (d) => samePath(d.path, extra.path) ? store : PageStore(d)),
        x,
        original,
        store,
      );
    }

    // 0190, R-2: a page that is not downloaded at the replay's re-read is never
    // read or taken for absent. The entry waits, and lands once the page is back.
    for (final stub in [true, false]) {
      test('a page evicted ${stub ? 'to a stub only' : 'but present'} at the re-read waits: the entry stays, nothing is read, the edit lands once it is back', () async {
        final (again, x, original, _) = await setUp1((_, _, _) {});
        addTearDown(() {
          storedReadObserver = null;
          debugDatalessPaths = null;
        });
        final asked = <String>[];
        again.askDownload = (p) async {
          asked.add(p);
          return null;
        };
        final reads = <String>[];
        void Function()? back;
        again.syncHook = (point, path) async {
          if (point != 'recover-reread' || back != null) return;
          final f = File(path);
          if (stub) {
            final text = f.readAsStringSync();
            final s = File('${f.parent.path}/.${f.uri.pathSegments.last}.icloud');
            f.deleteSync();
            s.writeAsStringSync('');
            back = () {
              s.deleteSync();
              f.writeAsStringSync(text);
            };
          } else {
            debugMarkDataless(path);
            back = () => debugUnmarkDataless(path);
          }
          storedReadObserver = (p) {
            if (p.endsWith('$x.canvas')) reads.add(p);
          };
        };
        await again.load();
        expect(back, isNotNull);
        expect(recFiles(), isNotEmpty, reason: 'the entry stays');
        expect(reads, isEmpty, reason: 'nothing was read');
        expect(asked, contains(isPath(pageFile(extra, x).path)));
        back!();
        await again.recoverNowForTest();
        expect(recFiles(), isEmpty);
        final disk = readPage(pageFile(extra, x).readAsStringSync());
        expect(disk.nodes, hasLength(original.nodes.length + 1), reason: 'the pending box landed');
      });
    }

    test('a newer generation landing before the publish is merged, not overwritten', () async {
      var entryPresent = false;
      final (again, x, original, _) = await setUp1((call, f, o) {
        if (call == 0) {
          entryPresent = recFiles().isNotEmpty;
          landNewer(f, 'newgen', o);
        }
      });
      await again.load();
      expect(entryPresent, isTrue, reason: 'the entry is still there when the publish is attempted');
      final disk = readPage(pageFile(extra, x).readAsStringSync());
      expect(disk.node('newgen'), isNotNull, reason: 'the newer edits survive');
      expect(disk.nodes, hasLength(original.nodes.length + 2)); // the pending box and theirs
      expect(recFiles(), isEmpty);
    });

    test('a page absent at the read is published only if still absent', () async {
      final (again, x, original, store) = await setUp1((call, f, o) {
        if (call == 0) landNewer(f, 'newgen', o);
      }, deleteFile: true);
      await again.load();
      final disk = readPage(pageFile(extra, x).readAsStringSync());
      expect(disk.node('newgen'), isNotNull, reason: 'the file that appeared is merged, not replaced');
      expect(disk.nodes, hasLength(original.nodes.length + 2)); // the pending box and theirs
      expect(store.calls, 2);
      expect(recFiles(), isEmpty);
    });

    test('a write landing after the publish: their deletion is flagged, the entry is retired, after a reload too', () async {
      final (again, x, _, _) = await setUp1((_, _, _) {});
      again.syncHook = (point, path) async {
        if (point != 'recover-published') return;
        final f = File(path);
        final cur = readPage(f.readAsStringSync());
        expect(cur.nodes, hasLength(1));
        f.writeAsStringSync(writePage(cur.removeNode(cur.nodes.single.id))); // they delete it
      };
      await again.load();
      final box = readPage(pageFile(extra, x).readAsStringSync()).nodes.single as BoxRecord;
      expect(box.conflicts.single.deleted, isTrue, reason: 'their deletion stands as a flag, the edit is kept');
      expect(recFiles(), isEmpty, reason: 'its edits are held: the entry goes (0130)');
      expect(again.recoveryProblems, isEmpty, reason: 'the conflict is the indication');

      quit(again);
      final third = make();
      await third.load();
      final again2 = readPage(pageFile(extra, x).readAsStringSync());
      expect(again2.nodes, hasLength(1));
      expect((again2.nodes.single as BoxRecord).conflicts, hasLength(1));
      expect(third.recoveryProblems, isEmpty);
      expect((await third.pendingRecovery()).entries, isEmpty);
    });

    test('a landed page that can never be read back stays as an entry, listed, and is retried', () async {
      final (nb, x, _) = await pendingEdit();
      await vanish(nb);
      quit(nb);
      await restore();
      var failing = true;
      final again = make(
        storeFactory: (d) => samePath(d.path, extra.path) ? _FlakyReadStore(d, () => failing) : PageStore(d),
      );
      await again.load();
      expect(readPage(pageFile(extra, x).readAsStringSync()).nodes, hasLength(1));
      expect(recFiles(), isNotEmpty, reason: 'never read back: the edits are held only by the entry');
      expect(again.recoveryProblems, hasLength(1));
      expect(again.recoveryProblems.single, contains("can't be checked just now"));
      expect(again.recoveryDamaged.map((d) => d.reason).join('\n'), contains('Recovery is waiting:'));
      failing = false;
      await again.recoverNowForTest();
      expect(recFiles(), isEmpty, reason: 'settled once the file reads');
      expect(again.recoveryProblems, isEmpty);
    });

    test('a read-back that fails once is retried', () async {
      var failures = 1;
      final (nb, x, _) = await pendingEdit();
      await vanish(nb);
      quit(nb);
      await restore();
      final again = make(
        storeFactory: (d) => samePath(d.path, extra.path) ? _FlakyReadStore(d, () => failures-- > 0) : PageStore(d),
      );
      await again.load();
      expect(failures, lessThan(0), reason: 'the read-back threw once');
      expect(readPage(pageFile(extra, x).readAsStringSync()).nodes, hasLength(1));
      expect(recFiles(), isEmpty);
    });

    test('a reread that fails once is retried', () async {
      final (nb, x, _) = await pendingEdit();
      await vanish(nb);
      quit(nb);
      await restore();
      final again = make();
      var failed = false;
      await IOOverrides.runZoned(
        () => again.load(),
        createFile: (p) => _FlakyFile(Zone.root.run(() => File(p)), () {
          if (failed || !p.endsWith('$x.canvas')) return false;
          return failed = true;
        }),
      );
      expect(failed, isTrue);
      expect(readPage(pageFile(extra, x).readAsStringSync()).nodes, hasLength(1));
      expect(recFiles(), isEmpty);
    });

    test('a scan started by a watcher does not run during the replay\'s replace', () async {
      final (nb, x, _) = await pendingEdit();
      await vanish(nb);
      quit(nb);
      await restore();
      final store = _OverlapStore(extra);
      late final Notebook again;
      final stray = '${extra.path}/stray-name.canvas';
      store.trigger = () {
        // A file the watcher reports, named other than its page id: looking at
        // it makes the store scan the folder to find it.
        File(stray).writeAsStringSync(
          writePage(NotedPage.create(PageMeta.create(id: 'strayid', title: 's', order: 5))),
        );
        unawaited(again.checkFile(stray));
      };
      again = make(storeFactory: (d) => samePath(d.path, extra.path) ? store : PageStore(d));
      await again.load();
      await again.checkFolders(); // the queued check is done
      expect(store.scans, greaterThan(1), reason: 'the watcher check did scan');
      expect(store.overlapped, isFalse);
      expect(readPage(pageFile(extra, x).readAsStringSync()).nodes, hasLength(1));
      expect(recFiles(), isEmpty);
      expect(extra.listSync().map((f) => f.path).where((p) => p.contains('recovered')), isEmpty);
      expect(again.tree['strayid'], isNotNull);
    });

    test('the entry stays when the file keeps changing, and nothing newer is lost', () async {
      var n = 0;
      final (again, x, _, _) = await setUp1((call, f, o) => landNewer(f, 'gen${n++}', o));
      await again.load();
      final disk = readPage(pageFile(extra, x).readAsStringSync());
      for (var i = 0; i < n; i++) {
        expect(disk.node('gen$i'), isNotNull);
      }
      expect(recFiles(), isNotEmpty, reason: 'never verified: the entry is not retired');    });
  });

  group('R-2 a landed page that is changed right after', () {
    // A page of `extra` with [boxes] boxes saved (the base), and an entry that
    // moves the first box (or deletes it) and retitles the page, or whatever
    // [mineOf] makes of the base. Returns a notebook about to replay it, with
    // [onPublished] run on the file right after the publish, [beforeLoad] run
    // on it before the replay reads it, and [hook] called for every sync hook.
    Future<(Notebook, String, NotedPage)> parkedEntry(
      void Function(File f, NotedPage cur, NotedPage base)? onPublished, {
      bool deleteBox = false,
      int boxes = 1,
      String? boxType,
      NotedPage Function(NotedPage base)? mineOf,
      void Function(File f, NotedPage base)? beforeLoad,
      Future<void> Function(String point, String path)? hook,
      PageStore Function(Directory)? storeFactory,
    }) async {
      final nb = make();
      await nb.load();
      final x = await nb.createPage(folderPath: extra.path);
      await nb.flush();
      await nb.open(x);
      for (var i = 0; i < boxes; i++) {
        nb.current!.createBoxAt(Bounds(40.0 + 150 * i, 40, 0, 0));
      }
      await nb.flush();
      var baseText = pageFile(extra, x).readAsStringSync();
      if (boxType != null) {
        baseText = baseText.replaceAll('"noted.note"', '"$boxType"');
        pageFile(extra, x).writeAsStringSync(baseText);
      }
      final base = readPage(baseText);
      quit(nb);
      final box = base.nodes.first as BoxRecord;
      final NotedPage mine;
      if (mineOf != null) {
        mine = mineOf(base);
      } else {
        final m = deleteBox ? base.removeNode(box.id) : base.replaceNode(box.withBounds(const Bounds(200, 200, 30, 30)));
        mine = m.withMeta(m.meta.withTitle('Mine'));
      }
      await RecoveryStore(rec).write(folder: extra.path, page: mine, baseText: baseText, time: DateTime.now());
      beforeLoad?.call(pageFile(extra, x), base);
      final again = make(storeFactory: storeFactory);
      again.syncHook = (point, path) async {
        if (point == 'recover-published' && onPublished != null) {
          final f = File(path);
          onPublished(f, readPage(f.readAsStringSync()), base);
        }
        await hook?.call(point, path);
      };
      return (again, x, base);
    }

    // Data a note can be read from: a version with data nothing here can read is
    // kept while that is nowhere else, as it may hold a file.
    BoxRecord edited(BoxRecord b, String tag) => b.withContent(
      data: RawJson.encode({'document': {'type': 'page', 'children': <Object?>[]}, 'tag': tag}),
      dataVersion: b.dataVersion,
      snapshotText: tag,
      newRev: 'r-$tag',
    );

    NotedPage disk(String x) => readPage(pageFile(extra, x).readAsStringSync());
    BoxRecord diskBox(String x, String id) => disk(x).node(id)! as BoxRecord;
    BoxRecord first(NotedPage p) => p.nodes.first as BoxRecord;
    List<String> ids(NotedPage p) => [for (final n in p.nodes) n.id];
    bool nested(BoxRecord b) => b.conflicts.any((c) => !c.deleted && c.node!.text.contains('"conflicts"'));
    BoxRecord stripConflicts(BoxRecord b) => b.withoutConflicts();

    // A page of `pages` whose recovered edits landed, with a foreign node the
    // entry deleted back right after (a deletion holds no data, so it stays and
    // the user is told once).
    Future<(Notebook, String)> noticed() async {
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      await nb.flush();
      quit(nb);
      final withForeign = readPage(pageFile(pages, a).readAsStringSync()).insertNode(
        ForeignNode.read(
          const RawJson.trusted('{"id":"fx","type":"group","x":10,"y":10,"width":50,"height":50,"label":"keep"}'),
          fallbackId: 'fx',
        ),
      );
      final baseText = writePage(withForeign);
      pageFile(pages, a).writeAsStringSync(baseText);
      await RecoveryStore(rec).write(
        folder: pages.path,
        page: withForeign.removeNode('fx'),
        baseText: baseText,
        time: DateTime.now(),
      );
      final again = make();
      again.syncHook = (point, path) async {
        if (point == 'recover-published') File(path).writeAsStringSync(baseText);
      };
      await again.load();
      expect(again.recoveryProblems, hasLength(1));
      return (again, a);
    }

    Future<void> expectClean(Notebook nb, {String? x}) async {
      expect(recFiles(), isEmpty, reason: 'its edits are held: retired');
      expect(nb.recoveryProblems, isEmpty, reason: 'the conflict is the indication');
      if (x != null) expect((await nb.pendingRecovery()).entries, isEmpty);
    }

    // 1
    test('content put back as it was is a version conflict, also after a restart', () async {
      final (nb, x, base) = await parkedEntry(
        (f, cur, base) => f.writeAsStringSync(writePage(cur.replaceNode(base.nodes.single))),
        mineOf: (b) => b.replaceNode(edited(first(b), 'mine')),
      );
      await nb.load();
      final id = base.nodes.single.id;
      final box = diskBox(x, id);
      expect(box.rev, first(base).rev, reason: 'the other writer\'s content stays displayed');
      expect(box.conflicts, hasLength(1));
      expect(box.conflicts.single.node!.text, contains('"rev":"r-mine"'));
      expect(nb.hasConflict(x), isTrue);
      await expectClean(nb, x: x);

      final text = pageFile(extra, x).readAsStringSync();
      quit(nb);
      final third = make();
      await third.load();
      expect(third.hasConflict(x), isTrue);
      expect(third.recoveryProblems, isEmpty);
      expect(pageFile(extra, x).readAsStringSync(), text);
    });

    // 2
    test('content replaced by an unrelated version is a version conflict', () async {
      final (nb, x, base) = await parkedEntry(
        (f, cur, base) => f.writeAsStringSync(writePage(cur.replaceNode(edited(first(base), 'theirs')))),
        mineOf: (b) => b.replaceNode(edited(first(b), 'mine')),
      );
      await nb.load();
      final box = diskBox(x, base.nodes.single.id);
      expect(box.rev, 'r-theirs');
      expect(box.conflicts.single.node!.text, contains('"rev":"r-mine"'));
      expect(nb.hasConflict(x), isTrue);
      await expectClean(nb);
    });

    // 3
    test('a deleted box that is back is flagged deleted', () async {
      final (nb, x, base) = await parkedEntry(
        (f, cur, base) => f.writeAsStringSync(writePage(cur.insertNode(base.nodes.single))),
        deleteBox: true,
      );
      await nb.load();
      final box = diskBox(x, base.nodes.single.id);
      expect(box.conflicts.single.deleted, isTrue);
      expect(nb.hasConflict(x), isTrue);
      await expectClean(nb);
    });

    // 4
    test('a box the other writer removed is back with the flag', () async {
      final (nb, x, base) = await parkedEntry(
        (f, cur, base) => f.writeAsStringSync(writePage(cur.removeNode(base.nodes.single.id))),
        mineOf: (b) => b.replaceNode(edited(first(b), 'mine')),
      );
      await nb.load();
      final box = diskBox(x, base.nodes.single.id);
      expect(box.rev, 'r-mine');
      expect(box.conflicts.single.deleted, isTrue);
      expect(nb.hasConflict(x), isTrue);
      await expectClean(nb);
    });

    // 5
    test('a title and a background put back are mine\'s again, with no conflict and no notice', () async {
      final (nb, x, _) = await parkedEntry(
        (f, cur, base) => f.writeAsStringSync(writePage(base)),
        mineOf: (b) => b.withMeta(b.meta.withTitle('Mine').withBackground(PageBackground.dots)),
      );
      await nb.load();
      final d = disk(x);
      expect(d.meta.title, 'Mine');
      expect(d.meta.background, PageBackground.dots);
      expect(nb.hasConflict(x), isFalse);
      await expectClean(nb);
      quit(nb);
      final third = make();
      await third.load();
      expect(disk(x).meta.title, 'Mine');
      expect(third.recoveryProblems, isEmpty);
    });

    // 6
    test('a move put back, and an order-only edit put back, are mine\'s again', () async {
      final (nb, x, base) = await parkedEntry(
        (f, cur, base) => f.writeAsStringSync(writePage(base)),
        boxes: 2,
        mineOf: (b) => b.replaceNode(first(b).withBounds(const Bounds(300, 300, 30, 30))),
      );
      await nb.load();
      expect(diskBox(x, base.nodes.first.id).bounds, const Bounds(300, 300, 30, 30));
      expect(nb.hasConflict(x), isFalse);
      await expectClean(nb);

      // Order only: the first box goes on top.
      final (nb2, x2, base2) = await parkedEntry(
        (f, cur, base) => f.writeAsStringSync(writePage(base)),
        boxes: 2,
        mineOf: (b) => b.removeNode(b.nodes.first.id).insertNode(b.nodes.first),
      );
      await nb2.load();
      expect(ids(disk(x2)), [base2.nodes[1].id, base2.nodes[0].id]);
      expect(nb2.hasConflict(x2), isFalse);
      expect(nb2.recoveryProblems, isEmpty);
    });

    // 7
    test('a change that leaves the edits alone is not told, and no conflict', () async {
      final (nb, x, _) = await parkedEntry((f, cur, base) {
        final other = BoxRecord.create(
          id: 'otherbox',
          typeId: 'test.other',
          dataVersion: 1,
          bounds: const Bounds(300, 300, 100, 40),
          data: RawJson.encode({'n': 1}),
          snapshotText: 'other',
          rev: 'r-other',
        );
        f.writeAsStringSync(writePage(cur.insertNode(other)));
      });
      await nb.load();
      expect(recFiles(), isEmpty);
      expect(nb.recoveryProblems, isEmpty);
      expect(nb.tree[x], isNotNull);
      expect(nb.hasConflict(x), isFalse);
      expect(disk(x).node('otherbox'), isNotNull);
    });

    test('a box edited further from the entry\'s version, or moved, is not a conflict', () async {
      final (nb, x, base) = await parkedEntry(
        (f, cur, base) {
          final landed = first(cur);
          final further = edited(landed, 'further').withBounds(const Bounds(400, 400, 30, 30));
          f.writeAsStringSync(writePage(cur.replaceNode(further)));
        },
        mineOf: (b) => b.replaceNode(edited(first(b), 'mine')),
      );
      await nb.load();
      final box = diskBox(x, base.nodes.single.id);
      expect(box.rev, 'r-further');
      expect(box.conflicts, isEmpty, reason: 'derived from the entry\'s version: its content is there');
      expect(nb.hasConflict(x), isFalse);
      await expectClean(nb);

      final (nb2, x2, base2) = await parkedEntry(
        (f, cur, base) => f.writeAsStringSync(writePage(cur.replaceNode(first(cur).withBounds(const Bounds(400, 400, 30, 30))))),
        mineOf: (b) => b.replaceNode(edited(first(b), 'mine')),
      );
      await nb2.load();
      expect(diskBox(x2, base2.nodes.single.id).rev, 'r-mine');
      expect(nb2.hasConflict(x2), isFalse);
      expect(nb2.recoveryProblems, isEmpty);
    });

    // 8
    group('a kill after the conflict publish', () {
      Future<void> killed(
        String name,
        void Function(File f, NotedPage cur, NotedPage base) onPublished, {
        int boxes = 1,
        required NotedPage Function(NotedPage base) mineOf,
        void Function(File f, NotedPage base)? beforeLoad,
        void Function(NotedPage disk, NotedPage base)? check,
      }) async {
        final (nb, x, base) = await parkedEntry(
          onPublished,
          boxes: boxes,
          mineOf: mineOf,
          beforeLoad: beforeLoad,
          hook: (point, path) async {
            if (point == 'recover-conflict-published') throw const FileSystemException('killed');
          },
        );
        await nb.load();
        expect(recFiles(), isNotEmpty, reason: '$name: the entry was not deleted');
        final afterKill = pageFile(extra, x).readAsStringSync();
        expect(readPage(afterKill).nodes.any((n) => n is BoxRecord && n.isConflicted), isTrue, reason: name);
        quit(nb);

        final third = make();
        await third.load();
        expect(pageFile(extra, x).readAsStringSync(), afterKill, reason: '$name: the replay changed nothing');
        expect(recFiles(), isEmpty, reason: '$name: the entry retired');
        expect(third.recoveryProblems, isEmpty, reason: name);
        final d = disk(x);
        for (final n in d.nodes) {
          if (n is BoxRecord) expect(nested(n), isFalse, reason: '$name: no nesting');
        }
        check?.call(d, base);
      }

      test('content put back', () async {
        await killed(
          'put back',
          (f, cur, base) => f.writeAsStringSync(writePage(cur.replaceNode(base.nodes.single))),
          mineOf: (b) => b.replaceNode(edited(first(b), 'mine')),
          check: (d, base) {
            expect(first(d).rev, first(base).rev, reason: 'the other writer\'s version is displayed');
            expect(first(d).conflicts, hasLength(1));
          },
        );
      });

      test('with a move in mine', () async {
        await killed(
          'move',
          (f, cur, base) => f.writeAsStringSync(writePage(base)),
          mineOf: (b) => b.replaceNode(edited(first(b), 'mine').withBounds(const Bounds(250, 250, 30, 30))),
          check: (d, base) {
            expect(first(d).bounds, const Bounds(250, 250, 30, 30));
            expect(first(d).conflicts, hasLength(1));
          },
        );
      });

      test('with the bounds taken from theirs at landing', () async {
        await killed(
          'theirs bounds',
          (f, cur, base) => f.writeAsStringSync(writePage(base)),
          beforeLoad: (f, base) => f.writeAsStringSync(
            writePage(base.replaceNode(first(base).withBounds(const Bounds(500, 500, 40, 40)))),
          ),
          mineOf: (b) => b.replaceNode(edited(first(b), 'mine')),
          check: (d, base) => expect(first(d).conflicts, hasLength(1)),
        );
      });

      test('a flagged box (the other writer deleted it)', () async {
        await killed(
          'flagged',
          (f, cur, base) => f.writeAsStringSync(writePage(cur.removeNode(base.nodes.single.id))),
          mineOf: (b) => b.replaceNode(edited(first(b), 'mine')),
          check: (d, base) {
            expect(d.nodes, hasLength(1));
            expect(first(d).conflicts.single.deleted, isTrue);
          },
        );
      });

      test('a removed box that is not the last node', () async {
        await killed(
          'removed',
          (f, cur, base) => f.writeAsStringSync(writePage(base)),
          boxes: 3,
          mineOf: (b) => b.removeNode(b.nodes.first.id),
          check: (d, base) {
            expect(ids(d), ids(base));
            expect(first(d).conflicts.single.deleted, isTrue);
          },
        );
      });

      test('mine displayed with theirs recorded', () async {
        // The file already holds another version at landing (a conflict shown
        // as mine with theirs recorded); then a third overwrites it.
        await killed(
          'mine displayed',
          (f, cur, base) => f.writeAsStringSync(writePage(cur.replaceNode(edited(first(base), 'third')))),
          beforeLoad: (f, base) => f.writeAsStringSync(writePage(base.replaceNode(edited(first(base), 'theirs')))),
          mineOf: (b) => b.replaceNode(edited(first(b), 'mine')),
          check: (d, base) {
            expect(first(d).rev, 'r-third');
            expect(first(d).conflicts.length, greaterThanOrEqualTo(2), reason: 'mine and theirs both recorded');
          },
        );
      });

      // The user's box records B, which records C; the other writer's file shows a
      // bare B (Codex 2026-12-17 design-review-3 R-2).
      NotedPage recordsNested(NotedPage b) {
        final c = edited(first(b), 'theirs C');
        final v = edited(first(b), 'theirs B').withConflict(BoxConflict.other(node: c.toRaw(), at: 1));
        return b.replaceNode(edited(first(b), 'mine').withConflict(BoxConflict.other(node: v.toRaw(), at: 2)));
      }

      void showsBare(File f, NotedPage cur, NotedPage base) =>
          f.writeAsStringSync(writePage(cur.replaceNode(edited(first(base), 'theirs B'))));

      void holdsNested(NotedPage d, NotedPage base) {
        expect(first(d).rev, edited(first(base), 'theirs B').rev);
        expect(first(d).conflicts.map((k) => k.node), contains(edited(first(base), 'theirs C').toRaw()));
      }

      test('a recorded version shown without the one it records', () async {
        await killed('nested', showsBare, mineOf: recordsNested, check: holdsNested);
      });

      test('a recorded version shown without the one it records, and no kill', () async {
        final (nb, x, base) = await parkedEntry(showsBare, mineOf: recordsNested);
        await nb.load();
        holdsNested(disk(x), base);
        await expectClean(nb);
      });

      // Codex 2026-12-29 discovery-2 R-5.
      test('a recorded version that records a deletion, shown in the file with mine recorded: the entry goes', () async {
        BoxRecord version(NotedPage base, String text) => edited(first(base), text);
        final (nb, x, base) = await parkedEntry(
          null,
          mineOf: (b) => b.replaceNode(
            version(b, 'mine').withConflict(
              BoxConflict.other(node: version(b, 'theirs B').withConflict(BoxConflict.deleted(at: 1)).toRaw(), at: 2),
            ),
          ),
          beforeLoad: (f, b) => f.writeAsStringSync(
            writePage(b.replaceNode(version(b, 'theirs B').withConflict(BoxConflict.other(node: version(b, 'mine').toRaw(), at: 3)))),
          ),
        );
        await nb.load();
        expect(first(disk(x)).rev, version(base, 'theirs B').rev);
        expect(first(disk(x)).conflicts.map((k) => k.node), [version(base, 'mine').toRaw()]);
        await expectClean(nb);
      });
    });

    // 9
    test('another write between the read and the publish: the loop goes round and keeps their bytes', () async {
      var wrote = false;
      final (nb, x, _) = await parkedEntry(
        (f, cur, base) => f.writeAsStringSync(writePage(cur.replaceNode(base.nodes.single))),
        mineOf: (b) => b.replaceNode(edited(first(b), 'mine')),
        hook: (point, path) async {
          if (point != 'recover-conflict-before-publish' || wrote) return;
          wrote = true;
          final f = File(path);
          final other = BoxRecord.create(
            id: 'late',
            typeId: 'test.other',
            dataVersion: 1,
            bounds: const Bounds(300, 300, 100, 40),
            data: RawJson.encode({'n': 1}),
            snapshotText: 'late',
            rev: 'r-late',
          );
          f.writeAsStringSync(writePage(readPage(f.readAsStringSync()).insertNode(other)));
        },
      );
      await nb.load();
      expect(wrote, isTrue);
      final d = disk(x);
      expect(d.node('late'), isNotNull, reason: 'the new writer\'s bytes are in the result');
      expect(first(d).conflicts, hasLength(1));
      await expectClean(nb);
    });

    // 10
    group('a read-back that can not be read as the page', () {
      for (final kind in ['not json', 'not utf-8', 'newer format', 'another page']) {
        test(kind, () async {
          final (nb, x, base) = await parkedEntry((f, cur, base) {
            switch (kind) {
              case 'not json':
                f.writeAsStringSync('{ nope');
              case 'not utf-8':
                f.writeAsBytesSync([0x7b, 0xff, 0xfe, 0x7d]);
              case 'newer format':
                f.writeAsStringSync(writePage(cur).replaceFirst(RegExp(r'"format"\s*:\s*1'), '"format":99'));
              default:
                f.writeAsStringSync(writePage(NotedPage.create(PageMeta.create(id: 'other', title: 'o', order: 0))));
            }
          });
          await nb.load();
          expect(recFiles(), isEmpty, reason: 'the edits are in the copy: retired');
          final copies = extra
              .listSync()
              .whereType<File>()
              .where((f) => f.path.contains('$x-undo-') && f.path.endsWith('.canvas'))
              .toList();
          expect(copies, hasLength(1), reason: 'a conflict copy holds the edits');
          final copy = readPage(copies.single.readAsStringSync());
          expect(copy.meta.title, 'Mine');
          expect(first(copy).bounds, const Bounds(200, 200, 30, 30));
          expect(first(copy).id, base.nodes.first.id);
          // The page file itself is untouched.
          final raw = pageFile(extra, x).readAsBytesSync();
          if (kind == 'not utf-8') expect(raw, [0x7b, 0xff, 0xfe, 0x7d]);
          if (kind == 'not json') expect(String.fromCharCodes(raw), '{ nope');
          final own = nb.recoveryOwnDamaged;
          expect(own, hasLength(1), reason: 'counted by the quit notice and listed in Can\'t open');
          expect(own.single.reason, contains('saved, but the page was then changed'));
          expect(own.single.reason, contains(copies.single.uri.pathSegments.last));
          expect(nb.hasLandedNotice(pageFile(extra, x).path), isTrue);
          // A rescan of the file or the folder does not drop or double it.
          await nb.checkFile(pageFile(extra, x).path);
          await nb.checkFolders();
          expect(nb.recoveryOwnDamaged, hasLength(1));
          expect(extra.listSync().whereType<File>().where((f) => f.path.contains('$x-undo-')), hasLength(1));
        });
      }

      test('a crash after the copy, before the entry is deleted: the real entry replays both ways', () async {
        final (nb, x, _) = await parkedEntry((f, cur, base) => f.writeAsStringSync('{ nope'));
        final entryFile = File(recFiles().singleWhere((p) => p.endsWith('.entry')));
        final entryBytes = entryFile.readAsBytesSync();
        await nb.load();
        expect(recFiles(), isEmpty);
        final copy = extra.listSync().whereType<File>().firstWhere((f) => f.path.contains('$x-undo-'));
        final copyText = copy.readAsStringSync();
        quit(nb);
        await endedWork(nb);

        // The entry is back (the delete never happened). The original is still
        // unreadable and the copy is not found: the entry stays, listed.
        entryFile.writeAsBytesSync(entryBytes);
        final hidden = File('${copy.path}.hidden');
        await userMove(copy, hidden.path);
        final again = make();
        await again.load();
        expect(recFiles().where((p) => p.endsWith('.entry')), isNotEmpty);
        expect(again.recoveryProblems, isNotEmpty);

        // A scan adopts the lone copy as the page: the entry merges into it and goes.
        quit(again);
        await userMove(hidden, copy.path);
        final third = make();
        await third.load();
        expect(recFiles().where((p) => p.endsWith('.entry')), isEmpty);
        expect(copy.readAsStringSync(), copyText, reason: 'the copy already holds the edits');
        expect(pageFile(extra, x).readAsStringSync(), '{ nope', reason: 'the original is untouched');
        expect(third.recoveryProblems, isEmpty);
      });
    });

    // 11
    group('not settled yet', () {
      test('a copy that fails to publish keeps the entry, listed; the retry does not merge again', () async {
        var publishes = 0;
        var failCopy = true;
        final (nb, x, _) = await parkedEntry(
          (f, cur, base) => f.writeAsStringSync('{ nope'),
          hook: (point, path) async {
            if (point == 'recover-before-publish') publishes++;
            if (point == 'undo-copy-before-publish' && failCopy) throw const FileSystemException('injected');
          },
        );
        await nb.load();
        expect(recFiles(), isNotEmpty, reason: 'nothing holds the edits but the entry');
        expect(nb.recoveryProblems, hasLength(1));
        expect(publishes, 1);
        await nb.recoverNowForTest();
        expect(publishes, 1, reason: 'the retry settles, it does not merge again');
        failCopy = false;
        await nb.recoverNowForTest();
        expect(publishes, 1);
        expect(recFiles(), isEmpty);
        expect(extra.listSync().whereType<File>().where((f) => f.path.contains('$x-undo-')), hasLength(1));
      });

      test('a landed page waiting to be settled is not offered for discarding as unlandable', () async {
        final toggle = _ToggleStore(extra);
        final (nb, x, _) = await parkedEntry(
          (f, cur, base) => f.writeAsStringSync(writePage(cur.replaceNode(base.nodes.single))),
          mineOf: (b) => b.replaceNode(edited(first(b), 'mine')),
          hook: (point, path) async {
            if (point == 'recover-published') toggle.failWrite = true;
          },
          storeFactory: (d) => samePath(d.path, extra.path) ? toggle : PageStore(d),
        );
        await nb.load();
        expect(recFiles(), isNotEmpty);
        await nb.open(x);
        expect(nb.trouble.kind, TroubleKind.preview, reason: 'the kept changes are shown');
        expect(nb.trouble.canDiscardKept, isFalse, reason: 'the page landed; discarding would drop nothing but is not a refusal');
      });

      test('the backoff timer retries an entry that could not be settled', () async {
        var failing = true;
        var publishes = 0;
        final (nb, x, _) = await parkedEntry(
          null,
          hook: (point, path) async {
            if (point == 'recover-before-publish') publishes++;
          },
          storeFactory: (d) => samePath(d.path, extra.path) ? _FlakyReadStore(d, () => failing) : PageStore(d),
        );
        await nb.load();
        expect(recFiles(), isNotEmpty);
        expect(nb.recoveryProblems, hasLength(1));
        failing = false;
        // The entry is removed before the retry ends and clears its problem,
        // so wait for both.
        for (var i = 0; i < 100 && (recFiles().isNotEmpty || nb.recoveryProblems.isNotEmpty); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(recFiles(), isEmpty, reason: 'the timer settled it once the file reads');
        expect(publishes, 1);
        expect(nb.recoveryProblems, isEmpty);
        expect(disk(x).meta.title, 'Mine');
      });

      test('a write that throws keeps the entry; the retry settles', () async {
        final toggle = _ToggleStore(extra);
        var publishes = 0;
        final (nb, x, _) = await parkedEntry(
          (f, cur, base) => f.writeAsStringSync(writePage(cur.replaceNode(base.nodes.single))),
          mineOf: (b) => b.replaceNode(edited(first(b), 'mine')),
          hook: (point, path) async {
            if (point == 'recover-before-publish') publishes++;
            if (point == 'recover-published') toggle.failWrite = true;
          },
          storeFactory: (d) => samePath(d.path, extra.path) ? toggle : PageStore(d),
        );
        await nb.load();
        expect(recFiles(), isNotEmpty);
        expect(nb.recoveryProblems, hasLength(1));
        toggle.failWrite = false;
        await nb.recoverNowForTest();
        expect(publishes, 1);
        expect(recFiles(), isEmpty);
        expect(first(disk(x)).conflicts, hasLength(1));
        expect(nb.recoveryProblems, isEmpty);
      });
    });

    // P6: the settle state is written into the entry, so a restart finds it.
    // The notebook is ended inside the store's delete (no catch path runs).
    group('P6 the settle state survives a restart', () {
      var publishes = 0;

      // Replays an entry whose page another writer then changes ([onPublished]);
      // the notebook is ended at the entry's first delete. Returns the page.
      Future<String> endedInDelete(
        void Function(File f, NotedPage cur, NotedPage base) onPublished, {
        NotedPage Function(NotedPage base)? mineOf,
        PageStore? store,
      }) async {
        late Notebook first;
        final (n, x, _) = await parkedEntry(
          onPublished,
          mineOf: mineOf ?? (b) => b.replaceNode(edited(b.nodes.first as BoxRecord, 'mine')),
          storeFactory: store == null ? null : (d) => samePath(d.path, extra.path) ? store : PageStore(d),
          hook: (point, path) async {
            if (point == 'recover-published') {
              var ended = false;
              first.recoveryStoreForTest!.hook = (p) async {
                // The delete fails and so does every mark write after it: as if the
                // process had ended inside the delete (no catch path leaves a trace).
                if (p == 'delete') ended = true;
                if (ended && (p == 'delete' || p == 'mark-landed')) throw const FileSystemException('the process ends');
              };
            }
          },
        );
        first = n;
        await n.load();
        quit(first);
        return x;
      }

      Notebook restart() {
        publishes = 0;
        final again = make();
        again.syncHook = (point, path) async {
          if (point == 'recover-before-publish') publishes++;
        };
        return again;
      }

      String entryText() => File(recFiles().singleWhere((p) => p.endsWith('.entry'))).readAsStringSync();

      setUp(() => publishes = 0);

      test('the page replaced after landing: the restart merges nothing, records the lost edits, retires', () async {
        final x = await endedInDelete((f, cur, base) => f.writeAsStringSync(writePage(cur.replaceNode(base.nodes.single))));
        expect(recFiles().where((p) => p.endsWith('.entry')), hasLength(1), reason: 'the entry is left');
        expect(entryText(), contains('"landed"'), reason: 'with its settle mark');
        final again = restart();
        await again.load();
        expect(publishes, 0, reason: 'nothing is merged on the first pass');
        expect(recFiles().where((p) => p.endsWith('.entry')), isEmpty, reason: 'settled and retired');
        expect(first(disk(x)).conflicts, hasLength(1), reason: 'the lost edits are recorded (0156)');
      });

      test('3a: the page turned unreadable: the restart reuses the copy beside it (no second copy)', () async {
        final x = await endedInDelete((f, cur, base) => f.writeAsStringSync('{ nope'));
        List<File> copies() => extra.listSync().whereType<File>().where((f) => f.path.contains('$x-undo-')).toList();
        expect(copies(), hasLength(1));
        expect(entryText(), contains('"copy"'));
        final again = restart();
        await again.load();
        expect(publishes, 0);
        expect(copies(), hasLength(1), reason: 'the copy of the first pass is the one kept');
        expect(recFiles().where((p) => p.endsWith('.entry')), isEmpty);
        expect(pageFile(extra, x).readAsStringSync(), '{ nope', reason: 'the original is untouched');
      });

      // A hand-made mark on an entry waiting in the recovery folder.
      Future<(String, NotedPage)> markedEntry(Map<String, Object?> landed) async {
        final nb = make();
        await nb.load();
        final x = await nb.createPage(folderPath: extra.path);
        await nb.flush();
        await nb.open(x);
        nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
        await nb.flush();
        final baseText = pageFile(extra, x).readAsStringSync();
        final base = readPage(baseText);
        quit(nb);
        final mine = base.replaceNode(edited(base.nodes.first as BoxRecord, 'mine'));
        await RecoveryStore(rec).write(folder: extra.path, page: mine, baseText: baseText, time: DateTime.now());
        final f = File(recFiles().firstWhere((p) => p.endsWith('.entry')));
        final meta = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
        meta['landed'] = {for (final e in (landed..['out'] ??= baseText).entries) e.key: e.value == '@base' ? baseText : e.value};
        f.writeAsStringSync(jsonEncode(meta));
        return (x, base);
      }

      test('a landed state that cannot be read: the entry waits, is listed, and is never settled, merged or deleted', () async {
        final (x, _) = await markedEntry({'theirs': 'not a page'});
        final before = entryText();
        final again = restart();
        await again.load();
        await again.recoverNowForTest();
        expect(publishes, 0);
        expect(entryText(), before, reason: 'the entry is as it was');
        expect(again.recoveryProblems.join(' '), contains('landed state kept with the edits'));
        await again.open(x);
        expect(again.trouble.kind, TroubleKind.preview, reason: 'still waiting: previewed');
        expect(entryText(), before);
      });

      // Regression guard: a settle entry that was only on disk (adopted after a
      // restart) is still waiting: previewed, never replaced or deleted, and the
      // delete-page question asks.
      test('a persisted settle mark after a restart: preview; a failed save of another page and the delete question leave the entry alone', () async {
        final toggle = _ToggleStore(extra);
        final x = await endedInDelete(
          (f, cur, base) => f.writeAsStringSync(writePage(cur.replaceNode(base.nodes.single))),
          store: toggle,
        );
        final markedPath = recFiles().singleWhere((p) => p.endsWith('.entry'));
        String markedText() => File(markedPath).readAsStringSync(); // a second entry comes later; listing order differs by OS
        final marked = markedText();
        expect(marked, contains('"landed"'));
        const y = 'ypage'; // another page of the same folder
        pageFile(extra, y).writeAsStringSync(writePage(NotedPage.create(PageMeta.create(id: y, title: 'y', order: 5))));
        final again = make(storeFactory: (d) => samePath(d.path, extra.path) ? toggle : PageStore(d));
        again.recoveryStoreForTest!.hook = (p) async {
          if (p == 'delete') throw const FileSystemException('the delete fails'); // the entry stays
        };
        await again.load();
        await again.checkFolders();
        toggle.failWrite = true; // nothing can be written into a page of this folder any more
        await again.open(x);
        expect(again.trouble.kind, TroubleKind.preview, reason: 'adopted, still waiting');
        expect(markedText(), marked, reason: 'the entry is as it was');
        await again.open(y);
        again.current!.createBoxAt(const Bounds(40, 40, 0, 0));
        await again.flush(); // the save of the other page fails and is kept
        final entries = recFiles().where((p) => p.endsWith('.entry')).toList();
        expect(entries, hasLength(2), reason: 'the other page was kept beside it');
        expect(markedText(), marked, reason: 'the marked entry is neither replaced nor folded');
        expect(entries, contains(markedPath), reason: 'the marked entry is one of them, under its own name');
        final asked = <UserQuestion>[];
        again.questioner = (q, t) async {
          asked.add(q);
          return false;
        };
        try {
          await again.delete(x);
        } on Object {
          // The user said no.
        }
        expect(asked, [UserQuestion.deleteKept], reason: 'the entry is still waiting');
        expect(markedText(), marked);
      });


      // H: a move's exact copy carries the settle mark, so a crash between the
      // copy and the victim's delete (here: the delete and every mark write
      // after it fail) never merges the landed edits again.
      test('a moved page with a settle entry: the copy in the new folder carries the mark and nothing is merged again after a restart', () async {
        final x = await endedInDelete((f, cur, base) => f.writeAsStringSync(writePage(cur.replaceNode(base.nodes.single))));
        final again = restart();
        again.recoveryStoreForTest!.hook = (p) async {
          if (p == 'delete') throw const FileSystemException('the delete fails'); // the entry stays after its settle
        };
        await again.load();
        expect(again.landedTextCount, 1, reason: 'adopted from the mark');
        var crashed = false;
        again.recoveryStoreForTest!.hook = (p) async {
          if (p == 'delete') crashed = true;
          if (crashed && (p == 'delete' || p == 'mark-landed')) throw const FileSystemException('the process ends');
        };
        expect(await again.moveToFolder(x, pages.path), isTrue);
        again.recoveryStoreForTest!.hook = null;
        final left = [for (final p in recFiles().where((p) => p.endsWith('.entry'))) File(p).readAsStringSync()];
        expect(left, hasLength(2), reason: 'the victim stays (its delete failed) beside the copy');
        expect(left.every((t) => t.contains('"landed"')), isTrue, reason: 'both carry the mark');
        quit(again);
        final third = restart();
        await third.load();
        await third.recoverNowForTest();
        expect(publishes, 0, reason: 'the landed edits were not merged again');
      });

      // Another device moved the page from folder A (extra) to B (pages) while
      // the marked entry waited in A.
      Future<String> markedThenMoved() async {
        // The entry adds a box; after the landing the box is deleted. Merged again
        // without its mark, the box would come back with no conflict.
        final x = await endedInDelete(
          (f, cur, base) => f.writeAsStringSync(writePage(cur.removeNode('added1'))),
          mineOf: (b) => b.insertNode(
            BoxRecord.create(
              id: 'added1',
              typeId: 'test.other',
              dataVersion: 1,
              bounds: const Bounds(300, 300, 100, 40),
              data: RawJson.encode({'n': 1}),
              snapshotText: 'added',
              rev: 'r-added1',
            ),
          ),
        );
        expect(entryText(), contains('"landed"'));
        final src = pageFile(extra, x);
        pageFile(pages, x).writeAsStringSync(src.readAsStringSync());
        await userDelete(src);
        return x;
      }

      // As if another device accepted the deletion of the box in the new folder.
      void deletedInB(String x) {
        final f = pageFile(pages, x);
        f.writeAsStringSync(writePage(readPage(f.readAsStringSync()).removeNode('added1')));
      }

      void expectBoxBackFlagged(String x) {
        final d = readPage(pageFile(pages, x).readAsStringSync());
        final added = d.nodes.whereType<BoxRecord>().where((n) => n.id == 'added1');
        expect(added.single.conflicts.single.deleted, isTrue, reason: 'the box deleted after the landing is back only with its deletion conflict (0156)');
      }

      test('a marked entry whose page another device moved: the re-keyed copy keeps the mark, nothing is merged, the lost edits are recorded', () async {
        final x = await markedThenMoved();
        deletedInB(x);
        final again = restart();
        await again.load();
        await again.recoverNowForTest();
        expect(publishes, 0, reason: 'the deleted box does not return: nothing is merged (0156)');
        expect(recFiles().where((p) => p.endsWith('.entry')), isEmpty, reason: 'settled and retired');
        expectBoxBackFlagged(x);
      });

      test('a marked entry re-keyed to the moved page: the copy is marked on disk before the source goes', () async {
        final x = await markedThenMoved();
        deletedInB(x);
        final again = restart();
        // Nothing is deleted or merged in this pass: what is on disk is what a restart finds.
        again.recoveryStoreForTest!.hook = (p) async {
          if (p == 'delete') throw const FileSystemException('the delete fails');
        };
        again.syncHook = (point, path) async {
          if (point == 'recover-reread') throw const FileSystemException('the replay stops');
        };
        await again.load();
        final texts = [for (final p in recFiles().where((p) => p.endsWith('.entry'))) File(p).readAsStringSync()];
        expect(texts, hasLength(2), reason: 'the source stays (its delete failed) beside the copy');
        expect(texts.every((t) => t.contains('"landed"')), isTrue, reason: 'no unmarked generation exists');
        quit(again);
        final third = restart();
        await third.load();
        await third.recoverNowForTest();
        expect(recFiles().where((p) => p.endsWith('.entry')), isEmpty, reason: 'the source and the copy are settled and retired');
        expect(publishes, 0, reason: 'nothing is merged after the crash');
        expectBoxBackFlagged(x);
      });

      test('the write of the marked copy fails: the source stays and no copy exists', () async {
        await markedThenMoved();
        final src = entryText();
        final again = restart();
        again.recoveryStoreForTest!.hook = (p) async {
          if (p == 'write') throw const FileSystemException('the write fails');
        };
        await again.load();
        final texts = [for (final p in recFiles().where((p) => p.endsWith('.entry'))) File(p).readAsStringSync()];
        expect(texts, hasLength(1), reason: 'only the source is left');
        expect(texts.single, src, reason: 'the marked source is as it was');
        expect(publishes, 0);
      });

      test('a marked source with a non-matching entry in the new folder: not merged into it, and it stays', () async {
        final x = await markedThenMoved();
        final marked = entryText();
        final other = readPage(pageFile(pages, x).readAsStringSync());
        final theirs = other.replaceNode(edited(other.nodes.first as BoxRecord, 'other'));
        await RecoveryStore(rec).write(folder: pages.path, page: theirs, baseText: pageFile(pages, x).readAsStringSync(), time: DateTime.now());
        final again = restart();
        again.recoveryStoreForTest!.hook = (p) async {
          if (p == 'delete') throw const FileSystemException('nothing is deleted here');
        };
        await again.load();
        final texts = [for (final p in recFiles().where((p) => p.endsWith('.entry'))) File(p).readAsStringSync()];
        expect(texts, contains(marked), reason: 'the marked source stays where it is');
        expect(texts, hasLength(2), reason: 'the entry already in the new folder, and the source: no third generation');
      });

      test('a marked source that waited on another entry of the new folder is re-keyed and lands once that entry has gone', () async {
        final x = await markedThenMoved();
        deletedInB(x);
        final text = pageFile(pages, x).readAsStringSync();
        final other = readPage(text);
        await RecoveryStore(rec).write(folder: pages.path, page: other.insertNode(BoxRecord.create(id: 'extra1', typeId: 'test.other', dataVersion: 1, bounds: const Bounds(0, 0, 10, 10), data: RawJson.encode({'n': 2}), snapshotText: 'e', rev: 'r-e')), baseText: text, time: DateTime.now());
        final again = restart();
        again.recoveryStoreForTest!.hook = (p) async {
          if (p == 'delete') throw const FileSystemException('nothing is deleted yet');
        };
        await again.load();
        expect(recFiles().where((p) => p.endsWith('.entry')), hasLength(2), reason: 'the source waits');
        again.recoveryStoreForTest!.hook = null;
        await again.recoverNowForTest();
        await again.recoverNowForTest(); // the next pass, as the backoff does
        expect(recFiles().where((p) => p.endsWith('.entry')), isEmpty, reason: 'the other entry is gone, the source is re-keyed and settled');
        expectBoxBackFlagged(x);
      });

      test('the copy of a marked source stops being written (a crash at the tmp file): the tmp is marked, and the restart settles without a merge', () async {
        final x = await markedThenMoved();
        deletedInB(x);
        final again = restart();
        again.recoveryStoreForTest!.hook = (p) async {
          if (p == 'tmp-written') throw const FileSystemException('the process ends');
        };
        await again.load();
        final tmps = recFiles().where((p) => p.endsWith('.tmp')).toList();
        expect(tmps, hasLength(1));
        expect(File(tmps.single).readAsStringSync(), contains('"landed"'), reason: 'a complete tmp is never unmarked');
        expect(recFiles().where((p) => p.endsWith('.entry')), hasLength(1), reason: 'the source stays');
        quit(again);
        final third = restart();
        await third.load();
        await third.recoverNowForTest();
        expect(recFiles().where((p) => p.endsWith('.entry') || p.endsWith('.tmp')), isEmpty);
        expect(publishes, 0);
        expectBoxBackFlagged(x);
      });

      test('the copy of a marked source does not read back: it is removed, the source stays', () async {
        final x = await markedThenMoved();
        deletedInB(x);
        final src = entryText();
        final again = restart();
        again.recoveryStoreForTest!.hook = (p) async {
          if (p != 'verify') return;
          for (final f in recFiles().where((f) => f.endsWith('.entry') && File(f).readAsStringSync() != src)) {
            File(f).deleteSync();
          }
        };
        await again.load();
        final texts = [for (final p in recFiles().where((p) => p.endsWith('.entry'))) File(p).readAsStringSync()];
        expect(texts, [src], reason: 'only the marked source is left');
        expect(publishes, 0);
      });

      test('a copy name that leaves the folder is ignored', () async {
        final (x, _) = await markedEntry({'theirs': null, 'copy': '../x'});
        pageFile(extra, x).writeAsStringSync('{ nope'); // unreadable: the copy name is resolved
        final s = RecoveryStore(rec);
        await s.list();
        expect(s.indexEntries.single.landed, isNotNull, reason: 'the mark is read');
        expect(s.indexEntries.single.landed!.copyName, isNull, reason: 'its copy name is not');
        final again = restart();
        await again.load();
        expect(publishes, 0, reason: 'settled from the mark, not merged');
        expect(recFiles().where((p) => p.endsWith('.entry')), isEmpty, reason: 'settled and retired');
        expect(File('${extra.parent.path}/x').existsSync(), isFalse, reason: 'nothing was made outside the folder');
        expect(extra.listSync().whereType<File>().where((f) => f.path.contains('$x-undo-')), hasLength(1), reason: 'the copy is beside the page');
        expect(x, isNotEmpty);
      });

      // Review: the move carries the in-memory state, not the file's mark. A
      // mark that was cleared in memory (its clearing failed on disk) is not
      // carried back to the copy in the new folder.
      test('a moved page whose mark was cleared in memory: the copy carries no mark', () async {
        final (x, _) = await markedEntry({'theirs': '@base'});
        final again = restart();
        again.recoveryStoreForTest!.hook = (p) async {
          if (p == 'mark-landed') throw const FileSystemException('the clear fails');
        };
        await again.load();
        expect(entryText(), contains('"landed"'), reason: 'the clear failed: the mark is still on disk');
        expect(again.landedTextCount, 0, reason: 'cleared in memory');
        again.recoveryStoreForTest!.hook = null;
        expect(await again.moveToFolder(x, pages.path), isTrue);
        final copies = [for (final p in recFiles().where((p) => p.endsWith('.entry'))) File(p).readAsStringSync()].where((t) => t.contains('/pages","pageId"')).toList();
        expect(copies, hasLength(1), reason: 'the copy in the new folder');
        expect(copies.single, isNot(contains('"landed"')), reason: 'the copy in the new folder is unmarked');
      });

      // Review: a persist that did not happen (here: the write failed) is tried
      // again at the next pass; a restart then does not merge the entry again.
      // Review (R-1): done is terminal. A stale settle state in memory never
      // replaces a done mark, in the store (a rule) or in the notebook's retry.
      test('a done mark is never replaced by a stale settle state', () async {
        late Notebook first;
        final (n, x, _) = await parkedEntry(
          (f, cur, base) => f.writeAsStringSync(writePage(cur.replaceNode(base.nodes.single))),
          mineOf: (b) => b.replaceNode(edited(b.nodes.first as BoxRecord, 'mine')),
          hook: (point, path) async {
            if (point == 'recover-published') {
              first.recoveryStoreForTest!.hook = (p) async {
                if (p == 'delete') throw const FileSystemException('the delete fails');
              };
            }
          },
        );
        first = n;
        await n.load();
        expect(entryText(), contains('"out"'), reason: 'settle-marked, and still in memory');
        final store = n.recoveryStoreForTest!;
        expect(await store.writeLandedMark(store.indexEntries.single, const RecoveryLanded.done()), LandedMarkOutcome.published);
        expect(
          await store.writeLandedMark(store.indexEntries.single, const RecoveryLanded.settle(out: 'x')),
          LandedMarkOutcome.refused,
          reason: 'the store refuses a settle mark over a done one',
        );
        await n.recoverNowForTest();
        expect(entryText(), contains('"done":true'), reason: 'the retry did not replace the done mark');
        expect(entryText(), isNot(contains('"out"')));
        expect(n.landedTextCount, 0, reason: 'the settle state is dropped');
        expect(n.supersededCountForTest, 0);
      });

      test('a settle mark that could not be written is written by the next pass; the restart merges nothing', () async {
        late Notebook first;
        var markFails = true;
        final (n, x, _) = await parkedEntry(
          (f, cur, base) => f.writeAsStringSync(writePage(cur.replaceNode(base.nodes.single))),
          mineOf: (b) => b.replaceNode(edited(b.nodes.first as BoxRecord, 'mine')),
          hook: (point, path) async {
            if (point == 'recover-before-publish') {
              first.recoveryStoreForTest!.hook = (p) async {
                if (p == 'delete') throw const FileSystemException('the delete fails');
                if (p == 'mark-landed' && markFails) throw const FileSystemException('the mark write fails');
              };
            }
          },
        );
        first = n;
        await n.load();
        expect(entryText(), isNot(contains('"landed"')), reason: 'the mark could not be written');
        markFails = false;
        await n.recoverNowForTest();
        expect(entryText(), contains('"landed"'), reason: 'the next pass writes it');
        quit(n);
        final again = restart();
        await again.load();
        expect(publishes, 0, reason: 'nothing is merged again');
        expect(recFiles().where((p) => p.endsWith('.entry')), isEmpty);
        expect(x, isNotEmpty);
      });

      test('the settled page fails its check: the mark is cleared, the entry merges again, and is not adopted again in the session', () async {
        // The page reads back as the mark says but lacks the entry's edits.
        final (x, base) = await markedEntry({'theirs': '@base'});
        var failClear = true;
        final again = restart();
        again.recoveryStoreForTest!.hook = (p) async {
          if (p == 'mark-landed' && failClear) throw const FileSystemException('the clear fails');
        };
        await again.load();
        expect(publishes, 0, reason: 'the first pass settles');
        expect(entryText(), contains('"landed"'), reason: 'the clear failed: the mark is still on disk');
        failClear = false;
        await again.recoverNowForTest();
        expect(publishes, 1, reason: 'merged again, the mark not adopted again');
        expect(recFiles().where((p) => p.endsWith('.entry')), isEmpty);
        expect(first(disk(x)).data.toString(), isNot(equals(first(base).data.toString())));
      });
    });

    // 12
    test('the file gone at the read-back: the page is back with its edits', () async {
      final (nb, x, _) = await parkedEntry(
        (f, cur, base) => f.deleteSync(),
        mineOf: (b) => b.replaceNode(edited(first(b), 'mine')),
      );
      await nb.load();
      expect(first(disk(x)).rev, 'r-mine');
      expect(first(disk(x)).conflicts, isEmpty);
      await expectClean(nb);
    });

    test('a file that arrives while the page is put back is not overwritten', () async {
      var arrived = false;
      late String x0;
      late NotedPage base0;
      final (nb, x, base) = await parkedEntry(
        (f, cur, base) => f.deleteSync(),
        mineOf: (b) => b.replaceNode(edited(first(b), 'mine')),
        hook: (point, path) async {
          if (point != 'new-before-publish' || arrived) return;
          arrived = true;
          pageFile(extra, x0).writeAsStringSync(writePage(base0));
        },
      );
      x0 = x;
      base0 = base;
      await nb.load();
      expect(arrived, isTrue);
      expect(first(disk(x)).rev, first(base0).rev, reason: 'their file stands');
      expect(first(disk(x)).conflicts, hasLength(1), reason: 'mine is recorded in it');
      await expectClean(nb);
    });

    // 13
    test('an unknown box type\'s conflict keeps the raw bytes, undecoded', () async {
      late BoxRecord mineBox;
      final (nb, x, base) = await parkedEntry(
        (f, cur, base) => f.writeAsStringSync(writePage(base)),
        boxType: 'future.thing',
        mineOf: (b) {
          mineBox = edited(first(b), 'mine');
          return b.replaceNode(mineBox);
        },
      );
      await nb.load();
      final box = diskBox(x, base.nodes.single.id);
      expect(box.typeId, 'future.thing');
      expect(box.conflicts.single.node!.text, mineBox.toRaw().text);
      expect(box.data!.text, first(base).data!.text);
      await expectClean(nb);
    });

    // 14
    test('a page opened after settling shows the conflict, and settling clears it for good', () async {
      final (nb, x, base) = await parkedEntry(
        (f, cur, base) => f.writeAsStringSync(writePage(cur.replaceNode(base.nodes.single))),
        mineOf: (b) => b.replaceNode(edited(first(b), 'mine')),
      );
      await nb.load();
      final id = base.nodes.single.id;
      await nb.open(x);
      expect(nb.hasConflict(x), isTrue);
      expect(pageIssues(nb.current!.page, canOpen: (_) => true).any((i) => i.boxId == id), isTrue);
      // Keep the other version, as the conflict view does, and save.
      final settled = keepOther(nb.current!.page, id);
      pageFile(extra, x).writeAsStringSync(writePage(settled));
      await nb.checkFile(pageFile(extra, x).path);
      expect(first(disk(x)).rev, 'r-mine');
      quit(nb);
      final third = make();
      await third.load();
      expect(third.hasConflict(x), isFalse);
      expect(first(disk(x)).conflicts, isEmpty);
      expect(third.recoveryProblems, isEmpty);
    });

    // Settled by hand while the folder was away: "Keep the box", "Delete it",
    // "Keep the other version". The entry's replay keeps it settled, and so
    // does a sync client that puts the flagged base back right after landing.
    for (final kind in ['keep the box', 'delete it', 'keep the other version']) {
      for (final restored in [false, true]) {
        test('settling offline ($kind) survives the entry\'s replay${restored ? ', and the base put back after' : ''}', () async {
          final nb = make();
          await nb.load();
          final x = await nb.createPage(folderPath: extra.path);
          await nb.flush();
          await nb.open(x);
          nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
          await nb.flush();
          final p0 = readPage(pageFile(extra, x).readAsStringSync());
          final box = first(p0);
          final other = edited(box, 'other');
          final record = kind == 'keep the other version'
              ? BoxConflict.other(node: other.toRaw(), at: 5)
              : BoxConflict.deleted(at: 5);
          final flagged = p0.replaceNode(box.withConflict(record));
          final baseText = writePage(flagged);
          pageFile(extra, x).writeAsStringSync(baseText);
          quit(nb);
          final settled = switch (kind) {
            'keep the box' => keepBox(flagged, box.id),
            'delete it' => deleteBox(flagged, box.id),
            _ => keepOther(flagged, box.id),
          };
          await RecoveryStore(rec).write(folder: extra.path, page: settled, baseText: baseText, time: DateTime.now());
          final again = make();
          if (restored) {
            again.syncHook = (point, path) async {
              if (point == 'recover-published') File(path).writeAsStringSync(baseText);
            };
          }
          await again.load();
          final d = disk(x);
          if (kind == 'delete it') {
            expect(d.nodes, isEmpty, reason: 'the box stays deleted');
          } else {
            expect(first(d).conflicts, isEmpty, reason: 'the settled result stays settled');
            if (kind == 'keep the other version') expect(first(d).rev, 'r-other');
          }
          expect(again.hasConflict(x), isFalse);
          expect(recFiles(), isEmpty);
          expect(again.recoveryProblems, isEmpty);
        });
      }
    }

    // A node the merge kept under a new id is still the entry's edit (an
    // entry with no base, over a file holding another node at its id).
    test('a box kept under a new id by the merge is back after the pre-merge file is restored', () async {
      final nb = make();
      await nb.load();
      final x = await nb.createPage(folderPath: extra.path);
      await nb.flush();
      quit(nb);
      final p0 = readPage(pageFile(extra, x).readAsStringSync());
      final boxA = BoxRecord.create(
        id: 'boxaaaaaaaaaaaa1',
        typeId: 'test.other',
        dataVersion: 1,
        bounds: const Bounds(50, 50, 100, 40),
        data: RawJson.encode({'n': 1}),
        snapshotText: 'a',
        rev: 'r-a',
      );
      final f = ForeignNode.read(
        RawJson.trusted('{"id":"${boxA.id}","type":"group","x":0,"y":0,"width":10,"height":10,"label":"f"}'),
        fallbackId: boxA.id,
      );
      final preText = writePage(p0.insertNode(f));
      pageFile(extra, x).writeAsStringSync(preText);
      await RecoveryStore(rec).write(folder: extra.path, page: p0.insertNode(boxA), baseText: null, time: DateTime.now());
      final again = make();
      again.syncHook = (point, path) async {
        if (point == 'recover-published') File(path).writeAsStringSync(preText);
      };
      await again.load();
      final boxes = disk(x).nodes.whereType<BoxRecord>().toList();
      expect(boxes.map((b) => b.rev), contains('r-a'), reason: 'the entry\'s box is in the file');
      expect(recFiles(), isEmpty);
      expect(again.recoveryProblems, isEmpty);
    });

    // An unrelated version with a learned deleted flag over an entry with no
    // base keeps both: the flag stays on the displayed box, the entry's version
    // is recorded.
    test('an unrelated version with a deleted flag over an entry with no base keeps both', () async {
      final nb = make();
      await nb.load();
      final x = await nb.createPage(folderPath: extra.path);
      await nb.flush();
      await nb.open(x);
      nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      await nb.flush();
      final p0 = readPage(pageFile(extra, x).readAsStringSync());
      quit(nb);
      final b0 = first(p0);
      final theirs = edited(b0, 'theirs').withConflict(BoxConflict.deleted(at: 4));
      pageFile(extra, x).writeAsStringSync(writePage(p0.replaceNode(theirs)));
      final mine = p0.replaceNode(edited(b0, 'mine'));
      await RecoveryStore(rec).write(folder: extra.path, page: mine, baseText: null, time: DateTime.now());
      final again = make();
      await again.load();
      final box = diskBox(x, b0.id);
      expect(box.rev, 'r-theirs');
      expect(box.conflicts.any((c) => c.deleted), isTrue, reason: 'their flag stays');
      expect(box.conflicts.any((c) => !c.deleted && c.node!.text.contains('"rev":"r-mine"')), isTrue, reason: 'mine is recorded');
      expect(recFiles(), isEmpty);
    });
    // 15
    test('a landed box with its own recorded version, then replaced: the version stays a record', () async {
      late BoxRecord alt;
      final (nb, x, base) = await parkedEntry(
        (f, cur, base) => f.writeAsStringSync(writePage(cur.replaceNode(edited(first(base), 'theirs')))),
        mineOf: (b) {
          alt = edited(first(b), 'alt');
          return b.replaceNode(edited(first(b), 'mine').withConflict(BoxConflict.other(node: alt.toRaw(), at: 3)));
        },
      );
      await nb.load();
      final box = diskBox(x, base.nodes.single.id);
      expect(box.rev, 'r-theirs');
      expect(box.conflicts.map((c) => c.node!.text), [
        stripConflicts(edited(first(base), 'mine')).toRaw().text,
        alt.toRaw().text,
      ]);
      expect(nested(box), isFalse);
      await expectClean(nb);
    });

    // 16
    test('an entry with no base, landed, then a move and a content change by another writer', () async {
      final nb = make();
      await nb.load();
      final x = await nb.createPage(folderPath: extra.path);
      await nb.flush();
      await nb.open(x);
      nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      nb.current!.createBoxAt(const Bounds(240, 40, 0, 0));
      await nb.flush();
      final page0 = readPage(pageFile(extra, x).readAsStringSync());
      quit(nb);
      final b0 = first(page0);
      final b1 = page0.nodes[1] as BoxRecord;
      final mine = page0.replaceNode(edited(b0, 'mine'));
      await RecoveryStore(rec).write(folder: extra.path, page: mine, baseText: null, time: DateTime.now());
      final again = make();
      again.syncHook = (point, path) async {
        if (point != 'recover-published') return;
        final f = File(path);
        final cur = readPage(f.readAsStringSync());
        f.writeAsStringSync(
          writePage(cur.replaceNode(b1.withBounds(const Bounds(700, 700, 60, 60))).replaceNode(edited(b0, 'theirs'))),
        );
      };
      await again.load();
      final d = disk(x);
      expect(diskBox(x, b1.id).bounds, const Bounds(700, 700, 60, 60), reason: 'the move stands');
      expect(diskBox(x, b0.id).rev, 'r-theirs');
      expect(diskBox(x, b0.id).conflicts.single.node!.text, contains('"rev":"r-mine"'));
      expect(d.nodes, hasLength(2));
      await expectClean(again, x: x);

      // The same entry replayed over that file leaves it byte for byte.
      final text = pageFile(extra, x).readAsStringSync();
      quit(again);
      await RecoveryStore(rec).write(folder: extra.path, page: mine, baseText: null, time: DateTime.now());
      final third = make();
      await third.load();
      expect(pageFile(extra, x).readAsStringSync(), text);
      expect(recFiles(), isEmpty);
    });

    {
      test('a foreign node mine deleted that is back is told, and stays', () async {
        final (nb, a) = await noticed();
        expect(nb.recoveryProblems.single, contains('saved, but the page changed right after'));
        expect(recFiles(), isEmpty);
        expect(nb.recoveryOwnDamaged, hasLength(1));
        expect(readPage(pageFile(pages, a).readAsStringSync()).node('fx'), isNotNull, reason: 'the deletion holds no data');
      });
    }

    group('the notice', () {
      test('goes when its page is deleted', () async {
        final (nb, a) = await noticed();
        await nb.delete(a);
        expect(nb.recoveryProblems, isEmpty);
      });

      test('survives its file being deleted and created again by a sync client', () async {
        final (nb, a) = await noticed();
        final b = await nb.createPage();
        await nb.open(b);
        final f = pageFile(pages, a);
        final text = f.readAsStringSync();
        await userDelete(f);
        await nb.checkFile(f.path); // gone: the page leaves the tree
        expect(nb.tree[a], isNull);
        expect(nb.recoveryProblems, hasLength(1));
        f.writeAsStringSync(text);
        await nb.checkFile(f.path);
        expect(nb.recoveryProblems, hasLength(1));
        await nb.open(a);
        expect(nb.recoveryProblems, isEmpty);
      });

      test('stays through a failed open of its page and the open of another page', () async {
        final (nb, a) = await noticed();
        final b = await nb.createPage();
        await nb.open(b);
        expect(nb.recoveryProblems, hasLength(1), reason: 'another page opened');
        final good = pageFile(pages, a).readAsStringSync();
        pageFile(pages, a).writeAsStringSync('{ nope');
        await expectLater(nb.open(a), throwsA(anything));
        expect(nb.recoveryProblems, hasLength(1), reason: 'the open failed');
        pageFile(pages, a).writeAsStringSync(good);
        await nb.open(a);
        expect(nb.recoveryProblems, isEmpty);
      });
    });

    // P5: the entry of a replay is deleted only while the page (or the copy
    // made for an unreadable page) still holds what the replay verified, checked
    // synchronously at the unlink. A refused delete keeps the entry, listed as
    // not settled yet, and the next pass settles without merging again.
    group('P5 the retirement is checked at the unlink', () {
      late Notebook nb;
      late String page;
      var publishes = 0;
      var deletes = 0;

      // The store's 'delete' hook, installed once the replay reached [at]; [fn]
      // runs at its first delete.
      Future<void> Function(String, String) arm(String at, void Function() fn) =>
          (point, path) async {
            if (point == 'recover-before-publish') publishes++;
            if (point != at) return;
            nb.recoveryStoreForTest!.hook = (p) async {
              if (p != 'delete') return;
              deletes++;
              if (deletes == 1) fn();
            };
          };

      void inPlace(File f, String from, String to) {
        final stamp = f.lastModifiedSync();
        f.writeAsStringSync(f.readAsStringSync().replaceFirst(from, to));
        f.setLastModifiedSync(stamp);
      }

      // The first box moved and the page retitled 'Mine'.
      NotedPage mineMoved(NotedPage b) {
        final m = b.replaceNode((b.nodes.first as BoxRecord).withBounds(const Bounds(200, 200, 30, 30)));
        return m.withMeta(m.meta.withTitle('Mine'));
      }

      setUp(() {
        publishes = 0;
        deletes = 0;
      });

      List<String> entries() => recFiles().where((p) => p.endsWith('.entry')).toList();

      bool mineKept() {
        final t = StringBuffer();
        for (final d in [extra, rec]) {
          if (!d.existsSync()) continue;
          for (final f in d.listSync().whereType<File>()) {
            t.write(utf8.decode(f.readAsBytesSync(), allowMalformed: true));
          }
        }
        return t.toString().contains('Mine');
      }

      Future<void> restartsKeep() async {
        var cur = nb;
        for (var i = 0; i < 3; i++) {
          quit(cur);
          cur = make();
          await cur.load();
          await cur.checkFolders();
          expect(mineKept(), isTrue, reason: 'restart ${i + 1}: the edits are in the page, a copy or an entry');
        }
      }

      final changes = <String, void Function(File)>{
        'rewritten in place, same length, time put back': (f) => inPlace(f, '"x":200', '"x":201'),
        'replaced by another writer with a longer page': (f) => f.writeAsStringSync('${f.readAsStringSync()}\n'),
        'missing': (f) => f.deleteSync(),
        'truncated': (f) => f.writeAsStringSync('{ "nodes": ['),
        'not UTF-8': (f) => f.writeAsBytesSync([0xff, 0xfe, 0x00]),
        'of a newer format': (f) => f.writeAsStringSync(f.readAsStringSync().replaceFirst(RegExp(r'"format"\s*:\s*1'), '"format":99')),
      };
      for (final c in changes.entries) {
        test('a landed page ${c.key} at the delete: the entry is kept and settled next, not merged again', () async {
          final (n, x, _) = await parkedEntry(
            null,
            mineOf: mineMoved,
            hook: (point, path) => arm('recover-published', () => c.value(pageFile(extra, page)))(point, path),
          );
          nb = n;
          page = x;
          await nb.load();
          expect(deletes, 1, reason: 'the delete was reached');
          expect(entries(), hasLength(1), reason: 'the entry stays');
          expect(nb.recoveryStoreForTest!.landedEntries, isEmpty);
          expect(nb.recoveryProblems, hasLength(1), reason: 'listed as not settled yet');
          expect(nb.landedTextCount, 1, reason: 'the settle state is in memory');
          nb.recoveryStoreForTest!.hook = null;
          await nb.recoverNowForTest();
          expect(publishes, 1, reason: 'settled, not merged again');
          expect(mineKept(), isTrue);
          await restartsKeep();
        });
      }

      test('a page that holds what was verified: the entry is retired (regression)', () async {
        final (n, x, _) = await parkedEntry(null, mineOf: mineMoved);
        nb = n;
        await nb.load();
        expect(entries(), isEmpty);
        expect(pageFile(extra, x).readAsStringSync(), contains('Mine'));
      });

      test('a replay that wrote nothing: a page rewritten at the delete keeps the entry; the next pass retires it', () async {
        final (n, x, _) = await parkedEntry(
          null,
          mineOf: (b) => b, // the merge changes nothing: no publish
          hook: (point, path) => arm('recover-reread', () => inPlace(pageFile(extra, page), '"x":40', '"x":41'))(point, path),
        );
        nb = n;
        page = x;
        await nb.load();
        expect(deletes, 1);
        expect(entries(), hasLength(1), reason: 'the page changed after it was read back');
        expect(nb.recoveryStoreForTest!.landedEntries, isEmpty);
        expect(nb.recoveryProblems, hasLength(1));
        nb.recoveryStoreForTest!.hook = null;
        await nb.recoverNowForTest();
        expect(entries(), isEmpty);
        expect(pageFile(extra, x).readAsStringSync(), contains('"x":41'), reason: "the other writer's change is kept");
      });

      List<File> copiesOf(String x) => extra.listSync().whereType<File>().where((f) => f.path.contains('$x-undo-')).toList();

      BoxRecord addedBox() => BoxRecord.create(
        id: 'added1',
        typeId: 'test.other',
        dataVersion: 1,
        bounds: const Bounds(300, 300, 100, 40),
        data: RawJson.encode({'n': 1}),
        snapshotText: 'added',
        rev: 'r-added1',
      );

      test('a replay that wrote nothing: a box another writer deletes at the delete is not added back by the next pass', () async {
        late NotedPage baseSeen;
        final (n, x, base) = await parkedEntry(
          null,
          mineOf: (b) => b.insertNode(addedBox()).withMeta(b.meta.withTitle('Mine')),
          beforeLoad: (f, base) {
            baseSeen = base;
            // The page already holds the entry's edits: the merge changes nothing.
            f.writeAsStringSync(writePage(base.insertNode(addedBox()).withMeta(base.meta.withTitle('Mine'))));
          },
          hook: (point, path) => arm('recover-reread', () => pageFile(extra, page).writeAsStringSync(writePage(baseSeen)))(point, path),
        );
        expect(base, isNotNull);
        nb = n;
        page = x;
        await nb.load();
        expect(deletes, 1);
        expect(entries(), hasLength(1), reason: 'the page changed after it was read back');
        expect(nb.landedTextCount, 1, reason: 'settled next, not merged again');
        nb.recoveryStoreForTest!.hook = null;
        await nb.recoverNowForTest();
        expect(publishes, 0, reason: 'nothing was merged again');
        final p = readPage(pageFile(extra, x).readAsStringSync());
        expect(entries(), isEmpty);
        final box = p.node('added1') as BoxRecord;
        expect(box.conflicts, hasLength(1), reason: 'recorded as a lost edit (a version conflict), not silently added back');
        // The deleted box is not live again after restarts.
        for (var i = 0; i < 3; i++) {
          quit(nb);
          nb = make();
          await nb.load();
          await nb.checkFolders();
          final q = readPage(pageFile(extra, x).readAsStringSync());
          expect((q.node('added1') as BoxRecord).conflicts, hasLength(1), reason: 'restart ${i + 1}');
        }
      });

      test('no file stamps (FAT, exFAT, SMB): the read alone decides, and the entry is retired', () async {
        noFileStampsForTest = true;
        addTearDown(() => noFileStampsForTest = false);
        final (n, x, _) = await parkedEntry(null, mineOf: mineMoved);
        nb = n;
        await nb.load();
        expect(entries(), isEmpty);
        expect(pageFile(extra, x).readAsStringSync(), contains('Mine'));
      });

      test('no file stamps: a page rewritten at the delete still keeps the entry', () async {
        noFileStampsForTest = true;
        addTearDown(() => noFileStampsForTest = false);
        final (n, x, _) = await parkedEntry(
          null,
          mineOf: mineMoved,
          hook: (point, path) => arm('recover-published', () => inPlace(pageFile(extra, page), '"x":200', '"x":201'))(point, path),
        );
        nb = n;
        page = x;
        await nb.load();
        expect(entries(), hasLength(1));
        expect(nb.landedTextCount, 1);
      });

      test('an unreadable page: a failed delete leaves the copy to be checked again, not published twice', () async {
        final (n, x, _) = await parkedEntry(
          (f, cur, base) => f.writeAsStringSync('{ nope'),
          mineOf: mineMoved,
          hook: (point, path) => arm('recover-published', () => throw const FileSystemException('injected'))(point, path),
        );
        nb = n;
        page = x;
        await nb.load();
        expect(entries(), hasLength(1));
        expect(nb.recoveryStoreForTest!.landedEntries, isEmpty);
        expect(nb.landedTextCount, 1, reason: 'the settle state and the copy path wait in memory');
        expect(copiesOf(x), hasLength(1));
        nb.recoveryStoreForTest!.hook = null;
        await nb.recoverNowForTest();
        expect(entries(), isEmpty);
        expect(copiesOf(x), hasLength(1), reason: 'the copy was checked again, not published a second time');
        expect(copiesOf(x).single.readAsStringSync(), contains('Mine'));
        expect(publishes, 1);
      });

      test('an unreadable page: a copy changed at the delete is not trusted; the entry stays and another copy is made', () async {
        final (n, x, _) = await parkedEntry(
          (f, cur, base) => f.writeAsStringSync('{ nope'),
          mineOf: mineMoved,
          hook: (point, path) => arm('recover-published', () => inPlace(copiesOf(page).single, 'Mine', 'Mind'))(point, path),
        );
        nb = n;
        page = x;
        await nb.load();
        expect(entries(), hasLength(1), reason: 'the copy no longer holds the edits');
        nb.recoveryStoreForTest!.hook = null;
        await nb.recoverNowForTest();
        expect(copiesOf(x).where((f) => f.readAsStringSync().contains('Mine')), hasLength(1));
        expect(entries(), isEmpty);
        await restartsKeep();
      });
    });
  });

  test('the page file was deleted while away: the recovered page is written', () async {
    final (nb, x, _) = await pendingEdit();
    final mine = writePage(nb.current!.page);
    await vanish(nb);
    quit(nb);
    pageFile(away, x).deleteSync();
    await restore();

    final again = make();
    await again.load();
    expect(pageFile(extra, x).readAsStringSync(), mine);
    expect(again.tree[x], isNotNull);
    expect(recFiles(), isEmpty);
  });

  test('the open page whose file was deleted while away is written again', () async {
    final (nb, x, _) = await pendingEdit();
    await vanish(nb);
    pageFile(away, x).deleteSync();
    await restore();
    await nb.checkFolders();
    expect(readPage(pageFile(extra, x).readAsStringSync()).nodes, hasLength(1));
    // Noted waits half a second for it: longer while another process has the entry open.
    await realIoUntil(() => recFiles().isEmpty, 'the entry to go');
    expect(nb.current!.readOnly, isFalse);
  });

  for (final saved in [false, true]) {
  test('the open page whose folder returns with an unreadable file keeps merging what lands later${saved ? ' (no recovery entry)' : ''}', () async {
    final (nb, x, _) = await pendingEdit();
    if (saved) await nb.flush();
    await vanish(nb);
    if (saved) expect(recFiles(), isEmpty);
    final original = readPage(pageFile(away, x).readAsStringSync());
    pageFile(away, x).deleteSync();
    await restore();
    // A newer-format file is in its place when the folder comes back.
    final newer = writePage(original).replaceFirst(RegExp(r'"format"\s*:\s*1'), '"format":99');
    pageFile(extra, x).writeAsStringSync(newer);
    await nb.checkFolders();
    expect(pageFile(extra, x).readAsStringSync(), newer, reason: 'never written over');
    expect(nb.current!.readOnly, isTrue);
    expect(nb.readOnlyReason, allOf(contains('from a newer version of Noted'), contains('open another page')));

    // A readable version lands, with a box the other device added.
    final theirBox = BoxRecord.create(
      id: 'theirbox',
      typeId: 'test.other',
      dataVersion: 1,
      bounds: const Bounds(300, 300, 100, 40),
      data: RawJson.encode({'n': 1}),
      snapshotText: 'theirs',
      rev: 'r-theirs',
    );
    pageFile(extra, x).writeAsStringSync(writePage(original.insertNode(theirBox)));
    await nb.checkFolders();
    expect(nb.current!.readOnly, isFalse);
    expect(nb.current!.page.node('theirbox'), isNotNull);

    nb.current!.createBoxAt(const Bounds(80, 80, 0, 0));
    await nb.flush();
    final disk = readPage(pageFile(extra, x).readAsStringSync());
    expect(disk.node('theirbox'), isNotNull, reason: 'their box must survive the next save');
    expect(disk.nodes.length, 3); // the pending box, theirs, the new one
  });
  }

  test('a landed write that keeps losing the recovered edits leaves the entry, listed', () async {
    final nb = make();
    await nb.load();
    final a = nb.currentId!;
    nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    final moved = Directory('${root.path}/pages-away');
    await userMove(pages, moved.path);
    await nb.checkFolders();
    expect((await nb.pendingRecovery()).entries, hasLength(1));
    quit(nb);
    await moved.rename(pages.path);

    final again = make(store: _LossyStore(pages));
    await again.load();
    expect((await again.pendingRecovery()).entries, hasLength(1), reason: 'the edits are held only by the entry');
    expect(again.recoveryProblems, hasLength(1));
    expect(again.recoveryProblems.single, contains('keeps changing'));
    expect(again.recoveryOwnDamaged, hasLength(1), reason: 'listed in the sidebar and the quit notice');
    await again.checkFolders(); // a following pass does not prune it
    expect(again.recoveryProblems, hasLength(1));
    await again.open(a); // looking at the page does not clear it: the edits are not saved
    expect(again.recoveryProblems, hasLength(1));
  });

  test('a damaged entry is kept and reported', () async {
    rec.createSync(recursive: true);
    File('${rec.path}/bad-1.json').writeAsStringSync('{ nope');
    File('${rec.path}/bad-1.canvas').writeAsStringSync('not a page');
    final nb = make();
    await nb.load();
    expect(nb.recoveryProblems, hasLength(1));
    expect(File('${rec.path}/bad-1.json').existsSync(), isTrue);
    expect(File('${rec.path}/bad-1.canvas').existsSync(), isTrue);
    expect((await nb.pendingRecovery()).entries, isEmpty);
  });

  test('a newer edit replaces the entry of the page', () async {
    final (nb, x, _) = await pendingEdit();
    await nb.flush(); // lands in the folder, no entry
    expect(recFiles(), isEmpty);
    nb.current!.createBoxAt(const Bounds(80, 80, 0, 0));
    await userMove(extra, away.path); // vanishes before the next look
    await nb.flush();
    expect((await nb.pendingRecovery()).entries.single.page.nodes, hasLength(2));
    nb.current!.createBoxAt(const Bounds(120, 120, 0, 0)); // still looks writable
    await nb.flush();
    final e = (await nb.pendingRecovery()).entries;
    expect(e, hasLength(1));
    expect(e.single.pageId, x);
    expect(e.single.page.nodes, hasLength(3));
  });

  test('verifyRecoveredPage notices a lost edit', () {
    final base = NotedPage.create(PageMeta.create(id: 'p', title: 'p', order: 0));
    final c = CanvasController(base, buildModules())..createBoxAt(const Bounds(0, 0, 0, 0));
    final mine = c.page;
    c.dispose();
    expect(
      verifyRecoveredPage(base: base, mine: mine, theirs: base, result: mine),
      isNull,
    );
    expect(
      verifyRecoveredPage(base: base, mine: mine, theirs: base, result: base),
      isNotNull,
    );
  });

  test('verifyRecoveredPage: a box that got only a new revision has no edit to lose', () {
    final empty = NotedPage.create(PageMeta.create(id: 'p', title: 'p', order: 0));
    BoxRecord box(String text, String rev) => BoxRecord.create(
      id: 'x',
      typeId: 'test.other',
      dataVersion: 1,
      bounds: const Bounds(0, 0, 100, 50),
      data: RawJson.encode({'text': text}),
      snapshotText: text,
      rev: rev,
    );
    String? verify(BoxRecord base, BoxRecord mine, BoxRecord theirs) {
      final page = empty.insertNode(theirs);
      return verifyRecoveredPage(base: empty.insertNode(base), mine: empty.insertNode(mine), theirs: page, result: page);
    }

    expect(verify(box('a', '1'), box('a', '2'), box('b', '3')), isNull, reason: 'changed there only');
    expect(verify(box('a', '1'), box('b', '2'), box('b', '3')), isNull, reason: 'the same change on both sides');
    expect(verify(box('a', '1'), box('c', '2'), box('b', '3')), 'the edit of box x was lost');
    final moved = box('a', '2').withBounds(const Bounds(9, 0, 100, 50));
    expect(verify(box('a', '1'), moved, box('a', '3')), 'the edit of box x was lost');
    final sealed = box('a', '1').withSeal(BoxSeal(rev: '1', at: 1, by: 'steward'));
    expect(verify(box('a', '1'), box('a', '1').withLabel(BoxLabel.digest), sealed), isNull, reason: 'a sealed box keeps its label');
    expect(verify(box('a', '1'), box('c', '2').withLabel(BoxLabel.digest), sealed), 'the edit of box x was lost');
  });

  // Task 6, Codex run-diff R-1: a conflicted result that dropped mine's label
  // change is a lost edit; one that kept it, or a sealed result, is not.
  test('verifyRecoveredPage refuses a result that lost mine\'s label change', () {
    final empty = NotedPage.create(PageMeta.create(id: 'p', title: 'p', order: 0));
    final c = CanvasController(empty, buildModules())..createBoxAt(const Bounds(0, 0, 0, 0));
    final box = c.page.nodes.single as BoxRecord;
    c.dispose();
    final base = empty.insertNode(box);
    final mine = base.replaceNode(box.withLabel(BoxLabel.digest));
    final other = BoxRecord.create(
      id: box.id,
      typeId: box.typeId,
      dataVersion: box.dataVersion,
      bounds: box.bounds,
      data: box.data!,
      snapshotText: 'other',
      rev: 'r-other',
    );
    final conflicted = box.withConflict(BoxConflict.other(node: other.toRaw(), at: 5, device: 'PC-B'));
    final theirs = base.replaceNode(conflicted);
    expect(
      verifyRecoveredPage(base: base, mine: mine, theirs: theirs, result: theirs),
      'the label of box ${box.id} was lost',
    );
    final kept = theirs.replaceNode(conflicted.withLabel(BoxLabel.digest));
    expect(verifyRecoveredPage(base: base, mine: mine, theirs: theirs, result: kept), isNull);
    final sealedTheirs = theirs.replaceNode(conflicted.withSeal(BoxSeal(rev: conflicted.rev, at: 1, by: 'steward')));
    expect(verifyRecoveredPage(base: base, mine: mine, theirs: sealedTheirs, result: sealedTheirs), isNull);
  });

  group('an open page whose saved file is gone when its folder returns', () {
    BoxRecord theirBox() => BoxRecord.create(
      id: 'theirbox',
      typeId: 'test.other',
      dataVersion: 1,
      bounds: const Bounds(300, 300, 100, 40),
      data: RawJson.encode({'n': 1}),
      snapshotText: 'theirs',
      rev: 'r-theirs',
    );

    test('stays editable, and a file that lands later is merged, not overwritten', () async {
      final (nb, x, _) = await pendingEdit();
      await nb.flush(); // saved: no recovery entry
      await vanish(nb);
      expect(recFiles(), isEmpty);
      final original = readPage(pageFile(away, x).readAsStringSync());
      pageFile(away, x).deleteSync();
      await restore();
      await nb.checkFolders();
      expect(nb.current!.readOnly, isFalse);

      pageFile(extra, x).writeAsStringSync(writePage(original.insertNode(theirBox())));
      await nb.checkFile(pageFile(extra, x).path);
      expect(nb.current!.page.node('theirbox'), isNotNull, reason: 'merged into the open page');

      nb.current!.createBoxAt(const Bounds(80, 80, 0, 0));
      await nb.flush();
      final disk = readPage(pageFile(extra, x).readAsStringSync());
      expect(disk.node('theirbox'), isNotNull, reason: 'their box must survive the next save');
      expect(disk.nodes.length, 3);
    });

    // 0190, R-2: a file that is not downloaded is not a file that is gone. The
    // page stays read-only, nothing is written, and it is merged once it is back.
    for (final stub in [true, false]) {
      test('the file ${stub ? 'a stub only' : 'present but dataless'}: the page is read-only "still downloading", asked for, nothing written; merged once it is back', () async {
        addTearDown(() => debugDatalessPaths = null);
        final (nb, x, _) = await pendingEdit();
        await nb.flush();
        final asked = <String>[];
        nb.askDownload = (p) async {
          asked.add(p);
          return null;
        };
        await vanish(nb);
        final text = pageFile(away, x).readAsStringSync();
        final stubName = '.$x.canvas.icloud';
        if (stub) {
          pageFile(away, x).deleteSync();
          File('${away.path}/$stubName').writeAsStringSync('');
        }
        await restore();
        final file = pageFile(extra, x);
        if (!stub) debugMarkDataless(file.path);
        await nb.checkFolders();
        expect(nb.current!.readOnly, isTrue, reason: 'not editable while its file is not there to merge');
        expect(nb.readOnlyReason, 'This page is read-only while its file downloads. Your edits are kept in recovery.');
        expect(asked, contains(isPath(file.path)));
        if (stub) {
          expect(file.existsSync(), isFalse, reason: 'nothing was written over the stub');
        } else {
          expect(file.readAsStringSync(), text);
        }
        // Back: the change event merges it, and the page is editable again.
        if (stub) {
          File('${extra.path}/$stubName').deleteSync();
          file.writeAsStringSync(text);
        } else {
          debugUnmarkDataless(file.path);
        }
        await nb.checkFile(file.path);
        expect(nb.current!.readOnly, isFalse);
      });
    }

    test('a file reported before the page is resumed is merged into it', () async {
      final plan = _Landing();
      final nb = make(storeFactory: (d) => _LandingStore(d, plan));
      await nb.load();
      final x = await nb.createPage(folderPath: extra.path);
      await nb.flush();
      await nb.open(x);
      nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      await nb.flush();
      await vanish(nb);
      final original = readPage(pageFile(away, x).readAsStringSync());
      pageFile(away, x).deleteSync();
      await restore();
      plan
        ..path = pageFile(extra, x).path
        ..text = writePage(original.insertNode(theirBox()))
        ..page = original;
      await nb.checkFolders();
      expect(nb.current!.page.node('theirbox'), isNotNull);
      plan.path = null;
      nb.current!.createBoxAt(const Bounds(80, 80, 0, 0));
      await nb.flush();
      expect(readPage(pageFile(extra, x).readAsStringSync()).node('theirbox'), isNotNull);
    });
  });

  group('R-4 kept files land before the entry is retired', () {
    final bytes = Uint8List.fromList([1, 2, 3, 4]);

    // A page with a pending edit and a file kept for it, the folder away and
    // the app quit. Returns the page id.
    Future<String> keptFile() async {
      final (nb, x, _) = await pendingEdit();
      await userMove(extra, away.path);
      await nb.attachments!.put(bytes, extension: 'txt');
      await nb.checkFolders();
      expect(Directory('${rec.path}/$x.assets').existsSync(), isTrue);
      quit(nb);
      await restore();
      return x;
    }

    List<String> entries() => recFiles().where((p) => p.endsWith('.entry')).toList();

    test('a failed copy after the page landed retires the entry and keeps the files; a restart lands them', () async {
      final x = await keptFile();
      File('${extra.path}/$x.assets').writeAsStringSync('in the way'); // the copy can't make the folder
      final again = make();
      await again.load();
      expect(readPage(pageFile(extra, x).readAsStringSync()).nodes, hasLength(1), reason: 'the page landed');
      expect(entries(), isEmpty, reason: 'the page part is done; the kept folder is the retry');
      expect(Directory('${rec.path}/$x.assets').existsSync(), isTrue);
      expect(again.recoveryDamaged, hasLength(1));

      File('${extra.path}/$x.assets').deleteSync();
      quit(again);
      final restarted = make();
      await restarted.load();
      expect(Directory('${extra.path}/$x.assets').listSync().whereType<File>().single.readAsBytesSync(), bytes);
      expect(Directory('${rec.path}/$x.assets').existsSync(), isFalse);
      expect(entries(), isEmpty);
      expect(restarted.recoveryDamaged, isEmpty);
    });

    test('stopped after the page landed and before the files landed, over and over: still retried', () async {
      final x = await keptFile();
      File('${extra.path}/$x.assets').writeAsStringSync('in the way');
      for (var i = 0; i < 2; i++) {
        final nb = make();
        await nb.load();
        quit(nb);
        expect(entries(), isEmpty);
        expect(Directory('${rec.path}/$x.assets').existsSync(), isTrue);
      }
      File('${extra.path}/$x.assets').deleteSync();
      final last = make();
      await last.load();
      expect(Directory('${extra.path}/$x.assets').existsSync(), isTrue);
      expect(entries(), isEmpty);
    });
  });

  group('R-4 an entry is retired when its page lands; kept files land on their own', () {
    final bytes = Uint8List.fromList([1, 2, 3, 4]);
    final keptName = attachmentFileName(contentHash(bytes), 'txt');
    const id = 'pg1';

    BoxRecord box(String rev, int n) => BoxRecord.create(
      id: 'abox',
      typeId: 'noted.note',
      dataVersion: 1,
      bounds: const Bounds(10, 10, 100, 40),
      data: RawJson.encode({'document': {'type': 'page', 'children': <Object?>[]}, 'n': n}),
      snapshotText: 's$n',
      rev: rev,
    );

    final meta = PageMeta.create(id: id, title: 'p', order: 0);
    Directory keptDir() => Directory('${rec.path}/$id.assets');
    Directory assetsOf(String page) => Directory('${pages.path}/$page.assets');
    List<String> entries() => recFiles().where((p) => p.endsWith('.entry')).toList();

    void keep({List<int>? content, String? name}) {
      keptDir().createSync(recursive: true);
      File('${keptDir().path}/${name ?? keptName}').writeAsBytesSync(content ?? bytes);
    }

    // The saved page holds box rev r1; the entry holds the same box edited
    // (rev r2) with a kept file; the target of the kept file is blocked.
    Future<void> parkedEntry() async {
      final base = NotedPage.create(meta).insertNode(box('r1', 1));
      pageFile(pages, id).writeAsStringSync(writePage(base));
      await RecoveryStore(rec).write(
        folder: pages.path,
        page: base.replaceNode(box('r2', 2)),
        baseText: writePage(base),
        time: DateTime.now(),
      );
      keep();
      File(assetsOf(id).path).writeAsStringSync('in the way');
    }

    Future<Notebook> launch() async {
      final nb = make();
      await nb.load();
      return nb;
    }

    test('the page lands and the entry is retired though the kept files can not land; they are listed', () async {
      await parkedEntry();
      final nb = await launch();
      expect((readPage(pageFile(pages, id).readAsStringSync()).node('abox') as BoxRecord).rev, 'r2');
      expect(entries(), isEmpty);
      expect(keptDir().existsSync(), isTrue);
      expect(nb.recoveryDamaged.map((d) => d.path.split(RegExp(r'[\\\\/]')).last), ['$id.assets']);
      quit(nb);
    });

    test('a re-replay can not bring back a box the user deleted since', () async {
      await parkedEntry();
      quit(await launch());
      // The user deletes the box the entry had changed; the blocker goes.
      final landed = readPage(pageFile(pages, id).readAsStringSync());
      pageFile(pages, id).writeAsStringSync(writePage(landed.removeNode('abox')));
      File(assetsOf(id).path).deleteSync();

      final again = await launch();
      expect(readPage(pageFile(pages, id).readAsStringSync()).node('abox'), isNull);
      expect(File('${assetsOf(id).path}/$keptName').readAsBytesSync(), bytes);
      expect(keptDir().existsSync(), isFalse);
      expect(again.recoveryDamaged, isEmpty);
    });

    test('a re-replay keeps the user\'s later edit, with no new conflict', () async {
      await parkedEntry();
      quit(await launch());
      final landed = readPage(pageFile(pages, id).readAsStringSync());
      pageFile(pages, id).writeAsStringSync(writePage(landed.replaceNode(box('r3', 3))));
      File(assetsOf(id).path).deleteSync();

      await launch();
      final b = readPage(pageFile(pages, id).readAsStringSync()).node('abox') as BoxRecord;
      expect(b.rev, 'r3');
      expect(b.conflicts, isEmpty);
      expect(keptDir().existsSync(), isFalse);
    });

    Future<void> pageOnly() async {
      pageFile(pages, id).writeAsStringSync(writePage(NotedPage.create(meta)));
    }

    test('a kept folder with no entry is landed on the next launch', () async {
      await pageOnly();
      keep();
      final nb = await launch();
      expect(File('${assetsOf(id).path}/$keptName').readAsBytesSync(), bytes);
      expect(keptDir().existsSync(), isFalse);
      expect(nb.recoveryDamaged, isEmpty);
    });

    // N4, C2: the landing's folder create, copy, delete and folder remove each go
    // through coordinated(); a refusal keeps every kept file, writes nothing
    // another way, lists the files as busy and lands them at the next check.
    Future<void> landsAfterRefusal(ScriptedCoordinator c, Notebook nb, String name) async {
      expect(nb.recoveryDamaged.single.reason, allOf(startsWith('The files kept for'), contains('the folder is busy')));
      expect(File('${keptDir().path}/$name').readAsBytesSync(), bytes, reason: 'the kept file is still there');
      c.refuse = null;
      await nb.checkFolders();
      expect(File('${assetsOf(id).path}/$name').readAsBytesSync(), bytes);
      expect(keptDir().existsSync(), isFalse, reason: 'landed at the next check');
      expect(nb.recoveryDamaged, isEmpty);
    }

    test('a refused create of the page\'s assets folder: nothing is made, the kept files stay and are listed busy', () async {
      await pageOnly();
      keep();
      final c = ScriptedCoordinator()..refuse = (w) => isOneWriteOn(w, pages.path);
      registerScripted(root, c);
      final nb = await launch();
      expect(assetsOf(id).existsSync(), isFalse);
      await landsAfterRefusal(c, nb, keptName);
    });

    test('a refused delete of a landed kept file: the verified copy is in place, the source stays, the files are listed busy', () async {
      await pageOnly();
      keep();
      final c = ScriptedCoordinator()
        ..refuse = (w) => w.intents.any((i) => i.kind == CoordinationKind.delete && i.path.replaceAll(r'\', '/').startsWith(keptDir().path.replaceAll(r'\', '/')));
      registerScripted(root, c);
      final nb = await launch();
      expect(File('${assetsOf(id).path}/$keptName').readAsBytesSync(), bytes);
      await landsAfterRefusal(c, nb, keptName);
    });

    test('a refused remove of the emptied kept folder: the folder stays (empty) and the files are listed busy', () async {
      await pageOnly();
      keep();
      final c = ScriptedCoordinator()..refuse = (w) => isOneWriteOn(w, rec.path);
      registerScripted(root, c);
      final nb = await launch();
      expect(File('${assetsOf(id).path}/$keptName').readAsBytesSync(), bytes);
      expect(keptDir().existsSync(), isTrue);
      expect(keptDir().listSync(), isEmpty);
      expect(nb.recoveryDamaged.single.reason, allOf(startsWith('The files kept for'), contains('the folder is busy')));
      c.refuse = null;
      await nb.checkFolders();
      expect(keptDir().existsSync(), isFalse);
      expect(nb.recoveryDamaged, isEmpty);
    });

    test('a refused copy of a kept file that is not hash-named leaves no temp and no landed file', () async {
      await pageOnly();
      keep(name: 'note.txt');
      final c = ScriptedCoordinator()..refuse = (w) => isOneWriteOn(w, assetsOf(id).path);
      registerScripted(root, c);
      final nb = await launch();
      expect(assetsOf(id).existsSync() ? assetsOf(id).listSync() : const [], isEmpty, reason: 'no landing temp, no file');
      await landsAfterRefusal(c, nb, 'note.txt');
    });

    // 2026-12-18-codex-discovery R-9: the decision to land rides the publication
    // and the delete of the kept file (0190); a released folder gets nothing.
    test('the page folder released while a kept file is copied: nothing is published, the kept file stays and lands later', () async {
      await pageOnly();
      keep();
      final c = ScriptedCoordinator();
      registerScripted(root, c);
      final real = root.resolveSymbolicLinksSync();
      attachmentBeforePublishHook = (_) async => unregisterCoordinator(real);
      addTearDown(() => attachmentBeforePublishHook = null);
      final nb = await launch();
      attachmentBeforePublishHook = null;
      expect(File('${assetsOf(id).path}/$keptName').existsSync(), isFalse, reason: 'published with no coordination');
      await landsAfterRefusal(c, nb, keptName);
    });

    test('the page folder released after the kept file landed: the kept file is not deleted until the next check', () async {
      await pageOnly();
      keep();
      final c = ScriptedCoordinator();
      registerScripted(root, c);
      final real = root.resolveSymbolicLinksSync();
      final nb = make();
      nb.keptLandedHook = (_) async => unregisterCoordinator(real);
      await nb.load();
      nb.keptLandedHook = null;
      expect(File('${assetsOf(id).path}/$keptName').readAsBytesSync(), bytes);
      await landsAfterRefusal(c, nb, keptName);
    });

    List<String> namesIn(Directory d) => d.listSync().map((f) => f.path.split(RegExp(r'[\\/]')).last).toList()..sort();

    // The wrong bytes are kept under a `.damaged-<12 hex>` name (0132), the
    // good copy takes the hash name.
    void expectKeptAsDamaged(List<int> wrong) {
      final names = namesIn(assetsOf(id));
      final damaged = names.where((n) => n.startsWith('$keptName.damaged-')).toList();
      expect(damaged, hasLength(1));
      expect(names, unorderedEquals([keptName, damaged.single]));
      expect(File('${assetsOf(id).path}/$keptName').readAsBytesSync(), bytes);
      expect(File('${assetsOf(id).path}/${damaged.single}').readAsBytesSync(), wrong);
    }

    test('a partial copy of the same size is kept as damaged, the good copy lands, and the kept folder goes only then', () async {
      await pageOnly();
      keep();
      assetsOf(id).createSync();
      File('${assetsOf(id).path}/$keptName').writeAsBytesSync([9, 9, 9, 9]);
      await launch();
      expectKeptAsDamaged([9, 9, 9, 9]);
      expect(keptDir().existsSync(), isFalse);
    });

    test('a partial copy of another size is kept as damaged too', () async {
      await pageOnly();
      keep();
      assetsOf(id).createSync();
      File('${assetsOf(id).path}/$keptName').writeAsBytesSync([1, 2]);
      await launch();
      expectKeptAsDamaged([1, 2]);
      expect(keptDir().existsSync(), isFalse);
    });

    test('a full-size wrong-hash file at the hash name is kept as damaged, and a notice is posted', () async {
      await pageOnly();
      keep();
      assetsOf(id).createSync();
      File('${assetsOf(id).path}/$keptName').writeAsBytesSync([8, 8, 8, 8]);
      final nb = make();
      final notices = <String>[];
      nb.attachmentNotices.listen(notices.add);
      await nb.load();
      await Future<void>.delayed(Duration.zero);
      expectKeptAsDamaged([8, 8, 8, 8]);
      expect(keptDir().existsSync(), isFalse);
      expect(notices, hasLength(1));
      expect(notices.single, allOf(contains('damaged'), contains(keptName), contains('.damaged-')));
    });

    test('a target that grows while it is checked is left alone, the source stays, a problem is listed', () async {
      await pageOnly();
      keep();
      assetsOf(id).createSync();
      final target = File('${assetsOf(id).path}/$keptName')..writeAsBytesSync([8, 8, 8, 8]);
      var grown = false;
      attachmentAfterHashHook = (f) async {
        if (grown || !f.path.endsWith(keptName) || f.path.contains('.damaged-')) return;
        grown = true;
        target.writeAsBytesSync([8, 8, 8, 8, 8, 8]);
      };
      addTearDown(() => attachmentAfterHashHook = null);
      final nb = await launch();
      expect(grown, isTrue);
      expect(target.readAsBytesSync(), [8, 8, 8, 8, 8, 8]);
      expect(namesIn(assetsOf(id)), [keptName]);
      expect(File('${keptDir().path}/$keptName').readAsBytesSync(), bytes);
      expect(nb.recoveryDamaged.single.reason, allOf(startsWith('The files kept for'), contains('still changing')));
    });

    test('wrong bytes that arrive at the target just before the publish are kept as damaged', () async {
      await pageOnly();
      keep();
      attachmentBeforePublishHook = (t) async {
        attachmentBeforePublishHook = null;
        File(t).writeAsBytesSync([6, 6, 6, 6]);
      };
      addTearDown(() => attachmentBeforePublishHook = null);
      await launch();
      expectKeptAsDamaged([6, 6, 6, 6]);
      expect(keptDir().existsSync(), isFalse);
    });

    // Run 2026-12-01-02, task 4 (P2, 0206): the kept file is rewritten (same length,
    // time put back) after its copy was published. The copy holds the verified
    // bytes and is not deleted; the kept file stays in recovery; the problem names
    // both and the path, and does not call the copy removable.
    test('a kept file that changes while it is copied: both are kept, and the problem names the copy', () async {
      await pageOnly();
      keep();
      final kept = File('${keptDir().path}/$keptName');
      final other = [for (final b in bytes) b ^ 0xff];
      var fired = false;
      attachmentAfterPublishHook = (src, t) async {
        if (fired || !t.endsWith(keptName)) return;
        fired = true;
        final stamp = src.lastModifiedSync();
        src.writeAsBytesSync(other);
        src.setLastModifiedSync(stamp);
      };
      addTearDown(() => attachmentAfterPublishHook = null);
      final nb = await launch();
      attachmentAfterPublishHook = null;
      expect(fired, isTrue);
      final copy = File('${assetsOf(id).path}/$keptName');
      expect(copy.readAsBytesSync(), bytes, reason: 'the page folder holds the verified bytes');
      expect(kept.readAsBytesSync(), other, reason: 'the kept file is still in recovery');
      final problem = nb.recoveryProblems.singleWhere((p) => p.contains('both are kept'));
      expect(pathKey(problem), contains(pathKey('the copy is in ${copy.parent.path}')));
      expect(problem, isNot(contains('can be deleted')), reason: 'the copy may be the only good one');
    });

    test('a wrong-hash source is not landed even when its target is free, and nothing is created', () async {
      await pageOnly();
      keep(content: [7, 7, 7, 7]);
      await launch();
      expect(assetsOf(id).existsSync() ? namesIn(assetsOf(id)) : <String>[], isEmpty);
      expect(File('${keptDir().path}/$keptName').readAsBytesSync(), [7, 7, 7, 7]);
    });

    test('a kept file that does not match its hash name is not landed and the folder stays', () async {
      await pageOnly();
      keep(content: [7, 7, 7, 7]);
      final nb = await launch();
      expect(File('${assetsOf(id).path}/$keptName').existsSync(), isFalse);
      expect(File('${keptDir().path}/$keptName').existsSync(), isTrue);
      expect(nb.recoveryDamaged.map((d) => d.path.split(RegExp(r'[\\\\/]')).last), ['$id.assets']);
    });

    test('a file whose name is not a hash is landed when identical', () async {
      await pageOnly();
      keep(name: 'note.txt');
      assetsOf(id).createSync();
      File('${assetsOf(id).path}/note.txt').writeAsBytesSync(bytes);
      await launch();
      expect(keptDir().existsSync(), isFalse);
    });

    test('a different file of the same non-hash name is never replaced: both are kept and listed', () async {
      await pageOnly();
      keep(name: 'note.txt');
      assetsOf(id).createSync();
      File('${assetsOf(id).path}/note.txt').writeAsBytesSync([4, 3, 2, 1]);
      final nb = await launch();
      expect(File('${assetsOf(id).path}/note.txt').readAsBytesSync(), [4, 3, 2, 1]);
      expect(File('${keptDir().path}/note.txt').readAsBytesSync(), bytes);
      expect(nb.recoveryProblems.single, contains('a different note.txt is already there; both are kept'));
      expect(nb.recoveryDamaged.single.reason, allOf(startsWith('The files kept for'), contains('could not be moved into place: a different note.txt')));
      expect(assetsOf(id).listSync(), hasLength(1), reason: 'no temp file left');
    });

    test('a different file that arrives at a non-hash name just before publishing is kept byte for byte', () async {
      await pageOnly();
      keep(name: 'note.txt');
      final target = '${assetsOf(id).path}/note.txt';
      // Another program creates the file after the copy was verified.
      Notebook.landBeforePublishHook = () => File(target).writeAsBytesSync([4, 3, 2, 1]);
      addTearDown(() => Notebook.landBeforePublishHook = null);
      final nb = await launch();
      expect(File(target).readAsBytesSync(), [4, 3, 2, 1]);
      expect(File('${keptDir().path}/note.txt').readAsBytesSync(), bytes);
      expect(nb.recoveryProblems.single, contains('a different note.txt is already there; both are kept'));
      expect(assetsOf(id).listSync(), hasLength(1), reason: 'no temp file left');
    });

    test('a publish that throws loses nothing: the source stays, the problem is listed, the temp goes', () async {
      await pageOnly();
      keep(name: 'note.txt');
      Notebook.landBeforePublishHook = () => throw const FileSystemException('no hard links here');
      addTearDown(() => Notebook.landBeforePublishHook = null);
      final nb = await launch();
      expect(File('${keptDir().path}/note.txt').readAsBytesSync(), bytes);
      expect(File('${assetsOf(id).path}/note.txt').existsSync(), isFalse);
      expect(nb.recoveryDamaged.single.reason, startsWith('The files kept for'));
      expect(assetsOf(id).listSync(), isEmpty, reason: 'no temp file left');
    });


    test('the correct file arriving before the publish is verified and no temp is left', () async {
      await pageOnly();
      keep();
      final target = '${assetsOf(id).path}/$keptName';
      attachmentBeforePublishHook = (t) async {
        attachmentBeforePublishHook = null;
        File(t).writeAsBytesSync(bytes);
      };
      addTearDown(() => attachmentBeforePublishHook = null);
      final nb = await launch();
      expect(File(target).readAsBytesSync(), bytes);
      expect(namesIn(assetsOf(id)), [keptName], reason: 'no temp file left');
      expect(keptDir().existsSync(), isFalse, reason: 'it counted as landed');
      expect(nb.recoveryDamaged, isEmpty);
    });

    test('a complete kept temp file (the writer\'s unique name) is landed under its hash name', () async {
      await pageOnly();
      keep(name: '$keptName.1700000000000-3.tmp');
      await launch();
      expect(File('${assetsOf(id).path}/$keptName').readAsBytesSync(), bytes);
      expect(keptDir().existsSync(), isFalse, reason: 'nothing is left, so the notice clears');
    });

    test('an incomplete kept file with the writer\'s unique name stays and keeps the folder', () async {
      await pageOnly();
      keep(name: '$keptName.1700000000000-4.tmp', content: [1, 2]);
      final nb = await launch();
      expect(File('${assetsOf(id).path}/$keptName').existsSync(), isFalse);
      expect(File('${keptDir().path}/$keptName.1700000000000-4.tmp').existsSync(), isTrue);
      expect(nb.recoveryProblems, hasLength(1));
    });

    test('a complete kept <hash>.<ext>.tmp of the old writer is still landed', () async {
      await pageOnly();
      keep(name: '$keptName.tmp');
      await launch();
      expect(File('${assetsOf(id).path}/$keptName').readAsBytesSync(), bytes);
      expect(keptDir().existsSync(), isFalse);
    });

    test('a kept <hash>.tmp (a real attachment called report.tmp) lands under its own name', () async {
      await pageOnly();
      final report = Uint8List.fromList([7, 7, 7, 1]);
      final name = attachmentFileName(contentHash(report), 'tmp');
      keep(name: name, content: report);
      await launch();
      expect(File('${assetsOf(id).path}/$name').readAsBytesSync(), report);
      expect(File('${assetsOf(id).path}/${contentHash(report)}').existsSync(), isFalse, reason: 'never renamed');
      expect(keptDir().existsSync(), isFalse);
    });

    test('an incomplete kept temp file is not landed and keeps the folder', () async {
      await pageOnly();
      keep(name: '$keptName.tmp', content: [1, 2]);
      final nb = await launch();
      expect(File('${assetsOf(id).path}/$keptName').existsSync(), isFalse);
      expect(File('${keptDir().path}/$keptName.tmp').existsSync(), isTrue);
      expect(nb.recoveryProblems, hasLength(1));
      expect(nb.recoveryDamaged.single.reason, startsWith('The files kept for'));
    });

    test('a file that arrives while landing is not deleted, and lands on the next check', () async {
      await pageOnly();
      keep();
      final late = Uint8List.fromList([5, 6, 7]);
      final lateName = attachmentFileName(contentHash(late), 'txt');
      final nb = make();
      nb.keptLandedHook = (_) async {
        File('${keptDir().path}/$lateName').writeAsBytesSync(late);
      };
      await nb.load();
      expect(File('${keptDir().path}/$lateName').readAsBytesSync(), late);
      expect(File('${keptDir().path}/$keptName').existsSync(), isFalse, reason: 'the verified file went');
      expect(nb.recoveryProblems, hasLength(1));
      expect(nb.recoveryDamaged.single.reason, allOf(contains('were moved into place'), contains('other files stay in the kept folder')));

      nb.keptLandedHook = null;
      await nb.checkFolders();
      expect(File('${assetsOf(id).path}/$lateName').readAsBytesSync(), late);
      expect(keptDir().existsSync(), isFalse);
      expect(nb.recoveryProblems, isEmpty);
    });

    // R-1 (t2): the kept source goes only while its target still holds it.
    String tPath([String? name]) => '${assetsOf(id).path}/${name ?? keptName}';
    bool problemHas(Notebook nb, String text) => nb.recoveryDamaged.any((d) => d.reason.contains(text));

    test('a hash-named target replaced after the check keeps the source; the next landing repairs it', () async {
      await pageOnly();
      keep();
      final nb = make();
      nb.keptLandedHook = (_) async => File(tPath()).writeAsBytesSync([9, 9, 9, 9]);
      await nb.load();
      expect(File('${keptDir().path}/$keptName').readAsBytesSync(), bytes, reason: 'the only good copy stays');
      expect(problemHas(nb, 'a copy in the page folder changed before the kept one could be removed; both are kept'), isTrue);

      nb.keptLandedHook = null;
      await nb.checkFolders();
      expect(File(tPath()).readAsBytesSync(), bytes);
      expect(namesIn(assetsOf(id)).where((n) => n.contains('.damaged-')), hasLength(1));
      expect(keptDir().existsSync(), isFalse);
      expect(nb.recoveryDamaged, isEmpty, reason: 'the later landing clears the problem');
    });

    test('a non-hash target replaced after the check keeps the source and reports the collision; nothing is replaced', () async {
      await pageOnly();
      keep(name: 'note.txt');
      final nb = make();
      nb.keptLandedHook = (_) async => File(tPath('note.txt')).writeAsBytesSync([4, 3, 2, 1]);
      await nb.load();
      expect(File('${keptDir().path}/note.txt').readAsBytesSync(), bytes);
      expect(problemHas(nb, 'changed before the kept one could be removed'), isTrue);

      nb.keptLandedHook = null;
      await nb.checkFolders();
      expect(File(tPath('note.txt')).readAsBytesSync(), [4, 3, 2, 1]);
      expect(File('${keptDir().path}/note.txt').readAsBytesSync(), bytes);
      expect(problemHas(nb, 'a different note.txt is already there; both are kept'), isTrue);
    });

    test('a target rewritten in place (same size, time put back) inside the checked delete keeps the source', () async {
      await pageOnly();
      keep();
      final nb = make();
      nb.landBeforeSourceDeleteHook = (_) async {
        final t = File(tPath());
        final when = t.lastModifiedSync();
        t.writeAsBytesSync([9, 9, 9, 9]);
        t.setLastModifiedSync(when);
      };
      await nb.load();
      expect(File('${keptDir().path}/$keptName').readAsBytesSync(), bytes, reason: 'back at its name');
      expect(namesIn(keptDir()), [keptName], reason: 'no aside left');
      expect(File(tPath()).readAsBytesSync(), [9, 9, 9, 9]);
      expect(problemHas(nb, 'changed before the kept one could be removed'), isTrue);
    });

    test('a target deleted after the check keeps the source; it lands again at the next check', () async {
      await pageOnly();
      keep();
      final nb = make();
      nb.keptLandedHook = (_) async => File(tPath()).deleteSync();
      await nb.load();
      expect(File('${keptDir().path}/$keptName').readAsBytesSync(), bytes);
      expect(problemHas(nb, 'could not be checked; the kept one stays'), isTrue);

      nb.keptLandedHook = null;
      await nb.checkFolders();
      expect(File(tPath()).readAsBytesSync(), bytes);
      expect(keptDir().existsSync(), isFalse);
      expect(nb.recoveryDamaged, isEmpty);
    });

    test('a target evicted after the check keeps the source, asks for the download and lists no problem', () async {
      await pageOnly();
      keep();
      final asked = <String>[];
      final nb = make()..askDownload = (p) async { asked.add(p); return null; };
      nb.keptLandedHook = (_) async => Notebook.placeholderMarksForTest = {fileStamp(tPath())!};
      addTearDown(() => Notebook.placeholderMarksForTest = {});
      await nb.load();
      expect(File('${keptDir().path}/$keptName').readAsBytesSync(), bytes);
      expect(nb.recoveryDamaged, isEmpty);
      expect(asked, contains(isPath(tPath())));

      nb.keptLandedHook = null;
      Notebook.placeholderMarksForTest = {};
      await nb.checkFolders();
      expect(keptDir().existsSync(), isFalse);
    });

    test('a "changed" text of one round does not stay when the next round is refused for another reason', () async {
      await pageOnly();
      keep();
      final nb = make()..askDownload = (p) async => null;
      nb.keptLandedHook = (_) async => File(tPath()).writeAsBytesSync([9, 9, 9, 9]);
      addTearDown(() => Notebook.placeholderMarksForTest = {});
      await nb.load();
      expect(problemHas(nb, 'changed before the kept one could be removed'), isTrue);

      // Round 2: the copy is repaired, then evicted before the delete.
      nb.keptLandedHook = (_) async => Notebook.placeholderMarksForTest = {fileStamp(tPath())!};
      await nb.checkFolders();
      expect(File('${keptDir().path}/$keptName').readAsBytesSync(), bytes, reason: 'refused again');
      expect(nb.recoveryDamaged, isEmpty, reason: 'the old text is not left behind');

      nb.keptLandedHook = null;
      Notebook.placeholderMarksForTest = {};
      await nb.checkFolders();
      expect(keptDir().existsSync(), isFalse);
    });

    test('two files in one kept folder: the first refused, the second deleted; the folder stays without the "other files" text', () async {
      await pageOnly();
      final other = Uint8List.fromList([8, 8, 8]);
      final otherName = attachmentFileName(contentHash(other), 'txt');
      keep();
      keep(name: otherName, content: other);
      final nb = make();
      // Whichever is deleted first or second, the one for [keptName] is refused.
      nb.landBeforeSourceDeleteHook = (path) async {
        if (path.contains(keptName)) File(tPath()).writeAsBytesSync([9, 9, 9, 9]);
      };
      await nb.load();
      expect(namesIn(keptDir()), [keptName], reason: 'the second was deleted, the first stays');
      expect(keptDir().existsSync(), isTrue);
      expect(nb.recoveryDamaged, hasLength(1));
      expect(problemHas(nb, 'other files stay'), isFalse);
      expect(problemHas(nb, 'changed before the kept one could be removed'), isTrue);
    });

    test('a kept file that is a -recovered- name is not landed, keeps the folder and is listed', () async {
      await pageOnly();
      const stray = 'photo-recovered-0123abcd.txt';
      keep();
      keep(name: stray);
      final nb = await launch();
      expect(File('${assetsOf(id).path}/$stray').existsSync(), isFalse);
      expect(File('${keptDir().path}/$stray').readAsBytesSync(), bytes);
      expect(File(tPath()).readAsBytesSync(), bytes, reason: 'the others land');
      expect(problemHas(nb, 'other files stay in the kept folder ($stray)'), isTrue);
    });

    test('a crash after the move-aside: the aside is put back at the next landing and lands (regression)', () async {
      await pageOnly();
      keep(name: '$keptName.4242-1a2b-3c4d.cas-old');
      final nb = await launch();
      expect(File(tPath()).readAsBytesSync(), bytes);
      expect(keptDir().existsSync(), isFalse);
      expect(nb.recoveryDamaged, isEmpty);
    });

    test('a stale landing temp file of a file that has landed is removed', () async {
      await pageOnly();
      keep();
      assetsOf(id).createSync();
      File('${assetsOf(id).path}/$keptName').writeAsBytesSync(bytes);
      File('${assetsOf(id).path}/$keptName.landing.tmp').writeAsBytesSync(bytes);
      await launch();
      expect(assetsOf(id).listSync().map((f) => f.path.split(RegExp(r'[\\/]')).last), [keptName]);
    });

    test('a stale landing temp with other bytes is kept and the landing succeeds', () async {
      await pageOnly();
      keep();
      assetsOf(id).createSync();
      final stale = File('${assetsOf(id).path}/$keptName.landing.tmp')..writeAsBytesSync([1]);
      final nb = await launch();
      expect(stale.readAsBytesSync(), [1]);
      expect(File('${assetsOf(id).path}/$keptName').readAsBytesSync(), bytes);
      expect(keptDir().existsSync(), isFalse);
      expect(nb.recoveryDamaged, isEmpty);
    });

    test('a folder at the stale temp name does not fail the landing', () async {
      await pageOnly();
      keep();
      assetsOf(id).createSync();
      Directory('${assetsOf(id).path}/$keptName.landing.tmp').createSync();
      final nb = await launch();
      expect(File('${assetsOf(id).path}/$keptName').readAsBytesSync(), bytes);
      expect(Directory('${assetsOf(id).path}/$keptName.landing.tmp').existsSync(), isTrue);
      expect(keptDir().existsSync(), isFalse);
      expect(nb.recoveryDamaged, isEmpty);
    });

    // Landing deletes only what it proved redundant (area 3 R-2): the bytes at
    // `note.txt.landing.tmp` are someone's unless they are the kept file's.
    group('a landing temp with bytes of its own is never deleted:', () {
      final other = [9, 8, 7, 6, 5];
      File legacy() => File('${assetsOf(id).path}/note.txt.landing.tmp');

      Future<void> withLegacy() async {
        await pageOnly();
        keep(name: 'note.txt');
        assetsOf(id).createSync();
        legacy().writeAsBytesSync(other);
      }

      test('the target already holds the kept file', () async {
        await withLegacy();
        File(tPath('note.txt')).writeAsBytesSync(bytes);
        final nb = await launch();
        expect(legacy().readAsBytesSync(), other);
        expect(File(tPath('note.txt')).readAsBytesSync(), bytes);
        expect(keptDir().existsSync(), isFalse, reason: 'the kept file was redundant');
        expect(nb.recoveryDamaged, isEmpty);
      });

      test('the target is missing', () async {
        await withLegacy();
        final nb = await launch();
        expect(legacy().readAsBytesSync(), other);
        expect(File(tPath('note.txt')).readAsBytesSync(), bytes);
        expect(namesIn(assetsOf(id)), ['note.txt', 'note.txt.landing.tmp'], reason: 'no temp of this landing stays');
        expect(keptDir().existsSync(), isFalse);
        expect(nb.recoveryDamaged, isEmpty);
      });

      test('another file takes the target right before the publish', () async {
        await withLegacy();
        Notebook.landBeforePublishHook = () => File(tPath('note.txt')).writeAsBytesSync([4, 3, 2, 1]);
        addTearDown(() => Notebook.landBeforePublishHook = null);
        final nb = await launch();
        expect(legacy().readAsBytesSync(), other);
        expect(File(tPath('note.txt')).readAsBytesSync(), [4, 3, 2, 1]);
        expect(namesIn(assetsOf(id)), ['note.txt', 'note.txt.landing.tmp']);
        expect(File('${keptDir().path}/note.txt').readAsBytesSync(), bytes);
        expect(problemHas(nb, 'a different note.txt is already there; both are kept'), isTrue);
      });

      test('the publish throws', () async {
        await withLegacy();
        Notebook.landBeforePublishHook = () => throw const FileSystemException('no hard links here');
        addTearDown(() => Notebook.landBeforePublishHook = null);
        await launch();
        expect(legacy().readAsBytesSync(), other);
        expect(namesIn(assetsOf(id)), ['note.txt.landing.tmp']);
        expect(File('${keptDir().path}/note.txt').readAsBytesSync(), bytes);
      });
    });

    group('landing through a temp of its own:', () {
      final digest = contentHash(bytes);
      const one = '0123456789abcdef';
      String landName(String id16, [String? hash]) => '.noted-land-${hash ?? digest}-$id16.landing.tmp';
      File inAssets(String name) => File('${assetsOf(id).path}/$name');
      File keptNote() => File('${keptDir().path}/note.txt');

      Future<void> withNote() async {
        await pageOnly();
        keep(name: 'note.txt');
        assetsOf(id).createSync();
      }

      tearDown(() {
        Notebook.landBeforePublishHook = null;
        Notebook.landBeforeTempDropHook = null;
        Notebook.landingIdForTest = null;
        landingTempOpener = null;
      });

      test('a kept folder named like a landing temp lands with its files (R-4 of 2026-12-23)', () async {
        await withNote();
        Directory('${keptDir().path}/old.landing.tmp').createSync();
        File('${keptDir().path}/old.landing.tmp/x.txt').writeAsBytesSync([7, 8]);
        await launch();
        expect(inAssets('old.landing.tmp/x.txt').readAsBytesSync(), [7, 8]);
        expect(keptDir().existsSync(), isFalse);
      });

      test('a taken temp name is left alone and another is drawn', () async {
        await withNote();
        inAssets(landName(one)).writeAsBytesSync([1, 2]);
        final ids = [one, 'fedcba9876543210'];
        Notebook.landingIdForTest = () => ids.removeAt(0);
        await launch();
        expect(ids, isEmpty);
        expect(inAssets(landName(one)).readAsBytesSync(), [1, 2]);
        expect(inAssets('note.txt').readAsBytesSync(), bytes);
        expect(keptDir().existsSync(), isFalse);
      });

      test('five taken temp names keep the kept file and overwrite nothing', () async {
        await withNote();
        inAssets(landName(one)).writeAsBytesSync([1, 2]);
        var draws = 0;
        Notebook.landingIdForTest = () {
          draws++;
          return one;
        };
        final nb = await launch();
        expect(draws, 5);
        expect(namesIn(assetsOf(id)), [landName(one)]);
        expect(inAssets(landName(one)).readAsBytesSync(), [1, 2]);
        expect(keptNote().readAsBytesSync(), bytes);
        expect(problemHas(nb, 'no temporary name is free for note.txt'), isTrue);
      });

      test('a write that stops part way leaves the partial temp and the kept file, also after the next landing', () async {
        await withNote();
        Notebook.landingIdForTest = () => one;
        landingTempOpener = (path) {
          final f = File(path)..createSync(exclusive: true);
          return _HalfFile(f.openSync(mode: FileMode.writeOnly));
        };
        final nb = await launch();
        expect(namesIn(assetsOf(id)), [landName(one)]);
        expect(inAssets(landName(one)).lengthSync(), 1);
        expect(keptNote().readAsBytesSync(), bytes);

        landingTempOpener = null;
        Notebook.landingIdForTest = null;
        await nb.checkFolders();
        expect(namesIn(assetsOf(id)), [landName(one), 'note.txt']);
        expect(inAssets('note.txt').readAsBytesSync(), bytes);
        expect(keptDir().existsSync(), isFalse);
      });

      test('a complete crash leftover goes once the file has landed; other bytes or another hash stay', () async {
        await withNote();
        final partial = landName('b' * 16);
        final otherHash = landName('c' * 16, contentHash([5]));
        inAssets(landName('a' * 16)).writeAsBytesSync(bytes);
        inAssets(partial).writeAsBytesSync(bytes.sublist(1));
        inAssets(otherHash).writeAsBytesSync(bytes);
        inAssets('note.txt.landing.tmp').writeAsBytesSync(bytes);
        await launch();
        expect(namesIn(assetsOf(id)), unorderedEquals([partial, otherHash, 'note.txt']));
        expect(inAssets('note.txt').readAsBytesSync(), bytes);
        expect(keptDir().existsSync(), isFalse);
      });

      test('a file named by its hash clears a complete crash leftover too', () async {
        await pageOnly();
        keep();
        assetsOf(id).createSync();
        inAssets(landName(one)).writeAsBytesSync(bytes);
        await launch();
        expect(namesIn(assetsOf(id)), [keptName]);
      });

      test('a temp another writer changed is not published and stays', () async {
        await withNote();
        Notebook.landingIdForTest = () => one;
        Notebook.landBeforePublishHook = () => inAssets(landName(one)).writeAsBytesSync([6, 6]);
        final nb = await launch();
        expect(namesIn(assetsOf(id)), [landName(one)]);
        expect(inAssets(landName(one)).readAsBytesSync(), [6, 6]);
        expect(keptNote().readAsBytesSync(), bytes);
        expect(problemHas(nb, 'The copy of note.txt differs from the kept file'), isTrue);
      });

      test('a kept file that changes before the publish is not landed; both versions stay', () async {
        await withNote();
        Notebook.landingIdForTest = () => one;
        Notebook.landBeforePublishHook = () => keptNote().writeAsBytesSync([6, 6]);
        final nb = await launch();
        Notebook.landBeforePublishHook = null;
        expect(keptNote().readAsBytesSync(), [6, 6]);
        expect(namesIn(assetsOf(id)), [landName(one)], reason: 'the only copy of the bytes read');
        expect(inAssets(landName(one)).readAsBytesSync(), bytes);
        expect(problemHas(nb, 'The copy of note.txt differs from the kept file'), isTrue);
      });

      for (final gone in ['the landed file', 'the kept file']) {
        test('a leftover stays when $gone changes right before its delete', () async {
          await withNote();
          inAssets('note.txt').writeAsBytesSync(bytes);
          inAssets(landName(one)).writeAsBytesSync(bytes);
          var ran = 0;
          Notebook.landBeforeTempDropHook = (_) async {
            if (ran++ > 0) return;
            (gone == 'the landed file' ? inAssets('note.txt') : keptNote()).writeAsBytesSync([6]);
          };
          await launch();
          expect(ran, 1);
          expect(inAssets(landName(one)).readAsBytesSync(), bytes);
        });
      }

      test('a refused publish lands nothing, leaves no temp and is tried again', () async {
        await withNote();
        final c = ScriptedCoordinator()
          ..refuse = (w) => w.intents.any((i) => i.path.endsWith('note.txt') && i.kind == CoordinationKind.move);
        registerScripted(root, c);
        final nb = await launch();
        expect(namesIn(assetsOf(id)), isEmpty, reason: 'the complete temp doubled the kept file');
        await landsAfterRefusal(c, nb, 'note.txt');
      });

      test('a link in the kept folder is not followed and keeps the folder', () async {
        await withNote();
        final elsewhere = Directory('${root.path}/linked')..createSync();
        File('${elsewhere.path}/private.txt').writeAsBytesSync([1]);
        try {
          Link('${keptDir().path}/link').createSync(elsewhere.path);
        } on FileSystemException {
          markTestSkipped('links can not be created here');
          return;
        }
        await launch();
        expect(namesIn(assetsOf(id)), ['note.txt']);
        expect(File('${elsewhere.path}/private.txt').readAsBytesSync(), [1]);
        expect(Link('${keptDir().path}/link').existsSync(), isTrue);
      });
    });

    test('a kept folder whose page is not there stays, and is listed only once nothing is away', () async {
      final (nb, x, _) = await pendingEdit();
      await vanish(nb);
      Directory('${rec.path}/ghost.assets').createSync(recursive: true);
      File('${rec.path}/ghost.assets/f').writeAsStringSync('x');
      quit(nb);

      final again = make();
      await again.load();
      expect(again.recoveryDamaged, isEmpty, reason: 'its folder may be the one that is away');
      expect(Directory('${rec.path}/ghost.assets').existsSync(), isTrue);

      await restore();
      await again.checkFolders();
      expect(Directory('${rec.path}/ghost.assets').existsSync(), isTrue);
      expect(again.recoveryDamaged.map((d) => d.path.split(RegExp(r'[\\\\/]')).last), ['ghost.assets']);
      expect(again.recoveryDamaged.single.reason, 'These kept files have no page to go with.');
      expect(again.tree[x], isNotNull);
    });

    test('the open page\'s kept files land while it stays open, and a failure is retried without a restart', () async {
      final (nb, x, _) = await pendingEdit();
      await userMove(extra, away.path);
      await nb.attachments!.put(bytes, extension: 'txt');
      await nb.checkFolders();
      expect(Directory('${rec.path}/$x.assets').existsSync(), isTrue);
      await restore();
      File('${extra.path}/$x.assets').writeAsStringSync('in the way');
      await nb.checkFolders();
      expect(nb.currentId, x);
      expect(entries(), isEmpty, reason: 'the page landed');
      expect(Directory('${rec.path}/$x.assets').existsSync(), isTrue);
      expect(nb.recoveryDamaged, hasLength(1));

      File('${extra.path}/$x.assets').deleteSync();
      await nb.checkFolders(); // the open page is not reopened; the check retries
      expect(File('${extra.path}/$x.assets/$keptName').readAsBytesSync(), bytes);
      expect(Directory('${rec.path}/$x.assets').existsSync(), isFalse);
      expect(nb.recoveryDamaged, isEmpty);
      expect(nb.currentId, x);
    });
  });

  group('R-7 replay failures are listed under Can\'t open', () {
    // A page of the default folder with a pending edit, parked as an entry
    // while the folder is away.
    Future<(Notebook, _ToggleStore, Directory)> parked() async {
      final st = _ToggleStore(pages);
      final nb = make(store: st);
      await nb.load();
      nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      final moved = Directory('${root.path}/pages-away');
      await userMove(pages, moved.path);
      await nb.checkFolders();
      expect((await nb.pendingRecovery()).entries, hasLength(1));
      // The page is closed, as replay (R-1 v5) only works on pages that are not open.
      final other = await Directory('${root.path}/other').create();
      await nb.createPage(folderPath: other.path);
      return (nb, st, moved);
    }

    test('a page that landed and then reads back differently is listed', () async {
      final (nb, st, moved) = await parked();
      st.lossy = true;
      await moved.rename(pages.path);
      await nb.checkFolders();
      expect((await nb.pendingRecovery()).entries, hasLength(1), reason: 'the edits can not be settled: the entry stays');
      expect(nb.recoveryDamaged, hasLength(1));
      expect(nb.recoveryProblems, hasLength(1));
    });

    test('an exception during replay is listed, and cleared by a later successful replay', () async {
      final (nb, st, moved) = await parked();
      st.failWrite = true;
      await moved.rename(pages.path);
      await nb.checkFolders();
      expect((await nb.pendingRecovery()).entries, hasLength(1));
      expect(nb.recoveryDamaged, hasLength(1));
      expect(nb.recoveryDamaged.single.reason, contains('could not be saved into the page file'));
      expect(nb.recoveryDamaged.single.reason, isNot(contains('injected')));

      await userMove(pages, moved.path);
      await nb.checkFolders();
      st.failWrite = false;
      await moved.rename(pages.path);
      await nb.checkFolders();
      expect((await nb.pendingRecovery()).entries, isEmpty);
      expect(nb.recoveryDamaged, isEmpty);
    });

    test('a read-back that differs but keeps the edits: retired, nothing listed, not merged again', () async {
      final nb = make();
      await nb.load();
      nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      final moved = Directory('${root.path}/pages-away');
      await userMove(pages, moved.path);
      await nb.checkFolders();
      quit(nb);
      await moved.rename(pages.path);
      final st = _ToggleStore(pages)..alterRead = true;
      final again = make(store: st);
      await again.load();
      expect((await again.pendingRecovery()).entries, isEmpty);
      expect(again.recoveryDamaged, isEmpty);
      expect(again.recoveryProblems, isEmpty, reason: 'its own edits are all there: nothing to tell');
    });
  });

  for (final kind in ['newer', 'damaged', 'not UTF-8']) {
    test('an entry whose saved file is $kind is kept and says so plainly', () async {
      final (nb, x, _) = await pendingEdit();
      await vanish(nb);
      quit(nb);
      await restore();
      final file = pageFile(extra, x);
      final original = file.readAsStringSync();
      switch (kind) {
        case 'newer':
          file.writeAsStringSync(original.replaceFirst(RegExp(r'"format"\s*:\s*1'), '"format":99'));
        case 'damaged':
          file.writeAsStringSync('{ not json');
        default:
          file.writeAsBytesSync([0xff, 0xfe, 0xfd]);
      }
      final again = make();
      await again.load();
      expect(recFiles().where((p) => p.endsWith('.entry')), isNotEmpty, reason: 'the entry stays');
      final reason = again.recoveryDamaged.map((d) => d.reason).join('\n');
      expect(reason, contains("Recovery can't finish: the saved file of"));
      expect(reason, isNot(contains('is waiting')));
      expect(
        reason,
        contains(kind == 'newer' ? 'is from a newer version of Noted' : "isn't a valid page file"),
      );
      expect(reason, isNot(contains('could not be saved into the page file')));
      expect(reason, isNot(contains('JSON')));
    });
  }

  test('replay refuses an entry whose page is another page than the entry says', () async {
    final (nb, x, _) = await pendingEdit();
    await vanish(nb);
    quit(nb);
    await restore();
    final entry = File(recFiles().singleWhere((p) => p.endsWith('.entry')));
    final text = entry.readAsStringSync();
    entry.writeAsStringSync(text.replaceFirst('"pageId":"$x"', '"pageId":"other"'));
    final again = make();
    await again.load();
    expect(pageFile(extra, 'other').existsSync(), isFalse);
    expect(readPage(pageFile(extra, x).readAsStringSync()).nodes, isEmpty);
    expect(entry.existsSync(), isTrue);
    expect(again.recoveryDamaged, isNotEmpty);
  });

  // A page file that starts with a byte order mark (area-2 2026-12-21, R-5):
  // it is compared exactly, and the mark stays, once.
  group('a page file with a byte order mark', () {
    // As [pendingEdit], over a file with the mark.
    Future<(Notebook, String)> markedEdit({PageStore Function(Directory)? storeFactory}) async {
      final first = make();
      await first.load();
      final x = await first.createPage(folderPath: extra.path);
      await first.flush();
      quit(first);
      addByteOrderMark(pageFile(extra, x));
      final nb = make(storeFactory: storeFactory);
      await nb.load();
      await nb.open(x);
      nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      return (nb, x);
    }

    test('an edit saves, twice, and a restart shows it', () async {
      final (nb, x) = await markedEdit();
      await nb.flush();
      expect(nb.trouble.isTrouble, isFalse);
      expect(readMarkedPage(pageFile(extra, x)).nodes, hasLength(1));
      nb.current!.createBoxAt(const Bounds(400, 40, 0, 0));
      await nb.flush();
      expect(nb.trouble.isTrouble, isFalse);
      expect(readMarkedPage(pageFile(extra, x)).nodes, hasLength(2));
      expect(recFiles().where((p) => p.endsWith('.entry')), isEmpty);
      quit(nb);

      final again = make();
      await again.load();
      await again.open(x);
      expect(again.current!.page.nodes, hasLength(2));
      expect(readMarkedPage(pageFile(extra, x)).nodes, hasLength(2));
    });

    test('a kept edit is replayed over it after a restart, and the entry is retired', () async {
      final (nb, x) = await markedEdit();
      await vanish(nb);
      quit(nb);
      expect(recFiles(), isNotEmpty);
      await restore();
      final again = make();
      await again.load();
      expect(readMarkedPage(pageFile(extra, x)).nodes, hasLength(1));
      expect(recFiles().where((p) => p.endsWith('.entry')), isEmpty);
      expect(again.recoveryProblems, isEmpty);
    });

    test('a kept edit lands when the folder is back while the page is open', () async {
      final (nb, x) = await markedEdit();
      await vanish(nb);
      await restore();
      await nb.checkFolders();
      expect(readMarkedPage(pageFile(extra, x)).nodes, hasLength(1));
      expect(recFiles().where((p) => p.endsWith('.entry')), isEmpty);
    });

    test('a file replaced before the replay publishes is merged, with one mark', () async {
      final (nb, x) = await markedEdit();
      await vanish(nb);
      quit(nb);
      await restore();
      var raced = false;
      final again = make();
      again.syncHook = (point, path) async {
        if (point != 'recover-before-publish' || raced) return;
        raced = true;
        final f = pageFile(extra, x);
        final theirs = BoxRecord.create(
          id: 'theirs',
          typeId: 'test.other',
          dataVersion: 1,
          bounds: const Bounds(300, 300, 100, 40),
          data: RawJson.encode({'n': 1}),
          snapshotText: 'theirs',
          rev: 'r-theirs',
        );
        f.writeAsStringSync(writePage(readMarkedPage(f).insertNode(theirs)));
        addByteOrderMark(f);
      };
      await again.load();
      expect(raced, isTrue);
      final disk = readMarkedPage(pageFile(extra, x));
      expect(disk.node('theirs'), isNotNull);
      expect(disk.nodes, hasLength(2));
      expect(recFiles().where((p) => p.endsWith('.entry')), isEmpty);
    });

    test('a publication that fails leaves the marked file and the entry; the retry lands it', () async {
      final (nb, x) = await markedEdit();
      await vanish(nb);
      quit(nb);
      await restore();
      final before = pageFile(extra, x).readAsBytesSync();
      final store = _ToggleStore(extra)..failWrite = true;
      final again = make(storeFactory: (d) => samePath(d.path, extra.path) ? store : PageStore(d));
      await again.load();
      expect(pageFile(extra, x).readAsBytesSync(), before);
      expect(recFiles().where((p) => p.endsWith('.entry')), isNotEmpty);
      store.failWrite = false;
      await again.recoverNowForTest();
      expect(readMarkedPage(pageFile(extra, x)).nodes, hasLength(1));
      expect(recFiles().where((p) => p.endsWith('.entry')), isEmpty);
    });

    test('a read-back that fails settles later from the text that landed', () async {
      final (nb, x) = await markedEdit();
      await vanish(nb);
      quit(nb);
      await restore();
      var failing = true;
      final again = make(storeFactory: (d) => samePath(d.path, extra.path) ? _FlakyReadStore(d, () => failing) : PageStore(d));
      await again.load();
      expect(recFiles().where((p) => p.endsWith('.entry')), isNotEmpty);
      failing = false;
      await again.recoverNowForTest();
      expect(readMarkedPage(pageFile(extra, x)).nodes, hasLength(1));
      expect(recFiles().where((p) => p.endsWith('.entry')), isEmpty);
    });

    test('a landed file gone at the read-back is put back as it landed', () async {
      final (nb, x) = await markedEdit();
      await vanish(nb);
      quit(nb);
      await restore();
      var gone = false;
      final again = make();
      again.syncHook = (point, path) async {
        if (point != 'recover-published' || gone) return;
        gone = true;
        pageFile(extra, x).deleteSync();
      };
      await again.load();
      expect(gone, isTrue);
      expect(readMarkedPage(pageFile(extra, x)).nodes, hasLength(1));
      expect(recFiles().where((p) => p.endsWith('.entry')), isEmpty);
    });

    test('a missing file whose kept base is marked is written with the mark', () async {
      final (nb, x) = await markedEdit();
      await vanish(nb);
      quit(nb);
      pageFile(away, x).deleteSync();
      await restore();
      final again = make();
      await again.load();
      expect(readMarkedPage(pageFile(extra, x)).nodes, hasLength(1));
      expect(recFiles().where((p) => p.endsWith('.entry')), isEmpty);
    });

    // 2026-12-23 run-diff R-4.
    test('the open page whose marked file was deleted while away is written again with the mark, and later saves keep it', () async {
      final (nb, x) = await markedEdit();
      await vanish(nb);
      pageFile(away, x).deleteSync();
      await restore();
      await nb.checkFolders();
      expect(readMarkedPage(pageFile(extra, x)).nodes, hasLength(1));
      await realIoUntil(() => recFiles().where((p) => p.endsWith('.entry')).isEmpty, 'the entry to go');
      expect(nb.current!.readOnly, isFalse);
      nb.current!.createBoxAt(const Bounds(400, 40, 0, 0));
      await nb.flush();
      expect(nb.trouble.isTrouble, isFalse);
      expect(readMarkedPage(pageFile(extra, x)).nodes, hasLength(2));
    });

    test('a file that arrives as the open page is written again with its mark is merged, not written over', () async {
      final store = _ArrivingStore(extra);
      final (nb, x) = await markedEdit(storeFactory: (d) => samePath(d.path, extra.path) ? store : PageStore(d));
      final original = readMarkedPage(pageFile(extra, x));
      await vanish(nb);
      pageFile(away, x).deleteSync();
      await restore();
      final theirs = BoxRecord.create(
        id: 'theirs',
        typeId: 'test.other',
        dataVersion: 1,
        bounds: const Bounds(300, 300, 100, 40),
        data: RawJson.encode({'n': 1}),
        snapshotText: 'theirs',
        rev: 'r-theirs',
      );
      store.arriving = writePage(original.insertNode(theirs));
      await nb.checkFolders();
      await nb.flush();
      expect(store.arriving, isNull, reason: 'the file arrived');
      final disk = readPage(pageFile(extra, x).readAsStringSync());
      expect(disk.node('theirs'), isNotNull);
      expect(disk.nodes, hasLength(2));
    });
  });

  // Area-2 2026-12-21, R-4: which of the two is meant can't be told, so the page
  // is not opened and nothing writes over it.
  group('a page file with a field twice', () {
    const only = '{"id":"z","type":"text","x":0,"y":0,"width":9,"height":9,"text":"","noted":{"type":"x.unknown","v":3,"data":{"only":"copy"}}}';
    for (final (what, field, stamps) in [
      ('nodes, the second with the only copy of a box', '"nodes":[$only]', true),
      ('nodes, no file stamps', '"nodes":[$only]', false),
      ('nodes, escaped', r'"n\u006fdes":[]', true),
      ('a second, newer header', '"noted":{"format":99,"pageId":"p"}', true),
    ]) {
      test('$what: rename, a check, an edit of the open page and a restart leave it as it is', () async {
        noFileStampsForTest = !stamps;
        addTearDown(() => noFileStampsForTest = false);
        final nb = make();
        await nb.load();
        final x = await nb.createPage(folderPath: extra.path);
        await nb.flush();
        final file = pageFile(extra, x);
        final text = addPageField(file, field);
        // Edited and renamed before Noted sees the change.
        nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
        await nb.rename(x, 'Renamed');
        await nb.flush();
        expect(file.readAsStringSync(), text);
        await nb.checkFile(file.path);
        await nb.flush();
        expect(file.readAsStringSync(), text);
        quit(nb);
        final again = make();
        await again.load();
        await again.recoverNowForTest();
        expect(file.readAsStringSync(), text);
      });

      test('$what: a closed page is not renamed', () async {
        noFileStampsForTest = !stamps;
        addTearDown(() => noFileStampsForTest = false);
        final nb = make();
        await nb.load();
        final x = await nb.createPage(folderPath: extra.path);
        await nb.createPage();
        await nb.flush();
        final file = pageFile(extra, x);
        final text = addPageField(file, field);
        await expectLater(nb.rename(x, 'Renamed'), throwsA(isA<PageFormatException>()));
        await nb.flush();
        expect(file.readAsStringSync(), text);
        await nb.checkFile(file.path);
        expect(file.readAsStringSync(), text);
      });

      test('$what: a kept edit is not replayed over it, and stays', () async {
        noFileStampsForTest = !stamps;
        addTearDown(() => noFileStampsForTest = false);
        final (nb, x, _) = await pendingEdit();
        await vanish(nb);
        quit(nb);
        final text = addPageField(pageFile(away, x), field);
        await restore();
        final again = make();
        await again.load();
        await again.recoverNowForTest();
        expect(pageFile(extra, x).readAsStringSync(), text);
        expect(recFiles().where((f) => f.endsWith('.entry')), hasLength(1));
        expect(again.recoveryProblems, isNotEmpty);
      });
    }

    test('a handle another program holds on it changes nothing (POSIX)', () async {
      final nb = make();
      await nb.load();
      final x = await nb.createPage(folderPath: extra.path);
      await nb.flush();
      final file = pageFile(extra, x);
      final text = addPageField(file, '"nodes":[$only]');
      final held = file.openSync(mode: FileMode.append);
      addTearDown(held.closeSync);
      nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      await nb.flush();
      expect(file.readAsStringSync(), text);
    }, skip: Platform.isWindows ? 'a held file can not be replaced on Windows' : false);
  });
}
