// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Binder writes (R-2): a change is reapplied to the file as it is on disk, a
// refused change shows the saved value again, a missing file makes the binder
// unavailable at once and the same binder's file brings it back, another
// binder's file is never adopted, and nothing that isn't saved loosens what AI
// may do. Run with `--dart-define=CACHED_SAVE=true` to run the tests against
// the old cached write and see which of them fail on it.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/binder_cover.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/icloud_folders.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted/src/save_trouble_bar.dart';
import 'package:noted_core/noted_core.dart';

import 'support/binder_seams.dart';
import 'support/busy_retry.dart';
import 'support/fake_cloud_folder_channel.dart';
import 'support/real_io.dart';
import 'support/scripted_coordinator.dart';
import 'support/notebook_folder.dart';
import 'support/settle_saves.dart';
import 'support/user_move.dart';

void main() {
  late Directory root;
  late Directory folder;
  late Notebook nb;
  late BinderSection section;
  late String pageId;
  late String standalonePage;
  late Seams seams;
  late StreamSubscription<String> noticeSub;
  late List<String> notices;
  late List<(UserQuestion, String)> asked;
  late bool answer;

  File binderFile() => File('${folder.path}${Platform.pathSeparator}$binderFileName');
  String fileText() => binderFile().readAsStringSync();
  // For waiting on the file while another job may have it set aside.
  String textOrEmpty() {
    try {
      return binderFile().readAsStringSync();
    } on FileSystemException {
      return '';
    }
  }
  List<String> names() => [
    for (final e in folder.listSync()) e.path.split(RegExp(r'[\\/]')).last,
  ]..sort();

  Notebook makeNotebook({bool watch = false, DateTime Function()? clock, IcloudFolders? icloud}) {
    final n = Notebook(
      PageStore(Directory('${root.path}/pages')),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}/binders.json'),
      binderStoreFactory: (d) => SeamStore(d, seams),
      watchFiles: watch,
      watchDebounce: const Duration(milliseconds: 50),
      binderRecheckDelay: const Duration(milliseconds: 100),
      asideRestoreAfter: const Duration(milliseconds: 400),
      coverRetryFirst: const Duration(milliseconds: 60),
      icloud: icloud,
    );
    if (clock != null) n.now = clock;
    n.questioner = (q, title) async {
      asked.add((q, title));
      return answer;
    };
    return n;
  }

  Future<void> start({bool watch = false, IcloudFolders? icloud}) async {
    seams = Seams();
    notices = [];
    asked = [];
    answer = true;
    root = await Directory.systemTemp.createTemp('noted_binder_writes');
    await Directory('${root.path}/pages').create();
    folder = await Directory('${root.path}/Work').create();
    nb = makeNotebook(watch: watch, icloud: icloud);
    noticeSub = nb.attachmentNotices.listen(notices.add);
    await nb.load();
    standalonePage = nb.currentId!;
    section = await nb.addBinder(folder.path);
    pageId = await nb.createPage(binderPath: section.path);
  }

  Future<void> idle() => nb.runOnChainForTest(() async {});

  Future<void> stop() async {
    for (final g in seams.gates) {
      if (!g.isCompleted) g.complete();
    }
    await nb.flush();
    await idle();
    await noticeSub.cancel();
    nb.dispose();
    await deleteTestFolder(root);
  }

  // [stop] for a widget test: its work may need the test's clock.
  Future<void> stopIn(WidgetTester t) async {
    for (final g in seams.gates) {
      if (!g.isCompleted) g.complete();
    }
    await flushSaves(t, nb);
    await t.runAsync(stop);
  }

  Future<void> until(bool Function() done, String what) => realIoUntil(done, what);

  // What another device does: replaces the file behind the app's back, adding a
  // field this build doesn't know and changing two cover fields.
  void externalReplace({String owner = 'Them', String title = 'Theirs'}) {
    final b = Binder.parse(fileText()).withOwner(owner).withTitle(title);
    binderFile().writeAsStringSync(b.write().replaceFirst('{', '{"x-future":{"k":1},'));
  }

  void expectExternalSurvived() {
    final text = fileText();
    expect(text, contains('"x-future":{"k":1}'));
    expect(text, contains('"owner":"Them"'));
    expect(text, contains('"title":"Theirs"'));
  }

  Binder foreign({String id = 'otherbinder00001', String title = 'Other'}) =>
      Binder.create(id: id, title: title, color: binderPalette.first);

  setUp(() {
    answer = true;
  });

  group('9. a change after an unseen replacement keeps the replacement', () {
    for (final (name, change) in <(String, Future<void> Function(Notebook, String))>[
      ('AI access', (nb, p) => nb.setBinderAiAccess(p, AiAccess.open)),
      ('a box type', (nb, p) => nb.setBinderBoxType(p, 'image', false)),
      ('attachment storage', (nb, p) => nb.setBinderAttachmentStorage(p, AttachmentStorage.embedded)),
      ('the cover', (nb, p) => nb.updateBinder(p, description: 'mine')),
    ]) {
      test(name, () async {
        await start();
        externalReplace();
        await change(nb, section.path);
        await nb.flush();
        expectExternalSurvived();
        await stop();
      });
    }

    test('a temp swapped while it is removed after a landed change, its path taken: the kept copy is listed', () async {
      await start();
      var once = true;
      seams.beforeMoveAside = () {
        if (!once) return;
        once = false;
        externalReplace();
      };
      seams.beforeFinalCheck = (path) async {
        if (!path.contains('.tmp.')) return;
        seams.beforeFinalCheck = null;
        File(path).writeAsStringSync('swapped in the temp\'s aside');
        File(path.substring(0, path.indexOf('.tmp.') + 4)).writeAsStringSync('a newer file');
      };
      await nb.updateBinder(section.path, description: 'mine');
      await nb.flush();
      seams.beforeMoveAside = null;
      final recovered = folder.listSync().whereType<File>().where((f) => f.path.contains('-recovered-')).toList();
      expect(recovered, hasLength(1), reason: 'the kept copy of the swapped temp');
      expect(nb.binderCopyRows(nb.binders.single).map((r) => r.path), contains(recovered.single.path));
      await stop();
    });

    test('queued changes each apply only their own delta', () async {
      await start();
      externalReplace();
      final a = nb.setBinderAiAccess(section.path, AiAccess.privileged);
      final b = nb.updateBinder(section.path, owner: 'Mine');
      await Future.wait([a, b]);
      final saved = Binder.parse(fileText());
      expect(saved.aiAccess, AiAccess.privileged);
      expect(saved.owner, 'Mine');
      expect(saved.title, 'Theirs');
      expect(fileText(), contains('"x-future":{"k":1}'));
      await stop();
    });
  });

  group('10. a refused setting shows the saved value', () {
    test('the panel value, aiAccessFor and a fresh notebook, with a notice', () async {
      await start();
      seams.failMoves = 5;
      await nb.setBinderAiAccess(section.path, AiAccess.open);
      expect(nb.binderAiAccess(section.path), isNull);
      expect(nb.aiAccessFor(pageId).value, AiAccess.guarded);
      expect(nb.shownAiAccessFor(pageId).value, AiAccess.guarded);
      expect(section.pending, isEmpty);
      expect(notices.single, startsWith("Binder Work: the change wasn't saved."));
      expect(fileText(), isNot(contains('"ai"')));
      expect(names().where((n) => n.endsWith('.tmp')), isEmpty, reason: 'the refused change''s temp is removed (T)');
      final again = makeNotebook();
      await again.load();
      final fresh = await again.addBinder(folder.path);
      expect(again.binderAiAccess(fresh.path), isNull);
      again.dispose();
      await stop();
    });

    test('a read-only file is named as such, with the file unchanged', () async {
      await start();
      final before = fileText();
      if (Platform.isWindows) {
        Process.runSync('attrib', ['+R', binderFile().path]);
      } else {
        Process.runSync('chmod', ['444', binderFile().path]);
      }
      await nb.setBinderBoxType(section.path, 'image', false);
      if (Platform.isWindows) {
        Process.runSync('attrib', ['-R', binderFile().path]);
      } else {
        Process.runSync('chmod', ['644', binderFile().path]);
      }
      expect(notices.single, contains('The binder file is read-only'));
      expect(nb.binderBoxType(section.path, 'image'), isNull);
      expect(fileText(), before);
      expect(names().where((n) => n.endsWith('.tmp')), isEmpty);
      await stop();
    });
  });

  test('11. a refused first setting with a second queued: saved plus the second', () async {
    await start();
    final c0 = seams.holdNext();
    final c1 = seams.holdNext();
    seams.failMoves = 5; // update 0 fails on every try
    final first = nb.setBinderAiAccess(section.path, AiAccess.open);
    final second = nb.updateBinder(section.path, title: 'Second');
    expect(nb.binderAiAccess(section.path), AiAccess.open);
    expect(section.title, 'Second');
    c0.complete();
    await first;
    // The second change is still waiting: the screen is saved plus the second.
    expect(nb.binderAiAccess(section.path), isNull);
    expect(section.title, 'Second');
    c1.complete();
    expect(await second, isTrue);
    expect(fileText(), contains('"title":"Second"'));
    expect(fileText(), isNot(contains('"ai"')));
    await stop();
  });

  test('a queued re-allow of a box type does not let the reflow move a box the saved binder disallows', () async {
    await start();
    await nb.setBinderBoxType(section.path, 'image', false);
    await idle();
    await nb.open(pageId);
    expect(nb.current!.fileDisallowedTypes, contains('image'));
    final c0 = seams.holdNext();
    final queued = nb.setBinderBoxType(section.path, 'image', true);
    expect(nb.binderBoxType(section.path, 'image'), isTrue, reason: 'the screen shows the queued change');
    nb.notifyListeners();
    expect(nb.current!.fileDisallowedTypes, contains('image'), reason: 'the reflow uses the saved file');
    c0.complete();
    await queued;
    nb.notifyListeners();
    expect(nb.current!.fileDisallowedTypes, isNot(contains('image')));
    await stop();
  });

  group('12. a pending change never loosens what AI may do', () {
    test('a pending loosening leaves AI strict, the screen shows it', () async {
      await start();
      final c0 = seams.holdNext();
      final f = nb.setBinderAiAccess(section.path, AiAccess.open);
      expect(nb.shownAiAccessFor(pageId).value, AiAccess.open);
      expect(nb.aiAccessFor(pageId).value, AiAccess.guarded);
      c0.complete();
      await f;
      expect(nb.aiAccessFor(pageId).value, AiAccess.open);
      await stop();
    });

    test('a pending tightening applies at once', () async {
      await start();
      await nb.setBinderAiAccess(section.path, AiAccess.open);
      final c = seams.holdNext();
      final f = nb.setBinderAiAccess(section.path, AiAccess.guarded);
      expect(nb.aiAccessFor(pageId).value, AiAccess.guarded);
      c.complete();
      await f;
      await stop();
    });
  });

  group('13. the stricter value on disk is kept', () {
    test('a. AI access made stricter elsewhere: the request does not loosen it, with a notice', () async {
      await start();
      await nb.setBinderAiAccess(section.path, AiAccess.open);
      binderFile().writeAsStringSync(Binder.parse(fileText()).withAiAccess(AiAccess.guarded).write());
      await nb.setBinderAiAccess(section.path, AiAccess.privileged);
      expect(Binder.parse(fileText()).aiAccess, AiAccess.guarded);
      expect(nb.binderAiAccess(section.path), AiAccess.guarded);
      expect(notices.single, contains('AI access stays Guarded'));
      await stop();
    });

    test('a. a box type disallowed elsewhere stays disallowed', () async {
      await start();
      binderFile().writeAsStringSync(Binder.parse(fileText()).withBoxType('image', false).write());
      await nb.setBinderBoxType(section.path, 'image', true);
      expect(Binder.parse(fileText()).boxTypeChoice('image'), isFalse);
      expect(nb.binderBoxType(section.path, 'image'), isFalse);
      expect(notices.single, contains('stays not allowed'));
      await stop();
    });

    test('b. made stricter after the request was queued', () async {
      await start();
      await nb.setBinderAiAccess(section.path, AiAccess.open);
      final c = seams.holdNext();
      final f = nb.setBinderAiAccess(section.path, AiAccess.privileged);
      binderFile().writeAsStringSync(Binder.parse(fileText()).withAiAccess(AiAccess.guarded).write());
      c.complete();
      await f;
      expect(Binder.parse(fileText()).aiAccess, AiAccess.guarded);
      await stop();
    });

    test('c. a looser value on disk is replaced by a stricter request (guard)', () async {
      await start();
      await nb.setBinderAiAccess(section.path, AiAccess.open);
      await nb.setBinderAiAccess(section.path, AiAccess.guarded);
      expect(Binder.parse(fileText()).aiAccess, AiAccess.guarded);
      expect(notices, isEmpty);
      await stop();
    });

    test('d. a request that loosens with nothing stricter on disk lands (guard)', () async {
      await start();
      await nb.setBinderAiAccess(section.path, AiAccess.open);
      expect(Binder.parse(fileText()).aiAccess, AiAccess.open);
      expect(notices, isEmpty);
      await stop();
    });

    test('e. saved Guarded; Open refused; Privileged queued: Privileged lands with no notice', () async {
      await start();
      final c0 = seams.holdNext();
      final c1 = seams.holdNext();
      seams.failMoves = 5;
      final first = nb.setBinderAiAccess(section.path, AiAccess.open);
      final second = nb.setBinderAiAccess(section.path, AiAccess.privileged);
      c0.complete();
      await first;
      seams.failMoves = 0;
      c1.complete();
      await second;
      expect(Binder.parse(fileText()).aiAccess, AiAccess.privileged);
      expect(notices.where((n) => n.contains('stays')), isEmpty);
      await stop();
    });
  });

  group('14. a binder that was here is the only one taken up again', () {
    late String original;
    late String id;

    Future<void> begin() async {
      await start();
      original = fileText();
      id = section.saved!.id;
    }

    Future<void> foreignThenRestore() async {
      final other = foreign().write();
      binderFile().writeAsStringSync(other);
      await nb.checkBinderFile(binderFile().path);
      final s = nb.binders.single;
      expect(s.available, isFalse);
      expect(s.binder, isNull);
      expect(s.other!.title, 'Other');
      expect(s.reason, startsWith('This folder now holds another binder ("Other")'));
      expect(nb.isReadOnlyPage(pageId), isTrue);
      expect(fileText(), other, reason: 'the other binder file is not touched');
      binderFile().writeAsStringSync(original);
      await nb.checkBinderFile(binderFile().path);
      expect(nb.binders.single.available, isTrue);
      expect(nb.binders.single.binder!.id, id);
    }

    // A box added to the open page, its save still to come.
    String pendingEdit() => nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;

    File pageFile() => File('${folder.path}${Platform.pathSeparator}$pageId.canvas');

    // The edit is kept in recovery, not written into the folder (held edits).
    void expectKept(String box) {
      final kept = nb.recoveryStoreForTest!.indexEntries.where((e) => e.pageId == pageId).toList();
      expect(kept, hasLength(1), reason: 'the edit is kept in recovery');
      expect(kept.single.page.node(box), isNotNull);
      expect(readPage(pageFile().readAsStringSync()).node(box), isNull, reason: 'nothing is written to the folder');
    }

    // Back with the original file: the kept edit lands.
    Future<void> expectLanded(String box) async {
      await nb.flush();
      await until(() {
        try {
          return readPage(pageFile().readAsStringSync()).node(box) != null &&
              nb.recoveryStoreForTest!.indexEntries.where((e) => e.pageId == pageId).isEmpty;
        } on Object {
          return false;
        }
      }, 'the kept edit to land');
    }

    test('original, missing, foreign', () async {
      await begin();
      // The edit after the delete: that can take a moment, and an autosave in it
      // would land the edit in the folder.
      await userDelete(binderFile());
      final box = pendingEdit();
      await nb.checkBinderFile(binderFile().path);
      expect(nb.binders.single.status, BinderStatus.unavailable);
      expectKept(box);
      await foreignThenRestore();
      await expectLanded(box);
      await stop();
    });

    test('original, damaged, foreign', () async {
      await begin();
      final box = pendingEdit();
      binderFile().writeAsStringSync('{oops');
      await nb.checkBinderFile(binderFile().path);
      expect(nb.binders.single.status, BinderStatus.unreadable);
      expectKept(box);
      await foreignThenRestore();
      await expectLanded(box);
      await stop();
    });

    test('the folder gone, back with another binder', () async {
      await begin();
      await nb.flush();
      final moved = Directory(awayFrom(folder.path)); // not beside it, where it would be found again (0280)
      await userMove(folder, moved.path);
      final box = pendingEdit(); // after the move, as above
      await nb.checkFolders();
      expect(nb.binders.single.missing, isTrue);
      await userMove(moved, folder.path);
      binderFile().writeAsStringSync(foreign().write());
      await nb.checkFolders();
      final s = nb.binders.single;
      expect(s.binder, isNull);
      expect(s.other, isNotNull);
      expect(s.available, isFalse);
      expectKept(box);
      await stop();
    });

    test('a replacement between the watcher read and the reopen read', () async {
      await begin();
      await userDelete(binderFile());
      await nb.checkBinderFile(binderFile().path);
      binderFile().writeAsStringSync(original);
      // The checker reads the original; before the reopen reads again, another
      // binder's file takes its place.
      seams.afterSweep = () {
        seams.afterSweep = null;
        binderFile().writeAsStringSync(foreign().write());
      };
      await nb.checkBinderFile(binderFile().path);
      final s = nb.binders.single;
      expect(s.available, isFalse);
      expect(s.other, isNotNull);
      expect(Binder.parse(fileText()).title, 'Other');
      await stop();
    });

    test('a restart lists the folder read-only too', () async {
      await begin();
      binderFile().writeAsStringSync(foreign().write());
      await nb.flush();
      final again = makeNotebook();
      await again.load();
      final s = again.binders.single;
      expect(s.available, isFalse);
      expect(s.other, isNotNull);
      again.dispose();
      await stop();
    });

    test('the same id reopens (guard)', () async {
      await begin();
      await userDelete(binderFile());
      await nb.checkBinderFile(binderFile().path);
      binderFile().writeAsStringSync(original);
      await nb.checkBinderFile(binderFile().path);
      expect(nb.binders.single.available, isTrue);
      expect(nb.binders.single.other, isNull);
      await stop();
    });

    test('Use this binder adopts the other binder and its id', () async {
      await begin();
      final other = foreign();
      binderFile().writeAsStringSync(other.write());
      await nb.checkBinderFile(binderFile().path);
      await nb.useThisBinder(section.path);
      final s = nb.binders.single;
      expect(s.available, isTrue);
      expect(s.binder!.id, other.id);
      final saved = jsonDecode(savedText(File('${root.path}/binders.json'))) as Map;
      expect((saved['binderIds'] as Map).values, [other.id]);
      await stop();
    });

    test('Use this binder is refused for an id listed at another folder', () async {
      await begin();
      final second = await Directory('${root.path}/Second').create();
      final other = foreign(id: 'secondbinder0001', title: 'Second');
      File('${second.path}/$binderFileName').writeAsStringSync(other.write());
      await nb.addBinder(second.path);
      binderFile().writeAsStringSync(other.write());
      await nb.checkBinderFile(binderFile().path);
      expect(nb.binders.first.other, isNotNull);
      await expectLater(nb.useThisBinder(section.path), throwsA(isA<NotebookException>()));
      expect(nb.binders.first.other, isNotNull);
      await stop();
    });

    test('Use this binder asks when cover changes of the old binder are pending', () async {
      await begin();
      seams.failMoves = 50;
      await nb.updateBinder(section.path, title: 'Draft');
      binderFile().writeAsStringSync(foreign().write());
      seams.failMoves = 0;
      await nb.checkBinderFile(binderFile().path);
      expect(nb.coverPendingFor(section.path), isNotEmpty);
      answer = false;
      await nb.useThisBinder(section.path);
      expect(asked.single.$1, UserQuestion.discardCoverChanges);
      expect(nb.binders.single.other, isNotNull, reason: 'declined: nothing changed');
      answer = true;
      await nb.useThisBinder(section.path);
      expect(nb.binders.single.available, isTrue);
      expect(nb.coverPendingFor(section.path), isEmpty);
      expect(Binder.parse(fileText()).title, 'Other');
      await stop();
    });
  });

  group('15. a missing file', () {
    test('a locked not-found read makes the binder unavailable at once, the file back reopens the page', () async {
      await start();
      final original = fileText();
      await nb.open(pageId);
      await userDelete(binderFile());
      await nb.checkBinderFile(binderFile().path);
      expect(section.status, BinderStatus.unavailable);
      expect(nb.currentId, standalonePage, reason: 'the fallback page');
      binderFile().writeAsStringSync(original);
      await nb.checkBinderFile(binderFile().path);
      final back = nb.binders.single;
      expect(back.available, isTrue);
      expect(nb.currentId, pageId, reason: 'the page that was open comes back');
      await stop();
    });

    test('a page the user opened meanwhile is not replaced', () async {
      await start();
      final original = fileText();
      await nb.open(pageId);
      await userDelete(binderFile());
      await nb.checkBinderFile(binderFile().path);
      final other = await nb.createPage();
      await nb.open(other);
      binderFile().writeAsStringSync(original);
      await nb.checkBinderFile(binderFile().path);
      expect(nb.binders.single.available, isTrue);
      expect(nb.currentId, other);
      await stop();
    });

    test('a not-found read after an abandoned lock wait decides nothing; it is checked again', () async {
      await start();
      final hold = Completer<void>();
      unawaited(nb.folderLocks.run(folder, () => hold.future));
      await userDelete(binderFile());
      final check = nb.checkBinderFile(binderFile().path);
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(section.status, BinderStatus.available, reason: 'not acted on');
      hold.complete();
      await check;
      await until(() => nb.binders.single.status == BinderStatus.unavailable, 'the recheck');
      await stop();
    });

    test('a binder-file aside with no file is not unavailable; it is put back after the wait', () async {
      await start();
      final original = fileText();
      File('${folder.path}/$binderFileName.4242-ab12-cd34.cas-old').writeAsStringSync(original);
      await userDelete(binderFile());
      await nb.checkBinderFile(binderFile().path);
      expect(section.status, BinderStatus.available);
      expect(binderFile().existsSync(), isFalse);
      await until(() => binderFile().existsSync(), 'the aside put back');
      expect(fileText(), original);
      await nb.checkBinderFile(binderFile().path);
      expect(nb.binders.single.available, isTrue);
      await stop();
    });
  });

  group('16. kept copies of the binder file', () {
    // An update that ends with the file deleted leaves its temp.
    Future<BinderCopyRow> goneWithTemp() async {
      await start();
      seams.beforeMoveAside = () {
        binderFile().deleteSync(); // refused as busy: Noted tries again, and so does this
        seams.beforeMoveAside = null;
      };
      await nb.setBinderBoxType(section.path, 'image', false);
      await nb.checkBinderFile(binderFile().path);
      final rows = nb.binderCopyRows(nb.binders.single);
      expect(rows, hasLength(1));
      return rows.single;
    }

    test('gone: the temp is listed at once with Put back; Put back restores it', () async {
      final row = await goneWithTemp();
      expect(nb.binders.single.status, BinderStatus.unavailable);
      expect(row.canPutBack, isTrue);
      expect(row.label, 'an interrupted change');
      await nb.putBackBinderCopy(section.path, row.path);
      expect(binderFile().existsSync(), isTrue);
      await until(() => nb.binders.single.available, 'the binder back');
      expect(nb.binderCopyRows(nb.binders.single), isEmpty);
      await stop();
    });


    test('R-3: a copy that arrives or goes while the app runs is listed or dropped through the change event', () async {
      await start();
      expect(nb.binderCopyRows(section), isEmpty);
      final copy = File('${folder.path}${Platform.pathSeparator}$binderFileName.1-2.tmp')..writeAsStringSync(fileText());
      await nb.filesChanged([copy.path]);
      expect(nb.binderCopyRows(nb.binders.single).map((r) => r.path), [copy.path]);
      await userDelete(copy);
      await nb.filesChanged([copy.path]);
      expect(nb.binderCopyRows(nb.binders.single), isEmpty);
      await stop();
    });

    // Area-data-integrity 2026-12-20, R-2.
    test('a binder file put back while a change is cleaned up: it stays, with a notice, and the replaced one is listed, also after a restart', () async {
      await start();
      final older = fileText();
      // Written on another device: nothing else holds it once sync puts [older] back.
      binderFile().writeAsStringSync(Binder.parse(older).withOwner('only here').write());
      await nb.checkBinderFile(binderFile().path);
      seams.beforeFinalCheck = (path) async {
        if (!path.contains('.cas-')) return;
        seams.beforeFinalCheck = null;
        binderFile().writeAsStringSync(older);
      };
      await nb.setBinderBoxType(section.path, 'image', false);
      await idle();
      Future<void> check(Notebook n) async {
        expect(fileText(), older);
        final s = n.binders.single;
        expect(s.available, isTrue);
        final row = n.binderCopyRows(s).single;
        expect(Binder.parse(File(row.path).readAsStringSync()).owner, 'only here');
      }

      await check(nb);
      expect(notices, ['Binder Work: $binderUnconfirmedText.']);
      final again = makeNotebook();
      await again.load();
      await check(again);
      await again.flush();
      again.dispose();
      await stop();
    });

    test('a setting published in doubt is told as "may have been saved", never as not saved', () async {
      await start();
      final older = fileText();
      seams.beforeFinalCheck = (path) async {
        if (path.contains('.cas-')) binderFile().writeAsStringSync(older);
      };
      await nb.setBinderBoxType(section.path, 'image', false);
      await idle();
      await until(() => notices.isNotEmpty, 'the notice');
      seams.beforeFinalCheck = null;
      expect(notices.single, contains('may have been saved'));
      expect(notices.single, isNot(contains("wasn't saved")));
      await stop();
    });

    test('a Drive-style copy of the binder file is listed, not merged', () async {
      await start();
      final before = binderFile().readAsStringSync();
      final copy = File('${folder.path}${Platform.pathSeparator}noted-binder (1).json')..writeAsStringSync(fileText());
      await nb.filesChanged([copy.path]);
      expect(nb.binderCopyRows(nb.binders.single).map((r) => r.path), [copy.path]);
      expect(copy.existsSync(), isTrue);
      expect(binderFile().readAsStringSync(), before);
      await stop();
    });
    testWidgets('R-2: a foreign copy offers only Delete; a valid copy offers Put back and Delete', (t) async {
      t.view.physicalSize = const Size(1200, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      late String valid;
      late String foreignCopy;
      await t.runAsync(() async {
        await start();
        valid = '${folder.path}${Platform.pathSeparator}$binderFileName.1-2.tmp';
        foreignCopy = '${folder.path}${Platform.pathSeparator}noted-binder-conflict-ab.json';
        File(valid).writeAsStringSync(fileText());
        File(foreignCopy).writeAsStringSync(foreign().write());
        await userDelete(binderFile());
        await nb.checkBinderFile(binderFile().path);
        await nb.refreshBinderCopies(folder.path);
      });
      await t.pumpWidget(MaterialApp(home: Home(notebook: nb)));
      await t.pump();
      expect(find.byKey(ValueKey('binder-copy-put-back-$valid')), findsOneWidget);
      expect(find.byKey(ValueKey('binder-copy-delete-$valid')), findsOneWidget);
      expect(find.byKey(ValueKey('binder-copy-put-back-$foreignCopy')), findsNothing);
      expect(find.byKey(ValueKey('binder-copy-delete-$foreignCopy')), findsOneWidget);
      expect(find.textContaining("Copy of another binder's file"), findsOneWidget);
      final rows = {for (final r in nb.binderCopyRows(nb.binders.single)) r.path: r.forOtherBinder};
      expect(rows, {valid: false, foreignCopy: true});
      await t.pumpWidget(const SizedBox());
      await stopIn(t);
    });

    test('R-1 (round 2): a copy replaced between the publish and its removal survives; the binder holds the verified bytes', () async {
      final row = await goneWithTemp();
      nb.putBackBeforeDeleteHook = () async => File(row.path).writeAsStringSync('a sync replacement');
      await nb.putBackBinderCopy(section.path, row.path);
      nb.putBackBeforeDeleteHook = null;
      expect(fileText(), utf8.decode(row.bytes!));
      expect(File(row.path).readAsStringSync(), 'a sync replacement');
      expect(nb.binderCopyRows(nb.binders.single).map((r) => r.path), contains(row.path));
      await nb.checkBinderFile(binderFile().path); // the reconcile that Put back queued
      await stop();
    });

    test('round 3: the binder file removed between the publish and the copy\'s removal: the copy survives', () async {
      final row = await goneWithTemp();
      nb.putBackBeforeDeleteHook = () async => binderFile().deleteSync();
      await nb.putBackBinderCopy(section.path, row.path);
      nb.putBackBeforeDeleteHook = null;
      expect(File(row.path).existsSync(), isTrue, reason: 'the only copy is kept');
      expect(File(row.path).readAsBytesSync(), row.bytes);
      await nb.checkBinderFile(binderFile().path);
      await stop();
    });

    test('the binder file replaced by another version of the same binder before the copy\'s removal: the copy survives '
        '(Codex run-diff-9 R-1)', () async {
      final row = await goneWithTemp();
      nb.putBackBeforeDeleteHook = () async {
        final json = jsonDecode(binderFile().readAsStringSync()) as Map<String, dynamic>;
        json['title'] = 'Changed on another device';
        binderFile().writeAsStringSync(jsonEncode(json));
      };
      await nb.putBackBinderCopy(section.path, row.path);
      nb.putBackBeforeDeleteHook = null;
      expect(File(row.path).existsSync(), isTrue, reason: 'the restored fields are kept only in the copy');
      expect(File(row.path).readAsBytesSync(), row.bytes);
      expect(nb.binderCopyRows(nb.binders.single).map((r) => r.path), contains(row.path));
      await nb.checkBinderFile(binderFile().path);
      expect(File(row.path).existsSync(), isTrue);
      expect(nb.binderCopyRows(nb.binders.single).map((r) => r.path), contains(row.path));
      await stop();
    });

    test('12. the binder file replaced by another version of the same binder while the copy is re-checked '
        '(the final check, not the early one): the copy survives and Put back reports it', () async {
      final row = await goneWithTemp();
      nb.putBackBeforeFinalCheckHook = (path) async {
        final json = jsonDecode(binderFile().readAsStringSync()) as Map<String, dynamic>;
        json['title'] = 'Changed on another device during the re-check';
        binderFile().writeAsStringSync(jsonEncode(json));
      };
      await nb.putBackBinderCopy(section.path, row.path);
      nb.putBackBeforeFinalCheckHook = null;
      expect(File(row.path).existsSync(), isTrue, reason: 'the copy was not deleted on an older redundancy check');
      expect(File(row.path).readAsBytesSync(), row.bytes);
      expect(nb.binderCopyRows(nb.binders.single).map((r) => r.path), contains(row.path));
      await nb.checkBinderFile(binderFile().path);
      expect(File(row.path).existsSync(), isTrue);
      await stop();
    });

    test('12. the binder file removed while the copy is re-checked (after its read): the copy survives', () async {
      final row = await goneWithTemp();
      nb.putBackBeforeFinalCheckHook = (path) async => binderFile().deleteSync();
      await nb.putBackBinderCopy(section.path, row.path);
      nb.putBackBeforeFinalCheckHook = null;
      expect(File(row.path).readAsBytesSync(), row.bytes);
      await nb.checkBinderFile(binderFile().path);
      await stop();
    });

    test('a pending cover change\'s temp, put back and kept, is not deleted when that change lands '
        '(Codex run-diff-9 R-1, reviewer)', () async {
      await start();
      var n = 0;
      seams.beforeMoveAside = () => externalReplace(owner: 'Them ${n++}');
      expect(await nb.updateBinder(section.path, title: 'Draft'), isFalse);
      seams.beforeMoveAside = null;
      final temp = nb.binderCopyRows(section).firstWhere((r) => r.label == 'an interrupted change');
      final kept = File(temp.path).readAsBytesSync();
      await userDelete(binderFile());
      await nb.checkBinderFile(binderFile().path);
      nb.putBackBeforeDeleteHook = () async {
        final json = jsonDecode(binderFile().readAsStringSync()) as Map<String, dynamic>;
        json['owner'] = 'Another device';
        binderFile().writeAsStringSync(jsonEncode(json));
      };
      await nb.putBackBinderCopy(section.path, temp.path);
      nb.putBackBeforeDeleteHook = null;
      await nb.checkBinderFile(binderFile().path, force: true);
      nb.retryCovers();
      await until(() => nb.coverPendingFor(section.path).isEmpty, 'the cover change lands');
      await idle();
      expect(File(temp.path).existsSync(), isTrue, reason: 'only its row\'s Delete removes a copy that was put back');
      expect(File(temp.path).readAsBytesSync(), kept);
      expect(nb.binderCopyRows(nb.binders.single).map((r) => r.path), contains(temp.path));
      await stop();
    });

    test('round 3: a check after a keepsChanging halt does not retry the cover change', () async {
      await start();
      var n = 0;
      seams.beforeMoveAside = () => externalReplace(owner: 'Them ${n++}');
      expect(await nb.updateBinder(section.path, title: 'Draft'), isFalse);
      seams.beforeMoveAside = null;
      await idle();
      final before = seams.updates;
      await nb.checkBinderFile(binderFile().path, force: true);
      await idle();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await idle();
      expect(seams.updates, before, reason: 'the halt holds until resume, hide or quit');
      // A check with no force, on the unchanged file, does not lift it either.
      await nb.checkBinderFile(binderFile().path);
      await idle();
      expect(seams.updates, before, reason: 'a plain check does not retry');
      expect(nb.coverNotSaved(section.path), isTrue);
      nb.retryCovers();
      await until(() => !nb.coverNotSaved(section.path), 'the retry after resume');
      await stop();
    });

    test('round 4: Put back with a failed temp write: a NotebookException, the temp gone, a foreign file kept', () async {
      final row = await goneWithTemp();
      Set<String> tmps() => {
        for (final f in folder.listSync().whereType<File>())
          if (f.path.endsWith('.tmp')) f.path,
      };
      final before = tmps();
      seams.partialTempWrite = true;
      await expectLater(nb.putBackBinderCopy(section.path, row.path), throwsA(isA<NotebookException>()));
      expect(tmps(), before, reason: 'the part-written temp is gone');
      expect(binderFile().existsSync(), isFalse);
      // Someone else's file at the temp path is kept.
      seams.partialTempWrite = true;
      seams.afterPartialTemp = (t) {
        seams.afterPartialTemp = null;
        t.writeAsStringSync('someone else wrote this');
      };
      await expectLater(nb.putBackBinderCopy(section.path, row.path), throwsA(isA<NotebookException>()));
      final extra = tmps().difference(before);
      expect(extra, hasLength(1));
      expect(File(extra.single).readAsStringSync(), 'someone else wrote this');
      await stop();
    });

    test('round 4: Discard removes only the changes the user was asked about', () async {
      await start();
      seams.failMoves = 100;
      await nb.updateBinder(section.path, title: 'First');
      expect(nb.coverNotSaved(section.path), isTrue);
      nb.questioner = (q, title) async {
        // A change typed while the question is open.
        unawaited(nb.updateBinder(section.path, description: 'Added while asking'));
        return true;
      };
      expect(await nb.confirmDiscardCoverChanges(section.path), isTrue);
      final left = nb.coverPendingFor(section.path);
      expect(left.map((c) => c.fields), [
        {'description': 'Added while asking'},
      ]);
      seams.failMoves = 0;
      await until(() => textOrEmpty().contains('Added while asking'), 'the kept change to land');
      expect(fileText(), isNot(contains('First')));
      await stop();
    });

    // Another writer puts the older file back at each publish; counts the publishes.
    int Function() putBackAtEachPublish(String older) {
      var publishes = 0;
      seams.beforeFinalCheck = (path) async {
        if (!path.contains('.cas-')) return;
        publishes++;
        binderFile().writeAsStringSync(older);
      };
      return () => publishes;
    }

    test('a cover change published in doubt is not written again: not by a check, the app coming back, hide or quit', () async {
      await start();
      final older = fileText();
      final publishes = putBackAtEachPublish(older);
      expect(await nb.updateBinder(section.path, title: 'Mine'), isFalse);
      await idle();
      await nb.checkBinderFile(binderFile().path, force: true);
      await until(() => notices.isNotEmpty, 'the notice');
      final published = publishes();
      final files = names();
      expect(published, greaterThan(0));
      expect(notices.single, 'Binder Work: $binderUnconfirmedText.');
      expect(nb.coverPendingFor(section.path), isEmpty);
      expect(nb.coverNotSaved(section.path), isFalse);
      expect(section.binder!.title, Binder.parse(older).title, reason: 'what the file holds is shown');
      for (var i = 0; i < 5; i++) {
        await nb.checkBinderFile(binderFile().path, force: i.isEven);
        await nb.checkFolders();
        nb.retryCovers();
        await nb.coverHidden();
        await idle();
      }
      expect(await nb.prepareToExit(), isTrue);
      await idle();
      expect(seams.updates, 1);
      expect(publishes(), published);
      expect(names(), files, reason: 'no more copies in the folder');
      expect(asked, isEmpty, reason: 'quit asks about no unwritten change');
      expect(fileText(), older);
      seams.beforeFinalCheck = null;
      await stop();
    });

    for (final field in ['title', 'description', 'owner', 'color']) {
      test('a cover change in doubt is not written over a $field set elsewhere', () async {
        await start();
        final b = Binder.parse(fileText());
        final theirs = switch (field) {
          'title' => b.withTitle('Theirs'),
          'description' => b.withDescription('Theirs'),
          'owner' => b.withOwner('Theirs'),
          _ => b.withColor(binderPalette[2]),
        }.write();
        putBackAtEachPublish(theirs);
        expect(
          await nb.updateBinder(
            section.path,
            title: field == 'title' ? 'Mine' : null,
            description: field == 'description' ? 'Mine' : null,
            owner: field == 'owner' ? 'Mine' : null,
            color: field == 'color' ? binderPalette[3] : null,
          ),
          isFalse,
        );
        seams.beforeFinalCheck = null;
        await nb.checkBinderFile(binderFile().path, force: true);
        await idle();
        nb.retryCovers();
        await nb.coverHidden();
        await idle();
        expect(await nb.prepareToExit(), isTrue);
        await idle();
        expect(fileText(), theirs, reason: 'the app coming back, hide or quit wrote over it');
        await stop();
      });
    }

    test('a cover change queued behind one in doubt is still written', () async {
      await start();
      final older = fileText();
      final hold = seams.holdNext();
      final first = nb.updateBinder(section.path, title: 'Mine');
      final second = nb.updateBinder(section.path, owner: 'Me');
      seams.beforeFinalCheck = (path) async {
        if (!path.contains('.cas-')) return;
        if (seams.updates > 1) return;
        binderFile().writeAsStringSync(older);
      };
      hold.complete();
      expect(await first, isFalse);
      expect(await second, isTrue);
      await idle();
      seams.beforeFinalCheck = null;
      expect(nb.coverPendingFor(section.path), isEmpty);
      expect(Binder.parse(fileText()).owner, 'Me');
      expect(Binder.parse(fileText()).title, Binder.parse(older).title);
      expect(seams.updates, 2);
      await stop();
    });

    test('a setting published in doubt is not written again', () async {
      await start();
      final publishes = putBackAtEachPublish(fileText());
      await nb.setBinderBoxType(section.path, 'image', false);
      await idle();
      final published = publishes();
      final files = names();
      for (var i = 0; i < 10; i++) {
        await nb.checkBinderFile(binderFile().path, force: true);
        await idle();
      }
      expect(seams.updates, 1);
      expect(publishes(), published);
      expect(names(), files);
      seams.beforeFinalCheck = null;
      await stop();
    });

    // One replacement, right after the publish: putting the other version back
    // at every publish hides a change that is applied again.
    int Function() replaceOnceAfterPublish(void Function() replace) {
      var publishes = 0;
      seams.beforeFinalCheck = (path) async {
        if (path.contains('.cas-') && publishes++ == 0) replace();
      };
      return () => publishes;
    }

    for (final (what, change, theirs, field) in <(String, Future<bool> Function(), Binder Function(Binder), Object? Function(Binder))>[
      ('cover change', () => nb.updateBinder(section.path, title: 'Mine'), (b) => b.withTitle('Theirs'), (b) => b.title),
      (
        'setting',
        () => nb.setBinderAttachmentStorage(section.path, AttachmentStorage.embedded).then((_) => false),
        (b) => b.withAttachmentStorage(AttachmentStorage.folder),
        (b) => b.attachmentStorage,
      ),
    ]) {
      test('a $what replaced once, right after its publish: the newer version stays', () async {
        await start();
        final newer = theirs(Binder.parse(fileText()));
        final publishes = replaceOnceAfterPublish(() => binderFile().writeAsStringSync(newer.write()));
        expect(await change(), isFalse);
        await nb.checkBinderFile(binderFile().path, force: true);
        await idle();
        nb.retryCovers();
        await nb.coverHidden();
        await idle();
        expect(fileText(), newer.write(), reason: 'the newer version was written over');
        expect(publishes(), 1);
        expect(seams.updates, 1);
        expect(field(section.saved!), field(newer), reason: 'what the file holds is shown');
        expect(section.pending, isEmpty);
        expect(nb.coverPendingFor(section.path), isEmpty);
        expect(notices, ['Binder Work: $binderUnconfirmedText.']);
        await stop();
      });

      test('a $what that can\'t be confirmed but is in the file: saved, with no notice', () async {
        await start();
        addTearDown(() => stampDoubtForTest = false);
        final before = field(section.saved!);
        final publishes = replaceOnceAfterPublish(() => stampDoubtForTest = true);
        final ok = await change();
        stampDoubtForTest = false;
        await idle();
        if (what == 'cover change') expect(ok, isTrue);
        expect(publishes(), 1);
        expect(seams.updates, 1);
        expect(field(Binder.parse(fileText())), isNot(before));
        expect(field(section.saved!), field(Binder.parse(fileText())));
        expect(section.pending, isEmpty);
        expect(nb.coverPendingFor(section.path), isEmpty);
        expect(notices, isEmpty);
        await stop();
      });

      test('a $what whose file can\'t be read after the publish: told, not written again, also not when the file is back', () async {
        await start();
        final newer = theirs(Binder.parse(fileText()));
        final publishes = replaceOnceAfterPublish(() => binderFile().writeAsStringSync('{oops'));
        expect(await change(), isFalse);
        await nb.checkBinderFile(binderFile().path, force: true);
        await idle();
        expect(notices.first, 'Binder Work: $binderUnconfirmedText.');
        expect(notices.where((n) => n.contains("wasn't saved")), isEmpty);
        expect(section.available, isFalse);
        expect(fileText(), '{oops');
        binderFile().writeAsStringSync(newer.write());
        await nb.checkBinderFile(binderFile().path, force: true);
        await idle();
        nb.retryCovers();
        await nb.coverHidden();
        await idle();
        expect(nb.binders.single.available, isTrue);
        expect(field(nb.binders.single.saved!), field(newer));
        expect(fileText(), newer.write());
        expect(publishes(), 1);
        expect(seams.updates, 1);
        await stop();
      });
    }

    test('round 4: removing the binder lifts the halt, so a change after re-adding it is retried', () async {
      await start();
      var n = 0;
      seams.beforeMoveAside = () => externalReplace(owner: 'Them ${n++}');
      expect(await nb.updateBinder(section.path, title: 'Draft'), isFalse);
      seams.beforeMoveAside = null;
      await idle();
      answer = true;
      await nb.removeBinder(section.path);
      final again = await nb.addBinder(folder.path);
      seams.failMoves = 5;
      expect(await nb.updateBinder(again.path, title: 'New'), isFalse);
      seams.failMoves = 0;
      await until(() => textOrEmpty().contains('"title":"New"'), 'the retry after re-adding');
      await stop();
    });

    test('an unlisted folder (no id recorded) uses the temp\'s own id', () async {
      final row = await goneWithTemp();
      nb.forgetBinderIdForTest(section.path);
      await nb.reopenForTest(section.path);
      final rows = nb.binderCopyRows(nb.binders.single);
      expect(rows.single.canPutBack, isTrue);
      await nb.putBackBinderCopy(section.path, rows.single.path);
      expect(binderFile().existsSync(), isTrue);
      expect(Binder.parse(fileText()).id, Binder.parse(utf8.decode(row.bytes!)).id);
      await stop();
    });

    test('Delete asks, and Cancel keeps; the only readable copy is named', () async {
      final row = await goneWithTemp();
      answer = false;
      expect(await nb.deleteBinderCopy(section.path, row.path), isFalse);
      expect(asked.single.$1, UserQuestion.deleteOnlyBinderCopy);
      expect(File(row.path).existsSync(), isTrue);
      answer = true;
      expect(await nb.deleteBinderCopy(section.path, row.path), isTrue);
      expect(File(row.path).existsSync(), isFalse);
      await stop();
    });

    test('Delete with a readable binder file asks the plain question', () async {
      final row = await goneWithTemp();
      await nb.putBackBinderCopy(section.path, row.path);
      await until(() => nb.binders.single.available, 'the binder back');
      final other = File('${folder.path}/$binderFileName.1-2.tmp')..writeAsStringSync('half');
      await nb.checkBinderFile(binderFile().path, force: true);
      await idle();
      await nb.reopenForTest(section.path);
      final rows = nb.binderCopyRows(nb.binders.single);
      expect(rows.single.label, "can't be read by this version");
      answer = false;
      await nb.deleteBinderCopy(section.path, rows.single.path);
      expect(asked.last.$1, UserQuestion.deleteBinderCopy);
      expect(other.existsSync(), isTrue);
      await stop();
    });

    test('a copy of another listed binder is refused; an unlisted folder uses the copy\'s own id', () async {
      final row = await goneWithTemp();
      // Another listed binder holds the id of the temp.
      final id = section.saved?.id ?? Binder.parse(utf8.decode(row.bytes!)).id;
      final second = await Directory('${root.path}/Second').create();
      File('${second.path}/$binderFileName').writeAsStringSync(
        Binder.create(id: 'secondbinder0001', title: 'Second', color: binderPalette.first).write(),
      );
      await nb.addBinder(second.path);
      // Make the copy hold the second binder's id: it belongs to another listed folder.
      final swapped = utf8.encode(Binder.parse(utf8.decode(row.bytes!)).write().replaceAll(id, 'secondbinder0001'));
      File(row.path).writeAsBytesSync(swapped);
      await nb.reopenForTest(section.path);
      final rows = nb.binderCopyRows(nb.binders.firstWhere((b) => b.path == section.path));
      expect(rows, isNotEmpty);
      await expectLater(
        nb.putBackBinderCopy(section.path, rows.first.path),
        throwsA(isA<NotebookException>()),
      );
      expect(binderFile().existsSync(), isFalse);
      await stop();
    });
  });

  group('17. a refused cover edit stays pending and lands by itself', () {
    test('inUse, then the lock is released: it lands, and its temps go only then', () async {
      await start();
      seams.failMoves = 5;
      expect(await nb.updateBinder(section.path, title: 'Draft'), isFalse);
      expect(nb.coverNotSaved(section.path), isTrue);
      expect(section.title, 'Draft', reason: 'the screen shows what was typed');
      expect(fileText(), isNot(contains('Draft')));
      seams.failMoves = 0;
      await until(() => !nb.coverNotSaved(section.path) && textOrEmpty().contains('Draft'), 'the retry');
      await idle();
      expect(nb.coverPendingFor(section.path), isEmpty);
      expect(nb.binderCopyRows(nb.binders.single), isEmpty, reason: 'the temp is not listed once its change landed');
      expect(names().where((n) => n.endsWith('.tmp')), isEmpty);
      await stop();
    });

    test('readOnly: Not saved yet, nothing written, no temp', () async {
      await start();
      if (Platform.isWindows) {
        Process.runSync('attrib', ['+R', binderFile().path]);
      } else {
        Process.runSync('chmod', ['444', binderFile().path]);
      }
      addTearDown(() {
        if (Platform.isWindows) {
          Process.runSync('attrib', ['-R', binderFile().path]);
        } else {
          Process.runSync('chmod', ['644', binderFile().path]);
        }
      });
      expect(await nb.updateBinder(section.path, title: 'Draft'), isFalse);
      expect(nb.coverNotSaved(section.path), isTrue);
      expect(names().where((n) => n.endsWith('.tmp')), isEmpty);
      await nb.discardCoverChanges(section.path);
      await stop();
    });

    test('keepsChanging: Not saved yet, the temp is listed', () async {
      await start();
      var n = 0;
      seams.beforeMoveAside = () => externalReplace(owner: 'Them ${n++}');
      expect(await nb.updateBinder(section.path, title: 'Draft'), isFalse);
      seams.beforeMoveAside = null;
      expect(nb.coverNotSaved(section.path), isTrue);
      expect(nb.binderCopyRows(section).where((r) => r.label == 'an interrupted change'), isNotEmpty);
      await nb.discardCoverChanges(section.path);
      expect(nb.binderCopyRows(nb.binders.single).where((r) => r.label == 'an interrupted change'), isEmpty);
      await stop();
    });

    test('cantWrite: Not saved yet', () async {
      await start();
      seams.failTempWrites = 100;
      expect(await nb.updateBinder(section.path, title: 'Draft'), isFalse);
      expect(nb.coverNotSaved(section.path), isTrue);
      seams.failTempWrites = 0;
      await until(() => textOrEmpty().contains('Draft'), 'the retry');
      await stop();
    });
  });

  test('18. a refused cover edit, then the binder damaged and repaired: it lands', () async {
    await start();
    final original = fileText();
    seams.failMoves = 5;
    await nb.updateBinder(section.path, title: 'Draft');
    seams.failMoves = 100;
    binderFile().writeAsStringSync('{oops');
    await nb.checkBinderFile(binderFile().path);
    expect(nb.binders.single.status, BinderStatus.unreadable);
    expect(nb.coverPendingFor(section.path), hasLength(1));
    seams.failMoves = 0;
    binderFile().writeAsStringSync(original);
    await nb.checkBinderFile(binderFile().path);
    await until(() => textOrEmpty().contains('Draft') && nb.coverPendingFor(section.path).isEmpty, 'the cover change to land');
    expect(nb.coverPendingFor(section.path), isEmpty);
    await stop();
  });

  group('19. a change that can no longer be written is skipped', () {
    // The first change is held inside its update; the binder turns unreadable
    // while the second waits behind it, so the second's job finds it so (U0).
    test('a queued setting, the binder damaged before its job: nothing written; a cover stays pending', () async {
      await start();
      final c0 = seams.holdNext();
      final first = nb.setBinderBoxType(section.path, 'image', false);
      await until(() => seams.updates == 1, 'the first update to start');
      final second = nb.setBinderAiAccess(section.path, AiAccess.open);
      final third = nb.updateBinder(section.path, title: 'Draft');
      nb.markDamagedForTest(section.path);
      c0.complete();
      await first;
      await second;
      await third;
      final text = fileText();
      expect(text, isNot(contains('"ai"')), reason: 'the skipped change wrote nothing');
      expect(nb.coverPendingCountForTest(section.path), 1, reason: 'a cover change stays pending');
      expect(text, isNot(contains('Draft')));
      await stop();
    });

    test('19b. a skipped setting: the screen and aiAccessFor are back to saved, a notice, no temps', () async {
      await start();
      final c0 = seams.holdNext();
      final first = nb.setBinderBoxType(section.path, 'image', false);
      await until(() => seams.updates == 1, 'the first update to start');
      final second = nb.setBinderAiAccess(section.path, AiAccess.open);
      expect(nb.shownAiAccessFor(pageId).value, AiAccess.open);
      nb.markDamagedForTest(section.path);
      c0.complete();
      await first;
      await second;
      expect(notices.where((n) => n.contains("the change wasn't saved")), hasLength(1));
      expect(names().where((n) => n.endsWith('.tmp')), isEmpty);
      expect(nb.aiAccessFor(pageId).value, AiAccess.guarded);
      expect(section.pending.where((p) => p.what == 'AI access'), isEmpty);
      await nb.reopenForTest(section.path);
      expect(nb.binderAiAccess(section.path), isNull);
      expect(nb.shownAiAccessFor(pageId).value, AiAccess.guarded);
      await nb.checkBinderFile(binderFile().path); // the reconcile that was queued
      await stop();
    });
  });

  test('20. a read during our own update is not a missing file (guard)', () async {
    await start();
    Future<void>? check;
    seams.beforePublish = () {
      seams.beforePublish = null;
      // The binder file is set aside right now.
      expect(binderFile().existsSync(), isFalse);
      // Started from the update's chain job, which doesn't await it: outside
      // the job (G1).
      check = Zone.root.run(() => nb.checkBinderFile(binderFile().path));
    };
    await nb.setBinderAiAccess(section.path, AiAccess.open);
    await check;
    await idle();
    expect(nb.binders.single.status, BinderStatus.available);
    expect(Binder.parse(fileText()).aiAccess, AiAccess.open);
    await stop();
  });

  group('22. typing taken before a state change', () {
    Future<void> cover(WidgetTester t) async {
      await t.pumpWidget(MaterialApp(home: Scaffold(body: BinderCover(notebook: nb, path: section.path))));
      await t.pump();
    }

    Future<void> run(WidgetTester t, Future<void> Function() f) async {
      var done = false;
      Object? error;
      unawaited(
        f().then<void>(
          (_) => done = true,
          onError: (Object e) {
            error = e;
            done = true;
          },
        ),
      );
      for (var i = 0; i < 400 && !done; i++) {
        await t.pump(const Duration(milliseconds: 25));
        await t.runAsync(() => realIoPause(20));
      }
      expect(done, isTrue);
      if (error != null) throw error!;
    }

    // Waits on the test clock, which [run] advances: the app's retries and lock
    // waits are test-clock timers, and a real-time limit shrinks under load.
    Future<void> until(bool Function() done, String what) => fakeUntil(done, what);

    Future<void> drain(WidgetTester t) async {
      for (var i = 0; i < 400 && nb.unsavedDescription != null; i++) {
        await t.pump(const Duration(milliseconds: 25));
        await t.runAsync(() => realIoPause(20));
      }
    }

    Future<void> begin(WidgetTester t) async {
      await t.runAsync(start);
      await t.pumpWidget(const SizedBox());
      nb.showCover(section.path);
      await cover(t);
    }

    Future<void> end(WidgetTester t) async {
      await t.pumpWidget(const SizedBox());
      await drain(t);
      await stopIn(t);
    }

    testWidgets('after a change in doubt the cover shows what the file holds, and sends nothing again when it closes', (t) async {
      await begin(t);
      final theirs = (await t.runAsync(() async => Binder.parse(fileText()).withTitle('Theirs').write()))!;
      seams.beforeFinalCheck = (path) async {
        if (path.contains('.cas-')) binderFile().writeAsStringSync(theirs);
      };
      final title = find.byKey(const ValueKey('cover-title'));
      await t.enterText(title, 'Mine');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await run(t, () => until(() => notices.isNotEmpty, 'the notice'));
      seams.beforeFinalCheck = null;
      await run(t, () => nb.checkBinderFile(binderFile().path, force: true));
      await t.pump();
      expect(t.widget<TextField>(title).controller!.text, 'Theirs');
      await t.pumpWidget(const SizedBox());
      await drain(t);
      await settleNotebooks(tester: t, notebooks: [nb]);
      await t.runAsync(() async => expect(fileText(), theirs));
      expect(seams.updates, 1);
      await end(t);
    });

    for (final (name, damage, repair) in <(String, FutureOr<void> Function(), void Function(String))>[
      ('damaged', () => binderFile().writeAsStringSync('{oops'), (o) => binderFile().writeAsStringSync(o)),
      ('missing', () => userDelete(binderFile()), (o) => binderFile().writeAsStringSync(o)),
    ]) {
      testWidgets('the typing survives: $name', (t) async {
        await begin(t);
        final original = await t.runAsync(() async => fileText());
        await t.enterText(find.byKey(const ValueKey('cover-title')), 'Typed title');
        await t.pump();
        await t.runAsync(() async => damage());
        await run(t, () => nb.checkBinderFile(binderFile().path));
        expect(nb.coverPendingFor(section.path).map((c) => c.fields['title']), ['Typed title']);
        await t.runAsync(() async => repair(original!));
        await run(t, () => nb.checkBinderFile(binderFile().path));
        await drain(t);
        await run(t, () => until(() => nb.coverPendingCountForTest(section.path) == 0, 'the typing to land'));
        expect(fileText(), contains('Typed title'));
        await end(t);
      });
    }

    testWidgets('another binder\'s file: the typing is kept, nothing lands on the other binder, the same binder lands it', (t) async {
      await begin(t);
      final original = await t.runAsync(() async => fileText());
      await t.enterText(find.byKey(const ValueKey('cover-title')), 'Typed title');
      await t.pump();
      final other = foreign().write();
      await t.runAsync(() async => binderFile().writeAsStringSync(other));
      await run(t, () => nb.checkBinderFile(binderFile().path));
      expect(nb.coverPendingFor(section.path), hasLength(1));
      await drain(t);
      expect(fileText(), other);
      await t.runAsync(() async => binderFile().writeAsStringSync(original!));
      await run(t, () => nb.checkBinderFile(binderFile().path));
      await run(t, () => until(() => nb.coverPendingCountForTest(section.path) == 0, 'the typing to land'));
      expect(fileText(), contains('Typed title'));
      await end(t);
    });

    testWidgets('typed in the cover, the binder goes away, another device changes the description: the title lands and the description survives', (t) async {
      await begin(t);
      final original = await t.runAsync(() async => fileText());
      await t.enterText(find.byKey(const ValueKey('cover-title')), 'Typed while away');
      await t.pump();
      await t.runAsync(() => userDelete(binderFile()));
      await run(t, () => nb.checkBinderFile(binderFile().path));
      expect(nb.binders.single.status, BinderStatus.unavailable);
      expect(nb.coverPendingFor(section.path), hasLength(1));
      // Another device changed the description meanwhile.
      final theirs = Binder.parse(original!).withDescription('Their description').write();
      await t.runAsync(() async => binderFile().writeAsStringSync(theirs));
      await run(t, () => nb.checkBinderFile(binderFile().path));
      await run(t, () => until(() => nb.coverPendingCountForTest(section.path) == 0, 'the title to land'));
      expect(fileText(), contains('Typed while away'));
      expect(Binder.parse(fileText()).description, 'Their description');
      await end(t);
    });

    testWidgets('a delta with no recorded id carries the shown binder\'s id; X\'s file is not given A\'s text', (t) async {
      await begin(t);
      // No id is recorded for the folder (an upgrade left none).
      nb.forgetBinderIdForTest(section.path);
      await t.enterText(find.byKey(const ValueKey('cover-title')), 'Typed title');
      await t.pump();
      final other = foreign().write();
      await t.runAsync(() async => binderFile().writeAsStringSync(other));
      await run(t, () => nb.checkBinderFile(binderFile().path));
      await drain(t);
      expect(fileText(), other, reason: 'nothing lands on the other binder');
      expect(nb.coverPendingCountForTest(section.path), 1);
      final x = nb.binders.single;
      expect(x.title, isNot('Typed title'), reason: 'the sidebar does not show A\'s text');
      expect(x.title, 'Other');
      expect(nb.coverPendingFor(section.path), isEmpty, reason: 'A\'s change is not shown as X\'s');
      // X\'s cover shows X\'s values, not A\'s text.
      nb.showCover(section.path);
      await t.pumpWidget(MaterialApp(home: Scaffold(body: BinderCover(notebook: nb, path: section.path))));
      await t.pump();
      expect((t.widget(find.byKey(const ValueKey('cover-title'))) as TextField).controller!.text, 'Other');
      // Leaving X\'s cover records nothing.
      await t.pumpWidget(const SizedBox());
      await t.pump();
      await drain(t);
      expect(nb.coverPendingCountForTest(section.path), 1);
      expect(fileText(), other);
      await end(t);
    });

    testWidgets('the dispose microtask after a state change records nothing more', (t) async {
      await begin(t);
      await t.enterText(find.byKey(const ValueKey('cover-title')), 'Typed title');
      await t.pump();
      await t.runAsync(() async => binderFile().writeAsStringSync('{oops'));
      await run(t, () => nb.checkBinderFile(binderFile().path));
      expect(nb.coverPendingFor(section.path), hasLength(1));
      // The cover closes; its dispose call finds the text equal to the base.
      await t.pumpWidget(const SizedBox());
      await t.pump();
      expect(nb.coverPendingFor(section.path), hasLength(1));
      await end(t);
    });

    testWidgets('Discard with the field focused, then leaving the cover records nothing', (t) async {
      await begin(t);
      seams.failMoves = 100;
      await t.tap(find.byKey(const ValueKey('cover-title')));
      await t.enterText(find.byKey(const ValueKey('cover-title')), 'Typed title');
      await t.pump();
      await t.tap(find.byKey(const ValueKey('cover-owner')));
      await run(t, () async {});
      await t.pump();
      await t.tap(find.byKey(const ValueKey('cover-title')));
      await t.pump();
      await run(t, () => until(() => nb.coverNotSaved(section.path), 'not saved yet'));
      await run(t, idle);
      await t.pump();
      expect(find.byKey(const ValueKey('cover-not-saved')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('cover-discard')));
      await run(t, () => until(() => nb.coverPendingFor(section.path).isEmpty, 'the confirmed discard'));
      await run(t, () => nb.runOnChainForTest(() async {}));
      await run(t, () => nb.refreshBinderCopies(folder.path)); // after the discard's own listing
      expect(asked.last.$1, UserQuestion.discardCoverChanges, reason: 'the cover Discard asks first');
      await t.pump();
      expect(nb.coverPendingFor(section.path), isEmpty);
      expect((t.widget(find.byKey(const ValueKey('cover-title'))) as TextField).controller!.text, 'Work');
      await t.pumpWidget(const SizedBox());
      await t.pump();
      await drain(t);
      expect(nb.coverPendingFor(section.path), isEmpty, reason: 'leaving the cover recorded nothing');
      seams.failMoves = 0;
      await stopIn(t);
    });
  });

  group('23. quit and hide', () {
    Future<void> cover(WidgetTester t) async {
      await t.pumpWidget(MaterialApp(home: Scaffold(body: BinderCover(notebook: nb, path: section.path))));
      await t.pump();
    }

    Future<T> run<T>(WidgetTester t, Future<T> Function() f) async {
      var done = false;
      T? value;
      Object? error;
      unawaited(
        f().then((v) {
          value = v;
          done = true;
        }).catchError((Object e) {
          error = e;
          done = true;
        }),
      );
      for (var i = 0; i < 600 && !done; i++) {
        await t.pump(const Duration(milliseconds: 25));
        await t.runAsync(() => realIoPause(20));
      }
      expect(done, isTrue);
      if (error != null) throw error!;
      return value as T;
    }

    Future<void> begin(WidgetTester t) async {
      await t.runAsync(start);
      await t.pumpWidget(const SizedBox());
      nb.showCover(section.path);
      await cover(t);
    }

    Future<void> end(WidgetTester t) async {
      await t.pumpWidget(const SizedBox());
      for (var i = 0; i < 200 && nb.unsavedDescription != null; i++) {
        await t.pump(const Duration(milliseconds: 25));
        await t.runAsync(() => realIoPause(20));
      }
      await stopIn(t);
    }

    // Waits on the test clock, which [run] advances (see group 22).
    Future<void> until(bool Function() done, String what) => fakeUntil(done, what);

    testWidgets('a pending cover change at quit: one try, then the question; Cancel keeps Noted open; Leave quits', (t) async {
      await begin(t);
      seams.failMoves = 10000;
      await run(t, () => nb.updateBinder(section.path, title: 'Draft'));
      expect(nb.coverNotSaved(section.path), isTrue);
      answer = false;
      expect(await run(t, () => nb.prepareToExit()), isFalse);
      expect(asked.single.$1, UserQuestion.leaveCoverUnsaved);
      expect(asked.single.$2, contains('title'));
      expect(nb.coverPendingFor(section.path), hasLength(1));
      answer = true;
      asked.clear();
      expect(await run(t, () => nb.prepareToExit()), isTrue);
      expect(asked, hasLength(1));
      seams.failMoves = 0;
      await end(t);
    });

    testWidgets('quit with a focused field and unsent typing: taken, tried and landed', (t) async {
      await begin(t);
      await t.tap(find.byKey(const ValueKey('cover-title')));
      await t.enterText(find.byKey(const ValueKey('cover-title')), 'Typed at quit');
      await t.pump();
      expect(fileText(), isNot(contains('Typed at quit')));
      expect(await run(t, () => nb.prepareToExit()), isTrue);
      expect(asked, isEmpty);
      expect(fileText(), contains('Typed at quit'));
      await end(t);
    });

    testWidgets('typing published in doubt at quit: told before leaving; Cancel keeps Noted open, and it is not written or asked again', (t) async {
      await begin(t);
      final older = (await t.runAsync(() async => fileText()))!;
      seams.beforeFinalCheck = (path) async {
        if (path.contains('.cas-')) binderFile().writeAsStringSync(older);
      };
      await t.enterText(find.byKey(const ValueKey('cover-title')), 'Typed at quit');
      await t.pump();
      answer = false;
      expect(await run(t, () => nb.prepareToExit()), isFalse);
      expect(asked.single.$1, UserQuestion.leaveCoverUnsure);
      expect(asked.single.$2, contains('title'));
      asked.clear();
      expect(await run(t, () => nb.prepareToExit()), isTrue);
      expect(asked, isEmpty);
      seams.beforeFinalCheck = null;
      expect(seams.updates, 1);
      await settleNotebooks(tester: t, notebooks: [nb]);
      await end(t);
    });

    testWidgets('the question for a change in doubt never says it was not saved', (t) async {
      final navigator = GlobalKey<NavigatorState>();
      await t.pumpWidget(MaterialApp(navigatorKey: navigator, home: const Scaffold(body: SizedBox())));
      final a = showTroubleQuestion(navigator, UserQuestion.leaveCoverUnsure, 'binder "Work" (title)');
      await t.pumpAndSettle();
      expect(find.textContaining('may have been saved'), findsOneWidget);
      expect(find.textContaining("couldn't be saved"), findsNothing);
      await t.tap(find.byKey(const ValueKey('trouble-question-yes')));
      await t.pumpAndSettle();
      expect(await a, isTrue);
    });

    testWidgets('quit refused for the typing: the question names it', (t) async {
      await begin(t);
      seams.failMoves = 10000;
      await t.enterText(find.byKey(const ValueKey('cover-title')), 'Typed at quit');
      await t.pump();
      answer = false;
      expect(await run(t, () => nb.prepareToExit()), isFalse);
      expect(asked.single.$1, UserQuestion.leaveCoverUnsaved);
      seams.failMoves = 0;
      await end(t);
    });

    // The real lifecycle: NotedApp's AppLifecycleListener reaches coverHidden
    // (main.dart onHide), not only a direct call.
    Future<void> beginApp(WidgetTester t) async {
      t.view.physicalSize = const Size(1200, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.runAsync(start);
      nb.showCover(section.path);
      await t.pumpWidget(NotedApp(notebook: nb, settings: AppSettings(null)));
      await t.pump();
    }

    void hide(WidgetTester t) {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    }

    testWidgets('hide (the app lifecycle) takes the typing and lands it', (t) async {
      await beginApp(t);
      seams.failMoves = 10000;
      await t.enterText(find.byKey(const ValueKey('cover-title')), 'Typed at hide');
      await t.pump();
      hide(t);
      await run(t, () async {});
      expect(nb.coverPendingFor(section.path).map((c) => c.fields['title']), ['Typed at hide']);
      seams.failMoves = 0;
      await run(t, () => until(() => nb.coverPendingCountForTest(section.path) == 0, 'the hide write'));
      expect(fileText(), contains('Typed at hide'));
      await end(t);
    });

    testWidgets('quit, Cancel, type more in the open cover, leave it: the dispose microtask carries it', (t) async {
      await begin(t);
      seams.failMoves = 10000;
      await t.enterText(find.byKey(const ValueKey('cover-title')), 'First');
      await t.pump();
      answer = false;
      expect(await run(t, () => nb.prepareToExit()), isFalse);
      expect(nb.coverPendingFor(section.path).map((c) => c.fields['title']), ['First']);
      // The cover stays open; more typing follows, and then the cover closes
      // with the field still focused.
      await t.tap(find.byKey(const ValueKey('cover-description')));
      await t.enterText(find.byKey(const ValueKey('cover-description')), 'More typing');
      await t.pump();
      expect(nb.coverPendingFor(section.path).any((c) => c.fields.containsKey('description')), isFalse);
      await t.pumpWidget(const SizedBox());
      await t.pump();
      await run(t, () async {});
      expect(nb.coverPendingFor(section.path).any((c) => c.fields['description'] == 'More typing'), isTrue);
      seams.failMoves = 0;
      await run(t, () => until(() => nb.coverPendingCountForTest(section.path) == 0, 'it to land'));
      expect(fileText(), contains('More typing'));
      await end(t);
    });

    testWidgets('hide (the app lifecycle), more typing, leave the cover: the dispose microtask carries it', (t) async {
      await beginApp(t);
      seams.failMoves = 10000;
      await t.enterText(find.byKey(const ValueKey('cover-title')), 'First');
      await t.pump();
      hide(t);
      await run(t, () async {});
      expect(nb.coverPendingFor(section.path).map((c) => c.fields['title']), ['First']);
      // Frames are off while hidden: the app comes back, and the cover is still open.
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      await t.tap(find.byKey(const ValueKey('cover-owner')));
      await t.enterText(find.byKey(const ValueKey('cover-owner')), 'Later');
      await t.pump();
      // Leaving the cover with the field still focused.
      await t.pumpWidget(const SizedBox());
      await run(t, () => until(() => nb.coverPendingFor(section.path).any((c) => c.fields['owner'] == 'Later'), 'the dispose call to record it'));
      await t.pump();
      expect(nb.coverPendingFor(section.path).any((c) => c.fields['owner'] == 'Later'), isTrue);
      seams.failMoves = 0;
      await end(t);
    });
  });

  test('24. Discard of a cover change whose temp fails g: the change is gone, the temp is listed', () async {
    await start();
    // The update ends gone: the file is deleted while the first try is under way.
    seams.beforeMoveAside = () {
      binderFile().deleteSync(); // refused as busy: Noted tries again, and so does this
      seams.beforeMoveAside = null;
    };
    expect(await nb.updateBinder(section.path, title: 'Draft'), isFalse);
    expect(binderFile().existsSync(), isFalse);
    await nb.checkBinderFile(binderFile().path);
    expect(nb.coverPendingFor(section.path), hasLength(1));
    await nb.discardCoverChanges(section.path);
    expect(nb.coverPendingFor(section.path), isEmpty);
    final rows = nb.binderCopyRows(nb.binders.single);
    expect(rows, hasLength(1));
    expect(File(rows.single.path).existsSync(), isTrue);
    await stop();
  });

  // 2026-12-18-codex-discovery R-8: the registration of the binder's folder that
  // a change was decided under rides its replace (0190). Each update is held in
  // its store call while the folder's root is released.
  group('25. the binder\'s folder released while a change is written', () {
    late String real;
    late String before;
    List<String> temps() => names().where((n) => n.contains('.tmp')).toList();

    Future<Completer<void>> startHeld({IcloudFolders? icloud}) async {
      await start(icloud: icloud);
      real = root.resolveSymbolicLinksSync();
      registerScripted(root, ScriptedCoordinator());
      before = fileText();
      return seams.holdNext();
    }

    // The folder's registration goes and comes again: the check taken before has
    // lapsed, and a new one is still a coordinated one.
    void anew() {
      unregisterCoordinator(real);
      registerScripted(root, ScriptedCoordinator());
    }

    for (final (what, run) in <(String, Future<void> Function(Completer<void>))>[
      ('a cover change of a binder removed meanwhile', (held) async {
        final change = nb.updateBinder(section.path, title: 'Draft');
        await until(() => seams.updates == 1, 'the update to start');
        await nb.removeBinder(section.path);
        anew();
        held.complete();
        await change;
        await idle();
      }),
      ('a setting', (held) async {
        final change = nb.setBinderAiAccess(section.path, AiAccess.open);
        await until(() => seams.updates == 1, 'the update to start');
        anew();
        held.complete();
        await change;
      }),
      ('a steward setting', (held) async {
        final refused = expectLater(nb.setStewardDefaultLevel(section.path, StewardLevel.write), throwsA(isA<NotebookException>()));
        await until(() => seams.updates == 1, 'the update to start');
        anew();
        held.complete();
        await refused;
      }),
    ]) {
      test('$what, the folder registered anew: the file is not replaced, and its temp goes', () async {
        await run(await startHeld());
        expect(fileText(), before);
        expect(temps(), isEmpty);
        await stop();
      });
    }

    test('a cover change of a binder removed meanwhile, its loss confirmed: the file is not replaced', () async {
      final held = await startHeld();
      final change = nb.updateBinder(section.path, title: 'Draft');
      await until(() => seams.updates == 1, 'the update to start');
      await nb.removeBinder(section.path);
      expect(asked.map((a) => a.$1), [UserQuestion.discardCoverChanges]);
      unregisterCoordinator(real);
      held.complete();
      await change;
      await idle();
      expect(fileText(), before, reason: 'replaced with no coordination');
      expect(temps(), hasLength(1), reason: 'deleted with no coordination');
      await stop();
    });

    test('a cover change of a listed binder: the file is not replaced, the change stays pending and lands at the retry', () async {
      final held = await startHeld();
      final change = nb.updateBinder(section.path, title: 'Draft');
      await until(() => seams.updates == 1, 'the update to start');
      unregisterCoordinator(real);
      final retry = seams.holdNext();
      held.complete();
      expect(await change, isFalse, reason: 'refused');
      expect(fileText(), before, reason: 'replaced with no coordination');
      expect(nb.coverNotSaved(section.path), isTrue);
      expect(section.title, 'Draft');
      retry.complete();
      await until(() => textOrEmpty().contains('Draft') && nb.coverPendingFor(section.path).isEmpty, 'the retry');
      await idle();
      expect(names().where((n) => n.endsWith('.tmp')), isEmpty);
      await stop();
    });

    test('a setting: the file is not replaced, the saved value shows again, with a notice', () async {
      final held = await startHeld();
      final change = nb.setBinderAiAccess(section.path, AiAccess.open);
      await until(() => seams.updates == 1, 'the update to start');
      unregisterCoordinator(real);
      held.complete();
      await change;
      expect(fileText(), before, reason: 'replaced with no coordination');
      expect(nb.binderAiAccess(section.path), isNull);
      expect(notices.where((n) => n.contains("the change wasn't saved") && n.contains('busy')), hasLength(1));
      expect(temps(), hasLength(1), reason: 'deleted with no coordination');
      await stop();
    });

    test('a setting, the folder no longer one Noted may write in: its temp stays and is listed', () async {
      final cloud = IcloudFolders(channel: FakeCloudFolderChannel(), file: File('${Directory.systemTemp.path}/unused-icloud.json'));
      final held = await startHeld(icloud: cloud);
      final change = nb.setBinderAiAccess(section.path, AiAccess.open);
      await until(() => seams.updates == 1, 'the update to start');
      cloud.onRootWritable!(real, false);
      anew();
      held.complete();
      await change;
      expect(fileText(), before);
      expect(temps(), hasLength(1), reason: 'deleted in a folder Noted may not write in');
      expect(nb.binderCopyRows(section).map((r) => r.name), temps());
      cloud.onRootWritable!(real, true);
      await stop();
    });

    test('a steward setting: the file is not replaced, and the change is refused', () async {
      final held = await startHeld();
      final change = nb.setStewardDefaultLevel(section.path, StewardLevel.write);
      final refused = expectLater(change, throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('busy'))));
      await until(() => seams.updates == 1, 'the update to start');
      unregisterCoordinator(real);
      held.complete();
      await refused;
      expect(fileText(), before, reason: 'replaced with no coordination');
      expect(temps(), hasLength(1), reason: 'deleted with no coordination');
      await stop();
    });
  });

  // A cover change whose write stalls, with no cloud folder involved: a discard
  // the user confirmed while it waits is a no at the publish.
  group('26. a cover change discarded while its write is stalled', () {
    late String before;
    List<String> temps() => names().where((n) => n.contains('.tmp')).toList();

    // The title "Draft", held inside its write.
    Future<(Completer<void>, Future<bool>)> stalled() async {
      before = fileText();
      final held = seams.holdNext();
      final change = nb.updateBinder(section.path, title: 'Draft');
      await until(() => seams.updates == 1, 'the update to start');
      return (held, change);
    }

    test('by removing the binder: nothing is published, and no temp stays', () async {
      await start();
      final (held, change) = await stalled();
      await nb.removeBinder(section.path);
      expect(asked.map((a) => a.$1), [UserQuestion.discardCoverChanges]);
      held.complete();
      await change;
      await idle();
      expect(fileText(), before, reason: 'published after its discard was confirmed');
      expect(temps(), isEmpty);
      await stop();
    });

    test('by removing the binder with its page open: the write ends while the page closes, and publishes nothing', () async {
      await start();
      await nb.open(pageId);
      final (held, change) = await stalled();
      final removed = nb.removeBinder(section.path);
      await until(() => asked.isNotEmpty, 'the question');
      await pumpEventQueue();
      final newer = nb.updateBinder(section.path, title: 'Newer');
      held.complete();
      await removed;
      await change;
      await newer;
      await idle();
      expect(nb.binders, isEmpty);
      expect(fileText(), before, reason: 'published after its discard was confirmed');
      expect(temps(), isEmpty);
      await stop();
    });

    test('by Discard, with a newer change of the same field: only the newer one lands', () async {
      await start();
      final (held, change) = await stalled();
      final published = <String>[];
      seams.beforePublish = () => published.add('');
      final asked = List.of(nb.coverPendingFor(section.path));
      final newer = nb.updateBinder(section.path, title: 'Newer');
      final discard = nb.discardCoverChanges(section.path, only: asked);
      held.complete();
      await Future.wait([change, newer, discard]);
      await idle();
      expect(published, hasLength(1), reason: 'the discarded title was published first');
      expect(Binder.parse(fileText()).title, 'Newer');
      expect(nb.coverPendingFor(section.path), isEmpty);
      expect(temps(), isEmpty);
      await stop();
    });

    test('after it was published, while the set-aside goes, and a new change typed: the new one lands', () async {
      await start();
      final reached = Completer<void>();
      final go = Completer<void>();
      seams.beforeFinalCheck = (path) async {
        seams.beforeFinalCheck = null;
        reached.complete();
        await go.future;
      };
      final change = nb.updateBinder(section.path, title: 'Draft');
      await reached.future;
      expect(fileText(), contains('Draft'), reason: 'published');
      final discard = nb.discardCoverChanges(section.path);
      final newer = nb.updateBinder(section.path, title: 'Newer');
      go.complete();
      await Future.wait([change, newer, discard]);
      await idle();
      expect(Binder.parse(fileText()).title, 'Newer', reason: 'lost without a word');
      expect(section.title, 'Newer');
      expect(nb.coverPendingFor(section.path), isEmpty);
      await stop();
    });

    test('not discarded (guard): it lands, and a newer change of the same field after it', () async {
      await start();
      final (held, change) = await stalled();
      final newer = nb.updateBinder(section.path, title: 'Newer');
      held.complete();
      await Future.wait([change, newer]);
      await idle();
      expect(Binder.parse(fileText()).title, 'Newer');
      expect(nb.coverPendingFor(section.path), isEmpty);
      await stop();
    });
  });
}
