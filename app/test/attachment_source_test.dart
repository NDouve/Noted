// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/io_trace.dart' show IoTrace, TracingFile;
import 'support/notebook_folder.dart';
import 'support/trouble_world.dart' show FailStore, accessDenied;

// The bytes of an embedded image or file after "Move attachments to folder":
// some file on disk must hold them after a restart, whatever sync does to the
// folder file between the conversion's check and the save.
void main() {
  late Directory root, pages, rec;
  late List<Notebook> opened;
  late FailStore store;
  final bytes = Uint8List.fromList(utf8.encode('a file to attach'));
  final second = Uint8List.fromList(utf8.encode('another file, attached second'));
  final foreign = Uint8List.fromList(List<int>.filled(bytes.length, 0x41));

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_attachment_source');
    pages = await Directory('${root.path}/pages').create();
    rec = Directory('${root.path}/rec');
    store = FailStore(pages);
    opened = [];
  });

  tearDown(() async {
    store.failWith = null;
    attachmentPublishHook = null;
    noFileStampsForTest = false;
    Notebook.attachmentBeforeSweepForTest = null;
    for (final nb in opened) {
      await nb.flush();
      nb.dispose();
    }
    await deleteTestFolder(root);
  });

  Notebook make({Duration saveDelay = const Duration(minutes: 5), PageStore? at}) {
    final nb = Notebook(
      at ?? store,
      buildModules(),
      saveDelay: saveDelay,
      bindersFile: File('${root.path}/app/binders.json'),
      templatesDirectory: Directory('${root.path}/app/templates'),
      recoveryDirectory: rec,
      folderCheckInterval: Duration.zero,
      cacheDirectory: Directory('${root.path}/cache'),
    );
    opened.add(nb);
    return nb;
  }

  File pageFile(String id) => File('${pages.path}/$id.canvas');
  File asset(String id, Uint8List b) => File('${pages.path}/$id.assets/${contentHash(b)}.txt');

  Future<String> attach(Notebook nb, Uint8List b, {String name = 'a.txt'}) async {
    final (data, size) = (await const FileModule().createFromFile(IncomingFile(name, b), nb.attachments!))!;
    const codec = FileCodec();
    final box = commitBox(createBox(codec, Bounds(10, 10, size.width, size.height)), codec, data);
    nb.current!.insertBox(box);
    return box.id;
  }

  Map<String, AttachmentRef> refs(Notebook nb) => {
    for (final b in nb.current!.page.nodes.whereType<BoxRecord>())
      if (b.typeId == 'noted.file') b.id: ((nb.current!.modules.codecs.resolve(b) as LiveBox).data as FileData).ref,
  };

  // A saved, empty page whose new attachments go into the page file.
  Future<(Notebook, String)> embeddedPage() async {
    final nb = make();
    await nb.load();
    final a = nb.currentId!;
    await nb.setAttachmentStorage(a, AttachmentStorage.embedded);
    await nb.flush();
    return (nb, a);
  }

  Future<void> toFolder(Notebook nb, String a, {int changed = 1}) async {
    final r = await nb.convertAttachments(a, AttachmentStorage.folder);
    expect((r.changed, r.failed), (changed, 0), reason: 'set-up: the conversion was committed');
  }

  // [page] with its one attachment only referred to, in a folder file that isn't
  // there.
  NotedPage refersOnly(NotedPage page) {
    const codec = FileCodec();
    final box = page.nodes.whereType<BoxRecord>().single;
    final ref = codec.decode(box.data!.decode(), 1)!.ref;
    return page.replaceNode(commitBox(box, codec, FileData(ref: ref.inFolder('${ref.hash}.txt'))));
  }

  // The files that hold [b], raw or as base64 (a page, a conflict or recovered
  // copy, a recovery entry); the display cache doesn't count.
  List<String> holders(Uint8List b) {
    final coded = base64Encode(b);
    final hash = contentHash(b);
    return [
      for (final f in root.listSync(recursive: true).whereType<File>())
        if (!f.path.contains('/cache/'))
          if (f.readAsBytesSync() case final x when contentHash(x) == hash || utf8.decode(x, allowMalformed: true).contains(coded)) f.path,
    ];
  }

  // Quits, starts again and opens [a]: every box of [ids] is there, and some
  // file still holds the bytes of each.
  Future<void> survivesRestart(Notebook nb, String a, Map<String, Uint8List> ids) async {
    await nb.flush();
    opened.remove(nb);
    nb.dispose();
    store.failWith = null;
    final fresh = make(at: PageStore(pages));
    await fresh.load();
    await fresh.open(a);
    await fresh.flush();
    expect(refs(fresh).keys.toSet(), containsAll(ids.keys), reason: 'the boxes are on the page');
    for (final e in ids.entries) {
      expect(holders(e.value), isNotEmpty, reason: 'no file holds the bytes of ${e.key} after a restart');
    }
  }

  group('the save after a conversion', () {
    test('control: the folder file removed before the save, nothing else', () async {
      final (nb, a) = await embeddedPage();
      final id = await attach(nb, bytes);
      await nb.flush();
      expect(holders(bytes), [pageFile(a).path], reason: 'set-up');
      await toFolder(nb, a);
      asset(a, bytes).deleteSync();
      await survivesRestart(nb, a, {id: bytes});
    });

    test('a second failed save keeps the only embedded recovery copy (verification 2026-12-20 R-1)', () async {
      final (nb, a) = await embeddedPage();
      store.failWith = accessDenied();
      final id = await attach(nb, bytes);
      await nb.flush();
      expect(holders(bytes).single, contains('/rec/'), reason: 'set-up: recovery holds the only copy');
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      if (r.changed == 1) asset(a, bytes).deleteSync();
      await nb.flush();
      expect(holders(bytes), isNotEmpty, reason: 'the second failed save replaced the only copy');
      await survivesRestart(nb, a, {id: bytes});
    });

    test('the type disallowed after the conversion (verification 2026-12-20 R-2)', () async {
      final (nb, a) = await embeddedPage();
      final id = await attach(nb, bytes);
      await nb.flush();
      await toFolder(nb, a);
      await nb.setBoxType(a, 'noted.file', false);
      asset(a, bytes).deleteSync();
      await nb.flush();
      await nb.setBoxType(a, 'noted.file', null);
      await survivesRestart(nb, a, {id: bytes});
    });

    test('inserted and converted before the first save (verification 2026-12-20 R-3)', () async {
      final (nb, a) = await embeddedPage();
      final id = await attach(nb, bytes);
      expect(holders(bytes), isEmpty, reason: 'set-up: not saved yet');
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      if (r.changed == 1) asset(a, bytes).deleteSync();
      await survivesRestart(nb, a, {id: bytes});
    });

    test('the box type written with an escape (verification 2026-12-20 R-4)', () async {
      var (nb, a) = await embeddedPage();
      final id = await attach(nb, bytes);
      await nb.flush();
      opened.remove(nb);
      nb.dispose();
      final text = pageFile(a).readAsStringSync();
      final escaped = text.replaceAll('noted.file', r'noted\u002efile');
      expect(escaped, isNot(text), reason: 'set-up');
      pageFile(a).writeAsStringSync(escaped);
      nb = make();
      await nb.load();
      await nb.open(a);
      expect(refs(nb).keys, [id], reason: 'set-up: the parser reads the type');
      await toFolder(nb, a);
      asset(a, bytes).deleteSync();
      await survivesRestart(nb, a, {id: bytes});
    });
  });

  group('the last check of the folder files', () {
    // Two embedded boxes on the saved page.
    Future<(Notebook, String, Map<String, Uint8List>)> two() async {
      final (nb, a) = await embeddedPage();
      final x = await attach(nb, bytes);
      final y = await attach(nb, second, name: 'b.txt');
      await nb.flush();
      return (nb, a, {x: bytes, y: second});
    }

    test('without file stamps, the file unlinked while its last read runs (run diff 2026-12-21 R-1)', () async {
      noFileStampsForTest = true;
      final (nb, a, ids) = await two();
      final io = _UnlinkOnOpen(asset(a, bytes).path);
      var sweeps = 0;
      Notebook.attachmentBeforeSweepForTest = () {
        if (++sweeps == 2) io.armed = true;
      };
      final r = await IOOverrides.runWithIOOverrides(() => nb.convertAttachments(a, AttachmentStorage.folder), io);
      expect(io.unlinked, isTrue, reason: 'set-up: removed between the open and the read');
      await survivesRestart(nb, a, ids);
      expect((r.changed, r.failed), (1, 1), reason: 'a file that is gone after its read never counts');
    }, skip: Platform.isWindows ? 'an open file cannot be unlinked' : false);

    test('other bytes of the same length and time after the last hash (run diff 2026-12-21 R-2)', () async {
      final (nb, a, ids) = await two();
      final file = asset(a, bytes);
      final time = DateTime.utc(2026, 1, 2, 3, 4, 5);
      attachmentPublishHook = (tmp, target) async {
        final ok = await publishExclusive(tmp, target);
        if (target.endsWith('${contentHash(bytes)}.txt')) File(target).setLastModifiedSync(time);
        return ok;
      };
      var sweeps = 0, same = false;
      Notebook.attachmentBeforeSweepForTest = () {
        if (++sweeps != 2) return;
        final was = fileStamp(file.path);
        file.writeAsBytesSync(foreign);
        file.setLastModifiedSync(time);
        same = was != null && fileStamp(file.path) == was;
      };
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      expect(same, isTrue, reason: 'set-up: the stamp did not change');
      await survivesRestart(nb, a, ids);
      expect((r.changed, r.failed), (1, 1), reason: 'the damaged file never counts');
    });
  });

  group('undo and redo', () {
    test('redo of a move whose folder file has gone (discovery 2026-12-20 R-6)', () async {
      final (nb, a) = await embeddedPage();
      final id = await attach(nb, bytes);
      await nb.flush();
      await toFolder(nb, a);
      nb.current!.undo();
      await nb.flush();
      expect(refs(nb)[id]!.isEmbedded, isTrue, reason: 'set-up');
      expect(pageFile(a).readAsStringSync(), contains(base64Encode(bytes)), reason: 'set-up');
      asset(a, bytes).deleteSync();
      nb.current!.redo();
      await survivesRestart(nb, a, {id: bytes});
    });

    test('undo of Embed attachments whose folder file has gone', () async {
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      final id = await attach(nb, bytes);
      await nb.flush();
      expect((await nb.convertAttachments(a, AttachmentStorage.embedded)).changed, 1);
      await nb.flush();
      asset(a, bytes).deleteSync();
      expect(holders(bytes), [pageFile(a).path], reason: 'set-up');
      nb.current!.undo();
      await survivesRestart(nb, a, {id: bytes});
    });

    test('redo of a move while only recovery holds the embedded page', () async {
      final (nb, a) = await embeddedPage();
      final id = await attach(nb, bytes);
      await nb.flush();
      await toFolder(nb, a);
      await nb.flush(); // the folder version is saved, its file whole
      store.failWith = accessDenied();
      nb.current!.undo();
      await nb.flush();
      asset(a, bytes).deleteSync();
      expect(holders(bytes).single, contains('/rec/'), reason: 'set-up: recovery holds the only copy');
      nb.current!.redo();
      await nb.flush();
      expect(holders(bytes), isNotEmpty, reason: 'the second failed save replaced the only copy');
      await survivesRestart(nb, a, {id: bytes});
    });
  });

  group('other retirements', () {
    test('the save that lands retires the only embedded recovery entry', () async {
      final (nb, a) = await embeddedPage();
      store.failWith = accessDenied();
      final id = await attach(nb, bytes);
      await nb.flush();
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      if (r.changed == 1) asset(a, bytes).deleteSync();
      store.failWith = null;
      await nb.flush();
      await survivesRestart(nb, a, {id: bytes});
    });

    test('an embedded conflict copy merged into a page whose folder file has gone', () async {
      final (nb, a) = await embeddedPage();
      final id = await attach(nb, bytes);
      await nb.flush();
      final embedded = pageFile(a).readAsStringSync();
      await toFolder(nb, a);
      await nb.flush();
      asset(a, bytes).deleteSync();
      final copy = File('${pages.path}/$a-conflict-0a1b2c3d.canvas')..writeAsStringSync(embedded);
      await nb.checkFile(copy.path);
      await survivesRestart(nb, a, {id: bytes});
    });

    test('a closed writer over the only embedded recovery entry, from the page before the attachment', () async {
      final (nb, a) = await embeddedPage();
      final before = nb.current!.page;
      store.failWith = accessDenied();
      await attach(nb, bytes);
      await nb.flush();
      final embedded = nb.current!.page;
      expect(holders(bytes).single, contains('/rec/'), reason: 'set-up: recovery holds the only copy');
      final moved = refersOnly(embedded);
      final out = await nb.keepClosedForTest(moved, before, pages.path);
      expect(out.safe, isTrue, reason: 'set-up: kept (${out.why})');
      expect(before.nodes.length + 1, embedded.nodes.length, reason: 'set-up');
      expect(holders(bytes), isNotEmpty, reason: 'the closed writer replaced the only copy');
    });

    test('a closed writer over the only embedded recovery entry, from the embedded page', () async {
      final (nb, a) = await embeddedPage();
      final before = nb.current!.page;
      store.failWith = accessDenied();
      await attach(nb, bytes);
      await nb.flush();
      final embedded = nb.current!.page;
      expect(holders(bytes).single, contains('/rec/'), reason: 'set-up: recovery holds the only copy');
      final moved = refersOnly(embedded);
      final out = await nb.keepClosedForTest(moved, embedded, pages.path);
      expect(out.safe, isTrue, reason: 'set-up: kept (${out.why})');
      expect(before.nodes.length + 1, embedded.nodes.length, reason: 'set-up');
      expect(holders(bytes), isNotEmpty, reason: 'the closed writer replaced the only copy');
    });

    test('the re-check of a merged embedded copy retires the only copy', () async {
      final (nb, a) = await embeddedPage();
      final id = await attach(nb, bytes);
      await nb.flush();
      final embedded = pageFile(a).readAsStringSync();
      await toFolder(nb, a);
      await nb.flush();
      asset(a, bytes).deleteSync();
      final copy = File('${pages.path}/$a-conflict-0a1b2c3d.canvas')..writeAsStringSync(embedded);
      await nb.checkFile(copy.path);
      await nb.flush();
      expect(copy.existsSync(), isFalse, reason: 'set-up: the copy was merged');
      expect(holders(bytes).single, contains('/rec/'), reason: 'set-up: the merged-copy entry holds the only copy');
      // The page closed, its merged copy is due for the re-check.
      final b = await nb.createPage();
      await nb.open(b);
      final late = DateTime.now().add(const Duration(hours: 1));
      nb.now = () => late;
      await nb.recoverNowForTest();
      await survivesRestart(nb, a, {id: bytes});
    });

    test('the page left right after the conversion', () async {
      final (nb, a) = await embeddedPage();
      final id = await attach(nb, bytes);
      final b = await nb.createPage();
      await nb.open(a);
      await toFolder(nb, a);
      asset(a, bytes).deleteSync();
      await nb.open(b);
      await survivesRestart(nb, a, {id: bytes});
    });
  });

  group('a move starts from a saved page', () {
    test('what waits is saved first, once; a saved page is not written again', () async {
      final (nb, a) = await embeddedPage();
      await attach(nb, bytes);
      final before = store.attempts;
      await toFolder(nb, a);
      expect(store.attempts, before + 1, reason: 'the embedded page was saved');
      expect(holders(bytes), containsAll([pageFile(a).path, asset(a, bytes).path]));
      await nb.flush();
      await attach(nb, second, name: 'b.txt');
      await nb.flush();
      final saved = store.attempts;
      await toFolder(nb, a);
      expect(store.attempts, saved, reason: 'the page was saved already');
    });

    test('a save that does not land: nothing moves, and each file counts as staying', () async {
      final (nb, a) = await embeddedPage();
      store.failWith = accessDenied();
      final x = await attach(nb, bytes);
      final y = await attach(nb, second, name: 'b.txt');
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      expect((r.changed, r.failed), (0, 2));
      expect([refs(nb)[x]!.bytes, refs(nb)[y]!.bytes], [bytes, second]);
      await survivesRestart(nb, a, {x: bytes, y: second});
    });

    test('a read-only page says why', () async {
      final (nb, a) = await embeddedPage();
      await attach(nb, bytes);
      await nb.flush();
      pageFile(a).writeAsStringSync('garbage');
      await nb.checkFile(pageFile(a).path);
      expect(nb.current!.readOnly, isTrue, reason: 'set-up');
      await expectLater(
        nb.convertAttachments(a, AttachmentStorage.folder),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', nb.readOnlyReason)),
      );
    });

    test('the location goes between the save and the commit', () async {
      final (nb, a) = await embeddedPage();
      final id = await attach(nb, bytes);
      final away = '${root.path}/away';
      attachmentPublishHook = (tmp, target) async {
        final ok = await publishExclusive(tmp, target);
        pages.renameSync(away);
        await nb.checkFolders();
        return ok;
      };
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      attachmentPublishHook = null;
      expect(r.changed, 0);
      expect(refs(nb)[id]!.bytes, bytes);
      Directory(away).renameSync(pages.path);
      await nb.checkFolders();
      await survivesRestart(nb, a, {id: bytes});
    });
  });

  group('kept entries that hold the last copy', () {
    // A page whose file only refers to the attachment, whose folder file has
    // gone, with the page as it was embedded: [e], and as it is: [f].
    Future<({String page, String box, NotedPage e, NotedPage f})> forms() async {
      final (nb, a) = await embeddedPage();
      final id = await attach(nb, bytes);
      await nb.flush();
      final e = nb.current!.page;
      await toFolder(nb, a);
      await nb.flush();
      final f = nb.current!.page;
      expect(readPage(pageFile(a).readAsStringSync()).node(id)!.toRaw(), f.node(id)!.toRaw(), reason: 'set-up: the page file refers to it');
      opened.remove(nb);
      nb.dispose();
      asset(a, bytes).deleteSync();
      expect(holders(bytes), isEmpty, reason: 'set-up');
      return (page: a, box: id, e: e, f: f);
    }

    Future<RecoveryEntry> keep(NotedPage page, NotedPage? base, {int at = 0, RecoveryLanded? landed, String? folder}) => RecoveryStore(rec).write(
      folder: folder ?? pages.path,
      page: page,
      baseText: base == null ? null : writePage(base),
      time: DateTime.utc(2026, 1, 1).add(Duration(minutes: at)),
      freshSlot: true,
      landed: landed,
    );

    // Starts the app, lets its retries run, and expects the picture back in the
    // page, from which it survives a restart.
    Future<void> comesBack(String a, String id) async {
      final nb = make();
      await nb.load();
      await nb.open(a);
      for (var i = 0; i < 100 && refs(nb)[id]?.bytes == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await nb.recoverNowForTest();
      }
      expect(refs(nb)[id]?.bytes, bytes, reason: 'the page embeds it again');
      await nb.flush();
      expect(holders(bytes), contains(pageFile(a).path));
      await survivesRestart(nb, a, {id: bytes});
    }

    test('an entry whose base alone holds the bytes', () async {
      final x = await forms();
      await keep(x.f, x.e);
      await comesBack(x.page, x.box);
    });

    test('an entry marked done', () async {
      final x = await forms();
      await keep(x.e, null, landed: const RecoveryLanded.done());
      await comesBack(x.page, x.box);
    });

    test('an old temporary beside a folder-only entry', () async {
      final x = await forms();
      final old = await keep(x.e, null);
      final file = old.file.renameSync('${old.file.path}.1-1.tmp');
      await keep(x.f, null, at: 5);
      final nb = make();
      await nb.load();
      expect(holders(bytes), isNotEmpty, reason: 'the listing dropped the temporary');
      expect(file.existsSync(), isFalse, reason: 'it is an entry of its own');
      opened.remove(nb);
      nb.dispose();
      await comesBack(x.page, x.box);
    });

    test('an older entry, replaced by a temporary that only refers to the file', () async {
      final x = await forms();
      final kept = await keep(x.f, null, at: 5);
      final file = kept.file.renameSync('${kept.file.path}.1-1.tmp');
      await keep(x.e, null);
      final nb = make();
      await nb.load();
      expect(holders(bytes), isNotEmpty, reason: 'the temporary was renamed over the entry');
      expect(file.existsSync(), isFalse);
      opened.remove(nb);
      nb.dispose();
      await comesBack(x.page, x.box);
    });

    test('a done mark is refused, and a delete by the user is not', () async {
      final x = await forms();
      final nb = make();
      await nb.load();
      final store = nb.recoveryStoreForTest!;
      final e = await keep(x.e, null);
      expect(await store.writeLandedMark(e, const RecoveryLanded.done()), LandedMarkOutcome.refused);
      await expectLater(store.delete(e), throwsA(isA<FileSystemException>()));
      expect(e.file.existsSync(), isTrue);
      await store.delete(e, byUser: true);
      expect(e.file.existsSync(), isFalse);
    });

    test('a box deleted from the page never holds its entry back', () async {
      final x = await forms();
      pageFile(x.page).writeAsStringSync(writePage(x.f.removeNode(x.box)));
      final nb = make();
      await nb.load();
      final e = await keep(x.e, null);
      await nb.recoveryStoreForTest!.delete(e);
      expect(e.file.existsSync(), isFalse);
    });

    for (final (what, there) in [('both in its folder', false), ('one already where it goes', true)]) {
      test('a page moved with two entries, $what', () async {
        final x = await forms();
        final to = await Directory('${root.path}/other').create();
        final nb = make();
        await nb.load();
        await nb.addStandaloneFolder(to.path);
        await nb.createPage();
        await keep(x.e, null);
        await keep(x.f, null, at: 5, folder: there ? to.path : null);
        await nb.refreshRecoveryIndexForTest();
        expect(await nb.moveToFolder(x.page, to.path), isTrue);
        await nb.recoverNowForTest();
        await nb.recoverNowForTest();
        expect(holders(bytes), isNotEmpty, reason: 'the move dropped the entry');
      });
    }
  });
}

/// Unlinks the file at [path] right after it is opened for reading, once
/// [armed]: the open handle still reads its bytes (POSIX).
base class _UnlinkOnOpen extends IOOverrides {
  _UnlinkOnOpen(this.path);
  final String path;
  bool armed = false;
  bool unlinked = false;

  static final IOOverrides _plain = _Plain();

  @override
  File createFile(String p) {
    final f = IOOverrides.runWithIOOverrides(() => File(p), _plain);
    return armed && !unlinked && p.replaceAll('\\', '/') == path ? _UnlinkedFile(f, this) : f;
  }
}

base class _Plain extends IOOverrides {}

class _UnlinkedFile extends TracingFile {
  _UnlinkedFile(this._real, this._io) : super(_real, IoTrace());
  final File _real;
  final _UnlinkOnOpen _io;

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) {
    final f = _real.openSync(mode: mode);
    if (mode == FileMode.read && !_io.unlinked) {
      _io.unlinked = true;
      _real.deleteSync();
    }
    return f;
  }
}
