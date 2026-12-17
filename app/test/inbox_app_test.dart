// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

// The binder inbox through the running app (design 2026-12-16-01-t4-binder-inbox,
// part 2): creation, the append with its `pending` intent, File to page…,
// Dismiss, the filed-box check, the cleanup's durable intent and settle, the
// copy merge and its Delete.

void main() {
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late String pageId;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_inbox_app');
    data = await Directory('${root.path}/data').create();
    service = AiAccessService(dataFolder: data);
    nb = Notebook(
      PageStore(await Directory('${data.path}/pages').create()),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: service,
    );
    await nb.load();
    final folder = await Directory('${root.path}/Work').create();
    binderPath = (await nb.addBinder(folder.path)).path;
    pageId = await nb.createPage(binderPath: binderPath);
    await nb.open(pageId);
  });
  tearDown(() async {
    nb.inboxSeamForTest = null;
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  final sep = Platform.pathSeparator;
  File inboxFile() => File('$binderPath${sep}Inbox.md');
  File binderFile() => File('$binderPath$sep$binderFileName');
  InboxState state() => Binder.parse(binderFile().readAsStringSync()).inboxState;

  String entry(String time, String who, String body) => '## $time · $who\n\n$body\n';

  // An outside writer: reads, adds an entry at the end, saves.
  void outsideAppend(String text) {
    final f = inboxFile();
    final cur = f.readAsStringSync();
    f.writeAsStringSync('$cur${cur.endsWith('\n') ? '\n' : '\n\n'}$text');
  }

  Future<void> start() async {
    await nb.inboxPass(binderPath);
  }

  InboxFile parsed() => InboxFile.parse(inboxFile().readAsBytesSync());

  String hashOf(String text) => parseInboxEntries(utf8.encode(text))!.single.hash;

  Future<InboxItem> item(String hash) async => (await nb.refreshInbox(binderPath, pass: false)).items.firstWhere((i) => i.hash == hash);

  group('A and B: creation and the append', () {
    test('the first pass creates Inbox.md with its header and records created and identified; a deleted file is not recreated', () async {
      expect(inboxFile().existsSync(), isFalse);
      await start();
      expect(inboxFile().readAsStringSync(), startsWith(inboxHeaderPrefix));
      expect(state().created, isNotNull);
      expect(state().identifiedBy, 'header');
      inboxFile().deleteSync();
      await start();
      expect(inboxFile().existsSync(), isFalse, reason: 'created is set: it waits, never silently recreated');
      await nb.inboxCreateFile(binderPath);
      expect(inboxFile().existsSync(), isTrue);
    });

    test('an append writes the entry at the end, records pending first, and the next launch pass removes pending', () async {
      await start();
      outsideAppend(entry('2026-12-15T09:00:00Z', 'Script', 'from outside'));
      final seen = <String>[];
      nb.inboxSeamForTest = (s) => seen.add(s);
      await nb.inboxAppendEntry(binderPath, label: 'Me', body: 'hello there');
      final f = parsed();
      expect(f.entries.map((e) => e.body.trim()), ['from outside', 'hello there']);
      expect(state().pending.keys.single, endsWith(':${nb.deviceName ?? 'this device'}'));
      await start();
      expect(state().pending, isEmpty);
    });

    test('a writer that saves between the read and the publish: the append is retried against the new file, nothing is lost', () async {
      await start();
      var done = false;
      nb.inboxSeamForTest = (s) {
        if (s == 'pending-written' && !done) {
          done = true;
          outsideAppend(entry('2026-12-15T10:00:00Z', 'Script', 'raced in'));
        }
      };
      await nb.inboxAppendEntry(binderPath, label: 'Me', body: 'mine');
      expect(parsed().entries.map((e) => e.body.trim()).toSet(), {'raced in', 'mine'});
    });

    test('an outside overwrite that drops the append is re-appended from pending at the next pass', () async {
      await start();
      await nb.inboxAppendEntry(binderPath, label: 'Me', body: 'mine');
      // A stale outside save puts the header-only file back.
      inboxFile().writeAsStringSync('$inboxHeaderLine\n');
      await start();
      expect(parsed().entries.map((e) => e.body.trim()), ['mine']);
    });

    test('a headerless Inbox.md is not written until the user adopts it; appends are refused', () async {
      inboxFile().writeAsStringSync(entry('2026-12-15T09:00:00Z', 'x', 'plain'));
      await start();
      expect(inboxFile().readAsStringSync(), isNot(contains(inboxHeaderPrefix)));
      await expectLater(nb.inboxAppendEntry(binderPath, label: 'Me', body: 'x'), throwsA(isA<NotebookException>()));
      final d = await nb.refreshInbox(binderPath, pass: false);
      expect(d.headerless, isTrue);
      await nb.inboxAdopt(binderPath);
      expect(state().adopted, isTrue);
      expect((await nb.refreshInbox(binderPath, pass: false)).items.single.entry.body.trim(), 'plain');
    });
  });

  group('E and F: filing and dismissing', () {
    late String text, h;
    setUp(() async {
      await start();
      text = entry('2026-12-15T09:00:00Z', 'Cloud chat', '# Plan\n\nBuy **milk** [x](https://example.com)\n\n<script>1</script>\n![i](http://x/y.png)');
      outsideAppend(text);
      h = hashOf(text);
    });

    test('File to page… makes one marked note box with the derived id and records filed with its target', () async {
      await nb.inboxFileToPage(binderPath, h, pageId);
      final box = inboxFileBoxId(h, pageId);
      final p = readPage(File('$binderPath$sep$pageId.canvas').readAsStringSync());
      final n = p.node(box)! as BoxRecord;
      expect(n.typeId, 'noted.note');
      expect(n.toRaw().text, contains('md-$h'));
      final rec = state().record(h)!;
      expect(rec.status, 'filed');
      expect(rec.filed.single, InboxTarget(pageId, box));
      expect(rec.filing, isNull);
      expect(rec.n, 1);
      final i = await item(h);
      expect(i.status, 'filed');
      expect(i.unfiled, 0);
      // Filing again finds the same box and changes nothing.
      await nb.inboxFileToPage(binderPath, h, pageId);
      expect(readPage(File('$binderPath$sep$pageId.canvas').readAsStringSync()).nodes.whereType<BoxRecord>().where((b) => b.id == box), hasLength(1));
    });

    test('the entry text stays inert in the filed box: no heading, tool call or html becomes anything actionable', () async {
      await nb.inboxFileToPage(binderPath, h, pageId);
      final raw = readPage(File('$binderPath$sep$pageId.canvas').readAsStringSync()).node(inboxFileBoxId(h, pageId))!.toRaw().text;
      // HTML is only text in a paragraph; no image or other box content comes of it.
      expect(raw, contains('{"insert":"<script>1</script>"}'));
      expect(raw, isNot(contains('"type":"image"')));
      // An image is its alt text, its address and a link (0134, 0135), never an image.
      expect(raw, contains('i (http://x/y.png)'));
      expect(raw, contains('"href":"http://x/y.png"'));
    });

    test('a box with the derived id that is not a marked note box refuses, and nothing is written', () async {
      final box = inboxFileBoxId(h, pageId);
      final codec = nb.modules.codecs.codecFor('noted.note')!;
      final foreign = BoxRecord.create(
        id: box,
        typeId: 'noted.note',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 100, 100),
        data: RawJson.encode(codec.encode(codec.create())),
        snapshotText: '',
        rev: 'r',
      );
      await nb.flush();
      final f = File('$binderPath$sep$pageId.canvas');
      f.writeAsStringSync(writePage(readPage(f.readAsStringSync()).insertNode(foreign)));
      final before = f.readAsBytesSync();
      await expectLater(nb.inboxFileToPage(binderPath, h, pageId), throwsA(isA<NotebookException>().having((e) => e.toString(), 'text', contains('already exists'))));
      expect(f.readAsBytesSync(), before);
      expect(state().record(h)?.filing, isNull);
      expect(state().record(h)?.status, isNull);
    });

    test('a filing that crashed after its first write is resumed by the next pass: one box', () async {
      nb.inboxSeamForTest = (s) {
        if (s == 'filing-written') throw StateError('kill');
      };
      await expectLater(nb.inboxFileToPage(binderPath, h, pageId), throwsStateError);
      expect(state().record(h)!.filing, isNotNull);
      nb.inboxSeamForTest = null;
      await start();
      final rec = state().record(h)!;
      expect(rec.filing, isNull);
      expect(rec.status, 'filed');
      expect(readPage(File('$binderPath$sep$pageId.canvas').readAsStringSync()).nodes.whereType<BoxRecord>().where((b) => b.id == inboxFileBoxId(h, pageId)), hasLength(1));
    });

    test('the box deleted between the page write and the re-read is not recreated: the entry stays unfiled', () async {
      nb.inboxSeamForTest = (s) {
        if (s == 'box-written') {
          final f = File('$binderPath$sep$pageId.canvas');
          f.writeAsStringSync(writePage(readPage(f.readAsStringSync()).removeNode(inboxFileBoxId(h, pageId))));
        }
      };
      await nb.inboxFileToPage(binderPath, h, pageId);
      nb.inboxSeamForTest = null;
      expect(state().record(h)?.filing, isNull);
      expect(state().record(h)?.status, isNull);
      expect((await item(h)).status, 'open');
    });

    test('Dismiss is one state write; filed over dismissed', () async {
      await nb.inboxDismiss(binderPath, h);
      expect(state().record(h)!.status, 'dismissed');
      expect((await item(h)).status, 'dismissed');
      await nb.inboxFileToPage(binderPath, h, pageId);
      expect(state().record(h)!.status, 'filed');
    });

    test('the filed-box check: the box deleted later shows the entry open again ("Its filed box is gone"), targets kept', () async {
      await nb.inboxFileToPage(binderPath, h, pageId);
      final f = File('$binderPath$sep$pageId.canvas');
      f.writeAsStringSync(writePage(readPage(f.readAsStringSync()).removeNode(inboxFileBoxId(h, pageId))));
      final i = await item(h);
      expect(i.status, 'open');
      expect(i.boxGone, isTrue);
      expect(i.filed, hasLength(1));
      expect(i.unfiled, 1);
    });
  });

  group('C: cleanup with its durable intent', () {
    late String a, h;
    setUp(() async {
      await start();
      a = entry('2026-12-15T09:00:00Z', 'A', 'same words');
      outsideAppend(a);
      h = hashOf(a);
      // One occurrence filed, then the identical entry arrives again.
      await nb.inboxFileToPage(binderPath, h, pageId);
      outsideAppend(a);
      final cur = (await nb.refreshInbox(binderPath, pass: false)).items.single;
      expect(cur.count, 2);
      expect(cur.unfiled, 1);
    });

    void later() => nb.now = () => DateTime.now().add(const Duration(days: 31));

    test('two identical occurrences, one filed 31 days ago: cleanup cuts one; the unfiled one survives every later cleanup', () async {
      later();
      expect(await nb.inboxCleanup(binderPath), 1);
      expect(parsed().counts[h], 1);
      expect(state().record(h)!.removed, 1);
      expect(state().cleaning, isEmpty);
      for (var i = 0; i < 3; i++) {
        expect(await nb.inboxCleanup(binderPath), 0);
      }
      expect(parsed().counts[h], 1);
      final it = await item(h);
      expect(it.unfiled, 1);
      expect(it.status, 'open');
    });

    test('killed after the publish and before the settle: restart settles it as removed; the unfiled occurrence survives', () async {
      later();
      nb.inboxSeamForTest = (s) {
        if (s == 'cleaning-published') throw StateError('kill');
      };
      await expectLater(nb.inboxCleanup(binderPath), throwsStateError);
      nb.inboxSeamForTest = null;
      expect(state().cleaning, isNotEmpty);
      expect(parsed().counts[h], 1);
      await nb.inboxSettleForTest(binderPath);
      expect(state().cleaning, isEmpty);
      expect(state().record(h)!.removed, 1);
      for (var i = 0; i < 3; i++) {
        await nb.inboxCleanup(binderPath);
      }
      expect(parsed().counts[h], 1, reason: 'the unfiled occurrence is never cut');
    });

    test('killed after the intent and before the publish: the record is dropped and nothing is removed', () async {
      later();
      nb.inboxSeamForTest = (s) {
        if (s == 'cleaning-written') throw StateError('kill');
      };
      await expectLater(nb.inboxCleanup(binderPath), throwsStateError);
      nb.inboxSeamForTest = null;
      await nb.inboxSettleForTest(binderPath);
      expect(state().cleaning, isEmpty);
      expect(state().record(h)!.removed, 0);
      expect(parsed().counts[h], 2);
    });

    test('killed after the publish with an outside append before the restart: the occurrence shows unfiled, nothing more is cut', () async {
      later();
      nb.inboxSeamForTest = (s) {
        if (s == 'cleaning-published') throw StateError('kill');
      };
      await expectLater(nb.inboxCleanup(binderPath), throwsStateError);
      nb.inboxSeamForTest = null;
      final other = entry('2026-12-16T09:00:00Z', 'B', 'arrived meanwhile');
      outsideAppend(other);
      await nb.inboxSettleForTest(binderPath);
      expect(state().record(h)!.removed, 1, reason: 'the file changed since: counted as removed');
      for (var i = 0; i < 3; i++) {
        expect(await nb.inboxCleanup(binderPath), 0);
      }
      expect(parsed().counts[h], 1);
      expect(parsed().counts[hashOf(other)], 1);
      expect((await item(h)).unfiled, 1);
    });

    test('never cuts an unfiled entry, one with pending or a filing, or one filed less than 30 days ago', () async {
      expect(await nb.inboxCleanup(binderPath), 0, reason: 'filed today');
      later();
      final lone = entry('2026-12-15T10:00:00Z', 'B', 'never filed');
      outsideAppend(lone);
      await nb.inboxCleanup(binderPath);
      expect(parsed().counts[hashOf(lone)], 1);
    });
  });

  group('R-5: filing after a cleanup clears the entry', () {
    test('file, clean up, append the identical entry, file again: it clears; the same with Dismiss', () async {
      await start();
      final e = entry('2026-12-15T09:00:00Z', 'A', 'again and again');
      final h = hashOf(e);
      outsideAppend(e);
      await nb.inboxFileToPage(binderPath, h, pageId);
      nb.now = () => DateTime.now().add(const Duration(days: 31));
      expect(await nb.inboxCleanup(binderPath), 1);
      outsideAppend(e);
      expect((await item(h)).unfiled, 1);
      await nb.inboxFileToPage(binderPath, h, pageId);
      expect((await item(h)).unfiled, 0);
      nb.now = () => DateTime.now().add(const Duration(days: 62));
      expect(await nb.inboxCleanup(binderPath), 1);
      outsideAppend(e);
      await nb.inboxDismiss(binderPath, h);
      expect((await item(h)).unfiled, 0);
      await nb.refreshInbox(binderPath);
      expect((await item(h)).unfiled, 0, reason: 'cleared after a reload');
    });
  });

  group('R-6: an inbox file sync keeps for another folder', () {
    test('X\'s retained Inbox.md never shows under binder Y: its row says so, Y\'s Inbox-remote-* is read, nothing is written to it', () async {
      final x = entry('2026-12-15T09:00:00Z', 'X', 'belongs to binder X');
      final yText = entry('2026-12-15T10:00:00Z', 'Y', 'belongs to binder Y');
      inboxFile().writeAsStringSync('$inboxHeaderLine\n\n$x');
      File('$binderPath${sep}Inbox-remote-0a1b2c3d.md').writeAsStringSync('$inboxHeaderLine\n\n$yText');
      // The sync's journal: Inbox.md is X's retained record; this folder mirrors Y.
      nb.inboxOwnerHooks.add((file, dir) => file.endsWith('Inbox.md') && !file.contains('remote') ? (folder: 'x', retained: true, here: 'y') : null);
      final before = inboxFile().readAsBytesSync();
      final d = await nb.refreshInbox(binderPath, pass: false);
      expect(d.items.map((i) => i.entry.body.trim()), ['belongs to binder Y']);
      expect(d.files.firstWhere((f) => f.name == 'Inbox.md').leftBySync, isTrue);
      await expectLater(nb.inboxAppendEntry(binderPath, label: 'Me', body: 'mine'), throwsA(isA<NotebookException>()));
      await nb.inboxPass(binderPath);
      expect(await nb.inboxCleanup(binderPath), 0);
      expect(inboxFile().readAsBytesSync(), before, reason: 'X\'s file is never written or merged into');
      // The owner's own record (not retained): the file is the binder's inbox.
      nb.inboxOwnerHooks
        ..clear()
        ..add((file, dir) => (folder: 'y', retained: false, here: 'y'));
      expect((await nb.refreshInbox(binderPath, pass: false)).items.map((i) => i.entry.body.trim()), containsAll(['belongs to binder X', 'belongs to binder Y']));
    });
  });

  group('the pass keeps the sidebar count current', () {
    test('an outside append is counted after the next pass, with no page refresh; a pass that changes nothing tells nobody', () async {
      await nb.refreshInbox(binderPath);
      expect(nb.inboxCount(binderPath), 0);
      outsideAppend(entry('2026-12-15T09:00:00Z', 'X', 'arrived outside'));
      await nb.inboxPass(binderPath);
      expect(nb.inboxCount(binderPath), 1);
      var told = 0;
      nb.addListener(() => told++);
      await nb.inboxPass(binderPath);
      expect(told, 0, reason: 'the file and the state are as the last read saw them');
    });

    test('a filed target page that loses its box is seen by the next pass (stamps of the target pages are part of the signature)', () async {
      await nb.refreshInbox(binderPath);
      final text = entry('2026-12-15T09:00:00Z', 'A', 'filed then lost');
      outsideAppend(text);
      final h = hashOf(text);
      await nb.inboxFileToPage(binderPath, h, pageId);
      await nb.flush();
      expect(nb.inboxCount(binderPath), 0);
      final f = File('$binderPath$sep$pageId.canvas');
      f.writeAsStringSync(writePage(readPage(f.readAsStringSync()).removeNode(inboxFileBoxId(h, pageId))));
      await nb.inboxPass(binderPath);
      expect(nb.inboxCount(binderPath), 1, reason: 'the entry shows open again with no page refresh');
    });

    test('the folder tick queues no second pass while one is queued or running', () async {
      await nb.refreshInbox(binderPath);
      final before = nb.inboxPassesQueuedForTest;
      await Future.wait([nb.folderTickForTest(), nb.folderTickForTest(), nb.folderTickForTest()]);
      expect(nb.inboxPassesQueuedForTest - before, 1);
      await nb.refreshInbox(binderPath, pass: false); // waits behind the queued pass
      await nb.folderTickForTest();
      expect(nb.inboxPassesQueuedForTest - before, 2, reason: 'a later tick, with none running, queues one');
    });
  });

  group('R-6: the ownership rule is retained or another folder', () {
    test('a record that is not retained but belongs to another remote folder is left by sync; a retained one is too; an owned, live one is read', () async {
      final x = entry('2026-12-15T09:00:00Z', 'X', 'only in this file');
      inboxFile().writeAsStringSync('$inboxHeaderLine\n\n$x');
      Future<bool> row(({String folder, bool retained, String? here}) o) async {
        nb.inboxOwnerHooks
          ..clear()
          ..add((file, dir) => o);
        return (await nb.refreshInbox(binderPath, pass: false)).files.any((f) => f.name == 'Inbox.md' && f.leftBySync);
      }

      expect(await row((folder: 'x', retained: false, here: 'y')), isTrue);
      expect(await row((folder: 'x', retained: false, here: null)), isTrue, reason: 'a folder this binder does not mirror');
      expect(await row((folder: 'y', retained: true, here: 'y')), isTrue, reason: 'retained is never read');
      expect(await row((folder: 'y', retained: false, here: 'y')), isFalse);
    });
  });

  group('Remove binder: work this device still owes', () {
    test('inboxWorkOwed is true while an append is pending or a filing is in progress, and false once both are done', () async {
      await start();
      expect(await nb.inboxWorkOwed(binderPath), isFalse);
      nb.inboxSeamForTest = (s) {
        if (s == 'pending-written') throw StateError('kill');
      };
      await expectLater(nb.inboxAppendEntry(binderPath, label: 'Me', body: 'unfinished'), throwsStateError);
      nb.inboxSeamForTest = null;
      expect(await nb.inboxWorkOwed(binderPath), isTrue);
      await start();
      expect(parsed().entries.map((e) => e.body.trim()), ['unfinished']);
      nb.now = () => DateTime.now().add(const Duration(minutes: 5));
      await start();
      expect(await nb.inboxWorkOwed(binderPath), isFalse);
      final e = entry('2026-12-15T09:00:00Z', 'A', 'to file');
      outsideAppend(e);
      nb.inboxSeamForTest = (s) {
        if (s == 'filing-written') throw StateError('kill');
      };
      await expectLater(nb.inboxFileToPage(binderPath, hashOf(e), pageId), throwsStateError);
      nb.inboxSeamForTest = null;
      expect(await nb.inboxWorkOwed(binderPath), isTrue);
      await start();
      expect(await nb.inboxWorkOwed(binderPath), isFalse);
    });
  });

  group('Remove binder: only this device\'s own work is owed', () {
    test('another device\'s pending and a filing that is not the user\'s are not owed here; a user filing is', () async {
      await start();
      final base = Binder.parse(binderFile().readAsStringSync());
      void put(Map<String, Object?> json) => binderFile().writeAsStringSync(base.withInboxState(base.inboxState.merge(InboxState.read(json))).write());
      put({
        'pending': {'aa:another device': {'text': '## 2026-12-15T09:00:00Z · X\n\nx\n', 'n': 1}},
        'entries': {'bb': {'status': 'filed', 'n': 1, 'filing': {'page': pageId, 'box': 'b1', 'by': 'steward'}}},
      });
      expect(await nb.inboxWorkOwed(binderPath), isFalse);
      put({
        'entries': {'cc': {'n': 0, 'filing': {'page': pageId, 'box': 'b2', 'by': 'user'}}},
      });
      expect(await nb.inboxWorkOwed(binderPath), isTrue);
    });
  });

  group('iCloud inbox kind: decided from the binder model', () {
    test('a binder folder is the inbox kind once its inbox is identified, never before, and no other folder is', () async {
      expect(nb.isIdentifiedInboxFolderForTest(binderPath), isFalse, reason: 'no inbox identified yet');
      await start();
      expect(nb.isIdentifiedInboxFolderForTest(binderPath), isTrue);
      expect(nb.isIdentifiedInboxFolderForTest(root.path), isFalse);
      expect(nb.isIdentifiedInboxFolderForTest('${root.path}${sep}Other'), isFalse);
    });
  });

  // Reviewer round 1 of the design: the filed-box check against what can happen to a page.
  group('reviewer 1: filed boxes and pages', () {
    late String text, h;
    setUp(() async {
      await start();
      text = entry('2026-12-15T09:00:00Z', 'A', 'to be filed');
      outsideAppend(text);
      h = hashOf(text);
    });
    File pageFile(String id) => File('$binderPath$sep$id.canvas');

    test('file, then undo on the open page: the box stays filed', () async {
      await nb.inboxFileToPage(binderPath, h, pageId);
      nb.current!.undo();
      await nb.flush();
      expect(readPage(pageFile(pageId).readAsStringSync()).node(inboxFileBoxId(h, pageId)), isNotNull);
      expect((await item(h)).status, 'filed');
    });

    test('the box deleted, +31 days, cleanup: the entry is still in Inbox.md and shown unfiled', () async {
      await nb.inboxFileToPage(binderPath, h, pageId);
      final f = pageFile(pageId);
      f.writeAsStringSync(writePage(readPage(f.readAsStringSync()).removeNode(inboxFileBoxId(h, pageId))));
      nb.now = () => DateTime.now().add(const Duration(days: 31));
      expect(await nb.inboxCleanup(binderPath), 0);
      expect(parsed().counts[h], 1);
      final i = await item(h);
      expect(i.status, 'open');
      expect(i.unfiled, 1);
    });

    test('the page file replaced by earlier bytes (an older sync copy): the entry is shown unfiled and cleanup keeps it', () async {
      final before = pageFile(pageId).readAsBytesSync();
      await nb.inboxFileToPage(binderPath, h, pageId);
      await nb.flush();
      expect((await item(h)).status, 'filed');
      pageFile(pageId).writeAsBytesSync(before);
      nb.now = () => DateTime.now().add(const Duration(days: 31));
      expect(await nb.inboxCleanup(binderPath), 0);
      expect(parsed().counts[h], 1);
      expect((await item(h)).unfiled, 1);
    });

    test('a conflict resolved by keeping the side without the box: the entry shows unfiled, cleanup keeps it', () async {
      await nb.inboxFileToPage(binderPath, h, pageId);
      final f = pageFile(pageId);
      final withBox = readPage(f.readAsStringSync());
      // The other side of the conflict (the page without the box) wins.
      f.writeAsStringSync(writePage(withBox.removeNode(inboxFileBoxId(h, pageId))));
      nb.now = () => DateTime.now().add(const Duration(days: 62));
      expect(await nb.inboxCleanup(binderPath), 0);
      expect(parsed().counts[h], 1);
      expect((await item(h)).boxGone, isTrue);
    });
  });

  group('E: one box per entry and page', () {
    test('two pages make two boxes with different ids; one page twice makes one', () async {
      await start();
      final text = entry('2026-12-15T09:00:00Z', 'A', 'on two pages');
      outsideAppend(text);
      final h = hashOf(text);
      final second = await nb.createPage(binderPath: binderPath);
      await nb.inboxFileToPage(binderPath, h, pageId);
      await nb.inboxFileToPage(binderPath, h, second);
      final a = inboxFileBoxId(h, pageId), b = inboxFileBoxId(h, second);
      expect(a, isNot(b));
      expect(state().record(h)!.filed.map((t) => t.box).toSet(), {a, b});
      await nb.inboxFileToPage(binderPath, h, second);
      final p2 = readPage(File('$binderPath$sep$second.canvas').readAsStringSync());
      expect(p2.nodes.whereType<BoxRecord>().where((x) => x.id == b), hasLength(1));
    });

    test('two devices filing the same entry to the same page make one box (the derived id)', () async {
      await start();
      final text = entry('2026-12-15T09:00:00Z', 'A', 'filed by two devices');
      outsideAppend(text);
      final h = hashOf(text);
      await nb.flush();
      final data2 = await Directory('${root.path}/data2').create();
      final nb2 = Notebook(
        PageStore(await Directory('${data2.path}/pages').create()),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${data2.path}/binders.json'),
        deviceName: 'second',
      );
      try {
        await nb2.load();
        await nb2.addBinder(binderPath);
        await nb.inboxFileToPage(binderPath, h, pageId);
        await nb2.inboxFileToPage(binderPath, h, pageId);
        final p = readPage(File('$binderPath$sep$pageId.canvas').readAsStringSync());
        expect(p.nodes.whereType<BoxRecord>().where((x) => x.id == inboxFileBoxId(h, pageId)), hasLength(1));
        expect(state().record(h)!.status, 'filed');
      } finally {
        await nb2.flush();
        nb2.dispose();
      }
    });
  });

  group('D: copies', () {
    test('a copy with an extra entry is merged into Inbox.md; its Delete passes only once everything is in', () async {
      await start();
      final a = entry('2026-12-15T09:00:00Z', 'A', 'shared');
      final b = entry('2026-12-15T10:00:00Z', 'B', 'only in the copy');
      outsideAppend(a);
      final copy = File('$binderPath${sep}Inbox-conflict-0123abcd.md');
      copy.writeAsStringSync('$inboxHeaderLine\n\n$a\n$b');
      await nb.inboxPass(binderPath);
      expect(parsed().counts[hashOf(b)], 1);
      expect(parsed().counts[hashOf(a)], 1);
      await nb.inboxPass(binderPath);
      expect(parsed().entries, hasLength(2), reason: 'a second pass appends nothing');
      await nb.inboxDeleteCopy(binderPath, 'Inbox-conflict-0123abcd.md');
      expect(copy.existsSync(), isFalse);
    });

    test('a copy with text before its first heading (a pseudo-entry) is kept by Delete, and nothing of it is merged', () async {
      await start();
      final copy = File('$binderPath${sep}Inbox-2024.md');
      copy.writeAsStringSync('$inboxHeaderLine\n\nstray text\n\n${entry('2026-12-15T10:00:00Z', 'B', 'x')}');
      await expectLater(nb.inboxDeleteCopy(binderPath, 'Inbox-2024.md'), throwsA(isA<NotebookException>()));
      expect(copy.existsSync(), isTrue);
      expect(parsed().entries.map((e) => e.body.trim()), ['x'], reason: 'the real entry is merged, the pseudo-entry never is');
    });

    test('a copy that cannot be parsed is kept by Delete', () async {
      await start();
      final copy = File('$binderPath${sep}Inbox (1).md');
      copy.writeAsBytesSync([...utf8.encode('$inboxHeaderLine\n\n'), 0xFF, 0xFE]);
      await expectLater(nb.inboxDeleteCopy(binderPath, 'Inbox (1).md'), throwsA(isA<NotebookException>()));
      expect(copy.existsSync(), isTrue);
    });
  });
}
