// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// R-1 v5: failed saves never lose edits (runs/designs/2026-11-05-r1-v5.md).

import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_lock.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessAbi, debugResetDataless;

import 'support/settle_saves.dart';
import 'support/notebook_folder.dart';
import 'support/page_reads.dart';
import 'support/same_path.dart';
import 'support/io_trace.dart' show IoRules, TracingIoOverrides, ioRules;
import 'support/real_io.dart';
import 'support/trouble_world.dart';
import 'support/user_move.dart';

void main() {
  late TroubleWorld w;

  setUp(() async {
    w = TroubleWorld();
    await w.init();
  });

  tearDown(() => w.dispose());

  group('a save fails with the folder present (states 2 and 4)', () {
    test('the page stays editable, the bar says why, and one entry holds the editor text and the file as base', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      final before = w.pageFile(id).readAsStringSync();
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      expect(nb.trouble.kind, TroubleKind.failing);
      expect(nb.trouble.reason, 'Access is denied');
      expect(nb.current!.readOnly, isFalse);
      expect(nb.currentId, id);
      final entries = (await nb.pendingRecovery()).entries;
      expect(entries, hasLength(1));
      expect(entries.single.pageText, writePage(nb.current!.page));
      expect(entries.single.baseText, before);
      expect(
        w.pageFile(id).readAsStringSync(),
        before,
        reason: 'the file was not touched',
      );
    });

    test(
      'Retry lands the save, clears the bar and retires the entry (T)',
      () async {
        final nb = w.make();
        final id = await w.editedPage(nb);
        final store = w.storeFor(w.pages)..failWith = accessDenied();
        await nb.flush();
        expect(nb.trouble.isTrouble, isTrue);
        store.failWith = null;
        await nb.retrySave();
        expect(nb.trouble.isTrouble, isFalse);
        expect(readPage(w.pageFile(id).readAsStringSync()).nodes, hasLength(1));
        expect((await nb.pendingRecovery()).entries, isEmpty);
        expect(w.recFiles(), isEmpty);
      },
    );

    test(
      'the backoff tries again by itself and a landed save ends the trouble',
      () async {
        final nb = w.make(
          backoffFirst: const Duration(milliseconds: 30),
          backoffMax: const Duration(milliseconds: 60),
        );
        final id = await w.editedPage(nb);
        final store = w.storeFor(w.pages)..failWith = accessDenied();
        await nb.flush();
        final attempts = store.attempts;
        await until(
          () => store.attempts >= attempts + 2,
          what: 'two more attempts',
        );
        store.failWith = null;
        await until(() => !nb.trouble.isTrouble, what: 'the page to save');
        expect(readPage(w.pageFile(id).readAsStringSync()).nodes, hasLength(1));
        await until(() => w.recFiles().isEmpty, what: 'the entry to go');
      },
    );

    test(
      'an error that is not an I/O error also enters state 2 and is kept',
      () async {
        final nb = w.make();
        await w.editedPage(nb);
        w.storeFor(w.pages).failWith = StateError('bug');
        await nb.flush();
        expect(nb.trouble.kind, TroubleKind.failing);
        expect(nb.trouble.reason, 'an unexpected error');
        expect(w.recFiles(), hasLength(1));
      },
    );

    test(
      'equal snapshots are dropped: a failed retry writes no new generation',
      () async {
        final nb = w.make();
        await w.editedPage(nb);
        w.storeFor(w.pages).failWith = accessDenied();
        await nb.flush();
        final first = w.recFiles().single.readAsStringSync();
        await nb.retrySave();
        expect(w.recFiles().single.readAsStringSync(), first);
      },
    );
  });

  group('leaving a page', () {
    test('from state 2 the edits stay in recovery, one notice is shown, and Show opens a preview that lands later', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      final notices = <KeptNotice>[];
      nb.keptNotices.listen(notices.add);
      final store = w.storeFor(w.pages)..failWith = accessDenied();
      await nb.flush();
      final other = await nb.createPage();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(nb.currentId, other);
      expect(notices.map((n) => n.pageId), [id]);
      expect(w.recFiles(), hasLength(1));
      // Show: the file can't be written, so the kept changes are shown read-only.
      await nb.open(id);
      expect(nb.trouble.kind, TroubleKind.preview);
      expect(nb.current!.readOnly, isTrue);
      expect(boxCount(nb.current!.page), 1);
      expect(nb.isBusy(id), isFalse);
      // Replay lands once the file can be written; the page is editable again.
      store.failWith = null;
      await nb.retryPreview();
      expect(nb.trouble.isTrouble, isFalse);
      expect(nb.current!.readOnly, isFalse);
      expect(boxCount(nb.current!.page), 1);
      expect(readPage(w.pageFile(id).readAsStringSync()).nodes, hasLength(1));
      expect(w.recFiles(), isEmpty);
    });

    test('a preview whose page file is not downloaded when its kept changes have landed stays open, read-only, and is reopened editable once it is (0194)', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      final store = w.storeFor(w.pages)..failWith = accessDenied();
      await nb.flush();
      await nb.createPage();
      await nb.open(id);
      expect(nb.trouble.kind, TroubleKind.preview);
      final path = w.pageFile(id).path;
      var notDownloaded = true;
      nb.syncHook = (point, p) async {
        if (point == 'open-read' && notDownloaded) {
          // From here on the file is not downloaded (every existing file fails closed).
          debugDatalessAbi = Abi.macosX64;
          debugResetDataless();
          throw StorageBusy(StorageBusyReason.dataless, [path]);
        }
      };
      addTearDown(() {
        nb.syncHook = null;
        debugDatalessAbi = null;
        debugResetDataless();
      });
      // The kept changes land; the reopen after them meets a file that is not downloaded.
      store.failWith = null;
      await nb.retryPreview();
      expect(nb.currentId, id, reason: 'the page is still shown');
      expect(nb.current!.readOnly, isTrue);
      expect(nb.readOnlyReason, contains('while its file downloads'));
      expect(boxCount(nb.current!.page), 1);
      // The download arrives, as another version of the page (a box more): the
      // change is looked at, the page shows it and is editable, the file keeps it.
      notDownloaded = false;
      debugDatalessAbi = null;
      debugResetDataless();
      final file = w.pageFile(id);
      final theirs = readPage(file.readAsStringSync()).insertNode(
        BoxRecord.create(
          id: '00000000000000e1',
          typeId: 'x.unregistered',
          dataVersion: 1,
          bounds: const Bounds(500, 500, 10, 10),
          data: const RawJson.trusted('{"k":1}'),
          snapshotText: 'theirs',
          rev: 'r',
        ),
      );
      file.writeAsStringSync(writePage(theirs));
      await nb.filesChanged([path]);
      expect(nb.currentId, id);
      expect(nb.current!.readOnly, isFalse);
      expect(boxCount(nb.current!.page), 2);
      expect(boxCount(readPage(file.readAsStringSync())), 2);
    }, skip: (Platform.isMacOS || Platform.isIOS) ? 'a real lstat exists: nothing fails closed' : null);

    test('a file already downloaded when the reopen is blocked is looked at at once', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      final store = w.storeFor(w.pages)..failWith = accessDenied();
      await nb.flush();
      await nb.createPage();
      await nb.open(id);
      final path = w.pageFile(id).path;
      // The change event passes while no page is open: the hook's one throw is the
      // only moment the file is not downloaded.
      var thrown = false;
      nb.syncHook = (point, p) async {
        if (point == 'open-read' && !thrown) {
          thrown = true;
          throw StorageBusy(StorageBusyReason.dataless, [path]);
        }
      };
      addTearDown(() => nb.syncHook = null);
      store.failWith = null;
      await nb.retryPreview();
      expect(thrown, isTrue);
      expect(nb.currentId, id);
      expect(nb.current!.readOnly, isFalse, reason: 'the file was there: no wait for another event');
      expect(boxCount(nb.current!.page), 1);
    });

    test('the notice is shown once per failure streak', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      final notices = <KeptNotice>[];
      nb.keptNotices.listen(notices.add);
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      final other = await nb.createPage();
      await nb.open(id); // preview
      await nb.open(other);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(notices, hasLength(1));
    });

    test('a save that hangs is cut at the limit: the edits are kept, the next page opens, and the old job frees the page when it ends', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      await nb.addStandaloneFolder(
        w.other.path,
      ); // known before anything hangs (it also saves)
      nb.current!.createBoxAt(const Bounds(60, 60, 0, 0));
      final store = w.storeFor(w.pages)
        ..stall = Completer<void>()
        ..stallId = id;
      final left = Stopwatch()..start();
      // A page of another folder: the hung one holds its own folder's lock.
      final other = await nb.createPage(folderPath: w.other.path);
      expect(left.elapsed, lessThan(const Duration(seconds: 5)));
      expect(nb.currentId, other);
      expect(w.recFiles(), hasLength(1), reason: 'kept after the limit');
      expect(
        nb.isBusy(id),
        isTrue,
        reason: 'a job of the page is still on the old chain',
      );
      // The new chain works: a watcher check completes while the old job hangs.
      await nb
          .checkFile(w.pageFile(id).path)
          .timeout(const Duration(seconds: 3));
      // A page opens and saves before the stalled job ends (review-7 R-1).
      nb.current!.createBoxAt(const Bounds(10, 10, 0, 0));
      await nb.flush().timeout(const Duration(seconds: 3));
      expect(
        readPage(w.pageFile(other, w.other).readAsStringSync()).nodes,
        hasLength(1),
      );
      // The old job ends: it lands, retires its own generation and frees the page.
      store.stall!.complete();
      await until(() => !nb.isBusy(id), what: 'the page to be free');
      await until(() => w.recFiles().isEmpty, what: 'its entry to be retired');
      expect(readPage(w.pageFile(id).readAsStringSync()).nodes, hasLength(2));
    });

    test('with the recovery write failing too, leaving asks; Cancel keeps the page, and the quit is cancelled', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      await w.rec.parent.create(recursive: true);
      File(w.rec.path)
          .writeAsStringSync('in the way'); // a file where the folder should be
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      expect(nb.trouble.kind, TroubleKind.recoveryFailing);
      final asked = <UserQuestion>[];
      var answer = false;
      nb.questioner = (q, t) async {
        asked.add(q);
        return answer;
      };
      expect(await nb.prepareToExit(), isFalse);
      expect(asked, [UserQuestion.leaveAndLose]);
      expect(nb.currentId, id, reason: 'Cancel keeps the page');
      expect(nb.trouble.kind, TroubleKind.recoveryFailing);
      expect(boxCount(nb.current!.page), 1);
      // Leaving by choosing another page asks too.
      final other = await nb.createPage();
      expect(nb.currentId, id);
      expect(asked, hasLength(2));
      answer = true;
      await nb.open(other);
      expect(nb.currentId, other, reason: 'the user chose to leave');
    });

    test('leaving from the saved state decides on its own outcome', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      await nb.flush(); // state 1
      expect(nb.trouble.isTrouble, isFalse);
      // A change after the last save; the leave save fails, and so does recovery.
      nb.current!.createBoxAt(const Bounds(80, 80, 0, 0));
      File(w.rec.path).createSync(recursive: true);
      w.storeFor(w.pages).failWith = accessDenied();
      var asked = false;
      nb.questioner = (q, t) async {
        asked = true;
        return false;
      };
      await nb.createPage();
      expect(asked, isTrue);
      expect(nb.currentId, id);
    });
  });

  group('opening', () {
    test('the file is read and the page looked up in one chain job: no write runs between', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      await nb.flush();
      final other = await nb.createPage();
      expect(other, isNot(id));
      if (w.settings.existsSync()) w.settings.deleteSync();
      Future<void>? queued;
      var settingsWrittenInside = false;
      nb.syncHook = (point, path) async {
        if (point != 'open-read') return;
        // A write queued now must wait until the open job is over. Started
        // as the user does, outside the open's chain job (G1).
        queued = Zone.root.run(() => nb.addStandaloneFolder(w.other.path));
        await Future<void>.delayed(const Duration(milliseconds: 200));
        settingsWrittenInside = w.settings.existsSync();
      };
      await nb.open(id);
      nb.syncHook = null;
      await queued;
      expect(settingsWrittenInside, isFalse);
      expect(w.settings.existsSync(), isTrue);
      expect(nb.currentId, id);
    });

    test('a busy page cannot be deleted or moved', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      await nb.addStandaloneFolder(w.other.path);
      nb.current!.createBoxAt(const Bounds(60, 60, 0, 0));
      w.storeFor(w.pages)
        ..stall = Completer<void>()
        ..stallId = id;
      await nb.createPage(folderPath: w.other.path);
      expect(nb.isBusy(id), isTrue);
      await expectLater(nb.delete(id), throwsA(isA<NotebookException>()));
      await expectLater(nb.moveToFolder(id, w.other.path), throwsA(isA<NotebookException>()));
      expect(w.pageFile(id).existsSync(), isTrue);
    });
  });

  group('unavailable storage still asks (pre-merge C2, C3)', () {
    Future<void> blockRecovery() async {
      await w.rec.parent.create(recursive: true);
      if (w.rec.existsSync()) w.rec.deleteSync(recursive: true);
      File(w.rec.path).writeAsStringSync('in the way');
    }

    test('a folder that went away with edits only on screen: leaving and quitting ask', () async {
      final nb = w.make();
      await nb.load();
      final id = await nb.createPage(folderPath: w.other.path);
      nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      await blockRecovery();
      w.storeFor(w.other).failWith = accessDenied();
      await nb.flush();
      expect(nb.trouble.kind, TroubleKind.recoveryFailing);
      // The folder goes away: the page loses its place and turns read-only.
      await userMove(w.other, '${w.root.path}/other-away');
      await nb.checkFolders();
      expect(nb.currentId, id);
      final asked = <UserQuestion>[];
      nb.questioner = (q, t) async {
        asked.add(q);
        return false;
      };
      await nb.open(nb.tree.roots.first.id);
      expect(asked, [UserQuestion.leaveAndLose]);
      expect(nb.currentId, id, reason: 'Cancel keeps the only copy on screen');
      expect(await nb.prepareToExit(), isFalse);
      expect(asked, hasLength(2));
    });

    test('an unreadable replacement file and a failed recovery write: the page is not abandoned unasked', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      await nb.flush();
      w.pageFile(id).writeAsStringSync('this is not a page');
      nb.current!.createBoxAt(const Bounds(90, 90, 0, 0));
      await blockRecovery();
      await nb.flush();
      expect(nb.readOnlyReason, contains('could not be kept'));
      expect(nb.trouble.kind, TroubleKind.recoveryFailing);
      final asked = <UserQuestion>[];
      nb.questioner = (q, t) async {
        asked.add(q);
        return false;
      };
      await nb.createPage();
      expect(asked, [UserQuestion.leaveAndLose]);
      expect(nb.currentId, id);
      expect(await nb.prepareToExit(), isFalse);
    });
  });

  group('Discard changes', () {
    test(
      'removes the kept generations and reopens the page as it is on disk',
      () async {
        final nb = w.make();
        final id = await w.editedPage(nb);
        w.storeFor(w.pages).failWith = accessDenied();
        await nb.flush();
        expect(w.recFiles(), hasLength(1));
        await nb.discardChanges();
        expect(nb.currentId, id);
        expect(nb.trouble.isTrouble, isFalse);
        expect(boxCount(nb.current!.page), 0);
        expect(w.recFiles(), isEmpty);
        expect(nb.isBusy(id), isFalse);
      },
    );

    test('a kept file that can not be read any more is kept, and the user is told (R-5 of 2026-12-23)', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      w.recFiles().single.writeAsStringSync('{ not an entry');
      await expectLater(
        nb.discardChanges(),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('so they were kept'))),
      );
      expect(w.recFiles().single.readAsStringSync(), '{ not an entry');
      expect(boxCount(nb.current!.page), 1, reason: 'nothing was discarded');
      expect(nb.isBusy(id), isFalse);
    });

    test('a retry already in file I/O when Discard is clicked lands and is kept, with a notice; Discard writes nothing', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      expect(nb.trouble.isTrouble, isTrue);
      final notices = <String>[];
      final sub = nb.attachmentNotices.listen(notices.add);
      w.storeFor(w.pages)
        ..failWith = null
        ..stall = Completer<void>();
      final retry = nb.retrySave();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final discard = nb.discardChanges();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(nb.current!.readOnly, isTrue, reason: 'typing while Discard waits is not accepted');
      w.storeFor(w.pages).stall!.complete(); // the retry's write goes through
      await retry;
      await discard;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(boxCount(readPage(w.pageFile(id).readAsStringSync())), 1, reason: 'the landed save is kept');
      expect(boxCount(nb.current!.page), 1, reason: 'and the page reopens showing it');
      expect(nb.current!.readOnly, isFalse);
      expect(notices, [contains('already running finished before Discard')]);
      expect(w.recFiles(), isEmpty);
      expect(nb.trouble.isTrouble, isFalse);
      await sub.cancel();
    });

    test('a retry loop that has not started its next attempt when Discard runs never publishes again', () async {
      final nb = w.make();
      final notices = <String>[];
      final sub = nb.attachmentNotices.listen(notices.add);
      final id = await w.editedPage(nb);
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      final store = w.storeFor(w.pages);
      store
        ..failWith = null
        ..stall = Completer<void>();
      final retry = nb.retrySave();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // Someone else changes the file, so attempt 1 does not land.
      final disk = readPage(w.pageFile(id).readAsStringSync());
      w.pageFile(id).writeAsStringSync(writePage(disk.withMeta(disk.meta.withTitle('elsewhere'))));
      final attempts = store.attempts;
      final discard = nb.discardChanges();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      store.stall!.complete();
      await retry;
      await discard;
      expect(store.attempts, attempts, reason: 'no attempt after Discard');
      expect(notices, isEmpty, reason: 'no save of ours landed, so no notice');
      expect(boxCount(readPage(w.pageFile(id).readAsStringSync())), 0);
      expect(boxCount(nb.current!.page), 0);
      expect(w.recFiles(), isEmpty);
      await sub.cancel();
    });

    test('a retry past the floor that is writing recovery when Discard runs leaves no kept generation', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      expect(w.recFiles(), hasLength(1));
      nb.current!.createBoxAt(const Bounds(90, 90, 0, 0)); // a newer snapshot
      final gate = Completer<void>();
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'write') await gate.future;
      };
      final retry = nb.retrySave();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final discard = nb.discardChanges();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      gate.complete();
      await retry;
      await discard;
      expect(w.recFiles(), isEmpty, reason: 'the generation written past the floor is deleted too');
      expect(nb.trouble.kind, isNot(TroubleKind.preview));
      expect(boxCount(nb.current!.page), 0);
      expect(boxCount(readPage(w.pageFile(id).readAsStringSync())), 0);
    });

    test('a second click on Discard while the first waits does nothing; one reopen', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      w.storeFor(w.pages)
        ..failWith = null
        ..stall = Completer<void>();
      final retry = nb.retrySave();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      var changes = 0;
      final first = nb.discardChanges();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final seen = nb.current;
      nb.addListener(() => changes++);
      await nb.discardChanges(); // returns at once
      expect(nb.current, same(seen), reason: 'the second click reopened nothing');
      expect(changes, 0);
      w.storeFor(w.pages).stall!.complete();
      await retry;
      await first;
      expect(nb.currentId, id);
      expect(nb.isBusy(id), isFalse);
      expect(w.recFiles(), isEmpty);
    });

    test('navigating away while Discard waits deletes the kept generations and reopens nothing', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      expect(w.recFiles(), hasLength(1));
      nb.current!.createBoxAt(const Bounds(90, 90, 0, 0));
      final gate = Completer<void>();
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'write') await gate.future;
      };
      final retry = nb.retrySave();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final discard = nb.discardChanges();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      nb.questioner = (q, t) async => true;
      final other = nb.createPage().then<void>((_) {}, onError: (_) {});
      await Future<void>.delayed(const Duration(milliseconds: 50));
      gate.complete();
      await retry;
      await discard;
      await other;
      expect(nb.isBusy(id), isFalse);
      expect(w.recFiles(), isEmpty, reason: 'the discarded edits are not left in recovery');
      expect(nb.currentId, isNot(id), reason: 'the user is on the new page; Discard did not reopen the old one');
      expect(boxCount(readPage(w.pageFile(id).readAsStringSync())), 0);
    });

    test('a delete that fails leaves the page in state 2 with the reason, and the page is not busy', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      nb.recoveryStoreForTest!.hook = (point) async {
        if (point == 'delete') throw accessDenied();
      };
      await expectLater(
        nb.discardChanges(),
        throwsA(
          isA<NotebookException>().having(
            (e) => e.message,
            'message',
            startsWith("Couldn't remove the changes kept"),
          ),
        ),
      );
      expect(nb.trouble.kind, TroubleKind.failing);
      expect(nb.current!.readOnly, isFalse, reason: 'the page is editable again after a failed Discard');
      expect(nb.currentId, id);
      expect(
        nb.isBusy(id),
        isFalse,
        reason: 'a failed Discard leaves busy (build note 5)',
      );
      expect(w.recFiles(), hasLength(1));
      // Nothing was discarded: the floor is back, so the edits are kept again.
      nb.recoveryStoreForTest!.hook = null;
      nb.current!.createBoxAt(const Bounds(70, 70, 0, 0));
      await nb.flush();
      expect(nb.trouble.kind, TroubleKind.failing);
      final held = (await nb.pendingRecovery()).entries.single;
      expect(held.page.nodes, hasLength(2), reason: 'the newer snapshot was written, not dropped');
    });
  });

  group('entries that landed but could not be deleted', () {
    test(
      'a retirement the page justified that fails marks nothing landed; the next landed save retires it',
      () async {
        final nb = w.make();
        final id = await w.editedPage(nb);
        final box = nb.current!.page.nodes.single.id;
        final store = w.storeFor(w.pages)..failWith = accessDenied();
        await nb.flush();
        store.failWith = null;
        // The page lands, but the entry can't be deleted.
        nb.recoveryStoreForTest!.hook = (point) async {
          if (point == 'delete') throw accessDenied();
        };
        await nb.retrySave();
        expect(readPage(w.pageFile(id).readAsStringSync()).nodes, hasLength(1));
        expect(w.recFiles(), hasLength(1));
        // The page justified this delete, so the entry is not marked landed (a
        // landed entry is deleted later with no page check): it waits for the
        // next landed save.
        expect(nb.recoveryStoreForTest!.landedEntries, isEmpty);
        // The user deletes the box and saves; the delete works now.
        nb.recoveryStoreForTest!.hook = null;
        nb.current!.delete(box);
        await nb.flush();
        await settleNotebooks(notebooks: [nb]);
        expect(readPage(w.pageFile(id).readAsStringSync()).nodes, isEmpty);
        expect(w.recFiles(), isEmpty, reason: 'the next landed save retired it');
        expect(await nb.prepareToExit(), isTrue);
        expect(nb.landedEntryLeft, isFalse);
        // Leaving and coming back: the box did not come back.
        final other = await nb.createPage();
        await nb.open(id);
        expect(
          boxCount(nb.current!.page),
          0,
          reason: 'the deleted box did not come back',
        );
        expect(w.recFiles(), isEmpty);
        expect(nb.currentId, id);
        expect(other, isNot(id));
      },
    );

    // The landed mark still comes from deletes the user asked for (moving the
    // page re-keys its entry): a failed delete of the old key marks it landed, and replay then deletes it and
    // merges nothing; quitting retries the delete.
    test('a move whose old key can not be deleted marks it landed: replay deletes it and merges nothing; quit retries the delete', () async {
      final nb = w.make();
      await nb.load();
      final id = nb.currentId!;
      await nb.flush();
      // An entry for the page (not superseded by a save of this session).
      final text = w.pageFile(id).readAsStringSync();
      final kept = readPage(text);
      await RecoveryStore(w.rec).write(
        folder: w.pages.path,
        page: kept.withMeta(kept.meta.withTitle('Kept')),
        baseText: text,
        time: DateTime.now(),
      );
      await nb.refreshRecoveryIndexForTest();
      nb.recoveryStoreForTest!.hook = (point) async {
        if (point == 'delete') throw accessDenied();
      };
      await nb.moveToFolder(id, w.other.path);
      expect(w.recFiles(), hasLength(2), reason: 'both keys');
      expect(nb.recoveryStoreForTest!.landedEntries, hasLength(1), reason: 'a user-intent delete that fails marks landed');
      expect(await nb.prepareToExit(), isTrue);
      expect(nb.landedEntryLeft, isFalse, reason: 'its done mark was written: it is only ever deleted, so the notice does not warn');
      nb.recoveryStoreForTest!.hook = null;
      await nb.recoverNowForTest();
      expect(w.recFiles(), isEmpty, reason: 'deleted, not merged');
      expect(w.pageFile(id).existsSync(), isFalse, reason: 'the deleted page did not come back');
    });
    // The page is listed in one folder, an edit of it waits in another, and the
    // page's own folder has an entry of the same text and base that stands for
    // something else: the edit is never dropped for it.
    for (final (name, landed, own) in [
      ('a done entry kept before it', (String _) => const RecoveryLanded.done(), false),
      ('a superseded entry', (String text) => RecoveryLanded.settle(out: text, superseded: true), false),
      ('the entry of a merged copy, whose box the user deleted', (String _) => null, true),
    ]) {
      test('an edit waiting for a page that moved is not dropped for $name', () async {
        final nb = w.make();
        await nb.load();
        final id = nb.currentId!;
        await nb.flush();
        final text = w.pageFile(id).readAsStringSync();
        await nb.addStandaloneFolder(w.other.path);
        await nb.createPage(); // the page is not open
        final edited = readPage(text).insertNode(
          BoxRecord.create(id: 'added1', typeId: 'test.other', dataVersion: 1, bounds: const Bounds(300, 300, 100, 40), data: RawJson.encode({'n': 1}), snapshotText: 'added', rev: 'r-added1'),
        );
        final t = DateTime.now();
        final s = RecoveryStore(w.rec);
        await s.write(
          folder: w.pages.path,
          page: edited,
          baseText: text,
          time: t.subtract(const Duration(minutes: 5)),
          landed: landed(text),
          consumed: own ? RecoveryConsumed(copyTime: 1, deleted: {'added1'}) : null,
        );
        await s.write(folder: w.other.path, page: edited, baseText: text, time: t);
        await nb.refreshRecoveryIndexForTest();
        nb.recoveryStoreForTest!.hook = (p) async {
          if (p == 'delete') throw accessDenied(); // the other entry stays for the pass
        };
        await nb.recoverNowForTest();
        nb.recoveryStoreForTest!.hook = null;
        await nb.recoverNowForTest();
        expect(w.pageFile(id).readAsStringSync(), contains('added1'));
      });
    }

    // Deletes of an entry whose edits another entry holds as well: each looks at
    // that entry again right before the unlink.
    group('an entry goes only while the other copy of its edits is still there:', () {
      late String text;
      late String id;
      late NotedPage edited;

      List<File> entriesIn(Directory d) => [
        for (final f in w.recFiles())
          if ('${(jsonDecode(f.readAsStringSync()) as Map<String, dynamic>)['folder']}'.split(RegExp(r'[\\/]')).last == d.path.split(RegExp(r'[\\/]')).last) f,
      ];

      // The page is listed in `pages` and is not open; `added1` is in no file.
      Future<Notebook> start({RecoveryLock? lock}) async {
        final nb = w.make(lock: lock);
        await nb.load();
        id = nb.currentId!;
        await nb.flush();
        text = w.pageFile(id).readAsStringSync();
        await nb.addStandaloneFolder(w.other.path);
        await nb.createPage();
        edited = readPage(text).insertNode(
          BoxRecord.create(id: 'added1', typeId: 'test.other', dataVersion: 1, bounds: const Bounds(300, 300, 100, 40), data: RawJson.encode({'n': 1}), snapshotText: 'added', rev: 'r-added1'),
        );
        return nb;
      }

      Future<void> keepIn(Directory d, {RecoveryLanded? landed, NotedPage? page, DateTime? time}) => RecoveryStore(w.rec).write(
        folder: d.path,
        page: page ?? edited,
        baseText: text,
        time: time ?? DateTime.now(),
        landed: landed,
      );

      // Another program removes the entries of [d] when the first delete begins;
      // from there on no page can be saved, so only an entry can hold the edit.
      void removedAtDelete(Notebook nb, Directory d) {
        var ran = false;
        nb.recoveryStoreForTest!.hook = (p) async {
          if (p != 'delete' || ran) return;
          ran = true;
          final there = entriesIn(d);
          expect(there, isNotEmpty);
          for (final f in there) {
            f.deleteSync();
          }
          for (final s in [w.pages, w.other]) {
            w.storeFor(s).failWith = accessDenied();
          }
        };
      }

      void expectKept() => expect(w.recFiles().map((f) => f.readAsStringSync()).join('\n'), contains('added1'), reason: 'the last entry with the edit');

      test('an identical entry where the page is listed', () async {
        final nb = await start();
        await keepIn(w.pages);
        await keepIn(w.other);
        await nb.refreshRecoveryIndexForTest();
        removedAtDelete(nb, w.pages);
        await nb.recoverNowForTest();
        expectKept();
      });

      test('an identical entry, when the delete fails: the entry is not marked done', () async {
        final nb = await start();
        await keepIn(w.pages);
        await keepIn(w.other);
        await nb.refreshRecoveryIndexForTest();
        removedAtDelete(nb, w.pages);
        final remove = nb.recoveryStoreForTest!.hook!;
        nb.recoveryStoreForTest!.hook = (p) async {
          await remove(p);
          if (p == 'delete') throw accessDenied();
        };
        await nb.recoverNowForTest();
        expectKept();
        expect(entriesIn(w.other).single.readAsStringSync(), isNot(contains('"done":true')));
      });

      test('a marked copy written where the page is listed', () async {
        final nb = await start();
        await keepIn(w.other, landed: RecoveryLanded.settle(out: writePage(edited)));
        await nb.refreshRecoveryIndexForTest();
        removedAtDelete(nb, w.pages);
        await nb.recoverNowForTest();
        expectKept();
      });

      test('an entry the edits were folded into where the page is listed', () async {
        final nb = await start();
        await keepIn(w.other);
        await nb.refreshRecoveryIndexForTest();
        removedAtDelete(nb, w.pages);
        await nb.recoverNowForTest();
        expectKept();
      });

      test('a marked copy that does not read back: the entry it was made from', () async {
        void Function()? onCheck;
        final nb = await start(lock: _CheckedLock(File('${w.root.path}/app/recovery.lock'), () => onCheck?.call()));
        await keepIn(w.other, landed: RecoveryLanded.settle(out: writePage(edited)));
        await nb.refreshRecoveryIndexForTest();
        nb.recoveryStoreForTest!.hook = (p) async {
          if (p != 'verify' || onCheck != null) return;
          final copy = entriesIn(w.pages).single;
          final bytes = copy.readAsBytesSync();
          copy.writeAsStringSync('{'); // unreadable for the read-back only
          onCheck = () {
            onCheck = () {};
            copy.writeAsBytesSync(bytes);
            removedAtDelete(nb, w.other);
          };
        };
        await nb.recoverNowForTest();
        expect(onCheck, isNotNull);
        expect(entriesIn(w.other), isEmpty, reason: 'the entry was removed');
        expectKept();
      });

      test('the entry of the target folder after a move', () async {
        final nb = await start();
        await keepIn(w.pages);
        await nb.refreshRecoveryIndexForTest();
        removedAtDelete(nb, w.other);
        await nb.moveToFolder(id, w.other.path);
        expectKept();
      });

      test('an entry of the target folder the edits were folded into by a move', () async {
        final nb = await start();
        await keepIn(w.pages);
        await keepIn(w.other, page: readPage(text).withMeta(readPage(text).meta.withTitle('Kept')));
        await nb.refreshRecoveryIndexForTest();
        removedAtDelete(nb, w.other);
        await nb.moveToFolder(id, w.other.path);
        expectKept();
      });

      test('the entry of the source folder after a move that failed', () async {
        final nb = await start();
        await keepIn(w.pages);
        await nb.refreshRecoveryIndexForTest();
        removedAtDelete(nb, w.pages);
        nb.syncHook = (p, _) async {
          if (p == 'move-rekeyed') throw accessDenied();
        };
        await expectLater(nb.moveToFolder(id, w.other.path), throwsA(isA<NotebookException>()));
        nb.syncHook = null;
        expectKept();
      });

      // The copy at the target could not be deleted, so it is marked done. Nothing
      // landed from it: it never stands for the edit that still waits.
      test('not the done copy of a move that failed, once sync moves the page', () async {
        final nb = await start();
        await keepIn(w.pages, time: DateTime.now().subtract(const Duration(minutes: 5)));
        await nb.refreshRecoveryIndexForTest();
        nb.recoveryStoreForTest!.hook = (p) async {
          if (p == 'delete') throw accessDenied();
        };
        nb.syncHook = (p, _) async {
          if (p == 'move-rekeyed') throw accessDenied();
        };
        await expectLater(nb.moveToFolder(id, w.other.path), throwsA(isA<NotebookException>()));
        nb.syncHook = null;
        expect(entriesIn(w.other).single.readAsStringSync(), contains('"landed":{"done":true}'));
        w.crash(nb);
        final from = w.pageFile(id);
        final to = File('${w.other.path}/${from.path.split(RegExp(r'[\\/]')).last}');
        from.renameSync(to.path);
        final nb2 = w.make();
        nb2.recoveryStoreForTest!.hook = (p) async {
          if (p == 'delete') throw accessDenied();
        };
        await nb2.load();
        await nb2.recoverNowForTest();
        nb2.recoveryStoreForTest!.hook = null;
        await nb2.recoverNowForTest();
        expect(to.readAsStringSync(), contains('added1'));
      });
    });

    // A keep deletes the older entries of the page once it wrote one that holds
    // their edits: that one is looked at again right before each unlink.
    group('a keep deletes an older entry only while the one it wrote is still there:', () {
      // At the first delete, the entry just written (the first slot) is removed,
      // or replaced by one without the edits.
      void lostAtDelete(Notebook nb, File written, String how) {
        var ran = false;
        nb.recoveryStoreForTest!.hook = (p) async {
          if (p != 'delete') return;
          if (!ran) {
            ran = true;
            final m = jsonDecode(written.readAsStringSync()) as Map<String, dynamic>;
            written.deleteSync();
            if (how == 'replaced') {
              written.writeAsStringSync(jsonEncode({...m, 'page': m['base'], 'time': DateTime.now().toUtc().toIso8601String()}));
            }
          }
          if (how == 'removed, and the delete fails') throw accessDenied();
        };
      }

      for (final how in ['removed', 'replaced', 'removed, and the delete fails']) {
        test('the open page ($how)', () async {
          final nb = w.make();
          await w.editedPage(nb);
          w.storeFor(w.pages).failWith = accessDenied();
          await nb.flush();
          final first = w.recFiles().single;
          final kept = first.readAsStringSync();
          // This window's entry is in the second slot, so the next goes to the first.
          final older = first.renameSync(first.path.replaceFirst('.entry', '_dup2.entry'));
          await nb.refreshRecoveryIndexForTest();
          lostAtDelete(nb, first, how);
          nb.current!.createBoxAt(const Bounds(200, 200, 0, 0));
          await nb.flush();
          expect(older.existsSync(), isTrue, reason: 'the last entry with the edits');
          expect(older.readAsStringSync(), kept, reason: 'and it is not marked');
          expect(nb.trouble.kind, TroubleKind.recoveryFailing, reason: 'the edits on screen are not said to be kept');
          nb.recoveryStoreForTest!.hook = null;
          await nb.retrySave();
          if (how == 'replaced') {
            expect(w.recFiles(), hasLength(2), reason: 'an entry this window did not write is not replaced, and none is added');
          } else {
            expect(w.recFiles(), hasLength(1), reason: 'the next keep replaces it');
            expect(readPage((jsonDecode(w.recFiles().single.readAsStringSync()) as Map<String, dynamic>)['page'] as String).nodes, hasLength(nb.current!.page.nodes.length));
            expect(nb.trouble.kind, TroubleKind.failing);
          }
        });

        test('a closed page ($how)', () async {
          final nb = w.make();
          final id = await w.editedPage(nb);
          await nb.flush();
          await nb.createPage();
          final text = w.pageFile(id).readAsStringSync();
          final base = readPage(text);
          NotedPage withBox(String box) => base.insertNode(
            BoxRecord.create(id: box, typeId: 'test.other', dataVersion: 1, bounds: const Bounds(300, 300, 100, 40), data: RawJson.encode({'n': 1}), snapshotText: box, rev: 'r-$box'),
          );
          final s = RecoveryStore(w.rec);
          final first = await s.write(folder: w.pages.path, page: withBox('added1'), baseText: text, time: DateTime.now());
          final older = await s.write(folder: w.pages.path, page: withBox('added2'), baseText: text, time: DateTime.now(), freshSlot: true);
          final kept = older.file.readAsStringSync();
          await nb.refreshRecoveryIndexForTest();
          lostAtDelete(nb, first.file, how);
          final out = await nb.keepClosedForTest(withBox('added3'), base, w.pages.path);
          expect(older.file.existsSync(), isTrue, reason: 'the last entry with the edit');
          expect(older.file.readAsStringSync(), kept, reason: 'and it is not marked');
          expect(out.safe, isFalse, reason: 'nothing holds the writer\'s edits');
          nb.recoveryStoreForTest!.hook = null;
          final again = await nb.keepClosedForTest(withBox('added3'), base, w.pages.path);
          expect(again.kind, KeepKind.kept, reason: again.why);
          expect(w.recFiles().single.readAsStringSync(), allOf(contains('added2'), contains('added3')), reason: 'one entry, with both');
        });
      }

      void markDone(File f) => f.writeAsStringSync(
        jsonEncode({...jsonDecode(f.readAsStringSync()) as Map<String, dynamic>, 'landed': const RecoveryLanded.done().toJson()}),
      );

      // A done entry needs no other one to go, but the keep still has to stand.
      test('the open page, when the older one is done: quitting is refused', () async {
        final nb = w.make();
        await w.editedPage(nb);
        w.storeFor(w.pages).failWith = accessDenied();
        await nb.flush();
        final first = w.recFiles().single;
        markDone(first.renameSync(first.path.replaceFirst('.entry', '_dup2.entry')));
        await nb.refreshRecoveryIndexForTest();
        lostAtDelete(nb, first, 'removed');
        nb.current!.createBoxAt(const Bounds(200, 200, 0, 0));
        nb.questioner = (_, _) async => false;
        expect(await nb.prepareToExit(), isFalse);
        expect(w.recFiles(), isEmpty, reason: 'nothing on disk holds the edits');
        expect(nb.trouble.kind, TroubleKind.recoveryFailing);
      });

      test('a closed page, when the older one is done', () async {
        final nb = w.make();
        final id = await w.editedPage(nb);
        await nb.flush();
        await nb.createPage();
        final text = w.pageFile(id).readAsStringSync();
        final base = readPage(text);
        final s = RecoveryStore(w.rec);
        final first = await s.write(folder: w.pages.path, page: base, baseText: text, time: DateTime.now());
        markDone(first.file.renameSync(first.file.path.replaceFirst('.entry', '_dup2.entry')));
        await nb.refreshRecoveryIndexForTest();
        lostAtDelete(nb, first.file, 'removed');
        final out = await nb.keepClosedForTest(base.withMeta(base.meta.withTitle('Kept')), base, w.pages.path);
        expect(w.recFiles(), isEmpty);
        expect(out.safe, isFalse, reason: 'nothing holds the writer\'s edits');
      });
    });

    test('quit: a landed entry whose done mark could not be written is left unmarked, so the notice warns', () async {
      final nb = w.make();
      await nb.load();
      final id = nb.currentId!;
      await nb.flush();
      final text = w.pageFile(id).readAsStringSync();
      final kept = readPage(text);
      await RecoveryStore(w.rec).write(
        folder: w.pages.path,
        page: kept.withMeta(kept.meta.withTitle('Kept')),
        baseText: text,
        time: DateTime.now(),
      );
      await nb.refreshRecoveryIndexForTest();
      nb.recoveryStoreForTest!.hook = (point) async {
        if (point == 'delete' || point == 'mark-landed') throw accessDenied();
      };
      await nb.moveToFolder(id, w.other.path);
      expect(await nb.prepareToExit(), isTrue);
      expect(nb.landedEntryLeft, isTrue, reason: 'unmarked, it would be merged again at the next start');
    });
  });

  group('P5 a retirement the saved page justifies is checked again at the unlink', () {
    // An edit that failed to save is kept; the page lands on Retry. Returns the
    // notebook, the page and the box that only the entry (and the page) hold.
    Future<(Notebook, String, String)> keptEdit() async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      final box = nb.current!.page.nodes.single.id;
      final store = w.storeFor(w.pages)..failWith = accessDenied();
      await nb.flush();
      store.failWith = null;
      expect(w.recFiles(), hasLength(1));
      return (nb, id, box);
    }

    String textOf(File f) => f.existsSync() ? utf8.decode(f.readAsBytesSync(), allowMalformed: true) : '';

    void rewriteInPlace(File f) {
      final stamp = f.lastModifiedSync();
      f.writeAsStringSync(f.readAsStringSync().replaceFirst('"x":40', '"x":41'));
      f.setLastModifiedSync(stamp);
    }

    // The edits are in the page, or still in an entry: after every restart.
    Future<void> restartsKeepEdits(Notebook first, String id, String box, {bool pageReadable = true, bool edits = true}) async {
      var nb = first;
      for (var i = 0; i < 3; i++) {
        w.crash(nb);
        nb = w.make();
        await nb.load();
        await nb.checkFolders();
        final inPage = textOf(w.pageFile(id)).contains(box);
        final inEntry = w.recFiles().any((f) => textOf(f).contains(box));
        final inCopy = w.pages.listSync().whereType<File>().any((f) => textOf(f).contains(box)); // a conflict copy beside the page (3a)
        if (edits) expect(inPage || inEntry || inCopy, isTrue, reason: 'restart ${i + 1}: the box $box is recoverable');
      }
      if (pageReadable && edits) expect(textOf(w.pageFile(id)), contains(box), reason: 'and in the page after three restarts');
    }

    // The entry as parsed, without its `landed` mark (a kept guarded delete leaves a superseded mark).
    String unmarked(File f) => jsonEncode((jsonDecode(f.readAsStringSync()) as Map<String, dynamic>)..remove('landed'));

    final changes = <String, void Function(File)>{
      'rewritten in place, same length, time put back': rewriteInPlace,
      'replaced by another writer with a longer page': (f) => f.writeAsStringSync('${f.readAsStringSync()}\n'),
      'missing': (f) => f.deleteSync(),
      'truncated': (f) => f.writeAsStringSync('{ "nodes": ['),
      'not UTF-8': (f) => f.writeAsBytesSync([0xff, 0xfe, 0x00]),
    };
    for (final c in changes.entries) {
      test('${c.key} after the read-back: the entry stays, nothing is marked landed', () async {
        final (nb, id, box) = await keptEdit();
        final entryBytes = unmarked(w.recFiles().single);
        var changed = 0;
        String? published;
        nb.recoveryStoreForTest!.hook = (p) async {
          if (p == 'delete' && changed++ == 0) {
            published = textOf(w.pageFile(id));
            c.value(w.pageFile(id));
          }
        };
        await nb.retrySave();
        expect(changed, greaterThan(0), reason: 'the hook ran');
        expect(w.recFiles(), hasLength(1), reason: 'the entry was not deleted');
        expect(unmarked(w.recFiles().single), entryBytes, reason: 'the entry is as it was, but for its landed mark');
        final landed = (jsonDecode(w.recFiles().single.readAsStringSync()) as Map<String, dynamic>)['landed'] as Map<String, dynamic>?;
        expect(landed?['superseded'], isTrue, reason: 'the kept entry carries the superseded mark');
        expect(landed?['out'], published, reason: 'with the text the saving page published');
        expect(nb.recoveryStoreForTest!.landedEntries, isEmpty, reason: 'a kept delete marks nothing landed');
        nb.recoveryStoreForTest!.hook = null;
        await restartsKeepEdits(nb, id, box, pageReadable: !c.key.startsWith('truncated') && !c.key.startsWith('not UTF'));
      });
    }

    test('the delete that failed is tried at the next landed save, not marked landed', () async {
      final (nb, id, box) = await keptEdit();
      var changed = false;
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'delete' && !changed) {
          changed = true;
          // The first delete of the entry is refused (no outside write): the mark stays and
          // the next landed save retires the entry.
          throw const FileSystemException('the first delete of the entry fails');
        }
      };
      await nb.retrySave();
      expect(w.recFiles(), hasLength(1));
      nb.recoveryStoreForTest!.hook = null;
      nb.current!.createBoxAt(const Bounds(90, 90, 0, 0));
      await nb.flush();
      await nb.flush();
      await settleNotebooks(notebooks: [nb]);
      expect(w.recFiles(), isEmpty, reason: 'the next landed save retired it');
      expect(w.pageFile(id).readAsStringSync(), contains(box));
    });

    // The sequence of the pre-merge review (R-1): a kept retirement must not let
    // a later reopen merge the old addition back over the user's deletion.
    Future<(Notebook, String, String)> deletedAfterKeptRetire() async {
      final (nb, id, x) = await keptEdit(); // X added; the save failed once
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'delete') throw const FileSystemException('the delete of the entry fails');
      };
      await nb.retrySave(); // the save lands; the retirement is kept
      expect(w.recFiles(), hasLength(1));
      expect(textOf(w.pageFile(id)), contains(x));
      nb.current!.delete(x); // the user deletes X and saves; deletes still fail
      await nb.flush();
      await settleNotebooks(notebooks: [nb]);
      expect(textOf(w.pageFile(id)), isNot(contains(x)));
      expect(w.recFiles(), hasLength(1));
      expect(nb.supersededCountForTest, 1);
      expect(nb.recoveryStoreForTest!.indexEntries.map((e) => e.folder), [w.pages.path], reason: 'its entry is still there');
      expect(nb.heldPagesFor(w.pages.path), 0, reason: 'its text is saved');
      expect(nb.recoveryStoreForTest!.landedEntries, isEmpty, reason: 'superseded is not landed: no unchecked delete');
      return (nb, id, x);
    }

    test('the user deletes X after a kept retirement and the failure clears before the page is reopened: X stays absent and the entry is retired', () async {
      final (nb, id, x) = await deletedAfterKeptRetire();
      await nb.createPage(); // leave the page
      nb.recoveryStoreForTest!.hook = null;
      await nb.open(id);
      expect(nb.current!.page.node(x), isNull, reason: 'the old addition was not merged back');
      expect(textOf(w.pageFile(id)), isNot(contains(x)));
      await nb.createPage(); // an open page is skipped; the backoff's pass on the closed page tries the guarded delete again
      await nb.recoverNowForTest();
      expect(w.recFiles(), isEmpty, reason: 'retired through the guarded delete');
      await restartsKeepEdits(nb, id, x, pageReadable: true, edits: false);
      expect(textOf(w.pageFile(id)), isNot(contains(x)), reason: 'and X stays absent after three restarts');
    });

    // R-1 (run-diff review): the page is reopened BEFORE the user deletes X, so the
    // new session owns nothing; its later saves must still refresh the published text.
    Future<void> reopenDeleteRetire({required int reopenings, int savesAfter = 1}) async {
      final (nb, id, x) = await keptEdit();
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'delete') throw const FileSystemException('the delete of the entry fails');
      };
      await nb.retrySave(); // lands; the retirement is kept (superseded)
      expect(nb.supersededCountForTest, 1);
      for (var i = 0; i < reopenings; i++) {
        await nb.createPage();
        await nb.open(id);
      }
      expect(nb.current!.page.node(x), isNotNull);
      nb.current!.delete(x);
      await nb.flush();
      for (var i = 1; i < savesAfter; i++) {
        nb.current!.createBoxAt(Bounds(100.0 + 90 * i, 200, 0, 0));
        await nb.flush();
      }
      expect(textOf(w.pageFile(id)), isNot(contains(x)));
      await settleNotebooks(notebooks: [nb]);
      expect(w.recFiles(), hasLength(1));
      await nb.createPage();
      nb.recoveryStoreForTest!.hook = null;
      await nb.recoverNowForTest();
      await nb.recoverNowForTest();
      expect(textOf(w.pageFile(id)), isNot(contains(x)), reason: 'X stays deleted');
      expect(hasConflicts(readPage(w.pageFile(id).readAsStringSync())), isFalse, reason: 'no deletion conflict');
      expect(w.recFiles(), isEmpty, reason: 'the entry is retired');
    }

    test('reopened before the user deletes X: the later save refreshes the superseded text, X stays deleted and the entry is retired', () => reopenDeleteRetire(reopenings: 1));

    test('reopened before the deletion, two saves after it: X stays deleted and the entry is retired', () => reopenDeleteRetire(reopenings: 1, savesAfter: 2));

    test('closed and reopened twice before the deletion: X stays deleted and the entry is retired', () => reopenDeleteRetire(reopenings: 2));

    // Review of the per-page refresh: the refresh may follow only text derived from the
    // published text. Sync restores the pre-edit page, so X is in no file but the entry.
    Future<(Notebook, String, String, String)> supersededThenRestored() async {
      final (nb, id, x) = await keptEdit();
      final before = textOf(w.pageFile(id));
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'delete') throw const FileSystemException('the delete of the entry fails');
      };
      await nb.retrySave();
      expect(nb.supersededCountForTest, 1);
      return (nb, id, x, before);
    }

    // A page with a settled-but-kept entry opens through replay (a preview, read-only) when the
    // file no longer holds the published text; an editable one is edited and saved.
    Future<void> editAndSaveIfEditable(Notebook nb) async {
      if (nb.current!.readOnly) return;
      nb.current!.createBoxAt(const Bounds(300, 300, 0, 0));
      await nb.flush();
    }

    Future<void> expectXKept(Notebook nb, String id, String x) async {
      await nb.createPage();
      nb.recoveryStoreForTest!.hook = null;
      await nb.recoverNowForTest();
      await nb.recoverNowForTest();
      final inPage = textOf(w.pageFile(id)).contains(x) || textOf(w.pageFile(id, w.other)).contains(x);
      final inEntry = w.recFiles().any((f) => textOf(f).contains(x));
      expect(inPage || inEntry, isTrue, reason: 'X was not lost');
    }

    test('sync restores the pre-edit page, the page is reopened and a later save lands: X is not lost', () async {
      final (nb, id, x, before) = await supersededThenRestored();
      await nb.createPage();
      w.pageFile(id).writeAsStringSync(before);
      await nb.open(id);
      expect(nb.current!.readOnly, isTrue, reason: 'opened through replay (a preview), not editable');
      await editAndSaveIfEditable(nb);
      await expectXKept(nb, id, x);
    });

    test('sync restores the pre-edit page, the page is moved, reopened and saved: X is not lost', () async {
      final (nb, id, x, before) = await supersededThenRestored();
      await nb.createPage();
      w.pageFile(id).writeAsStringSync(before);
      await nb.moveToFolder(id, w.other.path);
      await nb.open(id);
      expect(nb.supersededCountForTest, 0, reason: 'the mark was dropped at open: the entry was settled, not trusted');
      await editAndSaveIfEditable(nb);
      await expectXKept(nb, id, x);
    });

    test('sync restores the pre-edit page while the page is open and a later save lands: X is not lost', () async {
      final (nb, id, x, before) = await supersededThenRestored();
      w.pageFile(id).writeAsStringSync(before);
      await nb.checkFile(w.pageFile(id).path);
      nb.current!.createBoxAt(const Bounds(300, 300, 0, 0));
      await nb.flush();
      await expectXKept(nb, id, x);
    });

    // Second review: an outside revert that keeps every box but changes one (its bounds,
    // its content) must not let a later save refresh the mark with text lacking the edit.
    for (final reopen in [true, false]) {
      test('a kept move of a box, an outside revert keeps every box (reopen=$reopen): the move is not lost', () async {
        final nb = w.make();
        final id = await w.editedPage(nb);
        await nb.flush();
        final y = nb.current!.page.nodes.single.id;
        final before = textOf(w.pageFile(id));
        final b = (nb.current!.page.node(y) as BoxRecord).bounds;
        nb.current!.requestBounds(y, Bounds(500, 500, b.width, b.height));
        final store = w.storeFor(w.pages)..failWith = accessDenied();
        await nb.flush();
        store.failWith = null;
        expect(w.recFiles(), hasLength(1));
        nb.recoveryStoreForTest!.hook = (p) async {
          if (p == 'delete') throw const FileSystemException('the delete of the entry fails');
        };
        await nb.retrySave();
        expect(nb.supersededCountForTest, 1);
        if (reopen) {
          await nb.createPage();
          await nb.open(id);
          expect(nb.supersededCountForTest, 1, reason: 'the page opened from the published text: the mark is kept');
        }
        w.pageFile(id).writeAsStringSync(before); // sync restores the pre-move page
        await nb.checkFile(w.pageFile(id).path);
        expect(nb.supersededCountForTest, 0, reason: 'the absorbed file differs in a box: the mark is dropped');
        nb.current!.createBoxAt(const Bounds(300, 300, 0, 0));
        await nb.flush();
        await nb.createPage();
        nb.recoveryStoreForTest!.hook = null;
        await nb.recoverNowForTest();
        await nb.recoverNowForTest();
        final yb = readPage(textOf(w.pageFile(id))).node(y) as BoxRecord;
        final inEntry = w.recFiles().any((f) => textOf(f).contains('"x":500'));
        expect(yb.bounds.x == 500 || yb.conflicts.isNotEmpty || inEntry, isTrue, reason: 'the kept move is not lost');
      });
    }

    test('a kept content edit, the old content restored after a reopen, an unrelated save: the edit is not lost', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      await nb.flush();
      final y = nb.current!.page.nodes.single.id;
      final codec = nb.current!.modules.codecs.codecFor('noted.note')!;
      Map<String, Object?> doc(String t) => {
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
      };
      nb.current!.commit(y, codec.decode(doc('content A'), 1));
      await nb.flush();
      final before = textOf(w.pageFile(id));
      nb.current!.commit(y, codec.decode(doc('content B'), 1));
      final store = w.storeFor(w.pages)..failWith = accessDenied();
      await nb.flush();
      store.failWith = null;
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'delete') throw const FileSystemException('the delete of the entry fails');
      };
      await nb.retrySave();
      expect(nb.supersededCountForTest, 1);
      await nb.createPage();
      await nb.open(id);
      w.pageFile(id).writeAsStringSync(before);
      await nb.checkFile(w.pageFile(id).path);
      expect(nb.supersededCountForTest, 0);
      nb.current!.createBoxAt(const Bounds(300, 300, 0, 0));
      await nb.flush();
      await nb.createPage();
      nb.recoveryStoreForTest!.hook = null;
      await nb.recoverNowForTest();
      await nb.recoverNowForTest();
      final inPage = textOf(w.pageFile(id)).contains('content B');
      final inEntry = w.recFiles().any((f) => textOf(f).contains('content B'));
      final conflicted = (readPage(textOf(w.pageFile(id))).node(y) as BoxRecord).conflicts.isNotEmpty;
      expect(inPage || inEntry || conflicted, isTrue, reason: 'content B is not lost');
    });

    test('reopened with the mark kept, a later failed keep leaves the superseded entry byte for byte', () async {
      final (nb, id, x) = await keptEdit();
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'delete') throw const FileSystemException('the delete of the entry fails');
      };
      await nb.retrySave();
      await nb.createPage();
      await nb.open(id);
      expect(nb.supersededCountForTest, 1);
      await settleNotebooks(notebooks: [nb]);
      final held = w.recFiles().single.readAsStringSync();
      nb.recoveryStoreForTest!.hook = null;
      nb.current!.delete(x);
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      w.storeFor(w.pages).failWith = null;
      expect(w.recFiles().any((f) => f.readAsStringSync() == held), isTrue, reason: 'the entry holding X is still on disk');
    });

    // Third review: a box the kept edit deleted, or a header it changed, put back by an
    // outside writer must not be refreshed away; the mark goes and 0156 settles it.
    for (final reopen in [true, false]) {
      test('a kept delete of a box, sync puts it back (reopen=$reopen): not silently undone', () async {
        final nb = w.make();
        final id = await w.editedPage(nb);
        await nb.flush();
        nb.current!.createBoxAt(const Bounds(400, 400, 0, 0));
        await nb.flush();
        final z = nb.current!.page.nodes.last.id;
        final before = textOf(w.pageFile(id));
        expect(before, contains(z));
        nb.current!.delete(z);
        final store = w.storeFor(w.pages)..failWith = accessDenied();
        await nb.flush();
        store.failWith = null;
        expect(w.recFiles(), hasLength(1));
        nb.recoveryStoreForTest!.hook = (p) async {
          if (p == 'delete') throw const FileSystemException('the delete of the entry fails');
        };
        await nb.retrySave();
        expect(nb.supersededCountForTest, 1);
        if (reopen) {
          await nb.createPage();
          await nb.open(id);
          expect(nb.supersededCountForTest, 1);
        }
        w.pageFile(id).writeAsStringSync(before); // sync puts the page with Z back
        await nb.checkFile(w.pageFile(id).path);
        expect(nb.supersededCountForTest, 0);
        nb.current!.createBoxAt(const Bounds(300, 300, 0, 0));
        await nb.flush();
        await nb.createPage();
        nb.recoveryStoreForTest!.hook = null;
        await nb.recoverNowForTest();
        await nb.recoverNowForTest();
        final zb = readPage(textOf(w.pageFile(id))).node(z) as BoxRecord?;
        expect(zb == null || zb.conflicts.isNotEmpty, isTrue, reason: 'the kept delete is not silently undone');
      });
    }

    test('a kept rename, sync restores the old title after a reopen, an unrelated save: the new title is back or flagged', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      await nb.flush();
      final before = textOf(w.pageFile(id));
      final meta = nb.current!.page.meta;
      nb.current!.updateMeta(meta.withTitle('Renamed by the edit'));
      final store = w.storeFor(w.pages)..failWith = accessDenied();
      await nb.flush();
      store.failWith = null;
      expect(w.recFiles(), hasLength(1));
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'delete') throw const FileSystemException('the delete of the entry fails');
      };
      await nb.retrySave();
      expect(nb.supersededCountForTest, 1);
      await nb.createPage();
      await nb.open(id);
      w.pageFile(id).writeAsStringSync(before);
      await nb.checkFile(w.pageFile(id).path);
      expect(nb.supersededCountForTest, 0);
      nb.current!.createBoxAt(const Bounds(300, 300, 0, 0));
      await nb.flush();
      await nb.createPage();
      nb.recoveryStoreForTest!.hook = null;
      await nb.recoverNowForTest();
      await nb.recoverNowForTest();
      final inPage = textOf(w.pageFile(id)).contains('Renamed by the edit');
      final inEntry = w.recFiles().any((f) => textOf(f).contains('Renamed by the edit'));
      expect(inPage || inEntry, isTrue, reason: 'the new title is not lost');
    });

    // The superseded mark is on disk (the P6 gap, 0137, closed): while the
    // failure lasts through a restart the entry is not merged again, X stays
    // deleted, the page opens editable; with the failure cleared it is retired.
    test('P6: the failure lasts through a restart, the superseded entry is not merged again (X stays deleted) and is retired once the failure clears', () async {
      final (nb, id, x) = await deletedAfterKeptRetire();
      await nb.createPage();
      expect(textOf(w.pageFile(id)), isNot(contains(x)), reason: 'no merge in the running notebook');
      expect(w.recFiles(), hasLength(1));
      w.crash(nb);
      final again = w.make();
      again.recoveryStoreForTest!.hook = (p) async {
        if (p == 'delete') throw const FileSystemException('the delete of the entry fails');
      };
      await again.load();
      await again.checkFolders();
      expect(textOf(w.pageFile(id)), isNot(contains(x)), reason: 'a restart does not merge the entry again (P6)');
      expect(w.recFiles(), hasLength(1), reason: 'the delete still fails');
      expect(again.supersededCountForTest, 1, reason: 'adopted from the mark');
      await again.open(id);
      expect(again.current!.readOnly, isFalse, reason: 'a superseded page opens editable');
      expect(again.current!.page.node(x), isNull);
      await again.createPage();
      again.recoveryStoreForTest!.hook = null;
      await again.recoverNowForTest();
      expect(w.recFiles(), isEmpty, reason: 'retired through the guarded delete');
      expect(textOf(w.pageFile(id)), isNot(contains(x)));
    });

    // The same with a settle state: landed, then the page changed.
    test('P6 settle variant: the page changed after landing, a restart opens a preview, the entry is not merged and then settles', () async {
      final (nb, id, x, before) = await supersededThenRestored();
      await nb.createPage();
      w.pageFile(id).writeAsStringSync(before); // sync restores the pre-edit page
      await nb.open(id); // the superseded mark becomes a settle state
      expect(nb.supersededCountForTest, 0);
      expect(nb.landedTextCount, 1);
      expect(nb.current!.readOnly, isTrue);
      await nb.createPage();
      w.crash(nb);
      w.pageFile(id).writeAsStringSync(before); // sync puts the pre-edit page back again: only the mark tells the entry has landed
      final again = w.make();
      var merged = 0;
      again.syncHook = (point, path) async {
        if (point == 'recover-before-publish') merged++; // a merge of the entry (a settle publishes nothing here)
      };
      again.recoveryStoreForTest!.hook = (p) async {
        if (p == 'delete') throw const FileSystemException('the delete of the entry fails');
      };
      await again.load();
      await again.checkFolders();
      final n = readPage(textOf(w.pageFile(id))).node(x) as BoxRecord?;
      expect(n == null || n.conflicts.isNotEmpty, isTrue, reason: 'not merged in plainly: settled, X recorded (0156)');
      expect(merged, 0, reason: 'the first pass merged nothing: the landed state was adopted');
      expect(again.landedTextCount, 1, reason: 'adopted from the mark');
      await again.open(id);
      expect(again.current!.readOnly, isTrue, reason: 'a settle entry is still waiting: a preview');
      await again.createPage();
      again.recoveryStoreForTest!.hook = null;
      await recoverUntil(again, () => w.recFiles().isEmpty, 'the entry to be settled and retired');
      final settled = readPage(textOf(w.pageFile(id))).node(x) as BoxRecord?;
      expect(settled?.conflicts, hasLength(1), reason: 'X is in the page, recorded once against the page that sync put back');
      expect(again.landedTextCount, 0);
    });

    // Review (R-1): the page is deleted while the entry's deletes fail: the entry
    // is marked done, and a stale superseded state must never replace that mark
    // (a crash then would let the restart recreate the deleted page).
    test('a superseded entry whose page was deleted stays done; a restart does not recreate the page', () async {
      final (nb, id, _) = await deletedAfterKeptRetire();
      await nb.delete(id);
      expect(w.recFiles(), hasLength(1), reason: 'the entry stays: its delete fails');
      Map<String, dynamic>? marked() => (jsonDecode(w.recFiles().single.readAsStringSync()) as Map<String, dynamic>)['landed'] as Map<String, dynamic>?;
      expect(marked()?['done'], isTrue, reason: 'marked done when its delete failed');
      Map<String, dynamic>? atLandedDelete;
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'delete') {
          atLandedDelete ??= marked();
          throw const FileSystemException('the delete of the entry fails');
        }
      };
      await nb.recoverNowForTest();
      expect(atLandedDelete?['done'], isTrue, reason: 'the retry did not write the superseded state over it');
      expect(marked()?['done'], isTrue);
      w.crash(nb);
      final again = w.make();
      await again.load();
      await again.checkFolders();
      expect(w.pageFile(id).existsSync(), isFalse, reason: 'the deleted page is not recreated');
    });

    test('sync puts the pre-edit page back while the entry is superseded: the entry is not deleted, X stays recoverable', () async {
      final (nb, id, x) = await keptEdit();
      final before = textOf(w.pageFile(id)); // the page as it was before the edit
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'delete') throw const FileSystemException('the delete of the entry fails');
      };
      await nb.retrySave();
      expect(textOf(w.pageFile(id)), contains(x));
      expect(nb.supersededCountForTest, 1);
      await nb.createPage(); // leave the page
      w.pageFile(id).writeAsStringSync(before); // sync restores the pre-edit page
      nb.recoveryStoreForTest!.hook = null;
      await nb.recoverNowForTest();
      final inPage = textOf(w.pageFile(id)).contains(x);
      final inEntry = w.recFiles().any((f) => textOf(f).contains(x));
      expect(inPage || inEntry, isTrue, reason: 'X was not lost');
      expect(nb.supersededCountForTest, 0, reason: 'the mark is dropped: normal replay takes over');
      await nb.recoverNowForTest();
      expect(textOf(w.pageFile(id)), contains(x), reason: 'replayed into the restored page');
    });

    test('quit: a superseded entry still there after the guarded retry makes the notice warn', () async {
      final (nb, _, _) = await deletedAfterKeptRetire();
      expect(await nb.prepareToExit(), isTrue);
      expect(w.recFiles(), hasLength(1), reason: 'the delete still fails');
      expect(nb.landedEntryLeft, isTrue, reason: 'it would be merged again at the next start');
    });

    test('quit: a superseded entry is retried through the guarded delete and retired when the failure has cleared', () async {
      final (nb, _, _) = await deletedAfterKeptRetire();
      nb.recoveryStoreForTest!.hook = null;
      expect(await nb.prepareToExit(), isTrue);
      expect(w.recFiles(), isEmpty, reason: 'retired at the quit');
      expect(nb.landedEntryLeft, isFalse);
    });

    test('superseded, then two more saves, then the failure clears: the entry is retired against the latest saved text', () async {
      final (nb, id, x) = await keptEdit();
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'delete') throw const FileSystemException('the delete of the entry fails');
      };
      await nb.retrySave();
      for (var i = 0; i < 2; i++) {
        nb.current!.createBoxAt(Bounds(100.0 + 90 * i, 200, 0, 0));
        await nb.flush();
        expect(w.recFiles(), hasLength(1), reason: 'save ${i + 1}: still kept');
      }
      expect(nb.supersededCountForTest, 1);
      await nb.createPage();
      nb.recoveryStoreForTest!.hook = null;
      await nb.recoverNowForTest();
      expect(w.recFiles(), isEmpty, reason: 'the page held the latest recorded text');
      expect(textOf(w.pageFile(id)), contains(x));
    });

    test('a superseded entry is retired where the page is listed now, after a move', () async {
      final (nb, id, x) = await keptEdit();
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'delete') throw const FileSystemException('the delete of the entry fails');
      };
      await nb.retrySave();
      await nb.createPage();
      await nb.moveToFolder(id, w.other.path);
      expect(w.pageFile(id).existsSync(), isFalse);
      expect(w.pageFile(id, w.other).existsSync(), isTrue);
      nb.recoveryStoreForTest!.hook = null;
      // A move rewrites the page, so its bytes are not the published ones: the mark is
      // dropped (nothing deleted) and replay settles the entry in the moved page.
      await nb.recoverNowForTest();
      await nb.recoverNowForTest();
      expect(nb.supersededCountForTest, 0);
      expect(w.recFiles(), isEmpty, reason: 'read where the page is now; replayed into it, then retired');
      expect(textOf(w.pageFile(id, w.other)), contains(x));
    });

    test('superseded, then another writer replaces the page: X comes back recorded as a version (0156), not merged in plainly', () async {
      final (nb, id, x) = await keptEdit();
      final before = textOf(w.pageFile(id));
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'delete') throw const FileSystemException('the delete of the entry fails');
      };
      await nb.retrySave();
      await nb.createPage();
      // Another writer's page: the pre-edit one with its title changed.
      final other = readPage(before);
      w.pageFile(id).writeAsStringSync(writePage(other.withMeta(other.meta.withTitle('Theirs'))));
      nb.recoveryStoreForTest!.hook = null;
      await nb.recoverNowForTest();
      await nb.recoverNowForTest();
      expect(w.recFiles(), isEmpty, reason: 'settled and retired');
      final page = readPage(textOf(w.pageFile(id)));
      final box = page.node(x) as BoxRecord?;
      expect(box, isNotNull, reason: 'X is recoverable');
      expect(box!.conflicts, hasLength(1), reason: 'recorded as a version, not merged in plainly');
    });

    test('a superseded entry is not replaced or deleted by a later keep of the same page (the only copy of X stays)', () async {
      // kept, closed, sync restores the pre-edit page, reopened, a save fails again.
      final (nb, id, x) = await keptEdit();
      final before = textOf(w.pageFile(id));
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'delete') throw const FileSystemException('the delete of the entry fails');
      };
      await nb.retrySave(); // the page holds X; its entry is superseded and kept
      await nb.createPage(); // closed
      w.pageFile(id).writeAsStringSync(before); // sync restores the pre-edit page
      nb.recoveryStoreForTest!.hook = null;
      await nb.open(id);
      nb.current!.createBoxAt(const Bounds(300, 300, 0, 0));
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush(); // a new kept entry for the page
      w.storeFor(w.pages).failWith = null;
      final files = w.recFiles();
      // The restored page no longer holds the published text, so the open settled the entry
      // (0156) instead of trusting the mark: X is in the page or in an entry, never in neither.
      expect(textOf(w.pageFile(id)).contains(x) || files.any((f) => textOf(f).contains(x)), isTrue, reason: 'X was not lost');
    });

    // 0156: a page changed outside drops the superseded mark, and the entry waits to be
    // settled. It is not another window's, so the open page's next failed save is kept.
    Future<void> failedSaveIsKept(Notebook nb, String id, String x) async {
      final before = textOf(w.recFiles().single);
      expect(before, contains(x));
      expect(nb.supersededCountForTest, 1);
      // Another device's version of the page, absorbed by the open page.
      final p = readPage(textOf(w.pageFile(id)));
      w.pageFile(id).writeAsStringSync(writePage(p.removeNode(x)));
      await nb.checkFile(w.pageFile(id).path);
      expect(nb.supersededCountForTest, 0, reason: 'the mark is dropped');
      final store = w.storeFor(w.pages)..failWith = accessDenied(); // the page file can't be written
      final had = {for (final n in nb.current!.page.nodes) n.id};
      nb.current!.createBoxAt(const Bounds(300, 300, 0, 0));
      final y = nb.current!.page.nodes.map((n) => n.id).firstWhere((n) => !had.contains(n));
      await nb.flush();
      expect(w.recFiles().where((f) => textOf(f).contains(y)), hasLength(1), reason: 'the new edit is kept: ${nb.trouble.reason}');
      expect(nb.trouble.kind, isNot(TroubleKind.recoveryFailing));
      // What the last save published is kept apart from what was typed since, with X as well.
      final settled = w.recFiles().where((f) => (jsonDecode(textOf(f)) as Map)['landed'] != null);
      expect(settled, hasLength(1), reason: 'the settle entry is passed over, not replaced');
      expect(textOf(settled.single), allOf(contains(x), isNot(contains(y))));
      store.failWith = null;
      w.crash(nb);
      final again = w.make();
      await again.load();
      await again.checkFolders();
      expect(textOf(w.pageFile(id)), contains(y), reason: 'and lands after a restart');
    }

    test('a failed save after a check of the file dropped the superseded mark is kept in recovery', () async {
      final (nb, id, x) = await keptEdit();
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'delete') throw const FileSystemException('the delete of the entry fails');
      };
      await nb.retrySave();
      nb.recoveryStoreForTest!.hook = null; // recovery works from here on
      await failedSaveIsKept(nb, id, x);
    });

    test('the same after the page was closed and opened again with its superseded entry', () async {
      final (nb, id, x) = await keptEdit();
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'delete') throw const FileSystemException('the delete of the entry fails');
      };
      await nb.retrySave();
      await nb.createPage();
      await nb.open(id);
      expect(nb.trouble.kind, isNot(TroubleKind.preview), reason: 'the page opens editable');
      nb.recoveryStoreForTest!.hook = null;
      await failedSaveIsKept(nb, id, x);
    });

    test('no recovery lock at the delete: the entry stays and is not marked landed', () async {
      final lock = _LostLock(File('${w.root.path}/app/recovery.lock'))..acquireSync(tries: 1);
      addTearDown(lock.releaseForTest);
      final nb = w.make(lock: lock);
      final id = await w.editedPage(nb);
      final box = nb.current!.page.nodes.single.id;
      final store = w.storeFor(w.pages)..failWith = accessDenied();
      await nb.flush();
      store.failWith = null;
      expect(w.recFiles(), hasLength(1));
      lock.lost = true;
      await nb.retrySave();
      lock.lost = false;
      expect(readPage(w.pageFile(id).readAsStringSync()).nodes, hasLength(1), reason: 'the page landed');
      expect(w.recFiles(), hasLength(1), reason: 'no lock: nothing deleted');
      expect(nb.recoveryStoreForTest!.landedEntries, isEmpty, reason: 'and not marked landed');
      await restartsKeepEdits(nb, id, box);
    });
  });

  test('Discard kept changes: an entry that became an AI write while the question was open is kept (2026-12-23 R-3)', () async {
    final nb = w.make(backoffFirst: const Duration(milliseconds: 20), backoffMax: const Duration(milliseconds: 20));
    final id = await w.editedPage(nb);
    w.storeFor(w.pages).failWith = accessDenied();
    await nb.flush();
    await nb.createPage();
    await nb.open(id);
    await until(() => nb.trouble.canDiscardKept, what: 'Discard kept changes');
    await quiet(nb, id);
    final entry = w.recFiles().single;
    nb.questioner = (q, t) async {
      final json = jsonDecode(entry.readAsStringSync()) as Map<String, dynamic>;
      entry.writeAsStringSync(jsonEncode({...json, 'ai': {'code': 'c', 'hash': 'h', 'box': 'b', 'mode': 'replace'}}));
      return true;
    };

    await expectLater(nb.discardKept(), throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('have changed'))));

    expect(w.recFiles(), hasLength(1));
  });
  group('a preview that cannot land', () {
    test(
      'Discard kept changes asks first, then deletes only that generation',
      () async {
        final nb = w.make(
          backoffFirst: const Duration(milliseconds: 20),
          backoffMax: const Duration(milliseconds: 20),
        );
        final id = await w.editedPage(nb);
        w.storeFor(w.pages).failWith = accessDenied();
        await nb.flush();
        await nb.createPage();
        await nb.open(id);
        expect(nb.trouble.kind, TroubleKind.preview);
        // The write keeps failing past the longest wait: the preview offers to discard.
        await until(
          () => nb.trouble.canDiscardKept,
          what: 'Discard kept changes',
        );
        var answer = false;
        final asked = <UserQuestion>[];
        nb.questioner = (q, t) async {
          asked.add(q);
          return answer;
        };
        // While a retry holds the page, Discard refuses and asks nothing.
        final store = w.storeFor(w.pages);
        final gate = store.stall = Completer<void>();
        final held = store.attempts;
        await until(() => store.attempts > held, what: 'a retry to hold the page');
        await expectLater(nb.discardKept(), throwsA(isA<NotebookException>()));
        expect(asked, isEmpty);
        store.stall = null;
        gate.complete();
        // The write keeps failing, so retries go on: press until one is not running.
        Future<void> discardBetweenRetries() async {
          final end = DateTime.now().add(const Duration(seconds: 10) * realIoScale);
          for (;;) {
            asked.clear();
            try {
              return await nb.discardKept();
            } on NotebookException catch (e) {
              if (!e.message.startsWith('Noted is still trying') || DateTime.now().isAfter(end)) rethrow;
              await Future<void>.delayed(const Duration(milliseconds: 5));
            }
          }
        }

        await discardBetweenRetries();
        expect(asked, [UserQuestion.discardKept]);
        expect(w.recFiles(), hasLength(1), reason: 'Cancel changes nothing');
        answer = true;
        await discardBetweenRetries();
        expect(w.recFiles(), isEmpty);
        // Only now: a retry that lands before the discard would keep the box.
        store.failWith = null;
        await until(
          () => nb.trouble.kind == TroubleKind.saved,
          what: 'the page to open editable',
        );
        expect(boxCount(nb.current!.page), 0);
      },
    );

    test('a box deleted after the preview landed stays deleted, live and after a restart', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      final x = nb.current!.page.nodes.single.id;
      final store = w.storeFor(w.pages)..failWith = accessDenied();
      await nb.flush();
      await nb.createPage();
      await nb.open(id);
      expect(nb.trouble.kind, TroubleKind.preview);
      expect(nb.current!.page.node(x), isNotNull);
      store.failWith = null;
      await nb.retryPreview();
      expect(nb.trouble.isTrouble, isFalse);
      nb.current!.delete(x);
      await nb.flush();
      expect(readPage(w.pageFile(id).readAsStringSync()).node(x), isNull);
      w.crash(nb);
      final again = w.make();
      await again.load();
      await again.open(id);
      expect(again.current!.page.node(x), isNull);
      expect(w.recFiles(), isEmpty);
    });
  });

  group('another entry for the page', () {
    test('an entry this window did not write is never replaced', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      // A restored backup: an entry for the open page appears in the folder.
      final foreign = RecoveryStore(w.rec);
      final disk = readPage(w.pageFile(id).readAsStringSync());
      await foreign.write(
        folder: w.pages.path,
        page: disk.withMeta(disk.meta.withTitle('from a backup')),
        baseText: writePage(disk),
        time: DateTime.now(),
      );
      final planted = w.recFiles().single.readAsStringSync();
      await nb.refreshRecoveryIndexForTest();
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      // The session's own edits are kept beside it.
      expect((nb.trouble.kind, nb.trouble.kept), (TroubleKind.failing, true));
      expect(w.recFiles(), hasLength(2));
      expect(
        [for (final f in w.recFiles()) f.readAsStringSync()],
        contains(planted),
        reason: 'byte-identical',
      );
    });

    test('a refused keep says why in the log', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      final disk = readPage(w.pageFile(id).readAsStringSync());
      await RecoveryStore(w.rec).write(
        folder: w.pages.path,
        page: disk.withMeta(disk.meta.withTitle('from a backup')),
        baseText: writePage(disk),
        time: DateTime.now(),
      );
      await nb.refreshRecoveryIndexForTest();
      w.storeFor(w.pages).failWith = accessDenied();
      final log = <String>[];
      final print = debugPrint;
      debugPrint = (m, {wrapWidth}) => log.add(m ?? '');
      try {
        await nb.flush();
      } finally {
        debugPrint = print;
      }
      expect(nb.trouble.kind, TroubleKind.recoveryFailing);
      expect(log.join('\n'), contains('changes for this page that this window did not write'));
      expect(log.join('\n'), isNot(contains('from a backup')), reason: 'no page content in the log');
    });

    test('a file added to the slot from outside is not replaced even if the index does not list it', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      expect(w.recFiles(), hasLength(1));
      // The slot's content is replaced from outside (a backup put back).
      final disk = readPage(w.pageFile(id).readAsStringSync());
      final foreign = RecoveryStore(w.rec);
      final slot = w.recFiles().single;
      await userDelete(slot);
      await foreign.write(
        folder: w.pages.path,
        page: disk.withMeta(disk.meta.withTitle('backup')),
        baseText: writePage(disk),
        time: DateTime.now(),
      );
      final planted = w.recFiles().single.readAsStringSync();
      nb.current!.createBoxAt(const Bounds(90, 90, 0, 0)); // a newer snapshot
      await nb.flush();
      expect(w.recFiles(), hasLength(2));
      expect([for (final f in w.recFiles()) f.readAsStringSync()], contains(planted));
      expect((nb.trouble.kind, nb.trouble.kept), (TroubleKind.failing, true));
    });
  });

  group('an own entry that is found late', () {
    // Recovery can't read it for a while: X is kept, the listing can't read that entry, X is deleted and that is kept
    // beside it; then the older entry can be read again.
    Future<(Notebook, String, String)> older() async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      await nb.flush();
      nb.current!.createBoxAt(const Bounds(200, 200, 0, 0));
      final x = nb.current!.page.nodes.last.id;
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      final entry = w.recFiles().single, text = entry.readAsStringSync();
      expect(text, contains(x), reason: 'set-up');
      entry.writeAsStringSync('being scanned');
      await nb.refreshRecoveryIndexForTest();
      nb.current!.delete(x);
      await nb.flush();
      expect(nb.trouble.kept, isTrue);
      expect(w.recFiles(), hasLength(2), reason: 'set-up: written beside it');
      entry.writeAsStringSync(text);
      await nb.refreshRecoveryIndexForTest();
      return (nb, id, x);
    }

    test('the next keep takes its place', () async {
      final (nb, _, x) = await older();
      nb.current!.createBoxAt(const Bounds(300, 300, 0, 0));
      await nb.flush();
      expect(nb.trouble.kept, isTrue);
      expect(w.recFiles(), hasLength(1));
      expect(w.recFiles().single.readAsStringSync(), isNot(contains(x)));
    });

    for (final how in ['saved', 'left']) {
      test('the page is $how: what was deleted since does not come back', () async {
        final (nb, id, x) = await older();
        if (how == 'saved') {
          w.storeFor(w.pages).failWith = null;
          await nb.retrySave();
          expect(nb.trouble.kind, TroubleKind.saved);
        }
        final other = await nb.createPage();
        w.storeFor(w.pages).failWith = null;
        await nb.recoverNowForTest();
        expect(readPage(w.pageFile(id).readAsStringSync()).node(x), isNull);
        expect(w.recFiles(), isEmpty);
        w.crash(nb);
        final next = w.make();
        await next.load();
        await next.open(id);
        expect(next.currentId, isNot(other));
        expect(next.current!.page.node(x), isNull);
      });
    }

    for (final at in ['before the write is in place', 'before the rename', 'after the rename']) {
      test('a keep that is given up $at, and ends late: the next one takes the place of both', () async {
        final nb = w.make();
        final id = await w.editedPage(nb);
        await nb.flush();
        nb.current!.createBoxAt(const Bounds(200, 200, 0, 0));
        final x = nb.current!.page.nodes.last.id;
        w.storeFor(w.pages).failWith = accessDenied();
        await nb.flush();
        expect(w.recFiles(), hasLength(1), reason: 'set-up');
        final rec = nb.recoveryStoreForTest!..transactionLimit = const Duration(milliseconds: 100);
        final gate = Completer<void>();
        addTearDown(() {
          if (!gate.isCompleted) gate.complete();
        });
        final before = (rules: ioRules, io: IOOverrides.current);
        void restore() {
          ioRules = before.rules;
          IOOverrides.global = before.io;
        }

        addTearDown(restore);
        if (at == 'before the write is in place') {
          rec.hook = (p) async {
            if (p == 'tmp-written') await gate.future;
          };
        } else {
          ioRules = _LateRename(gate.future, done: at == 'after the rename');
          IOOverrides.global = TracingIoOverrides();
        }
        nb.current!.delete(x);
        await nb.flush();
        expect(nb.trouble.kind, TroubleKind.recoveryFailing, reason: 'set-up');
        gate.complete();
        await until(() => !rec.hasAbandonedJob, what: 'the late keep to end');
        rec.hook = null;
        restore();
        rec.transactionLimit = const Duration(seconds: 10);
        await nb.refreshRecoveryIndexForTest();
        nb.current!.createBoxAt(const Bounds(300, 300, 0, 0));
        await nb.flush();
        expect(nb.trouble.kept, isTrue);
        expect(w.recFiles(), hasLength(1));
        await nb.createPage();
        w.storeFor(w.pages).failWith = null;
        await nb.recoverNowForTest();
        expect(readPage(w.pageFile(id).readAsStringSync()).node(x), isNull);
        expect(w.recFiles(), isEmpty);
      });
    }

    test('it could not be deleted either, and the next listing misses it: it stays landed', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      await nb.flush();
      nb.current!.createBoxAt(const Bounds(200, 200, 0, 0));
      final x = nb.current!.page.nodes.last.id;
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      final entry = w.recFiles().single, text = entry.readAsStringSync();
      final rec = nb.recoveryStoreForTest!;
      // It can't be read while the newer one is written, nor deleted or marked after.
      entry.writeAsStringSync('being scanned');
      nb.current!.delete(x);
      await nb.flush();
      expect(w.recFiles(), hasLength(2), reason: 'set-up: written beside it');
      expect(rec.landedEntries.map((e) => e.pageText), [contains(x)], reason: 'set-up');
      await nb.refreshRecoveryIndexForTest();
      entry.writeAsStringSync(text);
      await nb.refreshRecoveryIndexForTest();
      expect(rec.landedEntries.map((e) => e.pageText), [contains(x)]);
      await nb.createPage();
      w.storeFor(w.pages).failWith = null;
      await nb.recoverNowForTest();
      expect(readPage(w.pageFile(id).readAsStringSync()).node(x), isNull);
    });
  });

  test('entries that landed, of an edit and its undo: a replay ends, and nothing comes back', () async {
    final nb = w.make();
    final id = await w.editedPage(nb);
    await nb.flush();
    await nb.createPage();
    w.crash(nb);
    final before = readPage(w.pageFile(id).readAsStringSync());
    BoxRecord box(String id) => BoxRecord.create(
      id: id,
      typeId: 'x.unregistered',
      dataVersion: 1,
      bounds: const Bounds(300, 300, 10, 10),
      data: const RawJson.trusted('{"k":1}'),
      snapshotText: 's',
      rev: 'r',
    );
    final edited = before.insertNode(box('00000000000000b1'));
    // The first entry's page, the edit over it, and the undo over that: the first text again.
    final empty = before.removeNode(before.nodes.single.id);
    final at = DateTime.now().toUtc();
    for (final (i, (base, page)) in [(empty, before), (before, edited), (edited, before)].indexed) {
      await RecoveryStore(w.rec).write(
        folder: w.pages.path,
        page: page,
        baseText: writePage(base),
        time: at.add(Duration(seconds: i)),
        freshSlot: true,
        landed: RecoveryLanded.settle(out: writePage(page)),
      );
    }
    // Since then another device has added a box.
    final now = before.insertNode(box('00000000000000b2'));
    w.pageFile(id).writeAsStringSync(writePage(now));
    final next = w.make();
    await next.load();
    await next.recoverNowForTest();
    await next.recoverNowForTest();
    expect(w.recFiles(), isEmpty);
    expect({for (final n in readPage(w.pageFile(id).readAsStringSync()).nodes) n.id}, {for (final n in now.nodes) n.id});
  });

  group('closed writers merge into the entries of a page', () {
    test('a closed write and an entry become one entry holding both, and the old generation is gone', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      final base = readPage(w.pageFile(id).readAsStringSync());
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      final other = await nb
          .createPage(); // the first page is closed with its entry
      expect(other, isNot(id));
      final entry = w.recFiles().single.readAsStringSync();
      // Another writer's change to the same page, with the same base.
      final b = BoxRecord.create(
        id: '00000000000000b1',
        typeId: 'x.unregistered',
        dataVersion: 1,
        bounds: const Bounds(300, 300, 10, 10),
        data: const RawJson.trusted('{"k":1}'),
        snapshotText: 's',
        rev: 'r',
      );
      final out = await nb.keepClosedForTest(
        base.insertNode(b),
        base,
        w.pages.path,
      );
      expect(out.kind, KeepKind.kept);
      final files = w.recFiles();
      expect(files, hasLength(1));
      expect(files.single.readAsStringSync(), isNot(entry));
      final listing = await nb.pendingRecovery();
      expect(
        listing.entries.single.page.nodes,
        hasLength(2),
        reason: 'the entry\'s box and the closed writer\'s',
      );
    });

    test('an entry that only changes the page header is not taken for incorporated by a closed writer', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      await nb.flush();
      await nb.createPage();
      final base = readPage(w.pageFile(id).readAsStringSync());
      await RecoveryStore(w.rec).write(
        folder: w.pages.path,
        page: base.withMeta(base.meta.withBackground(PageBackground.dots)),
        baseText: writePage(base),
        time: DateTime.now(),
      );
      await nb.refreshRecoveryIndexForTest();
      final b = BoxRecord.create(
        id: '00000000000000b2',
        typeId: 'x.unregistered',
        dataVersion: 1,
        bounds: const Bounds(300, 300, 10, 10),
        data: const RawJson.trusted('{"k":1}'),
        snapshotText: 's',
        rev: 'r',
      );
      final out = await nb.keepClosedForTest(base.insertNode(b), base, w.pages.path);
      expect(out.kind, KeepKind.kept, reason: out.why);
      final kept = (await nb.pendingRecovery()).entries.single.page;
      expect(kept.meta.background, PageBackground.dots, reason: 'the header change survives');
      expect(kept.node(b.id), isNotNull);
    });

    test('an entry that only reorders the boxes is not taken for incorporated by a closed writer', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      nb.current!.createBoxAt(const Bounds(200, 200, 0, 0));
      await nb.flush();
      await nb.createPage();
      final base = readPage(w.pageFile(id).readAsStringSync());
      expect(base.nodes, hasLength(2));
      final reordered = NotedPage.fromParts(base.top, base.meta, base.nodes.reversed.toList());
      await RecoveryStore(w.rec).write(
        folder: w.pages.path,
        page: reordered,
        baseText: writePage(base),
        time: DateTime.now(),
      );
      await nb.refreshRecoveryIndexForTest();
      final b = BoxRecord.create(
        id: '00000000000000b3',
        typeId: 'x.unregistered',
        dataVersion: 1,
        bounds: const Bounds(300, 300, 10, 10),
        data: const RawJson.trusted('{"k":1}'),
        snapshotText: 's',
        rev: 'r',
      );
      final out = await nb.keepClosedForTest(base.insertNode(b), base, w.pages.path);
      expect(out.kind, KeepKind.kept, reason: out.why);
      final kept = (await nb.pendingRecovery()).entries.single.page;
      final order = [for (final n in kept.nodes) n.id].where((i) => i != b.id).toList();
      expect(order, [for (final n in base.nodes.reversed) n.id], reason: 'the stacking-order change survives');
      expect(kept.node(b.id), isNotNull);
    });
  });

  group(
    'boxes this build does not know come back unchanged (build note 8)',
    () {
      test(
        'an unsupported box survives recovery and the preview byte for byte',
        () async {
          const data = r'{"b":1,  "z":"caf\u00e9", "a":[1, 2 ,3],"n":null}';
          final box = BoxRecord.create(
            id: '00000000000000f1',
            typeId: 'x.unregistered',
            dataVersion: 3,
            bounds: const Bounds(900, 900, 100, 50),
            data: const RawJson.trusted(data),
            snapshotText: 'snapshot',
            rev: 'opaquerev',
          );
          final nb = w.make();
          final id = await w.editedPage(nb);
          nb.current!.insertBox(box);
          w.storeFor(w.pages).failWith = accessDenied();
          await nb.flush();
          final kept = (await nb.pendingRecovery()).entries.single;
          expect(kept.page.node(box.id)!.toRaw().text, box.toRaw().text);
          // Leaving and coming back shows it unchanged in the preview.
          await nb.createPage();
          await nb.open(id);
          expect(nb.trouble.kind, TroubleKind.preview);
          final shown = nb.current!.page.node(box.id)! as BoxRecord;
          expect(shown.data!.text, data);
          expect(shown.toRaw().text, box.toRaw().text);
          // And lands unchanged.
          w.storeFor(w.pages).failWith = null;
          await nb.retryPreview();
          final onDisk =
              readPage(w.pageFile(id).readAsStringSync()).node(box.id)!
                  as BoxRecord;
          expect(onDisk.data!.text, data);
          expect(onDisk.toRaw().text, box.toRaw().text);
        },
      );
    },
  );

  group('a page file that is not downloaded (R5.5)', () {
    test('the save asks for the download, keeps the edit in recovery and says why; Retry lands it', () async {
      final nb = w.make();
      final asked = <String>[];
      nb.askDownload = (p) async {
        asked.add(p);
        return null;
      };
      final id = await w.editedPage(nb);
      final path = w.pageFile(id).path;
      w.storeFor(w.pages).failWith = StorageBusy(StorageBusyReason.dataless, [path]);
      await nb.flush();
      expect(asked, [path]);
      expect(nb.trouble.kind, TroubleKind.failing);
      expect(nb.trouble.reason, 'the page file is still downloading');
      expect(nb.current!.readOnly, isFalse);
      expect((await nb.pendingRecovery()).entries, hasLength(1));
      w.storeFor(w.pages).failWith = null;
      await nb.retrySave();
      expect(nb.trouble.isTrouble, isFalse);
    });

    test('a stub-only open page is not read or taken for gone: the save keeps the edit and says it is downloading', () async {
      final nb = w.make();
      final asked = <String>[];
      nb.askDownload = (p) async {
        asked.add(p);
        return null;
      };
      final id = await w.editedPage(nb);
      final file = w.pageFile(id);
      await userDelete(file);
      File('${w.pages.path}/.$id.canvas.icloud').writeAsStringSync('');
      await nb.flush();
      expect(nb.trouble.kind, TroubleKind.failing);
      expect(nb.trouble.reason, 'the page file is still downloading');
      expect(asked.map(pathKey), contains(pathKey(file.path)));
      expect(nb.current!.readOnly, isFalse);
      expect(nb.currentId, id);
      expect((await nb.pendingRecovery()).entries, hasLength(1));
      expect(file.existsSync(), isFalse, reason: 'nothing was written over the stub');
    });

    test('an open page that is not downloaded is never read, and its edit is kept', () async {
      final nb = w.make();
      final asked = <String>[];
      nb.askDownload = (p) async {
        asked.add(p);
        return null;
      };
      final id = await w.editedPage(nb);
      final before = w.pageFile(id).readAsStringSync();
      final reads = <String>[];
      storedReadObserver = pageReadsInto(reads);
      addTearDown(() {
        storedReadObserver = null;
        debugDatalessAbi = null;
        debugResetDataless();
      });
      debugDatalessAbi = Abi.macosX64; // no lstat$INODE64 off Apple: every existing file fails closed
      debugResetDataless();
      await nb.flush();
      expect(reads, isEmpty, reason: 'nothing was read');
      expect(nb.trouble.kind, TroubleKind.failing);
      expect(nb.trouble.reason, 'the page file is still downloading');
      expect(asked.map(pathKey), contains(pathKey(w.pageFile(id).path)));
      expect((await nb.pendingRecovery()).entries, hasLength(1));
      debugDatalessAbi = null;
      debugResetDataless();
      expect(w.pageFile(id).readAsStringSync(), before);
    }, skip: (Platform.isMacOS || Platform.isIOS) ? 'a real lstat exists: nothing fails closed' : null);
  });

  group('quitting', () {
    test('a save stuck on the drive does not hold up quitting; the edits are in recovery', () async {
      final nb = w.make();
      await w.editedPage(nb);
      w.storeFor(w.pages).stall = Completer<void>();
      final s = Stopwatch()..start();
      expect(await nb.prepareToExit(), isTrue);
      expect(s.elapsed, lessThan(const Duration(seconds: 6)));
      expect(w.recFiles(), hasLength(1));
    });
  });
}

/// A lock that can be lost on demand: [lost] makes it report the folder as unusable.
class _LostLock extends RecoveryLock {
  _LostLock(super.file);

  bool lost = false;

  @override
  bool check() => !lost && super.check();

  @override
  bool ensure() => !lost && super.ensure();
}

/// A lock that is always there and says when it is asked for.
class _CheckedLock extends RecoveryLock {
  _CheckedLock(super.file, this.asked);

  final void Function() asked;

  @override
  bool check() {
    asked();
    return true;
  }
}

/// The rename of a recovery file waits for [until], before it is done or after.
class _LateRename implements IoRules {
  _LateRename(this.until, {required this.done});
  final Future<void> until;
  final bool done;

  @override
  bool get refuses => false;

  @override
  void Function() begin(String op, String path, {String? to}) => () {};

  @override
  Future<T> run<T>(String op, String path, Future<T> Function() step, {String? to}) async {
    final late = op == 'rename' && path.endsWith('.tmp');
    if (late && !done) await until;
    final r = await step();
    if (late && done) await until;
    return r;
  }

  @override
  Stream<List<int>> stream(String path, Stream<List<int>> bytes) => bytes;

  @override
  RandomAccessFile handle(RandomAccessFile f) => f;
}
