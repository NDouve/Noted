// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/page_attachments.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/scripted_coordinator.dart';
import 'support/notebook_folder.dart';
import 'support/trouble_world.dart' show FailStore, accessDenied;

/// A store whose page [failId] can't be written (and from then on its folder is
/// [unwritable]), so Undo of that page fails.
class _FailNewStore extends PageStore {
  _FailNewStore(super.directory, this.unwritable);

  final Directory unwritable;
  String? failId;
  bool broken = false;

  @override
  Directory get directory => broken ? unwritable : super.directory;

  @override
  Future<bool> saveNew(NotedPage page, {Future<void> Function()? beforePublish, void Function(FileStamp?)? onPublishStamp, String? at, bool Function()? stillAllowed, CoordinationCheck? expect,}) async {
    if (page.id == failId) {
      broken = true;
      return false;
    }
    return super.saveNew(page, beforePublish: beforePublish, onPublishStamp: onPublishStamp, at: at, stillAllowed: stillAllowed, expect: expect);
  }
}

/// A store that runs a hook once, just before the next compare-and-delete of a page.
class _DeleteHookStore extends PageStore {
  _DeleteHookStore(super.directory);

  void Function()? beforeDeleteOnce;

  @override
  Future<DeleteResult> deleteIfUnchanged(
    String pageId,
    String expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    Future<void> Function()? beforeDelete,
    void Function()? beforeRestore, void Function(FileStamp?)? onPublishStamp,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    CoordinationCheck? expect,
  }) {
    final f = beforeDeleteOnce;
    beforeDeleteOnce = null;
    f?.call();
    return super.deleteIfUnchanged(
      pageId,
      expectedText,
      beforeMoveAside: beforeMoveAside,
      afterRead: afterRead,
      beforeDelete: beforeDelete,
      beforeRestore: beforeRestore,
      beforeAsideDelete: beforeAsideDelete,
      beforeFinalCheck: beforeFinalCheck,
      afterFinalRead: afterFinalRead,
      expect: expect,
    );
  }
}

