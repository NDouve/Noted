// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart' show MaterialApp, Scrollable, Size, SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/page_tree_view.dart' show PageTreeView;
import 'package:noted/src/recovery_store.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths, debugMarkDataless;

import 'support/real_io.dart';
import 'support/trouble_world.dart';

// Page files that were copied in the file manager, with both folders open: two
// pages have one id, and only one of them is listed. (The folder of a listed binder
// can be copied, but its copy is refused.) What is kept for one of the pages never
// goes into the other, and never goes because of what the other holds.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized(); // the canvas asks the scheduler
  const soon = Duration(milliseconds: 30);
  const id = 'same';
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
    if (w.rec.existsSync())
      for (final f in w.rec.listSync().whereType<File>())
        if (f.path.endsWith('.entry'))
          if (f.readAsStringSync() case final t when (jsonDecode(t) as Map)['folder'] == d.path) t,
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

  test('as a user gets there: edits kept while the other copy was away stay with their own binder', () async {
    var nb = await start();
    await nb.addBinder(b1.path);
    pageIn(b1).writeAsStringSync(writePage(blank()));
    await nb.checkFile(pageIn(b1).path);
    // A copy of the whole binder folder is refused, as long as the first is listed.
    copyFolder(b1, b2);
    await expectLater(nb.addBinder(b2.path), throwsA(isA<NotebookException>()));
    b2.deleteSync(recursive: true);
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
    b1.renameSync('${b1.path}-away');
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
    Directory('${b1.path}-away').renameSync(b1.path);
    w.storeFor(b2).failWith = null;
    nb = await start();
    await tries(nb);
    expect(nb.binderOfPage(id), b1.path, reason: 'set-up');
    expect(textIn(b1), isNot(contains('typed in the copy')));
    expect(keptFor(b2).single, contains('typed in the copy'));
    expect(keptFor(b1), isEmpty);
    // The user is told where the edits are and why they wait.
    expect(nb.recoveryProblems.join('\n'), contains('the same id'));
    expect(nb.canOpenKept(nb.recoveryDamaged.single.path), isTrue);
    // The listed page can be used meanwhile.
    await nb.open(id);
    expect(nb.trouble.isTrouble, isFalse);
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
      expect(nb.recoveryProblems.join(), contains('the same id'), reason: why);
    }

    pageIn(b2).writeAsStringSync('{"half');
    await waits('damaged');
    pageIn(b2).deleteSync();
    Directory(pageIn(b2).path).createSync(); // no file can be read there
    await waits('not readable');
    Directory(pageIn(b2).path).deleteSync();
    pageIn(b2).writeAsBytesSync(whole);
    debugMarkDataless(pageIn(b2).path);
    await waits('not downloaded');
    debugDatalessPaths = null;
    await waits('there');
    // The user deletes the copy's page: only one is left, and it takes the edits.
    pageIn(b2).deleteSync();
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

  test('an entry whose edits the copy holds goes, whatever the first page holds or is opened with', () async {
    final page = blank();
    final nb = await both(page, backoff: const Duration(hours: 1));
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
    await realIoUntil(() => nb.trouble.canDiscardKept, 'Discard kept changes');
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
    if (closed) await nb.removeBinder(b1.path);
    expect(await nb.prepareToExit(), isTrue);
    w.crash(nb);
    if (!closed) b1.renameSync('${b1.path}-away');
    nb = await start(backoff: const Duration(hours: 1));
    await tries(nb);
    expect(nb.binderOfPage(id), b2.path, reason: 'set-up');
    expect(keptFor(b1), hasLength(1), reason: 'set-up');
    final rows = nb.recoveryDamaged.where((u) => u.reason.contains('the same id')).toList();
    expect(rows, hasLength(1), reason: 'the user is told');
    expect(rows.single.reason, allOf(contains("isn't available"), contains('b1'), contains('Recovery is waiting')));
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
      expect(nb.trouble.reason, contains('the same id'));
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
      nb.questioner = (q, t) async => q == UserQuestion.discardKept;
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
    Directory('${b1.path}-away').renameSync(b1.path);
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
    b2.renameSync('${b2.path}-away');
    for (final looked in [false, true]) {
      if (looked) await nb.checkFolders();
      await tries(nb);
      final row = nb.recoveryDamaged.single;
      expect(row.reason, allOf(contains("isn't available"), contains('the same id')), reason: 'looked: $looked');
      expect(nb.canOpenKept(row.path), isTrue, reason: 'looked: $looked');
    }
    expect(textIn(b1), isNot(contains('of the copy')));
  });

  test('the folder comes back with a page that is not downloaded, and is the only one: the row does not stay', () async {
    final (nb, _) = await firstAway(blank());
    Directory('${b1.path}-away').renameSync(b1.path);
    debugMarkDataless(pageIn(b1).path);
    await nb.checkFolders();
    await tries(nb);
    expect(nb.recoveryProblems.join(), contains("can't be looked at just now"));
    await nb.removeBinder(b2.path);
    await tries(nb);
    expect(keptFor(b1), hasLength(1));
    expect(nb.recoveryProblems.join(), isNot(contains('the same id')));
  });

  test('the listed page goes while the other folder is away: nothing is said of two pages', () async {
    final (nb, row) = await firstAway(blank());
    await nb.removeBinder(b2.path);
    await tries(nb);
    expect(nb.canOpenKept(row), isFalse);
    expect(nb.recoveryDamaged, isEmpty);
    expect(keptFor(b1), hasLength(1));
  });

  testWidgets('the row of the "Can\'t open" list opens the kept edits', (t) async {
    late Notebook nb;
    late String row;
    await t.runAsync(() async => (nb, row) = await firstAway(blank()));
    t.view.physicalSize = const Size(1200, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: Home(notebook: nb)));
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 100));
      await t.runAsync(() => realIoPause(30));
    }
    final name = find.text(row.split(RegExp(r'[\\/]')).last);
    await t.scrollUntilVisible(name, 100, scrollable: find.descendant(of: find.byType(PageTreeView), matching: find.byType(Scrollable)).first);
    await t.tap(name);
    await t.runAsync(() => realIoUntil(() => nb.trouble.kind == TroubleKind.preview, 'the kept edits'));
    await t.pump();
    expect(find.textContaining("haven't been saved to this page yet"), findsOneWidget);
    expect(find.text('Discard kept changes'), findsOneWidget);
    expect(find.text('Copy page text'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
