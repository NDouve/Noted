// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What runs without a user's action on a drive that doesn't answer (0316, C-4):
// it makes no call that blocks there, takes nothing for missing, stray or
// expired, and does its work at a later check. The silent drive is a question that
// doesn't complete; its folders work, so a call that wasn't asked for is counted.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/notebook.dart';
import 'package:noted/src/page_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/counting_io.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';

void main() {
  const limit = Duration(milliseconds: 60);
  final bytes = [1, 2, 3];
  final name = attachmentFileName(ContentIdentity.ofBytes(bytes).sha256, 'txt');
  late Directory root;
  late String pages; // the default folder
  late String drive; // falls silent
  late String work; // a binder on it
  late IoLog io;
  Completer<void>? hang; // the drive is silent until it completes

  Future<void>? hangs(String p) =>
      pathKey(p).startsWith(pathKey(drive)) ? hang?.future : null;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_drive_sweep');
    pages = (await Directory('${root.path}/pages').create()).path;
    drive = '${root.path}/drive';
    work = (await Directory('$drive/Work').create(recursive: true)).path;
    hang = null;
    io = IoLog()
      ..hangs = hangs
      ..countStamps();
    Notebook.strayQuiet = Duration.zero;
  });

  tearDown(() async {
    Notebook.strayQuiet = const Duration(seconds: 30);
    io.stopCountingStamps();
    if (hang case final h? when !h.isCompleted) h.complete();
    for (final nb in notebooksIn(root)) {
      nb.dispose();
    }
    await deleteTestFolder(root);
  });

  void fallSilent() {
    hang = Completer();
    io.blocking.clear();
  }

  // The drive falls silent within the next folder check, once the check has found
  // the binder's folder there.
  void fallSilentInTheCheck() {
    io.clear();
    io.blocking.clear();
    io.hangs = (p) {
      if (hang == null &&
          io.ops.any((o) => o.kind == 'exists' && samePath(o.path, work))) {
        io.hangs = hangs;
        hang = Completer();
      }
      return hangs(p);
    };
  }

  // Completes once the notebook has heard it.
  Future<void> answer(Notebook nb) async {
    final h = hang!;
    hang = null;
    h.complete();
    await realIoUntil(
      () => ![drive, work, '$drive/Gone'].any(nb.driveGateForTest.isSilent),
      'the answer',
    );
  }

  // The binder on the drive with a closed page `top`; the page `own` in the default
  // folder is open.
  Future<({Notebook nb, String own, String top, List<String> notices})> world({
    bool watch = false,
    List<String>? downloads,
  }) async {
    final nb = Notebook(
      PageStore(Directory(pages)),
      buildModules(),
      saveDelay: const Duration(hours: 1),
      bindersFile: File('${root.path}/app/binders.json'),
      recoveryDirectory: Directory('${root.path}/app/recovery'),
      folderCheckInterval: Duration.zero,
      watchFiles: watch,
    );
    if (downloads != null) {
      nb.askDownload = (path) async {
        downloads.add(path);
        return null;
      };
    }
    nb.driveGateForTest.limit = limit;
    final notices = <String>[];
    nb.attachmentNotices.listen(notices.add);
    await nb.load();
    final own = nb.currentId!;
    await nb.addBinder(work);
    final top = await nb.createPage(binderPath: work);
    await nb.open(own);
    await nb.flush();
    await settleNotebooks(notebooks: [nb]);
    return (nb: nb, own: own, top: top, notices: notices);
  }

  void on(String name, Future<void> Function() body) =>
      test(name, () => countingIo(io, body));

  File put(String folder) => File('$folder/$name')
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(bytes);

  String aside(String id) =>
      '${root.path}/app/deleted-attachments/x/${assetsFolderName(id)}';

  void expectNoCall() => expect(io.blockingIn(drive), isEmpty);

  // Two folder checks after the drive answered, for what waits for a second look.
  Future<void> twoChecks(Notebook nb) async {
    for (var i = 0; i < 2; i++) {
      await nb.folderTickForTest();
    }
  }

  group('an attachments folder that lies in another place than its page', () {
    for (final onDrive in [true, false]) {
      on(
        '${onDrive ? 'on' : 'whose page is on'} a silent drive: stays, unreported, and moves once it answers',
        () async {
          final w = await world();
          final id = onDrive ? w.own : w.top;
          final stray = put(
            '${onDrive ? work : pages}/${assetsFolderName(id)}',
          );
          await w.nb.folderTickForTest(); // seen once
          await settleNotebooks(notebooks: [w.nb]); // the inbox's own read
          expect(stray.existsSync(), isTrue, reason: 'set-up');
          fallSilentInTheCheck();
          await w.nb.folderTickForTest();
          expect(hang, isNotNull, reason: 'the drive was asked');
          expectNoCall();
          expect(stray.existsSync(), isTrue);
          expect(w.notices, isEmpty);
          await answer(w.nb);
          await twoChecks(w.nb);
          expect(stray.existsSync(), isFalse);
          expect(
            File('${onDrive ? pages : work}/${assetsFolderName(id)}/$name')
                .existsSync(),
            isTrue,
          );
        },
      );
    }
  });

  on('a page written again on a silent drive while its delete can be undone: its files go beside it once it answers', () async {
    final w = await world();
    final path = '$work/${w.top}.canvas';
    final page = readPage(File(path).readAsStringSync());
    final file = put('$work/${assetsFolderName(w.top)}');
    await w.nb.delete(w.top);
    expect(file.existsSync(), isFalse, reason: 'set-up');
    File(path).writeAsStringSync(
      writePage(
        page.insertNode(
          BoxRecord.create(
            id: newId(),
            typeId: 'test.box',
            dataVersion: 1,
            snapshotText: '',
            rev: newId(),
            bounds: const Bounds(40, 0, 100, 50),
            data: RawJson.encode({'file': name}),
          ),
        ),
      ),
    );
    fallSilentInTheCheck();
    await w.nb.folderTickForTest();
    expect(hang, isNotNull, reason: 'the drive was asked');
    expectNoCall();
    expect(file.existsSync(), isFalse);
    await answer(w.nb);
    await twoChecks(w.nb);
    expect(file.readAsBytesSync(), bytes);
  });

  on('files a delete set aside, whose page is on a silent drive: they go back once it answers', () async {
    final w = await world();
    final kept = put(aside(w.top));
    fallSilentInTheCheck();
    await w.nb.folderTickForTest();
    expect(hang, isNotNull, reason: 'the drive was asked');
    expectNoCall();
    expect(kept.existsSync(), isTrue);
    expect(w.notices, isEmpty);
    await answer(w.nb);
    await twoChecks(w.nb);
    expect(File('$work/${assetsFolderName(w.top)}/$name').existsSync(), isTrue);
    expect(kept.existsSync(), isFalse);
  });

  on('the files of a deleted page stay while another place is silent, however often it is tried, and go once it answers', () async {
    final w = await world();
    final id = await w.nb.createPage();
    await w.nb.open(w.own);
    await settleNotebooks(notebooks: [w.nb]);
    put('$pages/${assetsFolderName(id)}');
    final deleted = await w.nb.delete(id);
    List<File> kept() =>
        Directory('${root.path}/app/deleted-attachments')
            .listSync(recursive: true)
            .whereType<File>()
            .toList();
    expect(kept(), hasLength(1), reason: 'set-up');
    fallSilent();
    w.nb.discardDeleted(deleted);
    await settleNotebooks(notebooks: [w.nb]);
    for (var i = 0; i < 4; i++) {
      await w.nb.checkFile('$pages/${w.own}.canvas');
      await settleNotebooks(notebooks: [w.nb]);
    }
    expectNoCall();
    expect(kept(), hasLength(1));
    await answer(w.nb);
    await w.nb.folderTickForTest();
    await realIoUntil(() => kept().isEmpty, 'the files to go');
  });

  on(
    'kept edits of a folder that is not listed, on a silent drive: they stay',
    () async {
      final w = await world();
      final base = readPage(File('$work/${w.top}.canvas').readAsStringSync());
      final edited = base.withMeta(base.meta.withTitle('Edited'));
      final rec = w.nb.recoveryStoreForTest!;
      for (final folder in ['$drive/Gone', work]) {
        await rec.write(
          folder: folder,
          page: edited,
          baseText: writePage(base),
          time: DateTime.utc(2026),
          freshSlot: true,
        );
      }
      fallSilent();
      await w.nb.recoverNowForTest();
      expectNoCall();
      expect(rec.indexEntries, hasLength(2));
    },
  );

  group('the files of the open page, on a silent drive', () {
    on(
      'are still syncing, not missing, and are there again once it answers',
      () async {
        final w = await world();
        final file = put('$work/${assetsFolderName(w.top)}');
        await w.nb.open(w.top);
        final store = w.nb.attachments!;
        fallSilent();
        final size = bytes.length;
        for (final look in [
          () => store.verify(name, size: size),
          () => store.readVerified(name, size: size),
        ]) {
          expect((await look()).state, AttachmentState.syncing);
        }
        expect(await store.read(name), isNull);
        expect(store.exists(name), isTrue);
        expectNoCall();
        expect(w.notices, isEmpty);
        var changed = 0;
        store.changes.addListener(() => changed++);
        await answer(w.nb);
        await realIoUntil(() => changed > 0, 'the boxes to be told');
        expect(
          (await store.verify(name, size: size)).state,
          AttachmentState.ok,
        );
        expect(file.existsSync(), isTrue);
      },
    );

    Future<StoredAttachment> give(AttachmentStore store) => store.put(
      Uint8List.fromList(bytes),
      extension: 'txt',
      storage: AttachmentStorage.folder,
    );
    File keptFor(String id) =>
        File('${root.path}/app/recovery/${assetsFolderName(id)}/$name');

    for (final damaged in [false, true]) {
      on(
        'a new one is kept in recovery, shown, and put beside the page once it '
        'answers${damaged ? ', where a damaged file with its name stays too' : ''}',
        () async {
          final w = await world();
          final folder = '$work/${assetsFolderName(w.top)}';
          final file = File('$folder/$name');
          if (damaged) {
            file.parent.createSync();
            file.writeAsStringSync('other');
          }
          await w.nb.open(w.top);
          final store = w.nb.attachments!;
          fallSilent();
          await give(store);
          expect(keptFor(w.top).readAsBytesSync(), bytes);
          final shown = await store.verify(name, size: bytes.length);
          expect(shown.state, AttachmentState.ok);
          expectNoCall();
          await answer(w.nb);
          // Neither a save nor a folder check is needed for it.
          await realIoUntil(
            () => !keptFor(w.top).existsSync(),
            'the kept file to land',
          );
          expect(file.readAsBytesSync(), bytes);
          expect(
            [
              for (final f in Directory(folder).listSync().whereType<File>())
                f.readAsStringSync(),
            ].where((text) => text == 'other'),
            hasLength(damaged ? 1 : 0),
          );
        },
      );
    }

    test(
      'a new one is refused with nothing written when it may only go beside the '
      'page, there is no recovery, or the page was closed or held meanwhile',
      () async {
        for (final why in [
          'page folder only',
          'no recovery',
          'closed',
          'held',
        ]) {
          final recovery = Directory('${root.path}/kept $why');
          var held = false;
          late final PageAttachments store;
          store = PageAttachments(
            pageFolder: Directory(work),
            pageId: 'abcdefabcdefabcd',
            storage: () => AttachmentStorage.folder,
            cacheDirectory: Directory('${root.path}/cache'),
            recoveryDirectory: why == 'no recovery' ? null : recovery,
            watch: false,
            readOnlyNow: () => held,
            driveAnswers: () async {
              if (why == 'closed') store.dispose();
              held = why == 'held';
              return false;
            },
          );
          await expectLater(
            why == 'page folder only'
                ? store.putInPageFolder(
                    Uint8List.fromList(bytes),
                    extension: 'txt',
                  )
                : give(store),
            throwsA(isA<FileSystemException>()),
            reason: why,
          );
          expect(recovery.existsSync(), isFalse, reason: why);
          expect(Directory(work).listSync(), isEmpty, reason: why);
          if (why != 'closed') store.dispose();
        }
      },
    );

    on('are scanned, asked for and watched only once it answers', () async {
      final downloads = <String>[];
      final w = await world(watch: true, downloads: downloads);
      await w.nb.open(w.top);
      final store = w.nb.attachments!;
      await store.scanIdle;
      final folder = '$work/${assetsFolderName(w.top)}';
      fallSilent();
      await w.nb.driveGateForTest.answers(work);
      // The stub of a file that isn't downloaded.
      await Directory(folder).create();
      await File('$folder/.$name.icloud').writeAsBytes(const []);
      io.blocking.clear();
      store.filesChanged();
      expect(store.download(name), AttachmentDownload.onDevice);
      await store.scanIdle;
      expectNoCall();
      expect(downloads, isEmpty);
      await answer(w.nb);
      await realIoUntil(() => downloads.isNotEmpty, 'the file to be asked for');
      expect(store.download(name), AttachmentDownload.downloading);
      await realIoUntil(
        () => io.watched.any((p) => samePath(p, folder)),
        'the folder to be watched',
      );
    });
  });

  group('a move on a silent drive is refused before anything is touched', () {
    Matcher refused(String words) => throwsA(
      isA<NotebookException>().having((e) => e.message, 'words', words),
    );
    const notMoved =
        "This page couldn't be moved now, so nothing was moved. Try again in a moment.";

    for (final away in [true, false]) {
      on('a page ${away ? 'from' : 'to'} it', () async {
        final w = await world();
        final id = away ? w.top : w.own;
        final from = File('${away ? work : pages}/$id.canvas');
        final to = File('${away ? pages : work}/$id.canvas');
        Future<void> go() =>
            w.nb.moveToLocation(id, binderPath: away ? null : work);
        fallSilent();
        await expectLater(go(), refused(notMoved));
        expectNoCall();
        expect(w.nb.currentId, w.own);
        await answer(w.nb);
        await settleNotebooks(notebooks: [w.nb]);
        expect(from.existsSync(), isTrue, reason: 'not moved later either');
        expect(to.existsSync(), isFalse);
        await go();
        expect(from.existsSync(), isFalse);
        expect(to.existsSync(), isTrue);
      });
    }

    on(
      'a page to a folder that is not in the list yet: it is not listed',
      () async {
        final w = await world();
        final other = (await Directory('$drive/Other').create()).path;
        fallSilent();
        await expectLater(w.nb.moveToFolder(w.own, other), refused(notMoved));
        expectNoCall();
        expect(
          w.nb.standaloneFolders.where((f) => samePath(f.path, other)),
          isEmpty,
        );
      },
    );

    // The binder's page `top` is to go under a page P of the default folder; [meanwhile]
    // changes that while the drive is asked.
    Future<void> changedMeanwhile(
      Future<void> Function(Notebook nb, String top, String parent) meanwhile,
      String words,
    ) async {
      final w = await world();
      final parent = await w.nb.createPage();
      await w.nb.open(w.own);
      await settleNotebooks(notebooks: [w.nb]);
      w.nb.driveGateForTest.limit = const Duration(seconds: 30);
      fallSilent();
      final move = expectLater(
        w.nb.move(w.top, parentId: parent),
        refused(words),
      );
      await meanwhile(w.nb, w.top, parent);
      await answer(w.nb);
      await move;
      expect(File('$work/${w.top}.canvas').existsSync(), isTrue);
      expect(File('$pages/${w.top}.canvas').existsSync(), isFalse);
      expect(w.nb.binderOfPage(w.top), isPath(work));
    }

    const parentGone =
        'The page it was to go under was moved or deleted, so nothing was moved.';

    on(
      'a page whose new parent is deleted meanwhile',
      () =>
          changedMeanwhile((nb, top, parent) => nb.delete(parent), parentGone),
    );

    on('a page whose new parent is moved meanwhile', () async {
      final other = (await Directory('${root.path}/Other').create()).path;
      await changedMeanwhile((nb, top, parent) async {
        await nb.addBinder(other);
        await nb.moveToLocation(parent, binderPath: other);
      }, parentGone);
    });

    on('a page whose new parent is under it by then', () async {
      final w = await world();
      final far = (await Directory('$drive/Far').create()).path;
      // P is stored on the drive, under Q of the default folder.
      final q = await w.nb.createPage();
      await w.nb.open(w.own);
      await settleNotebooks(notebooks: [w.nb]);
      const p = 'abcdefabcdefabcd';
      final text = File('$pages/$q.canvas').readAsStringSync();
      final page = readPage(text.replaceAll(q, p));
      await File('$far/$p.canvas').writeAsString(
        writePage(
          page.withMeta(page.meta.withPlacement(parentId: q, order: 0)),
        ),
      );
      await w.nb.addStandaloneFolder(far);
      expect(w.nb.treeOfPage(p).parentIdOf(p), q, reason: 'set-up');
      w.nb.driveGateForTest.limit = const Duration(seconds: 30);
      fallSilent();
      final move = expectLater(
        w.nb.move(w.own, parentId: p),
        refused(
          'The page it was to go under is now one of its own subpages, so nothing was moved.',
        ),
      );
      expect(await w.nb.move(q, parentId: w.own), isTrue);
      await answer(w.nb);
      await move;
      expect(File('$pages/${w.own}.canvas').existsSync(), isTrue);
      expect(File('$far/${w.own}.canvas').existsSync(), isFalse);
    });

    on('a page that is itself moved meanwhile: it stays there', () async {
      final w = await world();
      final other = (await Directory('${root.path}/Other').create()).path;
      await w.nb.addBinder(other);
      await settleNotebooks(notebooks: [w.nb]);
      w.nb.driveGateForTest.limit = const Duration(seconds: 30);
      fallSilent();
      final move = expectLater(
        w.nb.moveToLocation(w.own, binderPath: work),
        refused('That page is not available, so nothing was moved.'),
      );
      await w.nb.moveToLocation(w.own, binderPath: other);
      await answer(w.nb);
      await move;
      expect(File('$other/${w.own}.canvas').existsSync(), isTrue);
      expect(File('$work/${w.own}.canvas').existsSync(), isFalse);
    });

    on('a page deleted before its new folder is listed', () async {
      final w = await world();
      final other = (await Directory('$drive/Other').create()).path;
      final page = await w.nb.createPage();
      await w.nb.open(w.own);
      await settleNotebooks(notebooks: [w.nb]);
      w.nb.driveGateForTest.limit = const Duration(seconds: 30);
      fallSilent();
      final move = expectLater(
        w.nb.moveToFolder(page, other),
        refused('That page is not available, so nothing was moved.'),
      );
      await w.nb.delete(page);
      await answer(w.nb);
      await move;
      expect(
        w.nb.standaloneFolders.where((f) => samePath(f.path, other)),
        isEmpty,
      );
    });

    on('a page, when the drive falls silent after the first answer', () async {
      final w = await world();
      final gate = w.nb.driveGateForTest, question = gate.question;
      var asked = 0;
      gate.question = (folder) async {
        if (samePath(folder, work) && ++asked == 2) fallSilent();
        return question(folder);
      };
      await expectLater(w.nb.moveToLocation(w.top), refused(notMoved));
      expect(asked, 2);
      expectNoCall();
      await answer(w.nb);
      await settleNotebooks(notebooks: [w.nb]);
      expect(File('$work/${w.top}.canvas').existsSync(), isTrue);
      expect(File('$pages/${w.top}.canvas').existsSync(), isFalse);
    });

    on('a page whose new parent is deleted at the second question', () async {
      final w = await world();
      final parent = await w.nb.createPage();
      await w.nb.open(w.own);
      await settleNotebooks(notebooks: [w.nb]);
      final gate = w.nb.driveGateForTest..limit = const Duration(seconds: 30);
      final question = gate.question;
      var asked = 0;
      gate.question = (folder) async {
        if (samePath(folder, work) && ++asked == 2) await w.nb.delete(parent);
        return question(folder);
      };
      await expectLater(
        w.nb.move(w.top, parentId: parent),
        refused(parentGone),
      );
      expect(asked, greaterThan(1));
      expect(File('$work/${w.top}.canvas').existsSync(), isTrue);
      expect(File('$pages/${w.top}.canvas').existsSync(), isFalse);
    });

    on('a page deleted while its new folder is being listed', () async {
      final w = await world();
      final other = (await Directory('$drive/Other').create()).path;
      final page = await w.nb.createPage();
      await w.nb.open(w.top);
      await settleNotebooks(notebooks: [w.nb]);
      w.nb.driveGateForTest.limit = const Duration(seconds: 30);
      // The listing waits for the save of the open page, in another folder.
      final saved = Completer<void>();
      var waits = false;
      io.hangs = (p) {
        if (!p.contains('${w.top}.canvas')) return null;
        waits = true;
        return saved.future;
      };
      w.nb.rename(w.top, 'Typed').ignore();
      final move = expectLater(
        w.nb.moveToFolder(page, other),
        refused('That page is not available, so nothing was moved.'),
      );
      await realIoUntil(() => waits, 'the save');
      await w.nb.delete(page);
      saved.complete();
      await move;
      expect(
        w.nb.standaloneFolders.any((f) => samePath(f.path, other)),
        isTrue,
      );
      expect(File('$other/$page.canvas').existsSync(), isFalse);
    });

    on('the originals a copy left there: they are kept', () async {
      final w = await world();
      Notebook.forceCopyMoveForTest = true;
      addTearDown(() => Notebook.forceCopyMoveForTest = false);
      late CopiedMove move;
      try {
        await w.nb.moveToLocation(w.top);
      } on OriginalsKeptException catch (e) {
        move = e.move;
      }
      final original = File('$work/${w.top}.canvas');
      expect(original.existsSync(), isTrue, reason: 'set-up');
      fallSilent();
      await expectLater(
        w.nb.deleteOriginals(move),
        refused("The originals were kept. The drive isn't responding."),
      );
      expectNoCall();
      await answer(w.nb);
      expect(original.existsSync(), isTrue);
      await w.nb.deleteOriginals(move);
      expect(original.existsSync(), isFalse);
    });
  });

  group('an unfinished save on a silent drive', () {
    // One of `top` with a title of its own, listed.
    Future<File> unfinished(Notebook nb, String top) async {
      final page = readPage(File('$work/$top.canvas').readAsStringSync());
      final temp = File('$work/$top.canvas.1700000000000000-1.tmp')
        ..writeAsStringSync(
          writePage(page.withMeta(page.meta.withTitle('Unfinished'))),
        );
      await nb.removeBinder(work);
      await nb.addBinder(work);
      await settleNotebooks(notebooks: [nb]);
      expect(nb.unfinishedSaves, hasLength(1), reason: 'set-up');
      return temp;
    }

    on('stays listed, and is looked at again once it answers', () async {
      final w = await world();
      final temp = await unfinished(w.nb, w.top);
      // The page holds it now.
      File('$work/${w.top}.canvas').writeAsStringSync(temp.readAsStringSync());
      fallSilent();
      await w.nb.recoverNowForTest();
      await settleNotebooks(notebooks: [w.nb]);
      expectNoCall();
      expect(w.nb.unfinishedSaves, hasLength(1));
      await answer(w.nb);
      await w.nb.folderTickForTest();
      await realIoUntil(() => w.nb.unfinishedSaves.isEmpty, 'the look');
      expect(temp.existsSync(), isFalse);
    });

    on('is not kept or deleted: it says that it can\'t be read now', () async {
      final w = await world();
      final temp = await unfinished(w.nb, w.top);
      fallSilent();
      await expectLater(
        w.nb.keepUnfinishedSave(temp.path),
        throwsA(
          isA<NotebookException>().having(
            (e) => e.message,
            'message',
            contains("can't be read now"),
          ),
        ),
      );
      expectNoCall();
      expect(temp.existsSync(), isTrue);
      expect(w.nb.unfinishedSaves, hasLength(1));
    });

    on(
      'set aside by another one: a scan elsewhere makes no call there',
      () async {
        final w = await world();
        final later = DateTime.now().microsecondsSinceEpoch;
        final set = File('$work/${w.top}.canvas.$later-1.tmp.x.cas-old')
          ..writeAsStringSync('x');
        await w.nb.removeBinder(work);
        await w.nb.addBinder(work);
        await settleNotebooks(notebooks: [w.nb]);
        List<String> listed() => [
          for (final u in w.nb.binders.first.unreadable) u.path,
        ];
        expect(listed(), hasLength(1), reason: 'set-up');
        set.deleteSync();
        final other = await Directory('${root.path}/Other').create();
        fallSilent();
        await w.nb.addBinder(other.path);
        await settleNotebooks(notebooks: [w.nb]);
        expectNoCall();
        expect(listed(), hasLength(1));
      },
    );
  });
}
