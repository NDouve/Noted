// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/settle_saves.dart';
import 'support/counting_io.dart';
import 'support/io_trace.dart' show IoTrace, TracingFile;
import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';
import 'support/trouble_world.dart' show FailStore, accessDenied;
import 'support/test_clock.dart';
import 'support/user_move.dart';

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

  Notebook make({
    Duration saveDelay = const Duration(minutes: 5),
    PageStore? at,
    Duration leaveSaveLimit = const Duration(seconds: 5),
    Duration backoff = const Duration(seconds: 2),
  }) {
    final nb = Notebook(
      at ?? store,
      buildModules(),
      saveDelay: saveDelay,
      leaveSaveLimit: leaveSaveLimit,
      backoffFirst: backoff,
      backoffMax: backoff,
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
  Future<(Notebook, String)> embeddedPage({Duration leaveSaveLimit = const Duration(seconds: 5)}) async {
    final nb = make(leaveSaveLimit: leaveSaveLimit);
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

  // The files, by [pathKey], that hold [b], raw or as base64 (a page, a conflict or recovered
  // copy, a recovery entry); the display cache doesn't count.
  List<String> holders(Uint8List b) {
    final coded = base64Encode(b);
    final hash = contentHash(b);
    return [
      for (final f in root.listSync(recursive: true).whereType<File>())
        if (!pathKey(f.path).contains('/cache/'))
          if (f.readAsBytesSync() case final x when contentHash(x) == hash || utf8.decode(x, allowMalformed: true).contains(coded)) pathKey(f.path),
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
    await loadAndReplay(fresh);
    await fresh.open(a);
    await realIoUntil(() => fresh.trouble.kind != TroubleKind.preview, 'the kept edits to land');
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
      expect(holders(bytes), [isPath(pageFile(a).path)], reason: 'set-up');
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
      expect(holders(bytes), [isPath(pageFile(a).path)], reason: 'set-up');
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

    // A step that brings a reference to a folder file back over the saved,
    // embedded version. What sync does to that file, when, and how the page is
    // left: every combination.
    final losses = <String, void Function(File)>{
      'removed': (f) => f.deleteSync(),
      'removed with its folder': (f) => f.parent.deleteSync(recursive: true),
      'only partly there': (f) => f.writeAsBytesSync(bytes.sublist(0, 5)),
      'empty': (f) => f.writeAsBytesSync(const []),
      'other bytes of the same length': (f) => f.writeAsBytesSync(foreign),
    };
    for (final redo in [true, false]) {
      for (final MapEntry(key: what, value: lose) in losses.entries) {
        for (final before in [true, false]) {
          for (final end in ['a page switch', 'a quit', 'a failed save']) {
            final step = redo ? 'redo of a move to the folder' : 'undo of a move to the page';
            test('$step, the file $what ${before ? 'before' : 'after'} it, then $end', () async {
              final nb = make();
              await nb.load();
              final a = nb.currentId!;
              if (redo) await nb.setAttachmentStorage(a, AttachmentStorage.embedded);
              final id = await attach(nb, bytes);
              await nb.flush();
              expect((await nb.convertAttachments(a, redo ? AttachmentStorage.folder : AttachmentStorage.embedded)).changed, 1);
              final c = nb.current!;
              if (redo) c.undo();
              await nb.flush();
              expect(refs(nb)[id]!.isEmbedded, isTrue, reason: 'set-up');
              expect(pageFile(a).readAsStringSync(), contains(base64Encode(bytes)), reason: 'set-up');
              if (before) lose(asset(a, bytes));
              redo ? c.redo() : c.undo();
              expect(refs(nb)[id]!.isEmbedded, isFalse, reason: 'set-up: the step brought the reference back');
              if (!before) lose(asset(a, bytes));
              expect(holders(bytes), [isPath(pageFile(a).path)], reason: 'set-up: the last copy');
              switch (end) {
                case 'a page switch':
                  await nb.createPage();
                  expect(nb.currentId, isNot(a), reason: 'set-up');
                  await nb.open(a);
                  expect(refs(nb)[id]!.bytes, bytes, reason: 'the page embeds the file again');
                case 'a failed save':
                  store.failWith = accessDenied();
                  await nb.flush();
                  expect(holders(bytes), isNotEmpty);
              }
              await survivesRestart(nb, a, {id: bytes});
              expect(refs(opened.last)[id]!.bytes, bytes, reason: 'the page embeds the file again');
            });
          }
        }
      }
    }

    test('the file goes after the redo was saved: undo brings it back into the page', () async {
      final (nb, a) = await embeddedPage();
      final id = await attach(nb, bytes);
      await nb.flush();
      await toFolder(nb, a);
      nb.current!.undo();
      await nb.flush();
      nb.current!.redo();
      await nb.flush();
      expect(holders(bytes), [isPath(asset(a, bytes).path)], reason: 'set-up');
      asset(a, bytes).deleteSync();
      nb.current!.undo();
      await nb.createPage();
      await settleNotebooks(notebooks: [nb]); // recovery lets a late save's entry go
      expect(holders(bytes), [isPath(pageFile(a).path)]);
      await survivesRestart(nb, a, {id: bytes});
    });

    // The embedded copy is in no file any more, only in the undo history.
    for (final fails in [false, true]) {
      final how = fails ? ', and that save fails' : '';

      // A page with a box moved to the folder and not saved since.
      Future<(Notebook, String, String)> moved() async {
        final (nb, a) = await embeddedPage();
        final id = await attach(nb, bytes);
        await nb.flush();
        await toFolder(nb, a);
        return (nb, a, id);
      }

      Future<void> comesBack(Notebook nb, String a, String id) async {
        expect(refs(nb)[id]!.isEmbedded, isFalse, reason: 'set-up: the reference is back');
        expect(holders(bytes), isEmpty, reason: 'set-up: only the history has it');
        if (fails) {
          store.failWith = accessDenied();
          await nb.flush();
          expect(holders(bytes).single, contains('/rec/'));
        }
        await survivesRestart(nb, a, {id: bytes});
        expect(refs(opened.last)[id]!.bytes, bytes, reason: 'the page embeds the file again');
      }

      test('undo of a delete after a move, the file gone before the delete is saved$how', () async {
        final (nb, a, id) = await moved();
        nb.current!.delete(id);
        asset(a, bytes).deleteSync();
        await nb.flush();
        nb.current!.undo();
        await comesBack(nb, a, id);
      });

      test('undo of a delete that was saved before the file went$how', () async {
        final (nb, a, id) = await moved();
        nb.current!.delete(id);
        await nb.flush();
        asset(a, bytes).deleteSync();
        nb.current!.undo();
        await comesBack(nb, a, id);
      });

      test('undo and redo with no save between, the file gone since the move was saved$how', () async {
        final (nb, a, id) = await moved();
        await nb.flush();
        asset(a, bytes).deleteSync();
        nb.current!
          ..undo()
          ..redo();
        await comesBack(nb, a, id);
      });
    }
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

    test('a closed writer over the only embedded recovery entry, from the embedded page', () async {
      final (nb, a) = await embeddedPage();
      final before = nb.current!.page;
      final b = await nb.createPage();
      await nb.open(a);
      store.failWith = accessDenied();
      await attach(nb, bytes);
      await nb.flush();
      final embedded = nb.current!.page;
      expect(holders(bytes).single, contains('/rec/'), reason: 'set-up: recovery holds the only copy');
      await nb.open(b); // no window has the page open
      final moved = refersOnly(embedded);
      final out = await nb.keepClosedForTest(moved, embedded, pages.path);
      expect(out.safe, isTrue, reason: 'set-up: kept (${out.why})');
      expect(before.nodes.length + 1, embedded.nodes.length, reason: 'set-up');
      expect(holders(bytes), isNotEmpty, reason: 'the closed writer replaced the only copy');
      // Only the base it is merged over holds them: the replay gives them back.
      store.failWith = null;
      final id = embedded.nodes.whereType<BoxRecord>().single.id;
      final again = make();
      await again.load();
      await again.open(a);
      await again.recoverNowForTest();
      await realIoUntil(() => refs(again)[id]?.bytes != null, 'the page to embed it again');
      await survivesRestart(again, a, {id: bytes});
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
      expect(holders(bytes), containsAll([isPath(pageFile(a).path), isPath(asset(a, bytes).path)]));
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
  });

  group('a save that embeds a file again', () {
    // A page saved with [bytes] embedded once for each of [names], then moved
    // to the folder, whose file has gone.
    Future<(Notebook, String, List<String>, List<String>)> lost({int boxes = 1, Duration leaveSaveLimit = const Duration(seconds: 5)}) async {
      final (nb, a) = await embeddedPage(leaveSaveLimit: leaveSaveLimit);
      final ids = [for (var i = 0; i < boxes; i++) await attach(nb, bytes)];
      await nb.flush();
      await toFolder(nb, a, changed: boxes);
      asset(a, bytes).deleteSync();
      final notices = <String>[];
      final sub = nb.attachmentNotices.listen(notices.add);
      addTearDown(sub.cancel);
      return (nb, a, ids, notices);
    }

    test('shows it, keeps an edit made in the same save, and says so once', () async {
      final (nb, a, ids, notices) = await lost();
      final other = await attach(nb, second, name: 'b.txt');
      await nb.flush();
      expect(refs(nb)[ids.single]!.bytes, bytes, reason: 'on screen without a reload');
      expect(refs(nb).keys, contains(other));
      expect(nb.unsavedDescription ?? '', isNot(contains('autosave')), reason: 'what is on screen is what was written');
      expect(readPage(pageFile(a).readAsStringSync()).node(ids.single)!.toRaw(), nb.current!.page.node(ids.single)!.toRaw());
      await attach(nb, foreign, name: 'c.txt');
      await nb.flush();
      expect(notices, ["Noted couldn't confirm an attached file in the folder, so it stays in the page."]);
      // Moved, lost and embedded once more: said already.
      await toFolder(nb, a, changed: 3);
      asset(a, bytes).deleteSync();
      await nb.flush();
      expect(refs(nb)[ids.single]!.bytes, bytes, reason: 'embedded a second time');
      expect(notices, hasLength(1));
      await survivesRestart(nb, a, {ids.single: bytes, other: second});
    });

    test('an edit made while the save runs stays, in the same box too', () async {
      final (nb, a, ids, _) = await lost();
      final c = nb.current!;
      final id = ids.single;
      store.onAttempt = () {
        store.onAttempt = null;
        final ref = refs(nb)[id]!;
        c.commit(id, FileData(ref: AttachmentRef(name: 'renamed.txt', size: ref.size, hash: ref.hash, file: ref.file)));
      };
      await nb.flush();
      await nb.flush();
      expect((refs(nb)[id]!.name, refs(nb)[id]!.hash), ('renamed.txt', contentHash(bytes)));
      expect(refs(nb)[id]!.bytes, bytes);
      await survivesRestart(nb, a, {id: bytes});
    });

    test('two boxes with one file are one file, and both get it', () async {
      final (nb, a, ids, notices) = await lost(boxes: 2);
      await nb.flush();
      expect([for (final id in ids) refs(nb)[id]!.bytes], [bytes, bytes]);
      expect(notices, [contains('an attached file')]);
      await survivesRestart(nb, a, {for (final id in ids) id: bytes});
    });

    test('undo and redo go on across it', () async {
      final (nb, a, ids, notices) = await lost();
      final c = nb.current!;
      String shown() => c.page.node(ids.single)!.toRaw().text;
      final embedded = readPage(pageFile(a).readAsStringSync()).node(ids.single)!.toRaw().text;
      await nb.flush();
      final repaired = shown();
      c.undo(); // the move: not stale, though the save changed its box
      expect((shown(), embedded == repaired), (embedded, false));
      await nb.flush();
      c.redo(); // back to what was there before the undo
      expect(shown(), repaired);
      expect(c.canUndo, isTrue);
      await nb.flush();
      expect(refs(nb)[ids.single]!.bytes, bytes);
      expect(notices, hasLength(1));
      await survivesRestart(nb, a, {ids.single: bytes});
    });

    test('a pasted copy of a converted box whose original is deleted', () async {
      final (nb, a, ids, _) = await lost();
      const codec = FileCodec();
      final copy = commitBox(createBox(codec, const Bounds(200, 10, 100, 50)), codec, FileData(ref: refs(nb)[ids.single]!));
      nb.current!.insertBox(copy);
      nb.current!.delete(ids.single);
      await nb.flush();
      expect(refs(nb).keys, [copy.id]);
      expect(refs(nb)[copy.id]!.bytes, bytes);
      await survivesRestart(nb, a, {copy.id: bytes});
    });

    test('the picture of a Plan', () async {
      final (nb, a) = await embeddedPage();
      const codec = PlanCodec();
      final hash = contentHash(bytes);
      final data = codec.decode({
        ...codec.encode(PlanData.empty())! as Map<String, Object?>,
        'image': {
          'file': {'name': 'a.png', 'size': bytes.length, 'hash': hash, 'data': base64Encode(bytes)},
          'width': 3,
          'height': 2,
          'at': [0, 0],
          'metersPerPixel': 1,
        },
      }, 1);
      final box = commitBox(createBox(codec, const Bounds(10, 10, 300, 200)), codec, data);
      nb.current!.insertBox(box);
      BoxAttachment picture() => codec.attachments(codec.decode((nb.current!.page.node(box.id)! as BoxRecord).data!.decode(), 1)).single;
      await toFolder(nb, a);
      expect((picture().file, picture().bytes), ('$hash.png', null), reason: 'set-up');
      File('${pages.path}/$a.assets/$hash.png').deleteSync();
      await nb.flush();
      expect(picture().bytes, bytes);
      await nb.open(await nb.createPage());
      await nb.open(a);
      expect(picture().bytes, bytes);
    });

    test('the file goes between the check and the unlink: the older version stays, and the page gets it back', () async {
      final (nb, a) = await embeddedPage();
      final id = await attach(nb, bytes);
      await nb.flush();
      await toFolder(nb, a);
      nb.asideDeleteHookForTest = (_) async {
        nb.asideDeleteHookForTest = null;
        asset(a, bytes).deleteSync();
      };
      await nb.flush();
      expect(holders(bytes), isNotEmpty, reason: 'the older version was kept');
      await survivesRestart(nb, a, {id: bytes});
    });

    test('a quit during the first save, and leaving the page', () async {
      final (nb, a, ids, notices) = await lost();
      store.stall = Completer<void>();
      final before = store.attempts;
      final saving = nb.flush();
      await realIoUntil(() => store.attempts > before, 'the save to start');
      final quit = nb.prepareToExit();
      store.stall!.complete();
      store.stall = null;
      expect(await quit, isTrue);
      await saving;
      expect(notices, isEmpty, reason: 'a page being left is not changed on screen');
      await survivesRestart(nb, a, {ids.single: bytes});
    });

    for (final quits in [false, true]) {
      test('a folder file that never answers holds up ${quits ? 'quitting' : 'leaving'} for half the save limit', () async {
        final (nb, a) = await embeddedPage(leaveSaveLimit: const Duration(seconds: 2));
        final id = await attach(nb, bytes);
        final b = await nb.createPage();
        await nb.open(a);
        await toFolder(nb, a);
        final io = _StuckFile(asset(a, bytes).path);
        final clock = Stopwatch()..start();
        await IOOverrides.runWithIOOverrides(() async {
          if (quits) {
            expect(await nb.prepareToExit(), isTrue);
          } else {
            await nb.open(b);
          }
        }, io);
        expect(clock.elapsed, lessThan(const Duration(seconds: 2)), reason: 'the save landed within its limit');
        expect((io.asked, io.blocked), (true, false), reason: 'never opened on this isolate');
        expect(readPage(pageFile(a).readAsStringSync()).node(id)!.toRaw().text, contains(base64Encode(bytes)));
      });
    }

    test('no folder file is looked at for a page that embeds nothing, or a deleted box', () async {
      final log = IoLog();
      int looks() => log.ops.where((o) => o.path.contains('.assets')).length;
      await countingIo(log, () async {
        final (nb, a) = await embeddedPage();
        await nb.setAttachmentStorage(a, AttachmentStorage.folder);
        await attach(nb, bytes);
        await nb.flush();
        log.clear();
        nb.current!.updateMeta(nb.current!.page.meta.withTitle('Again'));
        await nb.flush();
        expect(log.writes('.tmp'), isPositive, reason: 'set-up: the page was saved');
        expect(looks(), 0, reason: 'a page without embedded data');

        await nb.setAttachmentStorage(a, AttachmentStorage.embedded);
        final gone = await attach(nb, second, name: 'b.txt');
        await nb.flush();
        nb.current!.delete(gone);
        log.clear();
        await nb.flush();
        expect(log.writes('.tmp'), isPositive, reason: 'set-up: the page was saved');
        expect(looks(), 0, reason: 'a deleted box');

        final kept = await attach(nb, second, name: 'b.txt');
        await nb.flush();
        await toFolder(nb, a);
        log.clear();
        await nb.flush();
        expect(looks(), 2, reason: 'one file, read before the write and at the unlink');
        expect(refs(nb)[kept]!.isEmbedded, isFalse);
      });
    });
  });

  group('a file that can not be put back', () {
    // [box], which embeds its file, as a damaged one: it names a folder file
    // that isn't there, and holds data that is no file.
    BoxRecord damaged(BoxRecord box) {
      final file = (box.data!.decode()! as Map)['file'] as Map;
      return commitBox(box, const FileCodec(), null).withContent(
        data: RawJson.encode({
          'file': {...file, 'file': '${file['hash']}.txt', 'data': 'no file'},
        }),
        dataVersion: 1,
        snapshotText: box.snapshotText,
        newRev: newId(),
      );
    }

    // The older version has the embedded file and another box, the newer one the
    // damaged box alone; [by] is what tried to let the older one go. The app has
    // quit, and no page is open.
    Future<({String page, String box, String gone, BoxRecord last})> kept([String by = 'the open page']) async {
      final (nb, a) = await embeddedPage();
      store.failWith = accessDenied();
      final x = await attach(nb, bytes);
      final gone = await attach(nb, second, name: 'b.txt');
      await nb.flush();
      final c = nb.current!;
      final last = damaged(c.page.node(x)! as BoxRecord);
      Future<void> edit() async {
        expect(c.putBoxRecord(last), isTrue);
        c.delete(gone);
        await nb.flush();
      }

      switch (by) {
        case 'the open page':
          await edit();
        case 'a landed save':
          store.failWith = null;
          await edit();
      }
      expect(holders(bytes), everyElement(contains('/rec/')), reason: 'set-up: no page file holds it');
      expect(holders(bytes), isNotEmpty, reason: 'set-up: the last copy');
      opened.remove(nb);
      nb.dispose();
      store.failWith = null;
      return (page: a, box: x, gone: gone, last: last);
    }

    Future<void> staysAsLeft(({String page, String box, String gone, BoxRecord last}) k) async {
      for (var start = 0; start < 3; start++) {
        final nb = make();
        await nb.load();
        await nb.open(k.page);
        await nb.recoverNowForTest();
        expect(nb.current!.readOnly, isFalse, reason: 'start $start: ${nb.readOnlyReason}');
        final saved = readPage(pageFile(k.page).readAsStringSync());
        for (final page in [nb.current!.page, saved]) {
          expect(page.node(k.gone), isNull, reason: 'start $start: the deleted box is back');
          final box = page.node(k.box)! as BoxRecord;
          expect(box.conflicts, isEmpty, reason: 'start $start');
          expect(box.data!.text, k.last.data!.text, reason: 'start $start');
        }
        expect(holders(bytes), isNotEmpty, reason: 'start $start: the last copy');
        // A later edit is saved, and stays too.
        nb.current!.updateMeta(nb.current!.page.meta.withTitle('Start $start'));
        await nb.flush();
        expect(readPage(pageFile(k.page).readAsStringSync()).meta.title, 'Start $start');
        opened.remove(nb);
        nb.dispose();
        // Another device saves the page.
        final now = readPage(pageFile(k.page).readAsStringSync());
        pageFile(k.page).writeAsStringSync(writePage(now.withMeta(now.meta.withTitle('Elsewhere $start'))));
      }
    }

    for (final by in ['the open page', 'a landed save']) {
      test('an older version $by keeps for it undoes no edit and makes no conflict after a restart', () async {
        await staysAsLeft(await kept(by));
      });
    }

    // The page file with the damaged box alone, and no entry kept.
    Future<({String page, String box, String gone, BoxRecord last, NotedPage file})> saved() async {
      final k = await kept('a landed save');
      for (final f in rec.listSync().whereType<File>()) {
        if (f.path.endsWith('.entry')) await userDelete(f);
      }
      return (page: k.page, box: k.box, gone: k.gone, last: k.last, file: readPage(pageFile(k.page).readAsStringSync()));
    }

    BoxRecord holding(String id, Uint8List b) {
      const codec = FileCodec();
      final ref = AttachmentRef(name: 'a.txt', size: b.length, hash: contentHash(b), bytes: b);
      return commitBox(createBox(codec, const Bounds(0, 0, 100, 50)), codec, FileData(ref: ref)).withId(id);
    }

    test('a replayed edit is not taken back by the page file it replaced', () async {
      final k = await saved();
      final file = k.file.insertNode(holding(k.gone, second));
      pageFile(k.page).writeAsStringSync(writePage(file));
      // It deleted the other box; only its base holds the bytes.
      await RecoveryStore(rec).write(
        folder: pages.path,
        page: k.file,
        baseText: writePage(file.replaceNode(holding(k.box, bytes))),
        time: DateTime.utc(2026),
      );
      final nb = make();
      await nb.load();
      await nb.open(k.page);
      expect(nb.current!.page.node(k.gone), isNull);
      expect(pages.listSync().map((f) => f.path), everyElement(isNot(contains('recovered'))));
      opened.remove(nb);
      nb.dispose();
      await staysAsLeft((page: k.page, box: k.box, gone: k.gone, last: k.last));
    });

    test('nor is one by the page file it was saved over', () async {
      final k = await saved();
      pageFile(k.page).writeAsStringSync(writePage(k.file.replaceNode(holding(k.box, bytes)).insertNode(holding(k.gone, second))));
      final nb = make();
      await nb.load();
      await nb.open(k.page);
      expect(nb.current!.putBoxRecord(k.last), isTrue, reason: 'set-up');
      nb.current!.delete(k.gone);
      await nb.flush();
      expect(holders(bytes), [contains('/rec/')], reason: 'not beside the page, where it would be merged');
      opened.remove(nb);
      nb.dispose();
      await staysAsLeft((page: k.page, box: k.box, gone: k.gone, last: k.last));
    });

    // A save over 3 s long: the edits are kept meanwhile, in an entry over the version
    // that the save replaces. That entry takes the place of the kept copy of it.
    group('while a save takes so long that the edits are kept as well', () {
      const drawing = DrawingCodec(), note = NoteCodec();
      Stroke stroke(String id) => Stroke(id: id, points: Float64List.fromList([1, 1, .5, 0, 9, 9, .5, 10]));
      NoteData text(String t) => note.decode({
        'document': {
          'type': 'page',
          'children': [
            {
              'type': 'paragraph',
              'data': {
                'delta': [
                  {'insert': t},
                ],
              },
            },
          ],
        },
      }, 1);

      // The page with a file only it embeds, a text, a drawing and another file.
      // [change] is made with the damaged box, and saved; [meanwhile] happens when the
      // new page is in place. Then the page as it was left.
      Future<({Notebook nb, String page, NotedPage left})> slowlySaved(
        TestClock clock,
        Future<void> Function(Notebook nb, String page, ({String file, String text, String drawing}) boxes) change, {
        void Function(String aside)? meanwhile,
      }) async {
        final k = await saved();
        final t = commitBox(createBox(note, const Bounds(0, 200, 100, 50)), note, text('first'));
        final d = commitBox(createBox(drawing, const Bounds(0, 400, 100, 50)), drawing, DrawingData(strokes: [stroke('s0'), stroke('s1')]));
        pageFile(k.page).writeAsStringSync(
          writePage(k.file.replaceNode(holding(k.box, bytes)).insertNode(holding(k.gone, second)).insertNode(t).insertNode(d)),
        );
        final nb = make();
        nb.recoveryStoreForTest!.uptime = () => clock.now;
        await nb.load();
        await nb.open(k.page);
        await change(nb, k.page, (file: k.gone, text: t.id, drawing: d.id));
        expect(nb.current!.putBoxRecord(k.last), isTrue, reason: 'set-up');
        final gate = Completer<void>();
        addTearDown(() {
          if (!gate.isCompleted) gate.complete();
        });
        String? aside;
        nb.asideDeleteHookForTest = (path) async {
          if (aside != null) return;
          aside = path;
          await gate.future;
        };
        final left = nb.current!.page;
        final save = nb.flush();
        await realIoUntil(() => aside != null, 'the new page to be in place');
        List<RecoveryEntry> kept() => nb.recoveryStoreForTest!.indexEntries;
        expect(kept().single.pageText, kept().single.baseText, reason: 'set-up: a kept copy of the replaced version');
        await clock.forward(const Duration(milliseconds: 3500), () => realIoPause(10));
        await realIoUntil(() => kept().any((e) => e.pageText == writePage(left)), 'the edits to be kept');
        meanwhile?.call(aside!);
        gate.complete();
        await save;
        await settleNotebooks(notebooks: [nb]);
        return (nb: nb, page: k.page, left: left);
      }

      // What the user sees of [page], and every version recorded in a box.
      List<String> described(NotedPage page) => [
        'title ${page.meta.title}',
        for (final n in page.nodes.cast<BoxRecord>())
          '${n.id} ${n.typeId} at ${n.bounds.x},${n.bounds.y}: ${n.data?.text}${n.conflicts.isEmpty ? '' : ', and ${n.conflicts.length} other versions'}',
      ];

      Future<void> edit(Notebook nb, String id, Object? data) async => expect(nb.current!.editBox(id, data), isNotNull, reason: 'set-up');
      final changes = <String, Future<void> Function(Notebook nb, String page, ({String file, String text, String drawing}) boxes)>{
        'a deleted box': (nb, _, x) async => nb.current!.delete(x.file),
        'a text edited once': (nb, _, x) => edit(nb, x.text, text('second')),
        'a text edited twice': (nb, _, x) async {
          await edit(nb, x.text, text('second'));
          await edit(nb, x.text, text('third'));
        },
        'a moved box': (nb, _, x) async => nb.current!.requestBounds(x.text, const Bounds(500, 500, 100, 50)),
        'a new title': (nb, _, x) async => nb.current!.updateMeta(nb.current!.page.meta.withTitle('Newer')),
        'a box taken to another page': (nb, page, x) async {
          final box = nb.current!.page.node(x.text)! as BoxRecord;
          await nb.createPage();
          nb.current!.insertBox(box);
          await nb.flush();
          await nb.open(page);
          nb.current!.delete(x.text);
        },
        'an erased stroke': (nb, _, x) => edit(nb, x.drawing, DrawingData(strokes: [stroke('s0')])),
        'a deleted drawing': (nb, _, x) async => nb.current!.delete(x.drawing),
      };
      for (final MapEntry(key: what, value: change) in changes.entries) {
        final clock = TestClock();
        test('the version it replaced does not undo $what', () => clock.run(() async {
          final r = await slowlySaved(clock, change);
          Future<void> asLeft(String when) async {
            await settleNotebooks(notebooks: [r.nb]);
            expect(described(r.nb.current!.page), described(r.left), reason: 'on screen, $when');
            expect(described(readPage(pageFile(r.page).readAsStringSync())), described(r.left), reason: 'on disk, $when');
          }

          await asLeft('after the save');
          await r.nb.checkFolders();
          await r.nb.recoverNowForTest();
          await asLeft('after a folder check');
          expect(holders(bytes), [contains('/rec/')], reason: 'the last copy of the file is kept');
          expect(pages.listSync().map((f) => f.path), everyElement(isNot(contains('recovered'))));
        }));
      }

      final after = TestClock();
      test('the kept copy goes with the box once the save has ended', () => after.run(() async {
        final r = await slowlySaved(after, (nb, _, x) async => nb.current!.delete(x.file));
        r.nb.current!.delete(r.left.nodes.first.id);
        await r.nb.flush();
        await r.nb.recoverNowForTest();
        await settleNotebooks(notebooks: [r.nb]);
        expect(holders(bytes), isEmpty);
        expect(r.nb.recoveryStoreForTest!.indexEntries, isEmpty);
      }));

      final clock = TestClock();
      test('what another device writes into that version meanwhile is merged', () => clock.run(() async {
        final theirs = commitBox(createBox(note, const Bounds(0, 800, 100, 50)), note, text('theirs'));
        final r = await slowlySaved(
          clock,
          (nb, _, x) => edit(nb, x.text, text('second')),
          meanwhile: (aside) {
            final f = File(aside);
            f.writeAsStringSync(writePage(readPage(f.readAsStringSync()).insertNode(theirs)));
          },
        );
        await r.nb.checkFolders();
        await settleNotebooks(notebooks: [r.nb]);
        for (final page in [r.nb.current!.page, readPage(pageFile(r.page).readAsStringSync())]) {
          expect((page.node(theirs.id) as BoxRecord?)?.data?.text, theirs.data!.text);
          for (final n in r.left.nodes) {
            expect((page.node(n.id) as BoxRecord?)?.data?.text, (n as BoxRecord).data!.text, reason: 'what was edited here stays');
          }
        }
      }));
    });

    test('nor does one a closed writer folded into its own', () async {
      // The older version deleted a box; another device puts it back later.
      final k = await saved();
      final other = holding(k.gone, second);
      final file = k.file.insertNode(other);
      pageFile(k.page).writeAsStringSync(writePage(file));
      final nb = make();
      await nb.load();
      await nb.open(await nb.createPage()); // the page is closed
      await RecoveryStore(rec).write(
        folder: pages.path,
        page: k.file,
        baseText: writePage(file.replaceNode(holding(k.box, bytes))),
        time: DateTime.utc(2026),
      );
      await nb.refreshRecoveryIndexForTest();
      final out = await nb.keepClosedForTest(file.withMeta(file.meta.withTitle('Closed')), file, pages.path);
      expect(out.safe, isTrue, reason: out.why);
      expect(holders(bytes), isNotEmpty);
      opened.remove(nb);
      nb.dispose();
      for (var start = 0; start < 2; start++) {
        final fresh = make();
        await fresh.load();
        await fresh.open(k.page);
        await fresh.recoverNowForTest();
        final c = fresh.current!;
        expect(c.readOnly, isFalse, reason: 'start $start: ${fresh.readOnlyReason}');
        expect(c.page.meta.title, 'Closed', reason: 'start $start');
        expect((c.page.node(k.box)! as BoxRecord).conflicts, isEmpty);
        expect(c.page.node(k.gone) != null, start == 1, reason: 'start $start');
        expect(holders(bytes), isNotEmpty);
        opened.remove(fresh);
        fresh.dispose();
        if (start == 0) pageFile(k.page).writeAsStringSync(writePage(readPage(pageFile(k.page).readAsStringSync()).insertNode(other)));
      }
    });

    test('nor does one that was replayed', () async {
      // Its replay adds the other box; the user then deletes that.
      final k = await saved();
      final base = k.file.replaceNode(holding(k.box, bytes));
      await RecoveryStore(rec).write(
        folder: pages.path,
        page: base.insertNode(holding(k.gone, second)),
        baseText: writePage(base),
        time: DateTime.utc(2026),
      );
      final nb = make();
      await nb.load();
      await nb.open(k.page);
      expect(nb.current!.page.node(k.gone), isNotNull, reason: 'set-up: it was replayed');
      expect(nb.current!.readOnly, isFalse);
      nb.current!.delete(k.gone);
      await nb.flush();
      opened.remove(nb);
      nb.dispose();
      expect(holders(bytes), isNotEmpty);
      await staysAsLeft((page: k.page, box: k.box, gone: k.gone, last: k.last));
    });

    test('its folder does not answer: nothing is given back until it does', () async {
      final io = IoLog();
      await countingIo(io, () async {
        final k = await kept();
        final nb = make(backoff: const Duration(milliseconds: 5));
        await nb.load();
        final other = await nb.createPage();
        await nb.open(other);
        await realIoUntil(() => !nb.backoffScheduledForTest, 'the first tries to end');
        final reads = <String>[]; // made to give files back
        io.failRead = (path) {
          if ('${StackTrace.current}'.contains(RegExp(r'Notebook\._giveBack\b'))) reads.add(path);
          return false;
        };
        final silent = Completer<Object?>();
        nb.driveGateForTest
          ..limit = const Duration(milliseconds: 60)
          ..question = (f) => silent.future;
        final before = nb.givesBackForTest;
        reads.clear();
        await nb.filesChanged(['${pages.path}/${k.page}.assets/other.txt']);
        await realIoUntil(() => nb.givesBackForTest > before + 1, 'two tries');
        expect(reads, isEmpty);
        silent.complete(null);
        await realIoUntil(() => reads.isNotEmpty, 'the page to be read');
      });
    });

    test('it is tried until that changes nothing, and again only after a change', () async {
      final k = await kept();
      final nb = make(backoff: const Duration(milliseconds: 5));
      await nb.load();
      await nb.open(k.page);
      // No retry waits for a hundred looks in a row, each longer than its wait.
      Future<void> quiet() {
        var looks = 0;
        return realIoUntil(() => (looks = nb.backoffScheduledForTest ? 0 : looks + 1) > 100, 'the retries to end');
      }

      await quiet();
      final tried = nb.givesBackForTest;
      expect(tried, inInclusiveRange(1, 3));
      await nb.recoverNowForTest();
      await quiet();
      expect(nb.givesBackForTest, tried, reason: 'nothing changed');
      expect(holders(bytes), isNotEmpty);

      await nb.filesChanged(['${pages.path}/${k.page}.assets/other.txt']);
      await realIoUntil(() => nb.givesBackForTest > tried, 'a try after the folder changed');
      await quiet();

      // The file is back: the copy goes.
      asset(k.page, bytes)
        ..parent.createSync()
        ..writeAsBytesSync(bytes);
      await nb.filesChanged([asset(k.page, bytes).path]);
      await realIoUntil(() => rec.listSync().whereType<File>().where((f) => f.path.endsWith('.entry')).isEmpty, 'the kept copy to go');
    });

    test('a page file that never answers: its entry stays, asked for no longer than half the save limit', () async {
      final k = await kept();
      final nb = make(leaveSaveLimit: const Duration(seconds: 1));
      await nb.load();
      const codec = FileCodec();
      final ref = AttachmentRef(name: 'a.txt', size: bytes.length, hash: contentHash(bytes), bytes: bytes);
      final box = commitBox(createBox(codec, const Bounds(0, 0, 100, 50)), codec, FileData(ref: ref));
      final embedded = readPage(pageFile(k.page).readAsStringSync()).insertNode(box);
      final io = _StuckFile(pageFile(k.page).path);
      final clock = Stopwatch()..start();
      final may = await IOOverrides.runWithIOOverrides(
        () async => (await nb.recoveryStoreForTest!.mayGo!(
          (folder: pages.path, pageId: k.page, page: writePage(embedded), base: null, binder: null),
          null,
          () => const [],
          FolderLooks(const Duration(seconds: 5), () => clock.elapsed, Timer.new),
        ))(),
        io,
      );
      expect(clock.elapsed, lessThan(const Duration(seconds: 1)));
      expect((may, io.asked, io.blocked), (false, true, false));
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

    // The two files of an entry in the old layout.
    void oldPair(String id, NotedPage page, NotedPage base) {
      var h = 0xcbf29ce484222325;
      for (final u in utf8.encode('${pages.path.replaceAll('\\', '/').toLowerCase()}|$id')) {
        h = ((h ^ u) * 0x100000001b3) & 0x7fffffffffffffff;
      }
      rec.createSync();
      final stem = '${rec.path}/$id-${h.toRadixString(16)}';
      File('$stem.canvas').writeAsStringSync(writePage(page));
      File('$stem.json').writeAsStringSync(
        jsonEncode({
          'format': 1,
          'folder': pages.path,
          'pageId': id,
          'time': DateTime.utc(2026).toIso8601String(),
          'base': writePage(base),
        }),
      );
    }

    // Starts the app, lets its retries run, and expects the picture back in the
    // page, from which it survives a restart.
    Future<void> comesBack(String a, String id) async {
      final nb = make();
      await nb.load();
      await nb.open(a);
      await nb.recoverNowForTest();
      await realIoUntil(() => refs(nb)[id]?.bytes != null, 'the page to embed it again');
      expect(refs(nb)[id]?.bytes, bytes, reason: 'the page embeds it again');
      await nb.flush();
      expect(holders(bytes), contains(isPath(pageFile(a).path)));
      await survivesRestart(nb, a, {id: bytes});
    }

    test('an entry whose base alone holds the bytes', () async {
      final x = await forms();
      await keep(x.f, x.e);
      await comesBack(x.page, x.box);
    });

    test('an entry with a file moved there and back, and one embedded on two devices, is replayed once', () async {
      final x = await forms();
      const codec = FileCodec();
      BoxRecord box(String id, NotedPage as) {
        final was = as.node(x.box)! as BoxRecord;
        return commitBox(was, codec, codec.decode(was.data!.decode(), 1)).withId(id); // a revision of its own
      }

      NotedPage page(NotedPage back, NotedPage twice) => x.f.replaceNode(box(x.box, back)).insertNode(box('twice', twice));
      pageFile(x.page).writeAsStringSync(writePage(page(x.e, x.e)));
      await keep(page(x.f, x.e), page(x.f, x.f));
      final texts = <String>{};
      final why = <String?>[];
      for (var start = 0; start < 3; start++) {
        final nb = make();
        await nb.load();
        await nb.open(x.page);
        await nb.recoverNowForTest();
        await nb.flush();
        texts.add(pageFile(x.page).readAsStringSync());
        expect(texts, hasLength(1), reason: 'start $start wrote the page again');
        why.add(nb.readOnlyReason);
        expect(nb.current!.page.nodes.whereType<BoxRecord>().expand((b) => b.conflicts), isEmpty);
        opened.remove(nb);
        nb.dispose();
      }
      expect(why, [null, null, null], reason: 'the page can be edited');
      expect(rec.listSync().where((f) => f.path.endsWith('.entry')), isEmpty);
    });

    test('an entry marked done', () async {
      final x = await forms();
      await keep(x.e, null, landed: const RecoveryLanded.done());
      await comesBack(x.page, x.box);
    });

    test('an entry of the old layout that a later one stands for, whose base alone holds the bytes', () async {
      final x = await forms();
      await keep(x.f.withMeta(x.f.meta.withTitle('Later')), x.f, at: 5);
      oldPair(x.page, x.f, x.e);
      await comesBack(x.page, x.box);
      expect(rec.listSync().where((f) => f.path.endsWith('.json')), isEmpty, reason: 'it went once the page had the file');
    });

    test('an old temporary beside a folder-only entry', () async {
      final x = await forms();
      final old = await keep(x.e, null);
      final file = File('${old.file.path}.1-1.tmp');
      await userMove(old.file, file.path);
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
      final file = File('${kept.file.path}.1-1.tmp');
      await userMove(kept.file, file.path);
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

    test('a delete by the user takes the entry that goes before it too', () async {
      final x = await forms();
      final nb = make();
      await nb.load();
      final store = nb.recoveryStoreForTest!;
      final old = await keep(x.e, null), copy = await keep(x.e, null);
      store.goesFirst[copy.file.path] = old;
      store.mayGo = (going, by, others, looks) async => () => false;
      await store.delete(copy, byUser: true);
      expect((old.file.existsSync(), copy.file.existsSync()), (false, false));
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

    // The type is disallowed on the page, so the box is never decoded (0166).
    group('with a box that can not be decoded', () {
      NotedPage off(NotedPage p) => p.withMeta(p.meta.withBoxType('noted.file', false));
      Future<String> start(({String page, String box, NotedPage e, NotedPage f}) x, {bool allow = false}) async {
        final nb = make(backoff: const Duration(milliseconds: 20));
        await nb.load();
        await nb.open(x.page);
        await recoverUntil(nb, () => !nb.current!.readOnly, 'the page to be editable');
        await nb.flush();
        expect(nb.current!.readOnly, isFalse, reason: nb.readOnlyReason);
        expect(nb.current!.page.nodes.whereType<BoxRecord>().expand((b) => b.conflicts), isEmpty);
        if (allow) {
          await nb.setBoxType(x.page, 'noted.file', null);
          await realIoUntil(() => refs(nb)[x.box]?.bytes != null, 'the page to embed it again');
          await nb.flush();
          await realIoUntil(() => rec.listSync().where((f) => f.path.contains('.entry')).isEmpty, 'the kept copy to go');
        }
        opened.remove(nb);
        nb.dispose();
        return pageFile(x.page).readAsStringSync();
      }

      // Three starts keep the bytes and write nothing; the type allowed again,
      // the page gets the file back and nothing is kept.
      Future<void> waitsForTheType(({String page, String box, NotedPage e, NotedPage f}) x) async {
        String? text;
        for (var i = 0; i < 3; i++) {
          final now = await start(x);
          expect(now, text ?? now, reason: 'start $i wrote the page again');
          text = now;
          expect(holders(bytes), isNotEmpty, reason: 'start $i: the last copy');
          expect(holders(bytes), everyElement(contains('/rec/')), reason: 'start $i');
        }
        await start(x, allow: true);
        expect(holders(bytes), [isPath(pageFile(x.page).path)]);
      }

      for (final what in ['a kept copy', 'an entry whose base holds it', 'an entry of the old layout']) {
        test('$what stays until the type can be read', () async {
          final x = await forms();
          pageFile(x.page).writeAsStringSync(writePage(off(x.f)));
          final e = writePage(off(x.e));
          switch (what) {
            case 'a kept copy':
              await keep(off(x.e), off(x.e), landed: RecoveryLanded.settle(out: e, superseded: true));
            case 'an entry whose base holds it':
              await keep(off(x.f), off(x.e));
            default:
              oldPair(x.page, off(x.f), off(x.e));
          }
          await waitsForTheType(x);
        });
      }

      test('a merged conflict copy stays until the type can be read', () async {
        final x = await forms();
        pageFile(x.page).writeAsStringSync(writePage(off(x.f)));
        final copy = File('${pages.path}/${x.page}-conflict-0a1b2c3d.canvas')..writeAsStringSync(writePage(off(x.e)));
        final nb = make();
        await nb.load();
        await nb.checkFile(copy.path);
        await nb.flush();
        expect(copy.existsSync(), isFalse, reason: 'set-up: the copy was merged');
        // The page closed, its merged copy is due for the re-check.
        await nb.open(await nb.createPage());
        final late = DateTime.now().add(const Duration(hours: 1));
        nb.now = () => late;
        await recoverUntil(nb, () => nb.recoveryStoreForTest!.indexEntries.every((e) => e.consumed == null), 'the re-check of the merged copy');
        expect(holders(bytes), isNotEmpty, reason: 'the re-check dropped it');
        opened.remove(nb);
        nb.dispose();
        await waitsForTheType(x);
      });

      for (final (what, records) in [('is kept in recovery, and undoes nothing', true), ('stays beside the page when recovery can not be written', false)]) {
        test('the page file a save replaces $what', () async {
          final x = await forms();
          const codec = FileCodec();
          final other = commitBox(createBox(codec, const Bounds(300, 0, 100, 50)), codec, codec.decode((x.f.node(x.box)! as BoxRecord).data!.decode(), 1));
          pageFile(x.page).writeAsStringSync(writePage(x.e.insertNode(other)));
          final nb = make();
          await nb.load();
          await nb.open(x.page);
          if (!records) {
            if (rec.existsSync()) rec.deleteSync(recursive: true);
            File(rec.path).writeAsStringSync('no folder');
          }
          // Moved in this session, then changed: its older data can't go back whole.
          await toFolder(nb, x.page);
          final ref = refs(nb)[x.box]!;
          nb.current!.commit(x.box, FileData(ref: AttachmentRef(name: 'renamed.txt', size: ref.size, hash: ref.hash, file: ref.file)));
          final moved = nb.current!.page.node(x.box)! as BoxRecord;
          nb.current!.delete(other.id);
          await nb.setBoxType(x.page, 'noted.file', false);
          asset(x.page, bytes).deleteSync();
          await nb.flush();
          final saved = readPage(pageFile(x.page).readAsStringSync());
          expect((saved.node(x.box)! as BoxRecord).data!.text, moved.data!.text, reason: 'set-up: saved');
          expect(saved.node(other.id), isNull, reason: 'set-up: saved');
          expect(holders(bytes), [contains(records ? '/rec/' : '-recovered-')]);
          if (!records) return;
          opened.remove(nb);
          nb.dispose();
          await waitsForTheType(x);
          expect(readPage(pageFile(x.page).readAsStringSync()).node(other.id), isNull, reason: 'the deleted box is back');
        });
      }

      int copies() => rec.existsSync() ? rec.listSync().where((f) => f.path.endsWith('.entry')).length : 0;

      test('an entry whose own page disallowed the type lands, and goes', () async {
        final x = await forms();
        asset(x.page, bytes)
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(bytes);
        pageFile(x.page).writeAsStringSync(writePage(x.f));
        await keep(off(x.f.withMeta(x.f.meta.withTitle('Edited'))), off(x.e));
        for (var i = 0; i < 3; i++) {
          final page = readPage(await start(x));
          expect(page.meta.title, 'Edited');
          expect((page.node(x.box)! as BoxRecord).data, (x.f.node(x.box)! as BoxRecord).data);
        }
        expect(copies(), 0);
      });

      test('a deleted one leaves no copy', () async {
        final (nb, a) = await embeddedPage();
        final id = await attach(nb, bytes);
        await attach(nb, second, name: 'b.txt');
        await nb.flush();
        await nb.setBoxType(a, 'noted.file', false);
        await nb.flush();
        nb.current!.delete(id);
        await nb.flush();
        await nb.recoverNowForTest();
        expect(copies(), 0);
        expect(holders(bytes), isEmpty);
        expect(nb.current!.page.node(id), isNull);
      });

      test('newer versions of a box that arrive by sync leave no copies', () async {
        final (nb, a) = await embeddedPage();
        final id = await attach(nb, bytes);
        await nb.flush();
        await nb.open(await nb.createPage());
        for (var i = 0; i < 5; i++) {
          final base = readPage(pageFile(a).readAsStringSync());
          final box = (base.node(id)! as BoxRecord).withContent(data: RawJson.encode({'n': i}), dataVersion: 9, snapshotText: '$i', newRev: 'r$i');
          final r = await nb.mergeRemote(pageFile(a).path, utf8.encode(writePage(base)), utf8.encode(writePage(base.replaceNode(box))));
          expect((r.outcome, copies()), (RemoteMergeOutcome.merged, 0), reason: 'version $i');
        }
      });

      test('two entries with one version of it leave one copy, which goes with the box', () async {
        final x = await forms();
        pageFile(x.page).writeAsStringSync(writePage(off(x.f)));
        await keep(off(x.f), off(x.e));
        await keep(off(x.f.withMeta(x.f.meta.withTitle('Later'))), off(x.e), at: 5);
        await start(x);
        await start(x);
        expect(copies(), 1);
        final file = readPage(pageFile(x.page).readAsStringSync());
        final other = file.replaceNode((file.node(x.box)! as BoxRecord).withContent(data: RawJson.encode({'n': 1}), dataVersion: 1, snapshotText: '', newRev: 'r1'));
        await keep(other, other, landed: RecoveryLanded.settle(out: writePage(other), superseded: true));
        await start(x);
        expect(copies(), 2, reason: 'other data');
        pageFile(x.page).writeAsStringSync(writePage(file.removeNode(x.box)));
        await start(x);
        expect(copies(), 0, reason: 'a copy does not keep another');
      });
    });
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
    return armed && !unlinked && samePath(p, path) ? _UnlinkedFile(f, this) : f;
  }
}

base class _Plain extends IOOverrides {}

/// A file at [path] on a drive that stopped answering: opening it never ends.
base class _StuckFile extends IOOverrides {
  _StuckFile(this.path);
  final String path;
  bool asked = false;

  /// It was opened synchronously, which would hang the app.
  bool blocked = false;

  @override
  File createFile(String p) {
    final f = IOOverrides.runWithIOOverrides(() => File(p), _UnlinkOnOpen._plain);
    return samePath(p, path) ? _Stuck(f, this) : f;
  }
}

class _Stuck extends TracingFile {
  _Stuck(File real, this._io) : super(real, IoTrace());
  final _StuckFile _io;

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) {
    _io.asked = true;
    return Completer<RandomAccessFile>().future;
  }

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) => _block();

  @override
  Future<Uint8List> readAsBytes() {
    _io.asked = true;
    return Completer<Uint8List>().future;
  }

  @override
  Uint8List readAsBytesSync() => _block();

  Never _block() {
    _io.blocked = true;
    throw const FileSystemException('never answers');
  }
}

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
