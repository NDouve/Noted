// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/app_theme.dart' show buildNotedTheme;
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/page_tree_view.dart' show PageTreeView;
import 'package:noted/src/recovery_notice.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted/src/save_trouble_bar.dart';
import 'package:noted/src/sidebar_row.dart';
import 'package:noted/src/sidebar_tree_rows.dart' show SidebarPageRow;
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths, debugMarkDataless;

import 'support/real_io.dart';
import 'support/same_path.dart';
import 'support/trouble_world.dart';
import 'support/user_move.dart';

// Page files that were copied in the file manager, with both folders open: two
// pages have one id, and only one of them is listed. (The folder of a listed binder
// can be copied, but its copy is refused.) What is kept for one of the pages never
// goes into the other, and never goes because of what the other holds.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized(); // the canvas asks the scheduler
  // Longer than one try takes on a slow disk: tries that overlap make each other wait.
  const soon = Duration(milliseconds: 500);
  const id = 'same';
  // What the reason of edits that wait for another page than the listed one says.
  const elsewhere = 'A copy of this page is in';
  const codec = FileCodec();
  late TroubleWorld w;
  late Directory b1, b2;

  setUp(() async {
    w = TroubleWorld();
    await w.init();
    b1 = Directory('${w.root.path}/b1')..createSync();
    b2 = Directory('${w.root.path}/b2');
  });

  tearDown(() async {
    debugDatalessPaths = null;
    await w.dispose();
  });

  Uint8List bytesOf(int n) => Uint8List.fromList(utf8.encode('the bytes of file $n'));
  String nameOf(int n) => attachmentFileName(contentHash(bytesOf(n)), 'txt');

  BoxRecord fileBox(int n, {bool embedded = true}) {
    final ref = AttachmentRef(name: '$n.txt', size: bytesOf(n).length, hash: contentHash(bytesOf(n)), bytes: embedded ? bytesOf(n) : null);
    return commitBox(createBox(codec, const Bounds(0, 0, 100, 50)), codec, FileData(ref: embedded ? ref : ref.inFolder(nameOf(n))));
  }

  // What the user typed: a box that names no bytes.
  BoxRecord words(String text) {
    final ref = AttachmentRef(name: text, size: 1, hash: contentHash([1])).inFolder('x.txt');
    return commitBox(createBox(codec, const Bounds(300, 0, 100, 50)), codec, FileData(ref: ref));
  }

  void copyFolder(Directory from, Directory to) {
    to.createSync();
    for (final f in from.listSync(recursive: true)) {
      final at = '${to.path}${f.path.substring(from.path.length)}';
      f is Directory ? Directory(at).createSync(recursive: true) : File(at).writeAsBytesSync((f as File).readAsBytesSync());
    }
  }

  File pageIn(Directory d) => File('${d.path}/$id.canvas');
  String textIn(Directory d) => pageIn(d).readAsStringSync();

  // What recovery keeps for [d], as the entry files say.
  List<String> keptFor(Directory d) => [
    for (final t in w.keptTexts())
      if (samePath((jsonDecode(t) as Map)['folder'] as String, d.path)) t,
  ];

  Future<Notebook> start({Duration backoff = soon}) async {
    final nb = w.make(leaveLimit: const Duration(seconds: 5), backoffFirst: backoff, backoffMax: backoff, pick: () async => w.other.path);
    await nb.load();
    return nb;
  }

  // A folder of pages was copied, and both were opened as binders: the first one's
  // page is listed. Another page is open.
  Future<Notebook> both(NotedPage page, {Duration backoff = soon}) async {
    pageIn(b1).writeAsStringSync(writePage(page));
    copyFolder(b1, b2);
    final nb = await start(backoff: backoff);
    await nb.addBinder(b1.path);
    await nb.addBinder(b2.path);
    await nb.open(await nb.createPage());
    await nb.flush();
    expect(nb.binderOfPage(id), b1.path, reason: 'set-up');
    return nb;
  }

  // Where [d] is while it is away: not beside its old place, where Noted finds a
  // renamed binder again by itself.
  String away(Directory d) => '${(Directory('${w.root.path}/drive')..createSync()).path}/${d.path.split(RegExp(r'[/\\]')).last}';

  NotedPage blank() => NotedPage.create(PageMeta.create(id: id, title: id, order: 5));

  Future<RecoveryEntry> keep(Notebook nb, Directory d, NotedPage page, NotedPage base, {RecoveryLanded? landed}) =>
      nb.recoveryStoreForTest!.write(folder: d.path, page: page, baseText: writePage(base), time: DateTime.utc(2026), landed: landed);

  // Tries of recovery, several.
  Future<void> tries(Notebook nb) async {
    for (var i = 0; i < 4; i++) {
      await nb.recoverNowForTest();
      await realIoPause(40);
    }
  }

  // A whole try that the backoff makes by itself, begun after this is called. Watched
  // closely: one takes a few ms.
  Future<void> ownTry(Notebook nb) async {
    bool runs() => nb.inFlightForTest?.contains('trying what waits again') ?? false;
    final going = inRealTime();
    for (final want in [false, true, false]) {
      while (runs() != want) {
        if (!going()) fail('No retry by the backoff: ${nb.inFlightForTest}, scheduled: ${nb.backoffScheduledForTest}');
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
    }
  }

  test('edits of the copy wait through the tries that come by themselves', () async {
    final page = blank();
    final nb = await both(page);
    await keep(nb, b2, page.insertNode(words('of the copy')), page);
    await nb.recoverNowForTest(); // the first; what follows is the backoff's
    for (var i = 0; i < 2; i++) {
      await ownTry(nb);
      expect(textIn(b1), isNot(contains('of the copy')));
      expect(textIn(b2), isNot(contains('of the copy')));
      expect(keptFor(b2).single, contains('of the copy'));
      expect(nb.recoveryProblems.join(), contains(elsewhere));
    }
  });

  test('as a user gets there: edits kept while the other copy was away stay with their own binder', () async {
    var nb = await start();
    await nb.addBinder(b1.path);
    pageIn(b1).writeAsStringSync(writePage(blank()));
    await nb.checkFile(pageIn(b1).path);
    // A copy of the whole binder folder is refused, as long as the first is listed.
    copyFolder(b1, b2);
    await expectLater(nb.addBinder(b2.path), throwsA(isA<NotebookException>()));
    await userDelete(b2, recursive: true);
    // But the page file can be copied into the folder of another binder.
    b2.createSync();
    await nb.addBinder(b2.path);
    pageIn(b1).copySync(pageIn(b2).path);
    await nb.checkFile(pageIn(b2).path);
    await nb.open(await nb.createPage());
    await nb.flush();
    expect(nb.binderOfPage(id), b1.path, reason: 'set-up');
    expect(await nb.prepareToExit(), isTrue);
    w.crash(nb);
    // At the next start the first binder's folder is away (a drive that was taken
    // out), so the copy's page is listed. An edit there can't be saved.
    await userMove(b1, away(b1));
    nb = await start();
    expect(nb.binderOfPage(id), b2.path, reason: 'set-up');
    w.storeFor(b2).failWith = accessDenied();
    await nb.open(id);
    nb.current!.insertBox(words('typed in the copy'));
    await nb.flush();
    expect(keptFor(b2), hasLength(1));
    expect(await nb.prepareToExit(), isTrue);
    w.crash(nb);
    // The next day the drive is back, and the first binder's page is listed.
    await userMove(Directory(away(b1)), b1.path);
    w.storeFor(b2).failWith = null;
    nb = await start();
    await tries(nb);
    expect(nb.binderOfPage(id), b1.path, reason: 'set-up');
    expect(textIn(b1), isNot(contains('typed in the copy')));
    expect(keptFor(b2).single, contains('typed in the copy'));
    expect(keptFor(b1), isEmpty);
    // The user is told where the edits are and why they wait.
    expect(nb.recoveryProblems.join('\n'), contains(elsewhere));
    expect(nb.canOpenKept(nb.recoveryDamaged.single.path), isTrue);
    // The listed page can be used meanwhile.
    await nb.open(id);
    // A try of recovery that holds the page right now shows it read-only first.
    await realIoUntil(() => !nb.trouble.isTrouble && nb.currentId == id, 'the page to be editable');
    nb.current!.insertBox(words('typed in the first'));
    await nb.flush();
    expect(textIn(b1), contains('typed in the first'));
    await nb.open(await nb.createPage());
    // The first binder is taken off the list: the copy's page gets its edits.
    await nb.removeBinder(b1.path);
    await realIoUntil(() => keptFor(b2).isEmpty, 'the edits to land');
    expect(textIn(b2), allOf(contains('typed in the copy'), isNot(contains('typed in the first'))));
    expect(textIn(b1), isNot(contains('typed in the copy')));
  });

  test('edits kept for both: each stays with its own binder', () async {
    final page = blank();
    final nb = await both(page);
    await keep(nb, b1, page.insertNode(words('of the first')), page);
    await keep(nb, b2, page.insertNode(words('of the copy')), page);
    await tries(nb);
    expect(textIn(b1), allOf(contains('of the first'), isNot(contains('of the copy'))));
    expect(textIn(b2), isNot(contains('of the first')));
    expect(keptFor(b1), isEmpty);
    expect(keptFor(b2).single, contains('of the copy'));
  });

  test('the copy\'s page can not be read, is damaged, or is not downloaded: its edits wait', () async {
    final page = blank();
    final nb = await both(page);
    await keep(nb, b2, page.insertNode(words('of the copy')), page);
    final whole = pageIn(b2).readAsBytesSync();
    Future<void> waits(String why) async {
      await tries(nb);
      expect(textIn(b1), isNot(contains('of the copy')), reason: why);
      expect(keptFor(b2), hasLength(1), reason: why);
      expect(nb.backoffScheduledForTest || nb.inFlightForTest != null, isTrue, reason: why);
      expect(nb.recoveryProblems.join(), contains(elsewhere), reason: why);
    }

    pageIn(b2).writeAsStringSync('{"half');
    await waits('damaged');
    await userDelete(pageIn(b2));
    Directory(pageIn(b2).path).createSync(); // no file can be read there
    await waits('not readable');
    await userDelete(Directory(pageIn(b2).path));
    pageIn(b2).writeAsBytesSync(whole);
    debugMarkDataless(pageIn(b2).path);
    await waits('not downloaded');
    debugDatalessPaths = null;
    await waits('there');
    // The user deletes the copy's page: only one is left, and it takes the edits.
    await userDelete(pageIn(b2));
    await realIoUntil(() => keptFor(b2).isEmpty && keptFor(b1).isEmpty, 'the edits to land');
    expect(textIn(b1), contains('of the copy'));
    expect(keptFor(b2), isEmpty);
  });

  for (final kind in ['superseded', 'deleted for the user', 'a kept copy']) {
    test('the last copy of a file ($kind) stays although the other page has the file', () async {
      final old = blank().insertNode(fileBox(1));
      final nb = await both(old, backoff: const Duration(hours: 1));
      // The copy's page only names the file, and its folder does not have it.
      final ref = old.nodes.whereType<BoxRecord>().single;
      final bare = AttachmentRef(name: '1.txt', size: bytesOf(1).length, hash: contentHash(bytesOf(1))).inFolder(nameOf(1));
      final named = old.replaceNode(commitBox(ref, codec, FileData(ref: bare)));
      pageIn(b2).writeAsStringSync(writePage(named));
      final e = await keep(
        nb,
        b2,
        old,
        kind == 'a kept copy' ? old : blank(),
        landed: switch (kind) {
          'superseded' => RecoveryLanded.settle(out: writePage(named), superseded: true),
          'a kept copy' => RecoveryLanded.settle(out: writePage(old), superseded: true),
          _ => null,
        },
      );
      if (kind == 'deleted for the user') nb.recoveryStoreForTest!.markLanded(e.gen);
      await tries(nb);
      final coded = base64Encode(bytesOf(1));
      expect(keptFor(b2).any((t) => t.contains(coded)), isTrue, reason: 'nothing else has it for the copy');
      expect(textIn(b2), writePage(named), reason: 'a page that is not listed is not written');
      expect(keptFor(b1), isEmpty);
    });
  }

  // What a row says never decides anything.
  for (final reworded in [false, true]) {
    test('an entry whose edits the copy holds goes, whatever the first page holds or is opened with${reworded ? ' (the row says something else)' : ''}', () async {
      final page = blank();
      final nb = await both(page, backoff: const Duration(hours: 1));
      if (reworded) nb.rewordDuplicatesForTest(b2.path, 'other words');
      final saved = page.insertNode(words('saved in the copy'));
      pageIn(b2).writeAsStringSync(writePage(saved));
      await keep(nb, b2, saved, page, landed: RecoveryLanded.settle(out: writePage(saved), superseded: true));
      await nb.refreshRecoveryIndexForTest();
      final first = nb.currentId!;
      await nb.open(id);
      await nb.open(first);
      await tries(nb);
      expect(keptFor(b2), isEmpty);
      expect(textIn(b1), isNot(contains('saved in the copy')));
      expect(textIn(b2), writePage(saved));
    });

    test('the copy is in two files with other names: its edits wait for it${reworded ? ' (the row says something else)' : ''}', () async {
      final page = blank();
      pageIn(b1).writeAsStringSync(writePage(page));
      b2.createSync();
      for (final name in ['another', 'one more']) {
        File('${b2.path}/$name.canvas').writeAsStringSync(writePage(page));
      }
      final nb = await start(backoff: const Duration(hours: 1));
      await nb.addBinder(b1.path);
      await nb.addBinder(b2.path);
      await nb.open(await nb.createPage());
      await nb.flush();
      expect(nb.binderOfPage(id), b1.path, reason: 'set-up');
      if (reworded) nb.rewordDuplicatesForTest(b2.path, 'other words');
      await keep(nb, b2, page.insertNode(words('of the copy')), page);
      await tries(nb);
      expect(textIn(b1), isNot(contains('of the copy')));
      expect(keptFor(b2), hasLength(1));
      expect(nb.recoveryProblems.join(), contains(elsewhere));
      // As long as one of its files holds the page.
      await userDelete(File(w.storeFor(b2).pathFor(id)));
      await tries(nb);
      expect(textIn(b1), isNot(contains('of the copy')));
      expect(keptFor(b2), hasLength(1));
    });
  }

  test('a new keep for the copy looks for its files in the copy', () async {
    final old = blank().insertNode(fileBox(1));
    final nb = await both(old, backoff: const Duration(hours: 1));
    final box = old.nodes.whereType<BoxRecord>().single;
    final bare = AttachmentRef(name: '1.txt', size: bytesOf(1).length, hash: contentHash(bytesOf(1))).inFolder(nameOf(1));
    final named = old.replaceNode(commitBox(box, codec, FileData(ref: bare)));
    // The first binder has the file beside its page; the copy does not.
    for (final d in [b1, b2]) {
      pageIn(d).writeAsStringSync(writePage(named));
      // Its edits have landed, so it is there only for the file.
      await keep(nb, d, old, blank(), landed: RecoveryLanded.settle(out: writePage(named), superseded: true));
    }
    await nb.refreshRecoveryIndexForTest();
    await nb.recoverNowForTest(); // the marks are known, and no folder has the file yet
    expect([keptFor(b1).length, keptFor(b2).length], [1, 1], reason: 'set-up');
    File('${b1.path}/$id.assets/${nameOf(1)}')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytesOf(1));
    for (final (d, brings) in [(b1, false), (b2, true)]) {
      final out = await nb.keepClosedForTest(named.insertNode(words('newer')), named, d.path);
      expect(out.kind, KeepKind.kept);
      final newest = keptFor(d).singleWhere((t) => t.contains('newer'));
      expect(newest.contains(base64Encode(bytesOf(1))), brings, reason: d.path);
    }
  });

  // An entry that marks a conflict copy as merged into the copy's page (0183).
  Future<RecoveryEntry> merged(Notebook nb) => nb.recoveryStoreForTest!.write(
    folder: b2.path,
    page: blank().insertNode(words('merged into the copy')),
    baseText: null,
    time: DateTime.utc(2026),
    freshSlot: true,
    consumed: RecoveryConsumed(copyTime: 1),
  );

  test('a conflict copy that was merged into the copy\'s page is not looked for in the first page', () async {
    final nb = await both(blank(), backoff: const Duration(hours: 1));
    await merged(nb);
    await nb.refreshRecoveryIndexForTest();
    await nb.recheckConsumedCopiesForTest();
    expect(textIn(b1), isNot(contains('merged into the copy')));
    expect(keptFor(b2), hasLength(1));
  });

  test('nor goes when the first page is deleted and the app quits', () async {
    final nb = await both(blank(), backoff: const Duration(hours: 1));
    await merged(nb);
    await nb.refreshRecoveryIndexForTest();
    await nb.delete(id);
    expect(pageIn(b1).existsSync(), isFalse);
    expect(await nb.prepareToExit(), isTrue);
    await nb.discardPendingDelete();
    w.crash(nb);
    expect(keptFor(b2), hasLength(1));
    expect(textIn(b2), isNot(contains('merged into the copy')));
  });

  test('Discard on the first page leaves the copy\'s edits, and its preview ends without them', () async {
    final page = blank();
    final nb = await both(page);
    nb.questioner = (q, t) async => true;
    await keep(nb, b1, page.insertNode(words('of the first')), page);
    await keep(nb, b2, page.insertNode(words('of the copy')), page);
    w.storeFor(b1).failWith = accessDenied();
    await nb.open(id);
    await realIoUntil(() => nb.trouble.canDiscardKept && !nb.isBusy(id), 'Discard kept changes');
    await nb.discardKept();
    expect(keptFor(b1), isEmpty);
    expect(keptFor(b2).single, contains('of the copy'));
    w.storeFor(b1).failWith = null;
    await realIoUntil(() => nb.trouble.kind == TroubleKind.saved && nb.currentId == id, 'the page to be editable');
    expect(textIn(b1), isNot(contains('of the')));
  });

  // The folder of the first binder is away, with edits kept for its page; the page
  // in the second one, which has the same id, is listed.
  Future<(Notebook, String row)> firstAway(NotedPage page, {bool closed = false}) async {
    var nb = await both(page, backoff: const Duration(hours: 1));
    await keep(nb, b1, page.insertNode(words('of the first')).withMeta(page.meta.withTitle('Its other title')), page);
    nb.questioner = (q, t) async => q == UserQuestion.removeWithKeptChanges;
    if (closed) await nb.removeBinder(b1.path);
    expect(await nb.prepareToExit(), isTrue);
    w.crash(nb);
    if (!closed) await userMove(b1, away(b1));
    nb = await start(backoff: const Duration(hours: 1));
    await tries(nb);
    expect(nb.binderOfPage(id), b2.path, reason: 'set-up');
    expect(keptFor(b1), hasLength(1), reason: 'set-up');
    final rows = nb.recoveryDamaged.where((u) => u.reason.contains(elsewhere)).toList();
    expect(rows, hasLength(1), reason: 'the user is told');
    final state = closed ? 'is not in the sidebar. If you still have the binder b1, open it from the folder it is in now to save them there; if not, select this row to read them and save a copy elsewhere' : "isn't available";
    expect(rows.single.reason, 'Recovery is waiting: the edits wait for b1, which $state. A copy of this page is in b2.');
    expect(nb.keptTitle(rows.single.path), 'Its other title');
    return (nb, rows.single.path);
  }

  for (final closed in [false, true]) {
    final which = closed ? 'is not on the list' : 'is away';
    test('edits kept for a binder that $which: they are listed with the reason, and can be read, saved elsewhere and left', () async {
      final (nb, row) = await firstAway(blank(), closed: closed);
      final before = nb.currentId;
      expect(nb.canOpenKept(row), isTrue);
      final listedTitle = nb.treeOfPage(id)[id]?.title;
      await nb.openKept(row);
      expect(nb.trouble.kind, TroubleKind.preview);
      expect(nb.trouble.reason, contains(elsewhere));
      expect(nb.current!.readOnly, isTrue);
      expect(writePage(nb.current!.page), contains('of the first'));
      expect(nb.treeOfPage(id)[id]?.title, listedTitle);
      // Saved elsewhere, as from any other preview.
      await nb.saveCopyElsewhere();
      expect(w.other.listSync().whereType<File>().single.readAsStringSync(), contains('of the first'));
      // The page that is listed with this id opens from it, and is another one.
      await nb.open(id);
      expect(nb.trouble.isTrouble, isFalse);
      expect(nb.current!.readOnly, isFalse);
      expect(writePage(nb.current!.page), isNot(contains('of the first')));
      nb.current!.insertBox(words('typed in the copy'));
      await nb.flush();
      expect(textIn(b2), allOf(contains('typed in the copy'), isNot(contains('of the first'))));
      await nb.open(before!);
      await tries(nb);
      expect(keptFor(b1).single, contains('of the first'));
    });

    test('edits kept for a binder that $which can be discarded, and only they go', () async {
      final (nb, row) = await firstAway(blank(), closed: closed);
      await keep(nb, b2, blank().insertNode(words('of the copy')), blank());
      await nb.openKept(row);
      expect(nb.trouble.canDiscardKept, isTrue);
      expect(writePage(nb.current!.page), isNot(contains('of the copy')));
      nb.questioner = (q, t) async => false;
      await nb.discardKept();
      expect(keptFor(b1), hasLength(1), reason: 'not without a yes');
      nb.questioner = (q, t) async => q == UserQuestion.discardWaiting;
      await nb.discardKept();
      expect(keptFor(b1), isEmpty);
      expect(nb.recoveryDamaged, isEmpty);
      await realIoUntil(() => nb.currentId == id && nb.trouble.kind == TroubleKind.saved, 'the listed page to open');
      await tries(nb);
      expect(textIn(b2), allOf(contains('of the copy'), isNot(contains('of the first'))));
    });
  }

  test('the folder comes back: the row says so, and the edits land once their page is the only one', () async {
    final (nb, row) = await firstAway(blank());
    await nb.openKept(row);
    await userMove(Directory(away(b1)), b1.path);
    await nb.checkFolders();
    await tries(nb);
    expect(nb.recoveryProblems.join(), isNot(contains("isn't available")));
    expect(textIn(b2), isNot(contains('of the first')));
    if (keptFor(b1).isNotEmpty) await nb.removeBinder(b2.path);
    await tries(nb);
    await realIoUntil(() => keptFor(b1).isEmpty && nb.trouble.kind == TroubleKind.saved, 'the edits to land');
    expect(textIn(b1), contains('of the first'));
    expect(textIn(b2), isNot(contains('of the first')));
    expect(nb.recoveryDamaged, isEmpty);
  });

  test('the folder of the copy is taken out, before and after Noted looks at the folders: the row says it', () async {
    final page = blank();
    final nb = await both(page, backoff: const Duration(hours: 1));
    await keep(nb, b2, page.insertNode(words('of the copy')), page);
    await userMove(b2, away(b2));
    for (final looked in [false, true]) {
      if (looked) await nb.checkFolders();
      await tries(nb);
      final row = nb.recoveryDamaged.single;
      expect(row.reason, allOf(contains("isn't available"), contains(elsewhere)), reason: 'looked: $looked');
      expect(nb.canOpenKept(row.path), isTrue, reason: 'looked: $looked');
    }
    expect(textIn(b1), isNot(contains('of the copy')));
  });

  test('the folder comes back with a page that is not downloaded, and is the only one: the row does not stay', () async {
    final (nb, _) = await firstAway(blank());
    await userMove(Directory(away(b1)), b1.path);
    debugMarkDataless(pageIn(b1).path);
    await nb.checkFolders();
    await tries(nb);
    expect(nb.recoveryProblems.join(), contains("can't be looked at just now"));
    await nb.removeBinder(b2.path);
    await tries(nb);
    expect(keptFor(b1), hasLength(1));
    expect(nb.recoveryProblems.join(), isNot(contains(elsewhere)));
  });

  test('the listed page goes while the other folder is away: nothing is said of two pages', () async {
    final (nb, row) = await firstAway(blank());
    await nb.removeBinder(b2.path);
    await tries(nb);
    expect(nb.canOpenKept(row), isFalse);
    expect(nb.recoveryDamaged, isEmpty);
    expect(keptFor(b1), hasLength(1));
  });

  // What acts on the open page takes its id: while kept edits of another page are
  // on screen, that is the id of no page.
  test('no action on the page on screen reaches the listed page, or changes the kept edits', () async {
    final (nb, row) = await firstAway(blank());
    await nb.openKept(row);
    final shown = nb.currentId!;
    expect(shown, isNot(id));
    final listed = textIn(b2), kept = keptFor(b1), title = nb.treeOfPage(id)[id]!.title, screen = writePage(nb.current!.page);
    nb.questioner = (q, t) async => fail('nothing to ask');
    final actions = <String, Future<Object?> Function()>{
      'delete': () => nb.delete(shown),
      'rename': () => nb.rename(shown, 'Another title'),
      'AI access': () => nb.setAiAccess(shown, AiAccess.values.last),
      'a box type': () => nb.setBoxType(shown, FileCodec.id, false),
      'attachment storage': () => nb.setAttachmentStorage(shown, AttachmentStorage.embedded),
      'convert attachments': () => nb.convertAttachments(shown, AttachmentStorage.embedded),
      'background': () => nb.setBackground(shown, PageBackground.values.last),
      'managed layout': () => nb.setManagedLayout(shown, true),
      'move': () => nb.move(shown, parentId: null),
      'move to a binder': () => nb.moveToLocation(shown, binderPath: b2.path),
      'move beside a page': () => nb.moveRelative(shown, id, after: true),
      'move up': () => nb.moveUp(shown),
      'move down': () => nb.moveDown(shown),
      'indent': () => nb.indent(shown),
      'outdent': () => nb.outdent(shown),
      'connect a steward': () => nb.connectSteward('box', 'label'),
      'revoke a steward': () => nb.revokeSteward('box', 'code'),
      'write while closed': () => nb.setStewardClosedWrites('box', true),
    };
    for (final MapEntry(key: what, value: act) in actions.entries) {
      Object? out;
      try {
        out = await act();
      } on NotebookException catch (e) {
        out = e;
      }
      expect(out, anyOf(false, isA<NotebookException>()), reason: what);
      await nb.flush();
      expect(nb.currentId, shown, reason: what);
      expect(writePage(nb.current!.page), screen, reason: what);
      expect(textIn(b2), listed, reason: what);
      expect(keptFor(b1), kept, reason: what);
      expect(nb.treeOfPage(id)[id]?.title, title, reason: what);
    }
    expect(nb.treeOfPage(shown)[shown], isNull, reason: 'the page menu has nothing to act on');
    expect(nb.folderOfPage(shown), isNull);
  });

  test('the listed page is acted on as a page that is not open while the kept edits are on screen', () async {
    final (nb, row) = await firstAway(blank());
    await nb.openKept(row);
    final shown = nb.currentId!;
    await nb.rename(id, 'Renamed in the list');
    expect(textIn(b2), contains('Renamed in the list'));
    expect(nb.current!.page.meta.title, 'Its other title');
    // Another device changes it.
    pageIn(b2).writeAsStringSync(writePage(readPage(textIn(b2)).insertNode(words('from elsewhere'))));
    await nb.checkFile(pageIn(b2).path);
    expect(nb.currentId, shown);
    expect(writePage(nb.current!.page), allOf(contains('of the first'), isNot(contains('from elsewhere'))));
    // Deleted from the list, with no question: nothing is kept for it.
    nb.questioner = (q, t) async => fail('$q');
    await nb.delete(id);
    expect(pageIn(b2).existsSync(), isFalse);
    expect(keptFor(b1).single, contains('of the first'));
    expect(nb.currentId, shown);
    // No page has the id now: the edits can go too, and another page opens.
    nb.questioner = (q, t) async => true;
    await nb.discardKept();
    expect(keptFor(b1), isEmpty);
    await realIoUntil(() => nb.currentId != shown && nb.currentId != null && !nb.trouble.isTrouble, 'another page');
  });

  // What asks whether a page is still opening (a folder check that would show a moved
  // page from its new place, a change to the page) must not go on taking it for one.
  test('an open that the kept edits overtake is over: its page is no longer "still opening"', () async {
    final (nb, row) = await firstAway(blank());
    final other = await nb.createPage();
    await nb.open(await nb.createPage());
    final read = Completer<void>();
    var reading = false;
    nb.syncHook = (point, path) async {
      if (point != 'open-read' || reading) return;
      reading = true;
      await read.future;
    };
    final opening = nb.open(other);
    await realIoUntil(() => reading, 'the read of the page');
    final kept = nb.openKept(row);
    await pumpEventQueue(); // as far as it gets without the read
    read.complete();
    await opening;
    await kept;
    expect(nb.trouble.kind, TroubleKind.preview, reason: 'set-up');
    // A change to it, with its file gone, says so, and not that it is still opening.
    w.pages.listSync().whereType<File>().singleWhere((f) => f.path.endsWith('$other.canvas')).deleteSync();
    final said = await nb.rename(other, 'renamed').then((_) => 'done', onError: (Object e) => '$e');
    expect(said, isNot(contains('still opening')));
  });

  test('types that the binder of the kept edits disallows are off in them', () async {
    final nb = await both(blank(), backoff: const Duration(hours: 1));
    await nb.setBinderBoxType(b2.path, FileCodec.id, false);
    await keep(nb, b2, blank().insertNode(words('of the copy')), blank());
    await tries(nb);
    expect(nb.disallowedBoxTypesFor(id), isEmpty, reason: 'set-up');
    await nb.openKept(nb.recoveryDamaged.single.path);
    expect(nb.binderOfPage(nb.currentId!), b2.path);
    expect(nb.disallowedBoxTypesFor(nb.currentId!), {FileCodec.id});
  });

  test('types that the listed page or the own page disallows stay off in the kept edits', () async {
    final page = blank();
    for (final own in [true, false]) {
      final (nb, row) = await firstAway(own ? NotedPage.create(page.meta.withBoxType(FileCodec.id, false)) : page);
      if (!own) await nb.setBoxType(id, FileCodec.id, false);
      if (own) {
        // The listed page allows it again.
        await nb.setBoxType(id, FileCodec.id, null);
        expect(nb.disallowedBoxTypesFor(id), isEmpty, reason: 'set-up');
      }
      await nb.openKept(row);
      expect(nb.disallowedBoxTypesFor(nb.currentId!), {FileCodec.id}, reason: 'own: $own');
      expect(nb.current!.disallowedTypes, contains(FileCodec.id), reason: 'own: $own');
      w.crash(nb);
      for (final d in [Directory(away(b1)), b2, w.rec]) {
        if (d.existsSync()) await userDelete(d, recursive: true);
      }
      w.settings.deleteSync();
      b1.createSync();
    }
  });

  // The app's window on [nb], with the "Can't open" list on screen.
  Future<void> shown(WidgetTester t, Notebook nb, {Size size = const Size(1400, 900), double text = 1, GlobalKey<NavigatorState>? navigator}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: buildNotedTheme(Brightness.light, touch: size.shortestSide < 600),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(text)),
          child: child!,
        ),
        home: Home(notebook: nb),
      ),
    );
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 100));
      await t.runAsync(() => realIoPause(30));
    }
  }

  Finder tree() => find.byType(PageTreeView);

  Future<void> preview(WidgetTester t, Notebook nb, String row) async {
    await t.runAsync(() async {
      await nb.openKept(row);
      await realIoUntil(() => nb.trouble.kind == TroubleKind.preview, 'the kept edits');
    });
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  // No text on screen has a path, the id or the name of a recovery file.
  void expectPlain(WidgetTester t, String row) {
    final file = row.split(RegExp(r'[\\/]')).last;
    for (final e in find.byType(Text).evaluate()) {
      final said = (e.widget as Text).data ?? '';
      expect(said, allOf(isNot(contains(w.root.path)), isNot(contains(file)), isNot(contains('same id'))));
    }
  }

  testWidgets('the row of the "Can\'t open" list says the page and why, and opens the kept edits', (t) async {
    late Notebook nb;
    late String row;
    await t.runAsync(() async => (nb, row) = await firstAway(blank()));
    await shown(t, nb);
    final name = find.descendant(of: tree(), matching: find.text('Its other title'));
    await t.scrollUntilVisible(name, 100, scrollable: find.descendant(of: tree(), matching: find.byType(Scrollable)).first);
    final reason = find.descendant(
      of: find.ancestor(of: name, matching: find.byType(SidebarRow)),
      matching: find.text(nb.recoveryDamaged.single.reason),
    );
    expect(reason, findsOneWidget);
    expect(t.renderObject<RenderParagraph>(find.descendant(of: reason, matching: find.byType(RichText))).didExceedMaxLines, isFalse, reason: 'all of it');
    expectPlain(t, row);
    await t.tap(name);
    await t.runAsync(() => realIoUntil(() => nb.trouble.kind == TroubleKind.preview, 'the kept edits'));
    await t.pump();
    expect(find.text("Changes kept in local recovery haven't been saved yet: the edits wait for b1, which isn't available. A copy of this page is in b2."), findsOneWidget);
    expect(find.text('Discard kept changes'), findsOneWidget);
    expect(find.text('Copy page text'), findsOneWidget);
    expectPlain(t, row);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the kept edits on screen name the place they belong to, and nothing takes the listed page for them', (t) async {
    late Notebook nb;
    late String row;
    await t.runAsync(() async => (nb, row) = await firstAway(blank()));
    await shown(t, nb);
    String crumb() => t.widget<Text>(find.byKey(const ValueKey('breadcrumb'))).data!;
    List<String> selected() => [
      for (final p in t.widgetList<SidebarPageRow>(find.byType(SidebarPageRow)))
        if (p.selected) p.title,
    ];
    Finder marked() => find.byKey(ValueKey('binder-contains-current-${b2.path}'));
    // Whether the File menu acts on a page (Delete is in it), and on a binder.
    Future<(bool, bool)> fileMenu() async {
      await t.tap(find.byKey(const ValueKey('menu-top-File')));
      await t.pumpAndSettle();
      bool has(String sub) => find.byKey(ValueKey('menu-sub-$sub')).evaluate().isNotEmpty;
      final there = (has('Page'), has('Binder'));
      await t.tap(find.byKey(const ValueKey('menu-top-File')));
      await t.pumpAndSettle();
      return there;
    }

    await preview(t, nb, row);
    expect(crumb(), 'b1 / Its other title');
    expect(t.widget<Text>(find.byKey(const ValueKey('panel-binder-name'))).data, 'b1');
    expect(selected(), isEmpty);
    expect(marked(), findsNothing);
    // The page's menu has nothing to act on; the binder's is that of the edits.
    expect(await fileMenu(), (false, true));
    // The listed page, opened from there, is marked as any other.
    await t.runAsync(() => nb.open(id));
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(crumb(), 'b2 / $id');
    expect(selected(), [id]);
    expect(await fileMenu(), (true, true));
    expect(nb.keptPlace, isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Discard says what the changes wait for and what goes', (t) async {
    late Notebook nb;
    late String row;
    await t.runAsync(() async => (nb, row) = await firstAway(blank()));
    final navigator = GlobalKey<NavigatorState>();
    nb.questioner = (q, title) => showTroubleQuestion(navigator, q, title);
    await shown(t, nb, navigator: navigator);
    await preview(t, nb, row);
    await t.tap(find.text('Discard kept changes'));
    await t.pumpAndSettle();
    expect(
      find.text(
        'The changes are for the page "Its other title" in b1 and wait to be saved there. Only these changes are deleted, '
        "which can't be undone. The copy of the page that Noted lists stays as it is.",
      ),
      findsOneWidget,
    );
    expect(find.textContaining("can't be saved"), findsNothing);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(keptFor(b1), hasLength(1));
    await t.pumpWidget(const SizedBox());
  });

  // The app's own font: the one that tests use is much wider.
  Future<void> loadInter() async {
    final font = FontLoader('Inter');
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(Future.value(ByteData.sublistView(File('assets/fonts/Inter/Inter-$w.ttf').readAsBytesSync())));
    }
    await font.load();
  }

  for (final (which, size) in [('a phone', const Size(390, 844)), ('a small phone', const Size(360, 640))]) {
    testWidgets('with text twice as large on $which, the kept edits and the row fit', (t) async {
      late Notebook nb;
      late String row;
      await t.runAsync(() async {
        await loadInter();
        (nb, row) = await firstAway(blank());
      });
      await shown(t, nb, size: size, text: 2);
      if (find.byKey(const ValueKey('sidebar-menu')).evaluate().isNotEmpty) {
        await t.tap(find.byKey(const ValueKey('sidebar-menu')));
        await t.pumpAndSettle();
      }
      final name = find.descendant(of: tree(), matching: find.text('Its other title'));
      await t.scrollUntilVisible(name, 100, scrollable: find.descendant(of: tree(), matching: find.byType(Scrollable)).first);
      expect(name, findsOneWidget);
      expect(t.takeException(), isNull);
      await preview(t, nb, row);
      expect(t.takeException(), isNull);
      // Every button can be reached.
      final discard = find.byKey(const ValueKey('save-trouble-discard-kept'));
      await t.pumpAndSettle();
      await t.ensureVisible(discard);
      await t.pumpAndSettle();
      expect(discard.hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a page whose folder does not answer: the window says that it is loading, and has no page to type into', (t) async {
    late Notebook nb;
    late Future<void> opening;
    final back = Completer<void>();
    await t.runAsync(() async {
      await loadInter();
      (nb, _) = await firstAway(blank());
      if (nb.currentId == id) await nb.open(await nb.createPage());
      nb.syncHook = (point, path) => point == 'open-read' ? back.future : Future.value();
    });
    await shown(t, nb, size: const Size(390, 844), text: 2);
    await t.runAsync(() async {
      opening = nb.open(id);
      await realIoUntil(() => nb.slowOpening != null, 'the open to be slow');
    });
    await t.pump();
    final says = find.byKey(const ValueKey('page-still-loading'));
    expect(says, findsOneWidget);
    expect(t.widget<Text>(says).data, contains("still loading: its drive isn't responding"));
    expect(t.takeException(), isNull);
    expect(find.byKey(const ValueKey('page-canvas-slot')), findsNothing);
    await t.runAsync(() async {
      back.complete();
      await opening;
    });
    await t.pump();
    expect(says, findsNothing);
    expect(find.byKey(const ValueKey('page-canvas-slot')), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the notice at quit names the page, not its file', (t) async {
    late Notebook nb;
    late String row;
    await t.runAsync(() async => (nb, row) = await firstAway(blank()));
    final navigator = GlobalKey<NavigatorState>();
    await t.pumpWidget(MaterialApp(navigatorKey: navigator, home: const SizedBox()));
    await t.runAsync(() async => unawaited(showRecoveryNoticeOnExit(nb, navigator)));
    final line = find.text('Its other title: ${nb.recoveryDamaged.single.reason}');
    for (var i = 0; line.evaluate().isEmpty; i++) {
      if (i == 500) fail('timed out waiting for the notice');
      await t.runAsync(() => realIoPause(10));
      await t.pump();
    }
    await t.pumpAndSettle();
    expect(line, findsOneWidget);
    expectPlain(t, row);
    await t.pumpWidget(const SizedBox());
  });

  test('a page without a title, and two places with one name, are told apart in plain words', () async {
    b1 = Directory('${w.root.path}/x/Notes')..createSync(recursive: true);
    b2 = Directory('${w.root.path}/y/Notes')..createSync(recursive: true);
    final page = NotedPage.create(PageMeta.create(id: id, title: '', order: 5));
    pageIn(b1).writeAsStringSync(writePage(page));
    pageIn(b2).writeAsStringSync(writePage(page));
    final nb = await start(backoff: const Duration(hours: 1));
    await nb.addBinder(b1.path);
    await nb.addBinder(b2.path);
    await nb.open(await nb.createPage());
    await nb.flush();
    await keep(nb, b2, page.insertNode(words('of the copy')), page);
    await tries(nb);
    final row = nb.recoveryDamaged.single;
    expect(nb.keptTitle(row.path), 'Untitled page');
    expect(
      row.reason,
      'Recovery is waiting: the edits are for the page in the binder Notes (y/Notes). A copy of this page is in the binder Notes (x/Notes), and Noted lists that one. '
      'They stay kept until only one of the two is left.',
    );
  });
}