// The images and files of a page in the notebook: the setting, the assets
// folder and its life with the page (move, template, delete, undo,
// recovery).
void main() {
  late Directory root;
  late Directory pages;
  late Directory extra;
  late Directory rec;
  late List<Notebook> opened;
  final bytes = Uint8List.fromList(utf8.encode('a file to attach'));
  final hash = contentHash(bytes);

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_attachments');
    pages = await Directory('${root.path}/pages').create();
    extra = await Directory('${root.path}/Elsewhere').create();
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

  Notebook make({Duration saveDelay = Duration.zero, PageStore? store, Future<String?> Function()? pick}) {
    final nb = Notebook(
      store ?? PageStore(pages),
      buildModules(),
      saveDelay: saveDelay,
      bindersFile: File('${root.path}/app/binders.json'),
      templatesDirectory: Directory('${root.path}/app/templates'),
      recoveryDirectory: rec,
      folderCheckInterval: Duration.zero,
      cacheDirectory: Directory('${root.path}/cache'),
      pickFolder: pick,
    );
    opened.add(nb);
    return nb;
  }

  Directory assets(Directory folder, String id) => Directory('${folder.path}/$id.assets');
  File asset(Directory folder, String id) => File('${assets(folder, id).path}/$hash.txt');

  // Adds a file box holding [bytes] to the open page, through its store.
  Future<void> attach(Notebook nb) async {
    final store = nb.attachments!;
    final made = await const FileModule().createFromFile(IncomingFile('a.txt', bytes), store);
    final (data, size) = made!;
    const codec = FileCodec();
    nb.current!.insertBox(
      commitBox(createBox(codec, Bounds(10, 10, size.width, size.height)), codec, data),
    );
    await nb.flush();
  }

  group('the setting', () {
    test('folder by default; a page, its subpages and a binder pass it down', () async {
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      final sub = await nb.createPage(parentId: a);
      expect(nb.attachmentStorageFor(a), AttachmentStorage.folder);
      await nb.setAttachmentStorage(a, AttachmentStorage.embedded);
      expect(nb.attachmentStorageFor(sub), AttachmentStorage.embedded, reason: 'inherited');
      expect(nb.ownAttachmentStorage(sub), isNull);
      await nb.setAttachmentStorage(sub, AttachmentStorage.folder);
      expect(nb.attachmentStorageFor(sub), AttachmentStorage.folder, reason: 'its own');
      await nb.setAttachmentStorage(sub, null);
      expect(nb.attachmentStorageFor(sub), AttachmentStorage.embedded);
      await nb.flush();
      // Saved in the page header.
      expect(readPage(File('${pages.path}/$a.canvas').readAsStringSync()).meta.attachmentStorage, AttachmentStorage.embedded);

      final binder = await nb.addBinder(extra.path);
      final p = await nb.createPage(binderPath: binder.path);
      expect(nb.attachmentStorageFor(p), AttachmentStorage.folder);
      await nb.setBinderAttachmentStorage(binder.path, AttachmentStorage.embedded);
      expect(nb.attachmentStorageFor(p), AttachmentStorage.embedded);
      expect(File('${extra.path}/$binderFileName').readAsStringSync(), contains('"attachments":"embedded"'));
    });

    test('an unknown value in a page file is kept when the page is saved', () async {
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      await nb.flush();
      final f = File('${pages.path}/$a.canvas');
      f.writeAsStringSync(f.readAsStringSync().replaceFirst('"pageId"', '"attachments":"cloud","pageId"'));
      final nb2 = make();
      await nb2.load();
      expect(nb2.attachmentStorageFor(a), AttachmentStorage.folder, reason: 'unknown: the default');
      await nb2.rename(a, 'Renamed');
      await nb2.flush();
      expect(f.readAsStringSync(), contains('"attachments":"cloud"'));
    });
  });

  group('the open page\'s store', () {
    test('folder mode writes <page id>.assets/<hash>.<ext>; embedded writes nothing', () async {
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      final s = await nb.attachments!.put(bytes, extension: 'txt');
      expect(s.embedded, isNull);
      expect(asset(pages, a).readAsBytesSync(), bytes);
      expect(nb.attachments!.exists('$hash.txt'), isTrue);
      expect(await nb.attachments!.read('$hash.txt'), bytes);

      await nb.setAttachmentStorage(a, AttachmentStorage.embedded);
      final e = await nb.attachments!.put(Uint8List.fromList([1, 2, 3]), extension: 'bin');
      expect(e.embedded, [1, 2, 3]);
      expect(assets(pages, a).listSync(), hasLength(1));
    });

    test('size guard: over 5 MB goes to the folder in embedded mode, with a notice', () async {
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      await nb.setAttachmentStorage(a, AttachmentStorage.embedded);
      final notices = <String>[];
      final sub = nb.attachmentNotices.listen(notices.add);
      final big = Uint8List(embedLimitBytes + 1);
      final s = await nb.attachments!.put(big, extension: 'zip');
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(s.embedded, isNull);
      expect(s.overLimit, isTrue);
      expect(File('${assets(pages, a).path}/${s.fileName}').lengthSync(), big.length);
      expect(notices, [overLimitNotice]);
    });

    test('Embed attachments and Move attachments to folder convert the boxes, as one undo step', () async {
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      await attach(nb);
      final r = await nb.convertAttachments(a, AttachmentStorage.embedded);
      expect(r.changed, 1);
      await nb.flush();
      final text = File('${pages.path}/$a.canvas').readAsStringSync();
      expect(text, contains(base64Encode(bytes)));
      nb.current!.undo();
      await nb.flush();
      expect(File('${pages.path}/$a.canvas').readAsStringSync(), isNot(contains(base64Encode(bytes))));
      nb.current!.redo();
      asset(pages, a).deleteSync();
      final back = await nb.convertAttachments(a, AttachmentStorage.folder);
      expect(back.changed, 1);
      expect(asset(pages, a).readAsBytesSync(), bytes);
    });

    test('a file box of a type the page disallows is not converted', () async {
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      await attach(nb);
      await nb.setBoxType(a, 'noted.file', false);
      final before = writePage(nb.current!.page);
      final r = await nb.convertAttachments(a, AttachmentStorage.embedded);
      expect(r.changed, 0);
      expect(writePage(nb.current!.page), before);
      await nb.setBoxType(a, 'noted.file', null);
      expect((await nb.convertAttachments(a, AttachmentStorage.embedded)).changed, 1);
    });
  });

  // R-1 (area-data-integrity-2): moving a box to the folder dropped its
  // embedded data although the good copy was never stored.
  group('Move attachments to folder when the copy cannot be stored', () {
    AttachmentRef refOf(Notebook nb) {
      final c = nb.current!;
      final b = c.page.nodes.whereType<BoxRecord>().single;
      return ((c.modules.codecs.resolve(b) as LiveBox).data as FileData).ref;
    }

    // An embedded file box whose file is, in the folder, only a prefix of
    // its bytes (a sync client mid-write).
    Future<(Notebook, String)> embeddedWithPrefix() async {
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      await attach(nb);
      expect((await nb.convertAttachments(a, AttachmentStorage.embedded)).changed, 1);
      await nb.flush();
      asset(pages, a).writeAsBytesSync(bytes.sublist(0, 3));
      return (nb, a);
    }

    void rejectNew({required bool recoveryToo}) {
      attachmentBeforeCreateHook = (path) {
        final inRec = path.replaceAll('\\', '/').contains('/rec/');
        if (path.contains('.assets') && (recoveryToo || !inRec)) throw const FileSystemException('injected');
      };
      addTearDown(() => attachmentBeforeCreateHook = null);
    }

    bool recHoldsAssets() => rec.existsSync() && rec.listSync(recursive: true).any((e) => e is File);

    for (final recoveryToo in [true, false]) {
      test('an incomplete file at the name, recovery ${recoveryToo ? 'read-only' : 'writable'}: the box stays embedded, also after a restart', () async {
        final (nb, a) = await embeddedWithPrefix();
        rejectNew(recoveryToo: recoveryToo);
        final r = await nb.convertAttachments(a, AttachmentStorage.folder);
        expect(r.changed, 0);
        expect(r.failed, 1);
        expect(refOf(nb).bytes, bytes);
        await nb.flush();
        expect(recHoldsAssets(), isFalse, reason: 'nothing hash-named waits in recovery');
        expect(asset(pages, a).lengthSync(), 3, reason: 'the incomplete file is left alone');

        final fresh = make();
        await fresh.load();
        await fresh.open(a);
        expect(refOf(fresh).bytes, bytes);
      });
    }

    test('the folder rejects new files and nothing is at the name: the box stays embedded and nothing waits in recovery', () async {
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      await attach(nb);
      expect((await nb.convertAttachments(a, AttachmentStorage.embedded)).changed, 1);
      asset(pages, a).deleteSync();
      rejectNew(recoveryToo: false);
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      expect(r.changed, 0);
      expect(r.failed, 1);
      expect(refOf(nb).bytes, bytes);
      expect(recHoldsAssets(), isFalse);
      expect(rec.existsSync() && rec.listSync().isNotEmpty, isFalse, reason: 'no kept assets folder waits to land');
    });
  });

  // Area-data-integrity 2026-12-20 R-1: sync removes or replaces the first
  // verified folder file while the second is stored; the commit dropped both
  // embedded copies.
  group('Move attachments to folder checks the files again before the embedded copies go (R-1)', () {
    final second = Uint8List.fromList(utf8.encode('another file, attached second'));
    // As long as [bytes], other bytes.
    final foreign = Uint8List.fromList(List<int>.filled(bytes.length, 0x41));

    tearDown(() {
      attachmentPublishHook = null;
      attachmentBeforeCreateHook = null;
      noFileStampsForTest = false;
      Notebook.placeholderMarksForTest = {};
      Notebook.attachmentBeforeSweepForTest = null;
    });

    Future<void> attachBytes(Notebook nb, String name, Uint8List b) async {
      final made = await const FileModule().createFromFile(IncomingFile(name, b), nb.attachments!);
      final (data, size) = made!;
      const codec = FileCodec();
      nb.current!.insertBox(commitBox(createBox(codec, Bounds(10, 10, size.width, size.height)), codec, data));
    }

    // The first page, with embedded file boxes for [bytes] and [second].
    Future<(Notebook, String)> twoEmbedded() async {
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      await nb.setAttachmentStorage(a, AttachmentStorage.embedded);
      await attachBytes(nb, 'a.txt', bytes);
      await attachBytes(nb, 'b.txt', second);
      await nb.flush();
      return (nb, a);
    }

    List<AttachmentRef> refs(Notebook nb) => [
      for (final b in nb.current!.page.nodes.whereType<BoxRecord>())
        ((nb.current!.modules.codecs.resolve(b) as LiveBox).data as FileData).ref,
    ];

    // Runs [during] once, while the second file is published, with the path of
    // the file published before it.
    void duringSecondPublish(Future<void> Function(String first) during) {
      String? first;
      var done = false;
      attachmentPublishHook = (tmp, target) async {
        if (first != null && !done && target != first) {
          done = true;
          await during(first!);
        }
        final ok = await publishExclusive(tmp, target);
        first ??= target;
        return ok;
      };
    }

    // After a restart, every box holds its bytes embedded or names a folder
    // file that holds them.
    Future<List<AttachmentRef>> noLostCopy(String a, {Directory? at}) async {
      final fresh = make();
      await fresh.load();
      await fresh.open(a);
      final all = refs(fresh);
      for (final ref in all) {
        if (ref.isEmbedded) {
          expect(contentHash(ref.bytes!), ref.hash);
          continue;
        }
        final f = File('${assets(at ?? pages, a).path}/${ref.file}');
        expect(f.existsSync() && contentHash(f.readAsBytesSync()) == ref.hash, isTrue, reason: '"${ref.name}" lost its only copy');
      }
      return all;
    }

    bool foreignKept(String a) => assets(pages, a).listSync().whereType<File>().any((f) => contentHash(f.readAsBytesSync()) == contentHash(foreign));

    test('the first file removed while the second is stored: it is stored again and both boxes move, also after a restart', () async {
      final (nb, a) = await twoEmbedded();
      var removed = false;
      duringSecondPublish((first) async {
        File(first).deleteSync();
        removed = true;
      });
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      await nb.flush();
      expect(removed, isTrue);
      expect(r.changed, 2);
      expect(r.failed, 0);
      expect(asset(pages, a).readAsBytesSync(), bytes);
      expect((await noLostCopy(a)).where((e) => e.isEmbedded), isEmpty);
    });

    test('the first file replaced by other bytes of the same length: the foreign bytes are kept and no box loses its copy', () async {
      final (nb, a) = await twoEmbedded();
      duringSecondPublish((first) async => File(first).writeAsBytesSync(foreign));
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      await nb.flush();
      expect(r.changed + r.failed, 2);
      await noLostCopy(a);
      expect(foreignKept(a), isTrue);
    });

    test('the same, without file stamps: the content is hashed again and no box loses its copy', () async {
      noFileStampsForTest = true;
      final (nb, a) = await twoEmbedded();
      duringSecondPublish((first) async => File(first).writeAsBytesSync(foreign));
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      await nb.flush();
      expect(r.changed + r.failed, 2);
      await noLostCopy(a);
      expect(foreignKept(a), isTrue);
    });

    test('without file stamps, the first file removed at the final sweep (discovery R-2): its box stays embedded', () async {
      noFileStampsForTest = true;
      final (nb, a) = await twoEmbedded();
      var sweeps = 0;
      Notebook.attachmentBeforeSweepForTest = () {
        // The second check is the last one before the commit: both files were
        // hashed whole, then sync removes the first.
        if (++sweeps == 2) asset(pages, a).deleteSync();
      };
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      await nb.flush();
      expect(sweeps, greaterThanOrEqualTo(2));
      expect(r.changed, 1);
      expect(r.failed, 1);
      expect(refs(nb).firstWhere((e) => e.hash == hash).bytes, bytes, reason: 'a null stamp never stands for the file');
      await noLostCopy(a);
    });

    test('the first file removed and the retry refused: its box stays embedded', () async {
      final (nb, a) = await twoEmbedded();
      duringSecondPublish((first) async {
        File(first).deleteSync();
        // From now on the folder takes no new file.
        attachmentBeforeCreateHook = (path) {
          if (path.contains('.assets')) throw const FileSystemException('injected');
        };
      });
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      attachmentBeforeCreateHook = null;
      await nb.flush();
      expect(r.changed, 1);
      expect(r.failed, 1);
      final kept = refs(nb).firstWhere((e) => e.hash == hash);
      expect(kept.bytes, bytes, reason: 'no false success');
      await noLostCopy(a);
    });

    test('the first file turned into a placeholder (not downloaded): no box loses its copy', () async {
      final (nb, a) = await twoEmbedded();
      duringSecondPublish((first) async {
        Notebook.placeholderMarksForTest = {fileStamp(first)!};
      });
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      await nb.flush();
      expect(r.changed + r.failed, 2);
      expect(refs(nb).firstWhere((e) => e.hash == hash).isEmbedded, isTrue, reason: 'a placeholder never counts as the copy');
      Notebook.placeholderMarksForTest = {};
      await noLostCopy(a);
    });

    test('a folder at the first file\'s name (not a file): its box stays embedded', () async {
      final (nb, a) = await twoEmbedded();
      duringSecondPublish((first) async {
        File(first).deleteSync();
        Directory(first).createSync();
      });
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      await nb.flush();
      expect(r.changed, 1);
      expect(r.failed, 1);
      expect(refs(nb).firstWhere((e) => e.hash == hash).bytes, bytes);
      await noLostCopy(a);
    });

    test('the page closed while the files are stored: nothing is committed to it and no box loses its copy', () async {
      final (nb, a) = await twoEmbedded();
      final b = await nb.createPage();
      await nb.open(a);
      Future<void>? closing;
      duringSecondPublish((first) async {
        closing = nb.open(b);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      await closing;
      await nb.flush();
      expect(r.changed, 0);
      expect(nb.currentId, b);
      expect((await noLostCopy(a)).where((e) => !e.isEmbedded), isEmpty);
    });

    test('the page deleted while the files are stored, then the delete undone: no box loses its copy', () async {
      final (nb, a) = await twoEmbedded();
      await nb.createPage();
      await nb.open(a);
      Future<DeletedPages>? deleting;
      duringSecondPublish((first) async {
        deleting = nb.delete(a);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      final deleted = await deleting!;
      expect(r.changed, 0);
      await nb.undoDelete(deleted);
      await nb.flush();
      expect((await noLostCopy(a)).where((e) => !e.isEmbedded), isEmpty);
    });

    // The first box keeps its embedded bytes: no false success.
    void firstStaysEmbedded(Notebook nb) => expect(refs(nb).firstWhere((e) => e.hash == hash).bytes, bytes, reason: 'no false success');

    test('the first file replaced and its aside name taken (the damaged file can\'t be set aside): its box stays embedded, the foreign bytes stay', () async {
      final (nb, a) = await twoEmbedded();
      var occupied = false;
      duringSecondPublish((first) async {
        File(first).writeAsBytesSync(foreign);
        // Sync puts other bytes at the aside as it is made: the set-aside is refused.
        attachmentAfterSetAsideHook = (aside) {
          occupied = true;
          File(aside).writeAsBytesSync([4, 4, 4]);
        };
      });
      addTearDown(() => attachmentAfterSetAsideHook = null);
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      attachmentAfterSetAsideHook = null;
      await nb.flush();
      expect(occupied, isTrue);
      expect(r.changed, 1);
      expect(r.failed, 1);
      firstStaysEmbedded(nb);
      expect(asset(pages, a).readAsBytesSync(), [4, 4, 4], reason: 'what sync left is put back, never replaced');
      await noLostCopy(a);
    });

    test('the first file removed and the folder\'s coordination refusing the retry: its box stays embedded', () async {
      final (nb, a) = await twoEmbedded();
      final c = ScriptedCoordinator();
      registerScripted(root, c);
      final secondFile = File('${assets(pages, a).path}/${contentHash(second)}.txt');
      duringSecondPublish((first) async {
        File(first).deleteSync();
        // Once the second file is published, the folder refuses every write.
        c.refuse = (w) => secondFile.existsSync() && w.intents.any((i) => i.path.contains('.assets'));
      });
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      c.refuse = null;
      await nb.flush();
      expect(c.calls.any((w) => w.intents.any((i) => i.path.contains('.assets'))), isTrue);
      expect(r.changed, 1);
      expect(r.failed, 1);
      firstStaysEmbedded(nb);
      expect(asset(pages, a).existsSync(), isFalse, reason: 'a refusal writes nothing');
      await noLostCopy(a);
    });

    test('the first file cut short (a partial fill by sync): its box stays embedded and the partial file is left alone', () async {
      final (nb, a) = await twoEmbedded();
      duringSecondPublish((first) async => File(first).writeAsBytesSync(bytes.sublist(0, 3)));
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      await nb.flush();
      expect(r.changed, 1);
      expect(r.failed, 1);
      firstStaysEmbedded(nb);
      expect(asset(pages, a).readAsBytesSync(), bytes.sublist(0, 3));
      await noLostCopy(a);
    });

    test('the page moved to a binder while the files are stored: nothing is committed to it and no box loses its copy', () async {
      final (nb, a) = await twoEmbedded();
      await nb.createPage();
      await nb.open(a);
      final binder = await nb.addBinder(extra.path);
      Future<void>? moving;
      duringSecondPublish((first) async {
        File(first).deleteSync();
        moving = nb.moveToLocation(a, binderPath: binder.path).then((_) {}, onError: (Object _) {});
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      await moving;
      await nb.flush();
      expect(r.changed, 0);
      final at = File('${extra.path}/$a.canvas').existsSync() ? extra : pages;
      expect((await noLostCopy(a, at: at)).where((e) => !e.isEmbedded), isEmpty);
    });

    test('the app quit while the files are stored: nothing is committed, and a fresh notebook over the folder finds every copy', () async {
      final (nb, a) = await twoEmbedded();
      Future<bool>? exiting;
      duringSecondPublish((first) async {
        File(first).deleteSync();
        // Marks the notebook as exiting before its first await.
        exiting = nb.prepareToExit();
      });
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      expect(await exiting, isTrue);
      opened.remove(nb);
      nb.dispose();
      expect(r.changed, 0);
      expect((await noLostCopy(a)).where((e) => !e.isEmbedded), isEmpty);
    });

    // Whether a page file, a conflict copy or a recovery entry holds [b]
    // embedded.
    bool heldEmbedded(Uint8List b) {
      final text = base64Encode(b);
      for (final d in [pages, rec]) {
        if (!d.existsSync()) continue;
        for (final f in d.listSync(recursive: true).whereType<File>()) {
          if (f.path.contains('.assets')) continue;
          try {
            if (f.readAsStringSync().contains(text)) return true;
          } on FileSystemException {
            continue;
          }
        }
      }
      return false;
    }

    List<String> recoveredCopies(String a) => [
      for (final f in pages.listSync().whereType<File>())
        if (f.uri.pathSegments.last.startsWith('$a-recovered-')) f.path,
    ];

    // Two embedded boxes saved, then converted; the save waits ([saveDelay]).
    // [before] runs first, with the page open.
    Future<(Notebook, String)> convertedNotSaved({Future<void> Function(Notebook nb, String a)? before}) async {
      final nb = make(saveDelay: const Duration(hours: 1));
      await nb.load();
      final a = nb.currentId!;
      await before?.call(nb, a);
      await nb.setAttachmentStorage(a, AttachmentStorage.embedded);
      await attachBytes(nb, 'a.txt', bytes);
      await attachBytes(nb, 'b.txt', second);
      await nb.flush();
      expect(File('${pages.path}/$a.canvas').readAsStringSync(), contains(base64Encode(bytes)));
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      expect(r.changed, 2);
      return (nb, a);
    }

    // Discovery R-1: the conversion's check passed, then sync removes a folder
    // file before the delayed save publishes the folder references.
    Future<(Notebook, String)> convertedThenRemoved() async {
      final (nb, a) = await convertedNotSaved();
      asset(pages, a).deleteSync();
      await nb.flush();
      await nb.checkFolders();
      return (nb, a);
    }

    // Changed at the save's final read of the set-aside previous version.
    final atFinalRead = <String, void Function(File f)>{
      'replaced by bytes of the same length': (f) => f.writeAsBytesSync(foreign),
      'replaced by a folder': (f) {
        f.deleteSync();
        Directory(f.path).createSync();
      },
      'turned into a placeholder': (f) => Notebook.placeholderMarksForTest = {fileStamp(f.path)!},
    };
    for (final e in atFinalRead.entries) {
      test('a folder file ${e.key} at the save\'s final read: the previous version is kept beside the page', () async {
        final (nb, a) = await convertedNotSaved();
        var done = false;
        nb.asideFinalReadHookForTest = (_) async {
          if (done) return;
          done = true;
          e.value(asset(pages, a));
        };
        await nb.flush();
        nb.asideFinalReadHookForTest = null;
        expect(done, isTrue);
        await nb.checkFolders();
        expect(recoveredCopies(a), isNotEmpty);
        expect(heldEmbedded(bytes), isTrue);
        if (e.key.contains('same length')) expect(asset(pages, a).readAsBytesSync(), foreign, reason: 'the foreign bytes stay');
      });
    }

    // The later actions on a converted page: the proof is rebuilt from the
    // versions each save replaces and publishes.
    test('an edit after the conversion, then the file removed: the save keeps the previous version', () async {
      final (nb, a) = await convertedNotSaved();
      await attachBytes(nb, 'c.txt', Uint8List.fromList(utf8.encode('a third file')));
      asset(pages, a).deleteSync();
      await nb.flush();
      await nb.checkFolders();
      expect(recoveredCopies(a), isNotEmpty);
      expect(heldEmbedded(bytes), isTrue);
    });

    test('undo before the save, the file removed, saved, then redo: only the redo\'s save needs the file and keeps the previous version', () async {
      final (nb, a) = await convertedNotSaved();
      nb.current!.undo();
      asset(pages, a).deleteSync();
      await nb.flush();
      await nb.checkFolders();
      expect(recoveredCopies(a), isEmpty, reason: 'an embedded page proves nothing');
      expect(refs(nb).every((r) => r.isEmbedded), isTrue);
      nb.current!.redo();
      await nb.flush();
      await nb.checkFolders();
      expect(recoveredCopies(a), isNotEmpty);
      expect(heldEmbedded(bytes), isTrue);
    });

    test('the page moved in the tree after the conversion, the file removed: the save keeps the previous version', () async {
      late String b;
      final (nb, a) = await convertedNotSaved(
        before: (nb, a) async {
          b = await nb.createPage();
          await nb.open(a);
        },
      );
      asset(pages, a).deleteSync();
      expect(await nb.move(a, parentId: b), isTrue);
      await nb.flush();
      await nb.checkFolders();
      expect(recoveredCopies(a), isNotEmpty);
      expect(heldEmbedded(bytes), isTrue);
    });

    test('the page closed after the conversion, the file removed: the leaving save keeps the previous version', () async {
      late String b;
      final (nb, a) = await convertedNotSaved(
        before: (nb, a) async {
          b = await nb.createPage();
          await nb.open(a);
        },
      );
      asset(pages, a).deleteSync();
      await nb.open(b);
      await nb.flush();
      await nb.checkFolders();
      expect(nb.currentId, b);
      expect(recoveredCopies(a), isNotEmpty);
      expect(heldEmbedded(bytes), isTrue);
    });

    test('quitting after the conversion, the file removed: the exit save keeps the previous version', () async {
      final (nb, a) = await convertedNotSaved();
      asset(pages, a).deleteSync();
      expect(await nb.prepareToExit(), isTrue);
      expect(heldEmbedded(bytes), isTrue);
      opened.remove(nb);
      nb.dispose();
      final fresh = make();
      await fresh.load();
      await fresh.checkFolders();
      await fresh.flush();
      expect(heldEmbedded(bytes), isTrue);
    });

    test('two boxes with the same bytes: one folder file, proved once, and the save retires the previous version', () async {
      final nb = make(saveDelay: const Duration(hours: 1));
      await nb.load();
      final a = nb.currentId!;
      await nb.setAttachmentStorage(a, AttachmentStorage.embedded);
      await attachBytes(nb, 'a.txt', bytes);
      await attachBytes(nb, 'a copy.txt', bytes);
      await nb.flush();
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      expect(r.changed, 2);
      await nb.flush();
      await nb.checkFolders();
      expect(assets(pages, a).listSync().whereType<File>(), hasLength(1));
      expect(recoveredCopies(a), isEmpty);
      expect(heldEmbedded(bytes), isFalse);
    });

    test('a folder file removed after the conversion, before the delayed save (discovery R-1): the embedded version survives reconciliation and a restart', () async {
      final (nb, a) = await convertedThenRemoved();
      expect(recoveredCopies(a), isNotEmpty, reason: 'the previous version is kept as a recovered copy');
      opened.remove(nb);
      await nb.flush();
      nb.dispose();
      final fresh = make();
      await fresh.load();
      await fresh.checkFolders();
      await fresh.flush();
      expect(heldEmbedded(bytes), isTrue, reason: '"a.txt" kept its only copy');
      // The other file was whole: its box may go to the folder.
      expect(File('${assets(pages, a).path}/${contentHash(second)}.txt').readAsBytesSync(), second);
    });

    test('the same, and sync then restores the exact file: the recovered copy is retired and nothing is lost', () async {
      final (nb, a) = await convertedThenRemoved();
      expect(recoveredCopies(a), isNotEmpty);
      asset(pages, a).writeAsBytesSync(bytes);
      await nb.checkFolders();
      await nb.flush();
      expect(recoveredCopies(a), isEmpty, reason: 'every folder file holds its bytes again');
      expect(await noLostCopy(a), hasLength(2));
    });

    test('with every folder file whole, the save retires the embedded version as before', () async {
      final nb = make(saveDelay: const Duration(hours: 1));
      await nb.load();
      final a = nb.currentId!;
      await nb.setAttachmentStorage(a, AttachmentStorage.embedded);
      await attachBytes(nb, 'a.txt', bytes);
      await attachBytes(nb, 'b.txt', second);
      await nb.flush();
      final undoBefore = nb.current!.canUndo;
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      expect(r.changed, 2);
      await nb.flush();
      await nb.checkFolders();
      expect(recoveredCopies(a), isEmpty);
      expect(heldEmbedded(bytes), isFalse, reason: 'no extra copy is kept');
      expect(undoBefore, isTrue);
      nb.current!.undo();
      expect(refs(nb).every((e) => e.isEmbedded), isTrue, reason: 'one undo step');
    });

    test('the embedded version only in recovery (its save failed), converted, a file removed, then the save lands: the entry is kept until the file holds its bytes', () async {
      final store = FailStore(pages);
      final nb = make(store: store);
      await nb.load();
      final a = nb.currentId!;
      await nb.setAttachmentStorage(a, AttachmentStorage.embedded);
      await nb.flush();
      store.failWith = accessDenied();
      await attachBytes(nb, 'a.txt', bytes);
      await attachBytes(nb, 'b.txt', second);
      await nb.flush();
      final page = File('${pages.path}/$a.canvas');
      expect(page.readAsStringSync(), isNot(contains(base64Encode(bytes))));
      expect(heldEmbedded(bytes), isTrue, reason: 'a recovery entry holds it');
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      expect(r.changed, 2);
      asset(pages, a).deleteSync();
      store.failWith = null;
      await nb.retrySave();
      await nb.flush();
      await nb.checkFolders();
      expect(page.readAsStringSync(), contains(contentHash(second)), reason: 'the save landed');
      expect(heldEmbedded(bytes), isTrue, reason: '"a.txt" kept its only copy');
      // Sync restores the exact file: a later landed save retires the entry.
      asset(pages, a).writeAsBytesSync(bytes);
      await attachBytes(nb, 'c.txt', Uint8List.fromList(utf8.encode('a third file')));
      await nb.flush();
      await nb.checkFolders();
      expect(heldEmbedded(bytes), isFalse, reason: 'retired once the file holds its bytes');
    });

    test('the page\'s save failing while the files are stored, then replayed: no box loses its copy', () async {
      final store = FailStore(pages);
      final nb = make(store: store);
      await nb.load();
      final a = nb.currentId!;
      await nb.setAttachmentStorage(a, AttachmentStorage.embedded);
      await attachBytes(nb, 'a.txt', bytes);
      await attachBytes(nb, 'b.txt', second);
      await nb.flush();
      List<String> boxIds(Notebook n) => [for (final b in n.current!.page.nodes.whereType<BoxRecord>()) b.id]..sort();
      List<String> entries() => [
        if (rec.existsSync())
          for (final f in rec.listSync(recursive: true).whereType<File>())
            if (f.path.endsWith('.entry')) f.path,
      ];
      final ids = boxIds(nb);
      expect(ids, hasLength(2));
      // Discovery R-4: counted from here, so the setup's own save is not one.
      final setupAttempts = store.attempts;
      final setupEntries = entries();
      duringSecondPublish((first) async {
        File(first).deleteSync();
        store.failWith = accessDenied();
      });
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      await nb.flush();
      expect(r.changed, 2, reason: 'the removed file was stored again');
      expect(r.failed, 0);
      expect(store.attempts, greaterThan(setupAttempts), reason: 'the converted page reached the failing store');
      expect(entries().where((e) => !setupEntries.contains(e)), isNotEmpty, reason: 'the failed save kept a recovery entry');
      // Closed while its save still fails: only the entry holds the conversion.
      opened.remove(nb);
      nb.dispose();
      final back = await noLostCopy(a);
      expect(boxIds(opened.last), ids, reason: 'the replay restored both boxes');
      expect(back.where((e) => e.isEmbedded), isEmpty, reason: 'the replay restored the converted form');
    });
  });

  // Area-data-integrity 2026-12-20 R-6: the open of the page to convert was
  // superseded, and the conversion took the page that won.
  test('Move attachments to folder for a page whose open is superseded converts nothing (R-6)', () async {
    final nb = make();
    await nb.load();
    final b = await nb.createPage();
    final c = await nb.createPage();
    await nb.open(c);
    await nb.setAttachmentStorage(c, AttachmentStorage.embedded);
    await attach(nb);
    await nb.flush();
    final cText = File('${pages.path}/$c.canvas').readAsStringSync();
    expect(cText, contains(base64Encode(bytes)));
    // B's file is mid-replace: its open waits for it to come back.
    final target = '${pages.path}/$b.canvas';
    final moved = '$target.1-aa-bb$asideSuffix';
    File(target).renameSync(moved);
    Future<void>? openC;
    nb.syncHook = (point, path) async {
      if (point != 'open-absent-retry' || openC != null) return;
      // C, with its embedded file, is opened while B waits.
      openC = nb.open(c);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      File(moved).renameSync(target);
    };
    final r = await nb.convertAttachments(b, AttachmentStorage.folder);
    await openC;
    await nb.flush();
    expect(openC, isNotNull);
    expect(r.changed, 0);
    expect(r.failed, 0);
    expect(File('${pages.path}/$c.canvas').readAsStringSync(), cText);
    expect(asset(pages, c).existsSync(), isFalse);
  });

  group('the assets folder follows its page', () {
    test('delete removes it; undo brings it back', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createPage();
      await nb.open(a);
      await attach(nb);
      expect(asset(pages, a).existsSync(), isTrue);
      final deleted = await nb.delete(a);
      expect(assets(pages, a).existsSync(), isFalse);
      await nb.undoDelete(deleted);
      expect(asset(pages, a).readAsBytesSync(), bytes);
    });

    test('a delete that can no longer be undone removes the set-aside copy', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createPage();
      await nb.open(a);
      await attach(nb);
      final deleted = await nb.delete(a);
      final trash = Directory('${root.path}/app/deleted-attachments');
      expect(trash.listSync(), isNotEmpty);
      nb.discardDeleted(deleted);
      // The removal runs in the background: wait for it (a slow runner needs longer than a fixed pause).
      for (var i = 0; i < 100 && trash.listSync().isNotEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(trash.listSync(), isEmpty);
    });

    test('moving to another storage folder moves it too', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createPage();
      await nb.open(a);
      await attach(nb);
      final binder = await nb.addBinder(extra.path);
      await nb.moveToLocation(a, binderPath: binder.path);
      expect(assets(pages, a).existsSync(), isFalse);
      expect(asset(extra, a).readAsBytesSync(), bytes);
    });

    // A page with its file box (a hash-named attachment) and a note.txt of its own.
    Future<(Notebook, String, BinderSection)> pageWithNotes({PageStore? store}) async {
      Notebook.forceCopyMoveForTest = true; // these tests are about the copy path
      addTearDown(() => Notebook.forceCopyMoveForTest = false);
      final nb = make(store: store);
      await nb.load();
      final a = await nb.createPage();
      await nb.open(a);
      await attach(nb);
      File('${assets(pages, a).path}/notes.txt').writeAsStringSync('mine');
      final binder = await nb.addBinder(extra.path);
      return (nb, a, binder);
    }

    test('a different file already at the destination is kept, the original stays, and it is reported', () async {
      Notebook.forceCopyMoveForTest = true; // the copy path
      addTearDown(() => Notebook.forceCopyMoveForTest = false);
      final (nb, a, binder) = await pageWithNotes();
      final clash = File('${assets(extra, a).path}/notes.txt')..createSync(recursive: true);
      clash.writeAsBytesSync([1, 2, 3]);

      await expectLater(
        nb.moveToLocation(a, binderPath: binder.path),
        throwsA(
          isA<NotebookException>()
              .having(
                (e) => e.message,
                'message',
                allOf(contains('The page was copied'), contains('"notes.txt"'), contains('the original stays'), contains('Elsewhere')),
              )
              .having((e) => e.needsAction, 'needsAction', isTrue),
        ),
      );
      expect(clash.readAsBytesSync(), [1, 2, 3], reason: 'the existing file is not trusted or replaced');
      expect(File('${assets(pages, a).path}/notes.txt').readAsStringSync(), 'mine', reason: 'the original is not deleted');
      expect(asset(extra, a).readAsBytesSync(), bytes, reason: 'the file that did copy moved');
      expect(asset(pages, a).existsSync(), isTrue);
      expect(File('${extra.path}/$a.canvas').existsSync(), isTrue, reason: 'the page itself moved');
      expect(extra.listSync(recursive: true).where((f) => f.path.endsWith('.tmp')), isEmpty);
    });

    // Old (damaged and short) bytes for a destination file, of the same length
    // as [bytes] and shorter.
    final damagedBytes = Uint8List.fromList(List.filled(bytes.length, 7));
    final shortBytes = Uint8List.fromList([1]);

    String nameOf(String path) => path.split(RegExp(r'[\\/]')).last;
    bool under(File f, String folder) => f.path.replaceAll('\\', '/').contains('/$folder/');

    List<File> damagedFiles(Directory d) => [
      for (final e in d.listSync())
        if (e is File && isDamagedCopyName(nameOf(e.path))) e,
    ];

    // Moves the page on the copy path and returns what the move kept.
    Future<CopiedMove> copiedMove(Notebook nb, String a, BinderSection binder) async {
      try {
        await nb.moveToLocation(a, binderPath: binder.path);
      } on OriginalsKeptException catch (e) {
        return e.move;
      }
      fail('the move should have copied the page and kept the original');
    }

    // Moves the page and returns the note the user is given (the move is made).
    Future<String> movedWithNote(Notebook nb, String a, BinderSection binder) async {
      try {
        await nb.moveToLocation(a, binderPath: binder.path);
      } on NotebookException catch (e) {
        expect(e.needsAction, isTrue);
        return e.message;
      }
      fail('the user should have been told');
    }

    void seedDestination(String a, List<int> old) {
      asset(extra, a)
        ..createSync(recursive: true)
        ..writeAsBytesSync(old);
    }

    test('a full-size destination file with other bytes is kept as .damaged-<hex>, the good copy takes its name, and the user is told', () async {
      final (nb, a, binder) = await pageWithNotes();
      seedDestination(a, damagedBytes);
      final note = await movedWithNote(nb, a, binder);
      final aside = damagedCopyName('$hash.txt', contentHash(damagedBytes));
      expect(
        note,
        allOf(
          startsWith('The page was copied'),
          contains('damaged copy of "$hash.txt"'),
          contains('"$aside"'),
          contains('the good copy was used'),
        ),
      );
      expect(asset(extra, a).readAsBytesSync(), bytes);
      final kept = damagedFiles(assets(extra, a));
      expect(kept.map((f) => nameOf(f.path)), [aside]);
      expect(kept.single.readAsBytesSync(), damagedBytes, reason: 'the old bytes are never lost');
      expect(assets(pages, a).existsSync(), isTrue, reason: 'the original stays until Delete the original');
    });

    test('a stable shorter destination file is kept as an incomplete copy, the good copy takes its name', () async {
      final (nb, a, binder) = await pageWithNotes();
      seedDestination(a, shortBytes);
      final note = await movedWithNote(nb, a, binder);
      final aside = damagedCopyName('$hash.txt', contentHash(shortBytes));
      expect(note, allOf(contains('incomplete copy of "$hash.txt"'), contains('"$aside"')));
      expect(asset(extra, a).readAsBytesSync(), bytes);
      expect(File('${assets(extra, a).path}/$aside').readAsBytesSync(), shortBytes);
      expect(assets(pages, a).existsSync(), isTrue);
    });

    for (final unreadable in [false, true]) {
      test('a destination file that is ${unreadable ? 'unreadable' : 'changing'} is left alone, the source stays and the user is told', () async {
        final (nb, a, binder) = await pageWithNotes();
        seedDestination(a, damagedBytes);
        var fired = false;
        attachmentAfterHashHook = (f) async {
          if (!f.path.endsWith('$hash.txt') || !under(f, 'Elsewhere')) return;
          fired = true;
          if (unreadable) throw const FileSystemException('locked');
          f.writeAsBytesSync([...damagedBytes, 1]); // a sync client is still writing
        };
        addTearDown(() => attachmentAfterHashHook = null);
        final note = await movedWithNote(nb, a, binder);
        expect(fired, isTrue);
        expect(note, allOf(contains('"$hash.txt"'), contains('still changing'), contains('the original stays')));
        expect(asset(extra, a).readAsBytesSync(), unreadable ? damagedBytes : [...damagedBytes, 1]);
        expect(damagedFiles(assets(extra, a)), isEmpty);
        expect(asset(pages, a).readAsBytesSync(), bytes, reason: 'the source is not deleted');
      });
    }

    for (final same in [false, true]) {
      test('a file that arrives between the set-aside and the publish is never replaced (${same ? 'same bytes: verified' : 'other bytes: differing'})', () async {
        final (nb, a, binder) = await pageWithNotes();
        seedDestination(a, damagedBytes);
        var fired = false;
        attachmentBeforePublishHook = (target) async {
          if (!target.endsWith('$hash.txt')) return;
          fired = true;
          File(target).writeAsBytesSync(same ? bytes : [9, 9]);
        };
        addTearDown(() => attachmentBeforePublishHook = null);
        final aside = damagedCopyName('$hash.txt', contentHash(damagedBytes));
        final note = await movedWithNote(nb, a, binder);
        expect(fired, isTrue);
        expect(note, allOf(contains('"$hash.txt"'), contains('"$aside"')));
        if (same) {
          expect(asset(extra, a).readAsBytesSync(), bytes);
          expect(assets(pages, a).existsSync(), isTrue, reason: 'the original stays');
        } else {
          expect(note, contains('different file'));
          expect(asset(extra, a).readAsBytesSync(), [9, 9], reason: 'what arrived is kept as it is');
          expect(asset(pages, a).readAsBytesSync(), bytes, reason: 'the source stays');
        }
        expect(File('${assets(extra, a).path}/$aside').readAsBytesSync(), damagedBytes, reason: 'the aside is kept');
      });
    }

    test('a set-aside that is refused (the aside is replaced) overwrites nothing and ends differing after one look', () async {
      final (nb, a, binder) = await pageWithNotes();
      seedDestination(a, damagedBytes);
      var fired = false;
      attachmentAfterSetAsideHook = (aside) {
        fired = true;
        File(aside).writeAsBytesSync([4, 4, 4]); // not what was checked
      };
      addTearDown(() => attachmentAfterSetAsideHook = null);
      final note = await movedWithNote(nb, a, binder);
      expect(fired, isTrue);
      expect(note, allOf(contains('"$hash.txt"'), contains('different file')));
      expect(asset(extra, a).readAsBytesSync(), [4, 4, 4], reason: 'put back as it was found, never replaced');
      expect(damagedFiles(assets(extra, a)), isEmpty);
      expect(asset(pages, a).readAsBytesSync(), bytes, reason: 'the source stays');
    });

    test('without hard links, the damaged destination file is kept aside and the good copy is filled', () async {
      var fired = false;
      attachmentPublishHook = (tmp, target) async {
        fired = true;
        throw const FileSystemException('no hard links');
      };
      addTearDown(() => attachmentPublishHook = null);
      final (nb, a, binder) = await pageWithNotes();
      seedDestination(a, damagedBytes);
      final note = await movedWithNote(nb, a, binder);
      expect(fired, isTrue);
      expect(note, contains('damaged copy of "$hash.txt"'));
      expect(asset(extra, a).readAsBytesSync(), bytes);
      expect(damagedFiles(assets(extra, a)).single.readAsBytesSync(), damagedBytes);
      expect(extra.listSync(recursive: true).where((f) => f.path.endsWith('.tmp')), isEmpty);
    });

    test('a volume that cannot set a file aside replaces nothing: both files stay and the target is differing', () async {
      final (nb, a, binder) = await pageWithNotes();
      seedDestination(a, damagedBytes);
      var fired = false;
      attachmentBeforeSetAsideHook = (aside) {
        fired = true;
        throw const FileSystemException('no exclusive move');
      };
      addTearDown(() => attachmentBeforeSetAsideHook = null);
      final note = await movedWithNote(nb, a, binder);
      expect(fired, isTrue);
      expect(note, allOf(contains('"$hash.txt"'), contains('different file'), contains('the original stays')));
      expect(asset(extra, a).readAsBytesSync(), damagedBytes);
      expect(asset(pages, a).readAsBytesSync(), bytes);
      expect(damagedFiles(assets(extra, a)), isEmpty);
    });

    test('an identical .damaged- file already there (the aside name is taken): nothing is deleted, the damaged file stays and the good copy is not published there', () async {
      final (nb, a, binder) = await pageWithNotes();
      seedDestination(a, damagedBytes);
      final aside = File('${assets(extra, a).path}/${damagedCopyName('$hash.txt', contentHash(damagedBytes))}')
        ..writeAsBytesSync(damagedBytes);
      final note = await movedWithNote(nb, a, binder);
      expect(note, contains('could not be moved'));
      expect(asset(extra, a).readAsBytesSync(), damagedBytes, reason: 'the damaged file stays');
      expect(damagedFiles(assets(extra, a)).map((f) => nameOf(f.path)), [nameOf(aside.path)]);
      expect(aside.readAsBytesSync(), damagedBytes);
      expect(assets(pages, a).existsSync(), isTrue);
    });

    test('a rollback after a later failure removes this move\'s good copy and keeps the aside, which the message names', () async {
      final (nb, a, binder) = await pageWithNotes();
      seedDestination(a, damagedBytes);
      final sub = await nb.createPage(parentId: a);
      await nb.flush();
      // The subpage's file is already at the destination, so its copy fails
      // after the page's was made.
      File('${pages.path}/$sub.canvas').copySync('${extra.path}/$sub.canvas');
      final aside = damagedCopyName('$hash.txt', contentHash(damagedBytes));
      await expectLater(
        nb.moveToLocation(a, binderPath: binder.path),
        throwsA(
          isA<NotebookException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('already has a file'),
              contains('damaged copy of "$hash.txt"'),
              contains('"$aside"'),
              contains("the good copy wasn't put in its place"),
              isNot(contains('the good copy was used')),
            ),
          ),
        ),
      );
      expect(asset(extra, a).existsSync(), isFalse, reason: 'the good copy this move published is removed');
      expect(File('${assets(extra, a).path}/$aside').readAsBytesSync(), damagedBytes, reason: 'the aside stays');
      expect(asset(pages, a).readAsBytesSync(), bytes);
    });

    test('undo delete into a page folder holding a damaged file keeps it aside and posts a notice', () async {
      Notebook.forceCopyMoveForTest = true;
      addTearDown(() => Notebook.forceCopyMoveForTest = false);
      final nb = make();
      await nb.load();
      final a = await nb.createPage();
      await nb.open(a);
      await attach(nb);
      final notices = <String>[];
      nb.attachmentNotices.listen(notices.add);
      final deleted = await nb.delete(a);
      assets(pages, a).createSync(recursive: true);
      asset(pages, a).writeAsBytesSync(damagedBytes);
      await nb.undoDelete(deleted);
      await Future<void>.delayed(Duration.zero);
      expect(asset(pages, a).readAsBytesSync(), bytes);
      expect(damagedFiles(assets(pages, a)).single.readAsBytesSync(), damagedBytes);
      expect(notices, contains(contains('damaged copy of "$hash.txt"')));
    });

    // A page is deleted on the copy path, the folder it returns to holds a file
    // that stops the undo, and the bar expires: the trash copy has to survive.
    for (final variant in ['changing', 'unreadable']) {
      test('9b: an undo that stops on a $variant file keeps the trash copy through expiry and a reload', () async {
        final nb = make();
        await nb.load();
        final a = await nb.createPage();
        await nb.open(a);
        await attach(nb);
        final notices = <String>[];
        nb.attachmentNotices.listen(notices.add);
        final deleted = await nb.delete(a);
        final trash = Directory('${root.path}/app/deleted-attachments');
        final inTrash = trash.listSync(recursive: true).whereType<File>().singleWhere((f) => f.path.endsWith('$hash.txt'));
        var fired = false;
        // What has to survive: the good copy, or (stray) the file no copy takes along.
        var keep = inTrash;
        if (variant == 'stray') {
          keep = File('${inTrash.parent.path}/junk.tmp')..writeAsStringSync('stray');
        } else {
          assets(pages, a).createSync(recursive: true);
          asset(pages, a).writeAsBytesSync(damagedBytes);
          attachmentAfterHashHook = (f) async {
            if (!f.path.endsWith('$hash.txt') || !under(f, 'pages')) return;
            fired = true;
            if (variant == 'unreadable') throw const FileSystemException('locked');
            f.writeAsBytesSync([...damagedBytes, 1]);
          };
          addTearDown(() => attachmentAfterHashHook = null);
        }
        await expectLater(nb.undoDelete(deleted), throwsA(isA<NotebookException>()));
        attachmentAfterHashHook = null;
        if (variant != 'stray') expect(fired, isTrue);
        expect(keep.readAsBytesSync(), variant == 'stray' ? utf8.encode('stray') : bytes, reason: 'survives the undo');
        if (variant == 'stray') expect(asset(pages, a).readAsBytesSync(), bytes, reason: 'the good copy went back');
        await nb.discardPendingDelete(); // the bar expires
        expect(keep.existsSync(), isTrue, reason: 'and the expiry');
        await Future<void>.delayed(Duration.zero);
        await nb.flush();
        nb.dispose();
        opened.remove(nb);
        final again = make();
        await again.load();
        if (variant == 'stray') {
          expect(keep.existsSync(), isTrue, reason: 'and a reload');
        } else {
          // B7/B8: the scan of the next launch finishes the put-back (0186's "stays for good"
          // changed): the good copy, kept until now, is in the page's folder.
          expect(asset(pages, a).readAsBytesSync(), bytes, reason: 'and a reload: put back once the page is listed');
        }
      });
    }

    // A store whose page [failId] can't be written back, and whose folder can't
    // take a conflict copy beside it either (so Undo of that page fails and the
    // bar is renewed).
    _FailNewStore failingStore() {
      File('${root.path}/blocker').writeAsStringSync('x'); // a folder under a file can't be made
      return _FailNewStore(pages, Directory('${root.path}/blocker/folder'));
    }

    Directory trashDir() => Directory('${root.path}/app/deleted-attachments');
    List<File> trashFiles() => trashDir().existsSync() ? trashDir().listSync(recursive: true).whereType<File>().toList() : [];

    for (final variant in ['changing', 'unreadable']) {
      test('9b: two pages deleted, a partial undo where B is blocked ($variant) and B\'s page can\'t be written: the bar really expires and B\'s kept folder keeps its bytes', () async {
        final store = failingStore();
        final nb = make(store: store);
        await nb.load();
        final a = await nb.createPage();
        await nb.open(a);
        await attach(nb);
        final b = await nb.createPage(parentId: a);
        await nb.open(b);
        await attach(nb);
        final deleted = await nb.delete(a);
        expect(trashFiles().where((f) => f.path.contains(b) && f.path.endsWith('$hash.txt')), hasLength(1));
        final inTrashB = trashFiles().singleWhere((f) => f.path.contains(b) && f.path.endsWith('$hash.txt'));
        // B's attachments are blocked by a file that is still being written.
        assets(pages, b).createSync(recursive: true);
        asset(pages, b).writeAsBytesSync(damagedBytes);
        var fired = false;
        attachmentAfterHashHook = (f) async {
          if (!f.path.endsWith('$hash.txt') || !f.path.contains(b) || !under(f, 'pages')) return;
          fired = true;
          if (variant == 'unreadable') throw const FileSystemException('locked');
          f.writeAsBytesSync([...damagedBytes, 1]);
        };
        addTearDown(() => attachmentAfterHashHook = null);
        store.failId = b;
        await expectLater(nb.undoDelete(deleted), throwsA(isA<NotebookException>()));
        attachmentAfterHashHook = null;
        store.failId = null;
        store.broken = false;
        expect(fired, isTrue);
        expect(nb.isPendingDelete(deleted), isTrue, reason: 'the bar is renewed');
        expect(asset(pages, a).readAsBytesSync(), bytes, reason: 'A is restored');
        expect(inTrashB.readAsBytesSync(), bytes);

        await nb.discardPendingDelete(); // an expiry does not reach a held entry
        expect(nb.isHeldDelete(deleted), isTrue);
        expect(inTrashB.readAsBytesSync(), bytes, reason: 'its set-aside is still there');
        nb.discardDeleted(deleted); // the user lets it go (the held bar's X): _removeSetAside runs
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(nb.isPendingDelete(deleted), isFalse);
        expect(inTrashB.readAsBytesSync(), bytes, reason: 'B\'s kept folder keeps its bytes');
        expect(trashFiles().where((f) => f.path.contains(a)), isEmpty, reason: 'A\'s trash folder is gone');
        await nb.flush();
        nb.dispose();
        opened.remove(nb);
        final again = make();
        await again.load();
        expect(inTrashB.readAsBytesSync(), bytes, reason: 'and a reload');
      });
    }

    test('a put-back that fails for another reason (a file in the way) still posts a notice that names the folder', () async {
      final store = _DeleteHookStore(pages);
      final nb = make(store: store);
      await nb.load();
      final a = await nb.createPage();
      await nb.open(a);
      await attach(nb);
      final notices = <String>[];
      nb.attachmentNotices.listen(notices.add);
      store.beforeDeleteOnce = () {
        final page = File('${pages.path}/$a.canvas');
        page.writeAsStringSync(page.readAsStringSync().replaceFirst('"title":"', '"title":"Synced '));
        File('${pages.path}/$a.assets').writeAsStringSync('in the way'); // a plain file where the folder goes
      };
      await nb.delete(a);
      await Future<void>.delayed(Duration.zero);
      final kept = trashFiles().singleWhere((f) => f.path.endsWith('$hash.txt'));
      expect(kept.readAsBytesSync(), bytes);
      expect(notices, contains(allOf(contains('could not be put back'), contains(nameOf(kept.parent.path)), contains('deleted-attachments'))));
    });

    test('a source file that can\'t be read during the copy is the move\'s own failure: it rolls back and does not blame the destination', () async {
      final (nb, a, binder) = await pageWithNotes();
      seedDestination(a, damagedBytes);
      final locked = asset(pages, a).openSync();
      try {
        locked.lockSync(FileLock.blockingExclusive);
        Object? error;
        try {
          await nb.moveToLocation(a, binderPath: binder.path);
        } on Object catch (e) {
          error = e;
        }
        expect(error, isA<NotebookException>());
        final msg = (error! as NotebookException).message;
        expect(msg, startsWith('Could not move the page'));
        expect(msg, isNot(contains('still changing')));
        expect(File('${extra.path}/$a.canvas').existsSync(), isFalse, reason: 'rolled back');
        expect(File('${assets(extra, a).path}/notes.txt').existsSync(), isFalse, reason: 'this move\'s copy is removed');
        expect(asset(extra, a).readAsBytesSync(), damagedBytes, reason: 'the destination file is untouched');
      } finally {
        locked.unlockSync();
        locked.closeSync();
      }
      expect(asset(pages, a).readAsBytesSync(), bytes);
    }, skip: Platform.isWindows ? null : 'needs a mandatory file lock (Windows)');

    test('9d: a page that changed while deleting, put back into a folder with a changing file, keeps its trash folder through expiry', () async {
      final store = _DeleteHookStore(pages);
      final nb = make(store: store);
      await nb.load();
      final a = await nb.createPage();
      await nb.open(a);
      await attach(nb);
      final b = await nb.createPage(parentId: a);
      await nb.open(b);
      await attach(nb);
      var fired = false;
      store.beforeDeleteOnce = () {
        // A's file changes after it was read, and a file that is still being
        // written is at the hash name in its (now empty) assets folder.
        final page = File('${pages.path}/$a.canvas');
        page.writeAsStringSync(page.readAsStringSync().replaceFirst('"title":"', '"title":"Synced '));
        assets(pages, a).createSync(recursive: true);
        asset(pages, a).writeAsBytesSync(damagedBytes);
        attachmentAfterHashHook = (f) async {
          if (!f.path.endsWith('$hash.txt') || !under(f, 'pages')) return;
          fired = true;
          f.writeAsBytesSync([...damagedBytes, 1]);
        };
      };
      addTearDown(() => attachmentAfterHashHook = null);
      final deleted = await nb.delete(a);
      attachmentAfterHashHook = null;
      expect(fired, isTrue);
      expect(deleted.keptNote, isNotNull);
      final trash = Directory('${root.path}/app/deleted-attachments');
      final aTrash = trash.listSync(recursive: true).whereType<File>().singleWhere(
        (f) => f.path.endsWith('$hash.txt') && f.path.contains(a),
      );
      expect(aTrash.readAsBytesSync(), bytes);
      await nb.discardPendingDelete(); // the bar expires
      expect(aTrash.readAsBytesSync(), bytes, reason: 'the folder that could not be put back is not removed with the trash');
      expect(
        trash.listSync(recursive: true).whereType<File>().where((f) => f.path.contains(b)),
        isEmpty,
        reason: 'the other page\'s set-aside folder is removed',
      );
    });

    test('a folder or other non-file at the destination is never trusted', () async {
      final (nb, a, binder) = await pageWithNotes();
      Directory('${assets(extra, a).path}/notes.txt').createSync(recursive: true);
      await expectLater(
        nb.moveToLocation(a, binderPath: binder.path),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('"notes.txt"'))),
      );
      expect(Directory('${assets(extra, a).path}/notes.txt').existsSync(), isTrue);
      expect(File('${assets(pages, a).path}/notes.txt').readAsStringSync(), 'mine');
    });

    test('a volume without hard links: the target is created exclusively and filled', () async {
      attachmentPublishHook = (tmp, target) async => throw const FileSystemException('no hard links');
      addTearDown(() => attachmentPublishHook = null);
      final (nb, a, binder) = await pageWithNotes();
      await copiedMove(nb, a, binder);
      expect(asset(extra, a).readAsBytesSync(), bytes);
      expect(File('${assets(extra, a).path}/notes.txt').readAsStringSync(), 'mine');
      expect(assets(pages, a).existsSync(), isTrue);
      expect(extra.listSync(recursive: true).where((f) => f.path.endsWith('.tmp')), isEmpty);
    });

    test('without hard links, a file that appears at the target meanwhile is never written over', () async {
      Notebook.forceCopyMoveForTest = true; // the copy path
      addTearDown(() => Notebook.forceCopyMoveForTest = false);
      attachmentPublishHook = (tmp, target) async => throw const FileSystemException('no hard links');
      attachmentBeforePublishHook = (target) async {
        if (target.endsWith('notes.txt')) File(target).writeAsStringSync('arrived first');
      };
      addTearDown(() {
        attachmentPublishHook = null;
        attachmentBeforePublishHook = null;
      });
      final (nb, a, binder) = await pageWithNotes();
      await expectLater(
        nb.moveToLocation(a, binderPath: binder.path),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('"notes.txt"'))),
      );
      expect(File('${assets(extra, a).path}/notes.txt').readAsStringSync(), 'arrived first');
      expect(File('${assets(pages, a).path}/notes.txt').readAsStringSync(), 'mine');
      expect(extra.listSync(recursive: true).where((f) => f.path.endsWith('.tmp')), isEmpty);
    });

    test('an extensionless write never clobbers an existing <hash>.tmp attachment', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createPage();
      await nb.open(a);
      final store = nb.attachments!;
      final real = await store.put(bytes, extension: 'tmp'); // a file called report.tmp
      expect(real.fileName.endsWith('.tmp'), isTrue);
      final plain = await store.put(bytes, extension: ''); // the same bytes, no extension
      expect(plain.fileName, isNot(real.fileName));
      expect(File('${assets(pages, a).path}/${real.fileName}').readAsBytesSync(), bytes);
      expect(File('${assets(pages, a).path}/${plain.fileName}').readAsBytesSync(), bytes);
    });

    test('Delete the original keeps an attachment that changed since the move, and deletes the rest', () async {
      final (nb, a, binder) = await pageWithNotes();
      final notes = File('${assets(pages, a).path}/notes.txt');
      final kept = await copiedMove(nb, a, binder);
      expect(notes.readAsStringSync(), 'mine', reason: 'the original stays after the move');
      notes.writeAsStringSync('mine, then edited');
      await expectLater(
        nb.deleteOriginals(kept),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('was kept'))),
      );
      expect(notes.readAsStringSync(), 'mine, then edited', reason: 'no longer what was copied');
      expect(asset(pages, a).existsSync(), isFalse, reason: 'the unchanged file is removed');
      expect(File('${pages.path}/$a.canvas').existsSync(), isFalse, reason: 'the page file was unchanged');
      expect(File('${assets(extra, a).path}/notes.txt').readAsStringSync(), 'mine', reason: 'the copy is untouched');
    });

    test('Delete the original keeps the originals when the copy of an attachment changed', () async {
      final (nb, a, binder) = await pageWithNotes();
      final kept = await copiedMove(nb, a, binder);
      File('${assets(extra, a).path}/notes.txt').writeAsStringSync('edited at the destination');
      await expectLater(
        nb.deleteOriginals(kept),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('changed since the move'))),
      );
      expect(File('${assets(pages, a).path}/notes.txt').readAsStringSync(), 'mine');
      expect(asset(pages, a).existsSync(), isFalse, reason: 'the other original goes: its copy is as it was');
    });

    test('R-1: an attachment that changed at the destination is kept when a later page fails and the copy is rolled back', () async {
      final (nb, a, binder) = await pageWithNotes();
      final sub = await nb.createPage(parentId: a);
      await nb.flush();
      // The subpage's file is already at the destination, so its copy fails
      // after the page's was made.
      File('${pages.path}/$sub.canvas').copySync('${extra.path}/$sub.canvas');
      var publishes = 0;
      nb.syncHook = (point, path) async {
        if (point == 'new-before-publish' && ++publishes == 2) {
          File('${assets(extra, a).path}/notes.txt').writeAsStringSync('changed at the destination');
        }
      };
      await expectLater(
        nb.moveToLocation(a, binderPath: binder.path),
        throwsA(
          isA<NotebookException>().having(
            (e) => e.message,
            'message',
            allOf(contains('already has a file'), contains('were kept')),
          ),
        ),
      );
      expect(publishes, 2);
      expect(File('${assets(extra, a).path}/notes.txt').readAsStringSync(), 'changed at the destination');
      expect(File('${assets(pages, a).path}/notes.txt').readAsStringSync(), 'mine');
      expect(File('${extra.path}/$a.canvas').existsSync(), isFalse, reason: 'the unchanged page copy goes');
      expect(File('${pages.path}/$a.canvas').existsSync(), isTrue, reason: 'the original never moves');
    });

    test('leftover unique temporary files in the source: a complete one is put back, an incomplete one is kept and reported', () async {
      Notebook.forceCopyMoveForTest = true; // the copy path
      addTearDown(() => Notebook.forceCopyMoveForTest = false);
      final (nb, a, binder) = await pageWithNotes();
      final done = Uint8List.fromList(utf8.encode('finished but never renamed'));
      final h = contentHash(done);
      File('${assets(pages, a).path}/$h.txt.1700000000000-3.tmp').writeAsBytesSync(done);
      File('${assets(pages, a).path}/$h.png.1700000000000-4.tmp').writeAsBytesSync([1, 2]);
      await expectLater(
        nb.moveToLocation(a, binderPath: binder.path),
        throwsA(
          isA<NotebookException>().having((e) => e.message, 'message', contains('a leftover temporary file')),
        ),
      );
      expect(File('${assets(extra, a).path}/$h.txt').readAsBytesSync(), done, reason: 'put back, then moved');
      expect(File('${assets(pages, a).path}/$h.png.1700000000000-4.tmp').existsSync(), isTrue);
    });

    test('a complete <hash>.<ext>.tmp (an unfinished write) in the source lands as <hash>.<ext>', () async {
      Notebook.forceCopyMoveForTest = true; // the copy path
      addTearDown(() => Notebook.forceCopyMoveForTest = false);
      final (nb, a, binder) = await pageWithNotes();
      final other = Uint8List.fromList(utf8.encode('stopped before its rename'));
      final h = contentHash(other);
      File('${assets(pages, a).path}/$h.txt.tmp').writeAsBytesSync(other);
      File('${assets(pages, a).path}/0000.tmp').writeAsBytesSync([1]); // not a hash name: skipped
      await copiedMove(nb, a, binder);
      expect(File('${assets(extra, a).path}/$h.txt').readAsBytesSync(), other);
      expect(File('${assets(extra, a).path}/0000.tmp').existsSync(), isFalse);
      expect(File('${assets(pages, a).path}/$h.txt.tmp').existsSync(), isTrue, reason: 'the original stays until Delete the original');
    });

    test('an attachment called report.tmp (<hash>.tmp) keeps its name through a move', () async {
      Notebook.forceCopyMoveForTest = true; // the copy path
      addTearDown(() => Notebook.forceCopyMoveForTest = false);
      final (nb, a, binder) = await pageWithNotes();
      final report = Uint8List.fromList(utf8.encode('a real file named report.tmp'));
      final name = attachmentFileName(contentHash(report), 'tmp');
      expect(name.endsWith('.tmp'), isTrue);
      File('${assets(pages, a).path}/$name').writeAsBytesSync(report);
      await copiedMove(nb, a, binder);
      expect(File('${assets(extra, a).path}/$name').readAsBytesSync(), report);
      expect(File('${assets(extra, a).path}/${contentHash(report)}').existsSync(), isFalse, reason: 'never renamed');
      expect(File('${assets(pages, a).path}/$name').existsSync(), isTrue);
    });

    test('a broken hash-named target is replaced only when the source holds the hash', () async {
      Notebook.forceCopyMoveForTest = true; // the copy path
      addTearDown(() => Notebook.forceCopyMoveForTest = false);
      final (nb, a, binder) = await pageWithNotes();
      // The source file does not hold the hash in its name either.
      asset(pages, a).writeAsBytesSync([5, 5]);
      asset(extra, a)
        ..createSync(recursive: true)
        ..writeAsBytesSync([1]);
      await expectLater(
        nb.moveToLocation(a, binderPath: binder.path),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains(hash))),
      );
      expect(asset(extra, a).readAsBytesSync(), [1]);
      expect(asset(pages, a).readAsBytesSync(), [5, 5]);
    });

    test('a destination file with the same bytes (an earlier interrupted move) is trusted; Delete the original then removes the original', () async {
      Notebook.forceCopyMoveForTest = true; // the copy path
      addTearDown(() => Notebook.forceCopyMoveForTest = false);
      final nb = make();
      await nb.load();
      final a = await nb.createPage();
      await nb.open(a);
      await attach(nb);
      final binder = await nb.addBinder(extra.path);
      asset(extra, a)
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);
      final kept = await copiedMove(nb, a, binder);
      expect(assets(pages, a).existsSync(), isTrue, reason: 'the original stays after the move');
      expect(await nb.deleteOriginals(kept), contains('deleted'));
      expect(assets(pages, a).existsSync(), isFalse);
      expect(asset(extra, a).readAsBytesSync(), bytes);
    });

    test('a file that reached the source after the copy survives Delete the original', () async {
      Notebook.forceCopyMoveForTest = true; // the copy path
      addTearDown(() => Notebook.forceCopyMoveForTest = false);
      final nb = make();
      await nb.load();
      final a = await nb.createPage();
      await nb.open(a);
      await attach(nb);
      final binder = await nb.addBinder(extra.path);
      final kept = await copiedMove(nb, a, binder);
      final arrived = File('${assets(pages, a).path}/arrived-later.txt')..writeAsStringSync('synced in');
      await nb.deleteOriginals(kept);
      expect(arrived.readAsStringSync(), 'synced in', reason: 'not part of what was copied, so not deleted');
      expect(File('${assets(extra, a).path}/arrived-later.txt').existsSync(), isFalse);
      expect(asset(pages, a).existsSync(), isFalse, reason: 'the copied and verified file is removed');
      expect(asset(extra, a).readAsBytesSync(), bytes);
    });

    test('a set-aside and its undo go file by file when a different file is in the way is kept with its source and reported', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createPage();
      await nb.open(a);
      await attach(nb);
      File('${assets(pages, a).path}/notes.txt').writeAsStringSync('mine');
      final deleted = await nb.delete(a);
      expect(assets(pages, a).existsSync(), isFalse);
      final trash = Directory('${root.path}/app/deleted-attachments');
      final inTrash = trash.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('notes.txt')).single;
      expect(inTrash.readAsStringSync(), 'mine');

      // Something else already sits under the same name at the original place.
      final clash = File('${assets(pages, a).path}/notes.txt')..createSync(recursive: true);
      clash.writeAsBytesSync([9, 9]);
      await expectLater(
        nb.undoDelete(deleted),
        throwsA(
          isA<NotebookException>()
              .having(
                (e) => e.message,
                'message',
                allOf(
                  contains('brought back'),
                  contains('could not be restored completely'),
                  contains('a different file with the same name was already there'),
                  contains('deleted-attachments'),
                ),
              )
              .having((e) => e.needsAction, 'needsAction', isTrue),
        ),
      );
      expect(clash.readAsBytesSync(), [9, 9], reason: 'never written over');
      expect(inTrash.existsSync(), isTrue, reason: 'the only verified copy is not deleted');
      expect(nb.tree[a], isNotNull, reason: 'the page itself is back');
    });

    test('an undo that fails for a reason that is not known names no cause, but shows where the files are', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createPage();
      await nb.open(a);
      await attach(nb);
      final deleted = await nb.delete(a);
      // A plain file where the assets folder has to be made.
      File('${pages.path}/$a.assets').writeAsStringSync('in the way');
      await expectLater(
        nb.undoDelete(deleted),
        throwsA(
          isA<NotebookException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('could not be restored completely'),
              isNot(contains('a different file')),
              contains('deleted-attachments'),
            ),
          ),
        ),
      );
    });

    test('a cross-drive undo with nothing in the way restores the files', () async {
      Notebook.forceCopyMoveForTest = true;
      addTearDown(() => Notebook.forceCopyMoveForTest = false);
      final nb = make();
      await nb.load();
      final a = await nb.createPage();
      await nb.open(a);
      await attach(nb);
      final deleted = await nb.delete(a);
      await nb.undoDelete(deleted);
      expect(asset(pages, a).readAsBytesSync(), bytes);
    });

    test('templates copy it: saving one, using one, deleting one', () async {
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      await attach(nb);
      final t = await nb.savePageAsTemplate(a, name: 'With file');
      final tAssets = Directory('${root.path}/app/templates/${t.id}.assets/$a');
      expect(File('${tAssets.path}/$hash.txt').existsSync(), isTrue);

      final made = await nb.createPageFromTemplate(t);
      expect(made, isNot(a));
      expect(asset(pages, made).readAsBytesSync(), bytes, reason: 'under the new page id');

      final listing = await nb.listTemplates(TemplateKind.page);
      await nb.deleteTemplate(listing.items.single);
      expect(Directory('${root.path}/app/templates/${t.id}.assets').existsSync(), isFalse);
    });

    test('deleting a template whose assets folders are busy: the files go, the folders stay, and the busy folder is said (C2)', () async {
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      await attach(nb);
      final t = await nb.savePageAsTemplate(a, name: 'With file');
      final tAssets = Directory('${root.path}/app/templates/${t.id}.assets/$a');
      final listing = await nb.listTemplates(TemplateKind.page);
      final c = ScriptedCoordinator()
        ..refuse = (w) => w.intents.length == 1 && w.intents.single.kind == CoordinationKind.write && w.intents.single.path.contains('.assets');
      registerScripted(root, c);
      final log = <String>[];
      final old = debugPrint;
      debugPrint = (m, {wrapWidth}) => log.add(m ?? '');
      addTearDown(() => debugPrint = old);
      await nb.deleteTemplate(listing.items.single);
      expect(File('${tAssets.path}/$hash.txt').existsSync(), isFalse, reason: 'the verified file went');
      expect(tAssets.existsSync(), isTrue, reason: 'the busy folder stays');
      expect(log.any((l) => l.contains('The folder is busy; not removing')), isTrue);
    });

    test('put with recovery on: a refused create of the assets folder is busy, and nothing goes to recovery or the page folder (C2)', () async {
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      final c = ScriptedCoordinator()..refuse = (w) => isOneWriteOn(w, pages.path);
      registerScripted(root, c);
      await expectLater(nb.attachments!.put(bytes, extension: 'txt'), throwsA(isA<StorageBusy>()));
      expect(c.calls.where((w) => isOneWriteOn(w, pages.path)), hasLength(1), reason: 'no second try in the recovery folder');
      expect(Directory('${pages.path}/$a.assets').existsSync(), isFalse);
      expect(Directory('${rec.path}/$a.assets').existsSync(), isFalse, reason: 'a refusal is not "the folder is away"');
    });

    test('a file added while the folder is away is kept for recovery and lands with the page', () async {
      final nb = make(saveDelay: const Duration(hours: 1));
      await nb.load();
      final x = await nb.createPage(folderPath: extra.path);
      await nb.flush();
      await nb.open(x);
      nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      final away = Directory('${root.path}/Elsewhere-away');
      await extra.rename(away.path);
      // The folder went before the notebook noticed: the file goes to the
      // recovery folder and can still be read.
      final s = await nb.attachments!.put(bytes, extension: 'txt');
      expect(File('${rec.path}/$x.assets/${s.fileName}').existsSync(), isTrue);
      expect(nb.attachments!.exists(s.fileName), isTrue);
      expect(await nb.attachments!.read(s.fileName), bytes);
      await nb.checkFolders();
      expect((await nb.pendingRecovery()).entries, hasLength(1));

      await away.rename(extra.path);
      await nb.checkFolders();
      expect(asset(extra, x).readAsBytesSync(), bytes);
      expect(Directory('${rec.path}/$x.assets').existsSync(), isFalse);
    });
  });

  test('the store is told when files arrive in the folder', () async {
    final nb = make();
    await nb.load();
    final a = nb.currentId!;
    final store = nb.attachments!;
    var told = 0;
    store.changes.addListener(() => told++);
    expect(store.exists('$hash.txt'), isFalse);
    // Another device's sync client writes the file.
    assets(pages, a).createSync();
    asset(pages, a).writeAsBytesSync(bytes);
    store.filesChanged();
    expect(told, greaterThan(0));
    expect(store.exists('$hash.txt'), isTrue);
  });

  test('PageAttachments opens an embedded file from a temporary copy with its name', () async {
    final openedFiles = <File>[];
    final store = PageAttachments(
      pageFolder: pages,
      pageId: 'p',
      storage: () => AttachmentStorage.folder,
      cacheDirectory: Directory('${root.path}/cache'),
      opener: (f) async => openedFiles.add(f),
      watch: false,
    );
    addTearDown(store.dispose);
    await store.open('Report.pdf', bytes: bytes);
    expect(openedFiles.single.path, endsWith('Report.pdf'));
    expect(openedFiles.single.readAsBytesSync(), bytes);
    await store.put(bytes, extension: 'txt');
    await store.open('a.txt', fileName: '$hash.txt');
    String norm(String p) => p.replaceAll(r'\', '/');
    expect(norm(openedFiles.last.path), norm(asset(pages, 'p').path));
  });

  group('Save a copy elsewhere and the attachments', () {
    late Directory dest;

    setUp(() async => dest = await Directory('${root.path}/Copies').create());

    test('a refused create of the chosen folder is "busy", and nothing is made (C2)', () async {
      final target = '${dest.path}/new';
      final nb = make(pick: () async => target);
      await nb.load();
      await attach(nb);
      final c = ScriptedCoordinator()..refuse = (w) => isOneWriteOn(w, dest.path);
      registerScripted(root, c);
      Object? e;
      try {
        await nb.saveCopyElsewhere();
      } on Object catch (x) {
        e = x;
      }
      expect(e, isA<NotebookException>());
      expect((e! as NotebookException).message, contains('the folder is busy. Try again.'));
      expect(Directory(target).existsSync(), isFalse);
    });

    // The attachments folder of the only copy made in [dest], or null.
    Directory? copiedAssets() {
      final d = dest.listSync().whereType<Directory>().where((d) => d.path.endsWith('.assets'));
      return d.isEmpty ? null : d.single;
    }

    test('the page\'s attachment files arrive, and the message is plain', () async {
      final nb = make(pick: () async => dest.path);
      await nb.load();
      final a = nb.currentId!;
      await attach(nb);
      final said = await nb.saveCopyElsewhere();
      expect(said, 'Saved a copy to ${dest.path}.');
      expect(File('${copiedAssets()!.path}/$hash.txt').readAsBytesSync(), bytes);
      expect(asset(pages, a).readAsBytesSync(), bytes, reason: 'the original is untouched');
    });

    test('a source folder that is not there is named, not skipped silently', () async {
      final nb = make(pick: () async => dest.path);
      await nb.load();
      final a = nb.currentId!;
      await attach(nb);
      assets(pages, a).deleteSync(recursive: true);
      final said = await nb.saveCopyElsewhere();
      expect(said, startsWith('Saved a copy to ${dest.path}, but '));
      expect(said, contains('$hash.txt'));
      expect(said, contains('not copied'));
    });

    test('a file only a recorded other version refers to, and that is missing, is named', () async {
      final nb = make(pick: () async => dest.path);
      await nb.load();
      final a = nb.currentId!;
      await attach(nb);
      // The other version's file never arrived: made through the store, then gone.
      final otherBytes = Uint8List.fromList(utf8.encode('the other device\'s file'));
      final otherHash = contentHash(otherBytes);
      final (data, size) = (await const FileModule().createFromFile(
        IncomingFile('b.txt', otherBytes),
        nb.attachments!,
      ))!;
      const codec = FileCodec();
      final theirs = commitBox(createBox(codec, Bounds(10, 10, size.width, size.height)), codec, data);
      File('${assets(pages, a).path}/$otherHash.txt').deleteSync();
      final c = nb.current!;
      final mine = c.page.nodes.whereType<BoxRecord>().single;
      c.applyExternal(
        c.page.replaceNode(
          mine.withConflict(BoxConflict.other(node: theirs.withId(mine.id).toRaw(), at: 5)),
        ),
      );
      await nb.flush();
      final said = await nb.saveCopyElsewhere();
      expect(said, startsWith('Saved a copy to ${dest.path}, but '));
      expect(said, contains('$otherHash.txt'));
      expect(said, contains('not copied'));
    });

    test('a different file already under the name is reported, and left as it is', () async {
      final nb = make(pick: () async => dest.path);
      await nb.load();
      final a = nb.currentId!;
      await attach(nb);
      // The recovery store holds another file under the same name.
      final other = File('${rec.path}/$a.assets/$hash.txt')..createSync(recursive: true);
      other.writeAsStringSync('something else');
      final said = await nb.saveCopyElsewhere();
      expect(said, contains('$hash.txt'));
      expect(said, contains('not copied'));
      expect(File('${copiedAssets()!.path}/$hash.txt').readAsBytesSync(), bytes);
      expect(other.readAsStringSync(), 'something else', reason: 'the source is untouched');
    });

    // The page's own folder holds a file under the hash name that fails its
    // hash, and the recovery store's folder holds the good one: the first copy
    // is damaged by the time the second arrives.
    Future<Notebook> pageWithDamagedFirst(List<int> damaged) async {
      final nb = make(pick: () async => dest.path);
      await nb.load();
      final a = nb.currentId!;
      await attach(nb);
      File('${rec.path}/$a.assets/$hash.txt')
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);
      asset(pages, a).writeAsBytesSync(damaged);
      return nb;
    }

    test('a damaged file at the copy\'s destination is kept aside and named, and the good one is used', () async {
      final damaged = List<int>.filled(bytes.length, 7);
      final nb = await pageWithDamagedFirst(damaged);
      final said = await nb.saveCopyElsewhere();
      final aside = damagedCopyName('$hash.txt', contentHash(damaged));
      expect(said, startsWith('Saved a copy to ${dest.path}, but '));
      expect(said, allOf(contains('damaged copy of "$hash.txt"'), contains('"$aside"')));
      expect(File('${copiedAssets()!.path}/$hash.txt').readAsBytesSync(), bytes);
      expect(File('${copiedAssets()!.path}/$aside').readAsBytesSync(), damaged);
    });

    test('a good copy whose publish is refused after the set-aside is not reported as used, though an earlier copy into the same target was verified', () async {
      final damaged = List<int>.filled(bytes.length, 7);
      final nb = await pageWithDamagedFirst(damaged);
      var calls = 0;
      attachmentBeforePublishHook = (target) async {
        if (!target.endsWith('$hash.txt') || !target.replaceAll(r'\', '/').contains('/Copies/')) return;
        // The first call is the page folder's own (damaged) file; the second is the good copy.
        if (++calls == 2) File(target).writeAsBytesSync([9, 9]);
      };
      addTearDown(() => attachmentBeforePublishHook = null);
      final said = await nb.saveCopyElsewhere();
      expect(calls, 2, reason: 'the hook fired for both copies');
      expect(said, allOf(contains('damaged copy of "$hash.txt"'), contains("the good copy wasn't put in its place")));
      expect(said, isNot(contains('was used')));
      // The good bytes are still in recovery, so that is named; the damaged
      // original's folder alone is not claimed to hold them.
      expect(said, contains('the recovery folder'));
      expect(said, isNot(contains("stays in the original's folder.")));
      expect(File('${copiedAssets()!.path}/$hash.txt').readAsBytesSync(), [9, 9], reason: 'what arrived is kept');
    });

    test('a destination file that is still changing during the copy is named, not reported as a plain success', () async {
      final damaged = List<int>.filled(bytes.length, 7);
      final nb = await pageWithDamagedFirst(damaged);
      var fired = false;
      attachmentAfterHashHook = (f) async {
        if (!f.path.endsWith('$hash.txt') || !f.path.replaceAll('\\', '/').contains('/Copies/')) return;
        fired = true;
        f.writeAsBytesSync([...damaged, 1]); // a sync client is still writing
      };
      addTearDown(() => attachmentAfterHashHook = null);
      final said = await nb.saveCopyElsewhere();
      expect(fired, isTrue);
      expect(said, startsWith('Saved a copy to ${dest.path}, but '));
      expect(said, allOf(contains('"$hash.txt"'), contains('still changing')));
      expect(File('${copiedAssets()!.path}/$hash.txt').readAsBytesSync(), [...damaged, 1], reason: 'left alone');
    });

    test('a page whose folder went away while it was open still reports its files', () async {
      final nb = make(pick: () async => dest.path);
      await nb.load();
      await nb.addStandaloneFolder(extra.path);
      final a = await nb.createPage(folderPath: extra.path);
      await nb.open(a);
      await attach(nb);
      extra.deleteSync(recursive: true);
      await nb.checkFolders();
      expect(nb.current!.readOnly, isTrue, reason: 'the page waits for its folder');
      final said = await nb.saveCopyElsewhere();
      expect(said, startsWith('Saved a copy to ${dest.path}, but '));
      expect(said, contains('$hash.txt'));
    });

    test('a leftover temporary file that could not be put back is reported', () async {
      final nb = make(pick: () async => dest.path);
      await nb.load();
      final a = nb.currentId!;
      await attach(nb);
      File('${assets(pages, a).path}/notes.1-1.tmp').writeAsStringSync('half a file');
      final said = await nb.saveCopyElsewhere();
      expect(said, contains('leftover temporary files'));
      expect(said, contains('notes.1-1.tmp'));
      expect(File('${copiedAssets()!.path}/$hash.txt').readAsBytesSync(), bytes);
    });

    test('with the page folder gone and a box type that cannot be asked, it says so', () async {
      final nb = make(pick: () async => dest.path);
      await nb.load();
      await nb.addStandaloneFolder(extra.path);
      final a = await nb.createPage(folderPath: extra.path);
      await nb.open(a);
      await attach(nb);
      await nb.setBoxType(a, FileCodec.id, false);
      extra.deleteSync(recursive: true);
      await nb.checkFolders();
      final said = await nb.saveCopyElsewhere();
      expect(said, startsWith('Saved a copy to ${dest.path}, but '));
      expect(said, contains("attachments folder wasn't available"));
      expect(said, contains('1 box is'));
    });

    // Records [other] as the other version of the open page's only box.
    void recordVersion(Notebook nb, RawJson other) {
      final c = nb.current!;
      final mine = c.page.nodes.whereType<BoxRecord>().single;
      c.applyExternal(c.page.replaceNode(mine.withConflict(BoxConflict.other(node: other, at: 5))));
    }

    // A file box's record, as another device's version of box [id].
    Future<RawJson> otherFileVersion(Notebook nb, String id) async {
      final (data, size) = (await const FileModule().createFromFile(
        IncomingFile('b.txt', Uint8List.fromList(utf8.encode('other'))),
        nb.attachments!,
      ))!;
      const codec = FileCodec();
      return commitBox(createBox(codec, Bounds(10, 10, size.width, size.height)), codec, data).withId(id).toRaw();
    }

    test('a switched-off type in the live box and in its other version counts the box once', () async {
      final nb = make(pick: () async => dest.path);
      await nb.load();
      await nb.addStandaloneFolder(extra.path);
      final a = await nb.createPage(folderPath: extra.path);
      await nb.open(a);
      await attach(nb);
      final id = nb.current!.page.nodes.whereType<BoxRecord>().single.id;
      recordVersion(nb, await otherFileVersion(nb, id));
      await nb.setBoxType(a, FileCodec.id, false);
      extra.deleteSync(recursive: true);
      await nb.checkFolders();
      final said = await nb.saveCopyElsewhere();
      expect(said, contains("attachments folder wasn't available"));
      expect(said, contains('1 box is'));
    });

    // A drawing box (which can be asked) whose other version can't be: the
    // folder is gone, so only the wording can say it wasn't checked.
    Future<String> savedWithUnaskableVersion({required bool malformed}) async {
      final nb = make(pick: () async => dest.path);
      await nb.load();
      await nb.addStandaloneFolder(extra.path);
      final a = await nb.createPage(folderPath: extra.path);
      await nb.open(a);
      nb.current!.insertBox(
        BoxRecord.create(
          id: 'draw1',
          typeId: 'noted.drawing',
          dataVersion: 1,
          bounds: const Bounds(10, 10, 100, 100),
          data: RawJson.encode(const <String, Object?>{}),
          snapshotText: '',
          rev: 'r',
        ),
      );
      recordVersion(nb, malformed ? RawJson.trusted('{"x":1}') : await otherFileVersion(nb, 'draw1'));
      if (!malformed) await nb.setBoxType(a, FileCodec.id, false);
      await nb.flush();
      extra.deleteSync(recursive: true);
      await nb.checkFolders();
      return nb.saveCopyElsewhere();
    }

    test('an other version of a switched-off type is counted as not checked', () async {
      final said = await savedWithUnaskableVersion(malformed: false);
      expect(said, contains("attachments folder wasn't available"));
      expect(said, contains('1 box is'));
    });

    test('a malformed other version is counted as not checked', () async {
      final said = await savedWithUnaskableVersion(malformed: true);
      expect(said, contains("attachments folder wasn't available"));
      expect(said, contains('1 box is'));
    });

    test('a recorded version that itself records a version with a missing file names that file', () async {
      final nb = make(pick: () async => dest.path);
      await nb.load();
      final a = nb.currentId!;
      await attach(nb);
      final id = nb.current!.page.nodes.whereType<BoxRecord>().single.id;
      // The inner version's file never arrived: made through the store, then gone.
      final innerBytes = Uint8List.fromList(utf8.encode('the inner version\'s file'));
      final innerHash = contentHash(innerBytes);
      final (data, size) = (await const FileModule().createFromFile(
        IncomingFile('c.txt', innerBytes),
        nb.attachments!,
      ))!;
      const codec = FileCodec();
      final inner = commitBox(createBox(codec, Bounds(10, 10, size.width, size.height)), codec, data).withId(id);
      File('${assets(pages, a).path}/$innerHash.txt').deleteSync();
      // The outer version's own file is present; it records the inner one.
      final outer = BoxRecord.tryRead(RawObject.parse((await otherFileVersion(nb, id)).text), await otherFileVersion(nb, id))!
          .withConflict(BoxConflict.other(node: inner.toRaw(), at: 6));
      recordVersion(nb, outer.toRaw());
      await nb.flush();
      final said = await nb.saveCopyElsewhere();
      expect(said, startsWith('Saved a copy to ${dest.path}, but '));
      expect(said, contains('$innerHash.txt'));
      expect(said, contains('not copied'));
    });

    test('a box with an unreadable recorded conflict entry is counted as not checked', () async {
      final nb = make(pick: () async => dest.path);
      await nb.load();
      await nb.addStandaloneFolder(extra.path);
      final a = await nb.createPage(folderPath: extra.path);
      await nb.open(a);
      await attach(nb);
      // An entry a newer format wrote: the `conflicts` getter does not return it.
      final c = nb.current!;
      final mine = c.page.nodes.whereType<BoxRecord>().single;
      final text = mine.toRaw().text.replaceFirst('"noted":{', '"noted":{"conflicts":[{"future":true}],');
      final box = BoxRecord.tryRead(RawObject.parse(text), RawJson.trusted(text))!;
      expect(box.hasRecordedConflicts, isTrue);
      c.applyExternal(c.page.replaceNode(box));
      await nb.flush();
      extra.deleteSync(recursive: true);
      await nb.checkFolders();
      final said = await nb.saveCopyElsewhere();
      expect(said, contains("attachments folder wasn't available"));
      expect(said, contains('1 box is'));
    });

    // A page in a folder that is then gone, holding an attached file box.
    Future<Notebook> fileBoxWithFolderGone() async {
      final nb = make(pick: () async => dest.path);
      await nb.load();
      await nb.addStandaloneFolder(extra.path);
      final a = await nb.createPage(folderPath: extra.path);
      await nb.open(a);
      await attach(nb);
      return nb;
    }

    // Replaces the open page's only box by [box], then removes the folder.
    Future<String> savedWith(Notebook nb, BoxRecord box) async {
      final c = nb.current!;
      c.applyExternal(c.page.replaceNode(box));
      await nb.flush();
      extra.deleteSync(recursive: true);
      await nb.checkFolders();
      return nb.saveCopyElsewhere();
    }

    BoxRecord withConflictsField(BoxRecord mine, String field) {
      final text = mine.toRaw().text.replaceFirst('"noted":{', '"noted":{"conflicts":$field,');
      return BoxRecord.tryRead(RawObject.parse(text), RawJson.trusted(text))!;
    }

    test('a box with a nested version that cannot be asked and an unreadable entry counts once', () async {
      final nb = await fileBoxWithFolderGone();
      final mine = nb.current!.page.nodes.whereType<BoxRecord>().single;
      final drawing = BoxRecord.create(
        id: mine.id,
        typeId: 'noted.drawing',
        dataVersion: 1,
        bounds: const Bounds(10, 10, 100, 100),
        data: RawJson.encode(const <String, Object?>{}),
        snapshotText: '',
        rev: 'r',
      );
      final entry = BoxConflict.other(node: drawing.toRaw(), at: 5).raw.text;
      final said = await savedWith(nb, withConflictsField(mine, '[$entry,{"future":true}]'));
      expect(said, contains("attachments folder wasn't available"));
      expect(said, contains('1 box is'));
    });

    test('a conflicts field that is not an array counts the box as not checked', () async {
      final nb = await fileBoxWithFolderGone();
      final mine = nb.current!.page.nodes.whereType<BoxRecord>().single;
      final said = await savedWith(nb, withConflictsField(mine, '{}'));
      expect(said, contains("attachments folder wasn't available"));
      expect(said, contains('1 box is'));
    });

    test('a chain of recorded versions deeper than the cap counts the box as not checked', () async {
      final nb = await fileBoxWithFolderGone();
      final mine = nb.current!.page.nodes.whereType<BoxRecord>().single;
      final base = await otherFileVersion(nb, mine.id);
      final baseBox = BoxRecord.tryRead(RawObject.parse(base.text), base)!;
      // Each level wraps the one before it once (the text grows linearly).
      var raw = base;
      for (var i = 0; i < 70; i++) {
        raw = baseBox.withConflict(BoxConflict.other(node: raw, at: 5)).toRaw();
      }
      final said = await savedWith(nb, mine.withConflict(BoxConflict.other(node: raw, at: 5)));
      expect(said, contains("attachments folder wasn't available"));
      expect(said, contains('1 box is'));
    });

    test('a switched-off box type with no attachments folder at all is not a warning', () async {
      final nb = make(pick: () async => dest.path);
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(
        BoxRecord.create(
          id: 'draw1',
          typeId: 'noted.drawing',
          dataVersion: 1,
          bounds: const Bounds(10, 10, 100, 100),
          data: RawJson.encode(const <String, Object?>{}),
          snapshotText: '',
          rev: 'r',
        ),
      );
      await nb.setBoxType(a, 'noted.drawing', false);
      await nb.flush();
      expect(assets(pages, a).existsSync(), isFalse);
      expect(await nb.saveCopyElsewhere(), 'Saved a copy to ${dest.path}.');
    });

    test('the page folder gone but a recovery attachments folder present still gets the note', () async {
      final nb = make(pick: () async => dest.path);
      await nb.load();
      await nb.addStandaloneFolder(extra.path);
      final a = await nb.createPage(folderPath: extra.path);
      await nb.open(a);
      await attach(nb);
      await nb.setBoxType(a, FileCodec.id, false);
      File('${rec.path}/$a.assets/$hash.txt')
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);
      extra.deleteSync(recursive: true);
      await nb.checkFolders();
      final said = await nb.saveCopyElsewhere();
      expect(said, contains("attachments folder wasn't available"));
    });
  });
}
