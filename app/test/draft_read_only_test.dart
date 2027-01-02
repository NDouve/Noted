// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A draft open in a box when its page turns read-only, by the routes of the
// notebook: it goes in the page like any typed text, never into a folder that
// holds something else, and Discard doesn't bring it back.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted/src/save_trouble_bar.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_canvas/noted_canvas.dart' show CanvasController;
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/raw_fields.dart';
import 'support/real_io.dart';
import 'support/trouble_world.dart';
import 'support/user_move.dart';

/// Opens a draft in [c], as an editor does; it ends when it is committed.
void openDraft(CanvasController c, VoidCallback write, {String? boxId}) {
  late final VoidCallback commit;
  commit = () {
    c.removeEditorCommit(commit);
    write();
  };
  c.addEditorCommit(commit, boxId: boxId);
}

// Undoes the last edit of [c] when the first recovery write starts: the page it
// writes was taken before that.
void undoInKeep(Notebook nb, CanvasController c) {
  final store = nb.recoveryStoreForTest!, make = store.timerFactory;
  store.timerFactory = (limit, over) {
    store.timerFactory = make;
    expect(c.readOnly, isFalse);
    c.undo();
    return make(limit, over);
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('in a binder whose', () {
    final sep = Platform.pathSeparator;
    late Directory root, folder;
    late Notebook nb;
    late String page, box;

    File binderFile() => File('${folder.path}$sep$binderFileName');
    File pageFile() => File('${folder.path}$sep$page.canvas');

    // Types [text] in the first row of the open page's sheet box.
    void write(String text, {int column = 0}) {
      final c = nb.current!;
      final data = const SheetCodec().decode((c.page.node(box)! as BoxRecord).data!.decode(), 1);
      if (SheetCommands(data).commitText(CellAddress(0, 0, column), text) case SheetChanged(:final data, :final undo)) {
        c.editBox(box, data, undo: undo);
      }
    }

    // The same, as a draft.
    void draft(String text, {int column = 0}) => openDraft(nb.current!, () => write(text, column: column));

    setUp(() async {
      root = await Directory.systemTemp.createTemp('noted_draft_read_only');
      folder = await Directory('${root.path}${sep}Work').create();
      nb = Notebook(
        PageStore(await Directory('${root.path}${sep}pages').create()),
        buildModules(),
        // Nothing is saved by the clock, so only the route itself saves.
        saveDelay: const Duration(minutes: 10),
        bindersFile: File('${root.path}${sep}binders.json'),
        recoveryDirectory: Directory('${root.path}${sep}recovery'),
        backoffFirst: const Duration(minutes: 10),
      );
      await nb.load();
      await nb.addBinder(folder.path);
      page = await nb.createPage(binderPath: nb.binders.single.path);
      final sheet = createBox(const SheetCodec(), const Bounds(0, 0, 400, 200));
      box = sheet.id;
      nb.current!.insertBox(sheet);
      await nb.flush();
      draft('typed');
    });

    tearDown(() async {
      nb.dispose();
      await deleteTestFolder(root);
    });

    bool holds(NotedPage page, String text) => (page.node(box)! as BoxRecord).snapshotText.contains(text);
    bool typedIn(NotedPage page) => holds(page, 'typed');
    // The recovery entries of the page that hold [text].
    int keptWith(String text) =>
        nb.recoveryStoreForTest!.indexEntries.where((e) => e.pageId == page && holds(e.page, text)).length;
    Map<String, String> files() => {
      for (final file in folder.listSync(recursive: true).whereType<File>()) file.path: file.readAsStringSync(),
    };

    test('folder now holds another binder: it is in recovery, and nothing is written there', () async {
      final own = binderFile().readAsStringSync();
      binderFile().writeAsStringSync(Binder.create(title: 'Other', color: binderPalette[2]).write());
      final other = files();
      await nb.checkBinderFile(binderFile().path);
      await nb.afterHoldForTest(folder.path);
      expect((nb.current!.readOnly, nb.current!.hasOpenEditorCommits), (true, false));
      expect(typedIn(nb.recoveryStoreForTest!.indexEntries.singleWhere((e) => e.pageId == page).page), isTrue);
      expect(files(), other);
      // With its own binder back it lands.
      binderFile().writeAsStringSync(own);
      await nb.checkBinderFile(binderFile().path);
      await nb.afterHoldForTest(folder.path);
      await nb.flush();
      expect(typedIn(readPage(pageFile().readAsStringSync())), isTrue);
    });

    test('folder goes away: it is in the page, and lands when the folder is back', () async {
      await userMove(folder, awayFrom(folder.path));
      await nb.checkFolders();
      expect((nb.current!.readOnly, typedIn(nb.current!.page)), (true, true));
      expect(folder.existsSync(), isFalse);
      await userMove(Directory(awayFrom(folder.path)), folder.path);
      await nb.checkFolders();
      await nb.flush();
      expect(nb.current!.readOnly, isFalse);
      expect(typedIn(readPage(pageFile().readAsStringSync())), isTrue);
    });

    test('page file can\'t be read: it is in the page, and lands when the file is back', () async {
      final was = pageFile().readAsStringSync();
      pageFile().writeAsStringSync('garbage');
      await nb.checkFile(pageFile().path);
      expect((nb.current!.readOnly, typedIn(nb.current!.page)), (true, true));
      expect(pageFile().readAsStringSync(), 'garbage');
      pageFile().writeAsStringSync(was);
      await nb.checkFile(pageFile().path);
      await nb.flush();
      expect(typedIn(readPage(pageFile().readAsStringSync())), isTrue);
    });

    for (final (name, moved) in [('itself', false), ('by the parent it is moved under', true)]) {
      test('page is changed outside and disallows the type $name: it is typed first, and both are kept', () async {
        var parent = '';
        if (moved) {
          parent = await nb.createPage(binderPath: nb.binders.single.path);
          await nb.setBoxType(parent, SheetCodec.id, false);
          await nb.open(page);
        }
        await nb.flush();
        Set<String>? off;
        openDraft(nb.current!, () {
          off = nb.disallowedBoxTypesFor(page);
          write('mine');
        }, boxId: box);
        final before = readPage(pageFile().readAsStringSync());
        final record = before.node(box)! as BoxRecord;
        final data = const SheetCodec().decode(record.data!.decode(), 1);
        final other = SheetCommands(data).commitText(const CellAddress(0, 1, 0), 'theirs') as SheetChanged;
        final theirs = commitBox(record, const SheetCodec(), other.data, device: 'other', at: 1900000000000);
        var meta = moved ? PageMeta.tryRead(before.meta.fields.set('parentId', RawJson.encode(parent)))! : before.meta;
        if (!moved) meta = meta.withBoxType(SheetCodec.id, false);
        pageFile().writeAsStringSync(writePage(before.withMeta(meta).replaceNode(theirs)));
        await nb.checkFile(pageFile().path);
        expect(off, isEmpty, reason: 'the draft went in while its type was allowed');
        expect(nb.disallowedBoxTypesFor(page), {SheetCodec.id});
        await nb.flush();
        final saved = readPage(pageFile().readAsStringSync());
        expect(holds(saved, 'mine'), isTrue);
        expect((saved.node(box)! as BoxRecord).conflicts.single.node, theirs.toRaw());
      });
    }

    // A draft in the box that says it collides with any other version of it.
    group('a file has another version of the box a draft collides with:', () {
      var commits = 0;
      late NotedPage before;

      void collide() {
        final c = nb.current!;
        late final VoidCallback commit;
        commit = () {
          commits++;
          c.removeEditorCommit(commit);
          write('mine', column: 1);
        };
        c.addEditorCommit(commit, boxId: box, beforeExternal: (_, _) => commit);
      }

      // The page on disk with another device's edit of the box.
      NotedPage theirs([String text = 'theirs']) {
        final record = before.node(box)! as BoxRecord;
        final data = const SheetCodec().decode(record.data!.decode(), 1);
        final other = SheetCommands(data).commitText(const CellAddress(0, 1, 0), text) as SheetChanged;
        return before.replaceNode(
          commitBox(record, const SheetCodec(), other.data, device: 'other', at: 1900000000000),
        );
      }

      NotedPage onDisk() => readPage(pageFile().readAsStringSync());
      List<BoxConflict> recorded(NotedPage page) => (page.node(box)! as BoxRecord).conflicts;
      File copyFile() => File('${folder.path}$sep$page-DESKTOP-4QK2N8L.canvas');

      // Puts a recorded version this build can't read in the box, everywhere.
      Future<void> withNewerRecord() async {
        pageFile().writeAsStringSync(
          writePage(before.replaceNode(withRawRecords(before.node(box)! as BoxRecord, '[$newerRecord]'))),
        );
        await nb.checkFile(pageFile().path);
        before = nb.current!.page;
        expect(rawRecordsOf(before, box), '[$newerRecord]');
      }

      setUp(() async {
        await nb.flush();
        before = onDisk();
        commits = 0;
      });

      // Both versions, on screen and in the page file.
      void expectBoth(NotedPage other) {
        for (final page in [nb.current!.page, onDisk()]) {
          expect(holds(page, 'mine'), isTrue);
          expect([for (final x in recorded(page)) x.node], [other.node(box)!.toRaw()]);
        }
        expect(commits, 1);
      }

      // The draft is in the page, and what the merge would lose is in both.
      void expectRefused() {
        expect((commits, holds(nb.current!.page, 'mine')), (1, true));
        expect(rawRecordsOf(nb.current!.page, box), '[$newerRecord]');
      }

      Future<RemoteMergeResult> merge(NotedPage other) => nb.mergeRemote(
        pageFile().path,
        utf8.encode(writePage(before)),
        utf8.encode(writePage(other)),
      );

      test('the page file: both are saved, once, also when it is read again first', () async {
        collide();
        final other = theirs();
        pageFile().writeAsStringSync(writePage(other));
        for (var i = 0; i < 3; i++) {
          await nb.checkFile(pageFile().path);
        }
        await nb.flush();
        expectBoth(other);
        await nb.checkFile(pageFile().path);
        await nb.flush();
        expectBoth(other);
      });

      test('the page file, and the merge would lose a recorded version: it is not taken in', () async {
        await withNewerRecord();
        collide();
        final other = writePage(theirs());
        pageFile().writeAsStringSync(other);
        await nb.checkFile(pageFile().path);
        expectRefused();
        await nb.flush();
        expect(pageFile().readAsStringSync(), other, reason: 'theirs is the only copy of it');
        expect(keptWith('mine'), greaterThan(0));
      });

      test('the page file no longer has the box, a plain draft and a recorded version that can\'t be read', () async {
        await withNewerRecord();
        openDraft(nb.current!, () {
          commits++;
          write('mine', column: 1);
        }, boxId: box);
        final other = writePage(before.removeNode(box));
        pageFile().writeAsStringSync(other);
        for (var i = 0; i < 2; i++) {
          await nb.checkFile(pageFile().path);
          expectRefused();
        }
        await nb.flush();
        expectRefused();
        expect(pageFile().readAsStringSync(), other, reason: 'the merge was refused');
        final kept = nb.recoveryStoreForTest!.indexEntries.where((e) => e.pageId == page && holds(e.page, 'mine'));
        expect(kept, isNotEmpty);
        expect([for (final e in kept) rawRecordsOf(e.page, box)], everyElement('[$newerRecord]'));
      });

      test('a remote version without the box, a plain draft and a recorded version that can\'t be read', () async {
        await withNewerRecord();
        openDraft(nb.current!, () {
          commits++;
          write('mine', column: 1);
        }, boxId: box);
        final r = await merge(before.removeNode(box));
        expect(r.outcome, RemoteMergeOutcome.refused, reason: '$r');
        expectRefused();
        await nb.flush();
        expect((rawRecordsOf(onDisk(), box), holds(onDisk(), 'mine')), ('[$newerRecord]', true));
      });

      test('a file changed during a save: both are saved', () async {
        collide();
        final other = theirs();
        final added = createBox(const SheetCodec(), const Bounds(0, 400, 400, 200));
        nb.current!.insertBox(added);
        pageFile().writeAsStringSync(writePage(other));
        await nb.flush();
        expect(onDisk().node(added.id), isNotNull);
        expectBoth(other);
      });

      test('a remote version: both are saved, once, also when it is sent again', () async {
        collide();
        final other = theirs();
        for (var i = 0; i < 2; i++) {
          final r = await merge(other);
          expect(r.outcome, RemoteMergeOutcome.merged, reason: '$r');
          expectBoth(other);
        }
      });

      test('a remote version, and the merge would lose a recorded version: it is refused', () async {
        await withNewerRecord();
        collide();
        final r = await merge(theirs());
        expect(r.outcome, RemoteMergeOutcome.refused, reason: '$r');
        expectRefused();
        await nb.flush();
        expect(rawRecordsOf(onDisk(), box), '[$newerRecord]');
        expect(holds(onDisk(), 'mine'), isTrue);
      });

      test('a conflict copy: both are saved and the copy retires', () async {
        collide();
        final other = theirs();
        copyFile().writeAsStringSync(writePage(other));
        await nb.checkFile(copyFile().path);
        expect(copyFile().existsSync(), isFalse);
        expectBoth(other);
        await nb.flush();
        expectBoth(other);
        // The same copy comes back.
        copyFile().writeAsStringSync(writePage(other));
        await nb.checkFile(copyFile().path);
        await nb.flush();
        expect(copyFile().existsSync(), isFalse);
        expectBoth(other);
      });

      test('a conflict copy, and the merge would lose a recorded version: the copy stays', () async {
        await withNewerRecord();
        collide();
        final other = writePage(theirs());
        copyFile().writeAsStringSync(other);
        await nb.checkFile(copyFile().path);
        expectRefused();
        expect(copyFile().readAsStringSync(), other);
        await nb.flush();
        expect(rawRecordsOf(onDisk(), box), '[$newerRecord]');
        expect(copyFile().readAsStringSync(), other);
      });

      test('while the page file is away, then lands once: the kept version is replayed with no second conflict', () async {
        collide();
        final other = theirs();
        pageFile().writeAsStringSync(writePage(other));
        await nb.checkFile(pageFile().path);
        folder.renameSync(awayFrom(folder.path));
        await nb.checkFolders();
        expect(keptWith('mine'), greaterThan(0));
        Directory(awayFrom(folder.path)).renameSync(folder.path);
        for (var i = 0; i < 2; i++) {
          await nb.checkFolders();
          await nb.recoverNowForTest();
          await nb.flush();
          expectBoth(other);
        }
      });
    });

    // Each way the open page locks, by the check that finds it.
    Future<void> lock(String how) async {
      if (how == 'gone') {
        await userMove(folder, awayFrom(folder.path));
        await nb.checkFolders();
      } else {
        pageFile().writeAsStringSync('garbage');
        await nb.checkFile(pageFile().path);
      }
    }

    for (final how in ['gone', 'unreadable']) {
      test('$how, then left: the draft is in recovery', () async {
        await lock(how);
        expect((nb.current!.readOnly, typedIn(nb.current!.page), keptWith('typed')), (true, true, 1), reason: 'before the page is left');
        await nb.createPage();
        expect(keptWith('typed'), 1);
        if (how == 'gone') {
          expect(folder.existsSync(), isFalse);
        } else {
          expect(pageFile().readAsStringSync(), 'garbage');
        }
      });

      test('$how, with a draft opened while the first is kept: both are in recovery', () async {
        // Holds the write of the first draft until the second is open.
        final gate = Completer<void>();
        final held = nb.recoveryStoreForTest!.transaction((_) => gate.future);
        final locking = lock(how);
        await realIoUntil(() => !nb.current!.hasOpenEditorCommits, 'the first draft to be committed');
        expect(nb.current!.readOnly, isFalse);
        draft('later', column: 1);
        gate.complete();
        await held;
        await locking;
        expect(nb.current!.readOnly, isTrue);
        await nb.createPage();
        expect((keptWith('typed'), keptWith('later')), (1, 1));
      });

      test('$how, with an edit made while the first is kept: both are in recovery', () async {
        final gate = Completer<void>();
        final held = nb.recoveryStoreForTest!.transaction((_) => gate.future);
        final locking = lock(how);
        await realIoUntil(() => !nb.current!.hasOpenEditorCommits, 'the first draft to be committed');
        write('later', column: 1);
        gate.complete();
        await held;
        await locking;
        expect((nb.current!.readOnly, holds(nb.current!.page, 'later')), (true, true));
        expect((keptWith('typed'), keptWith('later')), (1, 1), reason: 'before the page is left');
        await nb.createPage();
        expect((keptWith('typed'), keptWith('later')), (1, 1));
      });

      test('$how, with something new at each commit: it locks, and what the page holds is in recovery', () async {
        var times = 0;
        nb.current!.addEditorCommit(() {
          // A lock that never comes fails here and doesn't hang.
          if (times < 100) write('typed ${++times}');
        });
        await lock(how);
        expect(nb.current!.readOnly, isTrue);
        expect(times, lessThan(100));
        expect(holds(nb.current!.page, 'typed $times'), isTrue);
        expect(keptWith('typed $times'), 1);
      });
    }

    test('folder goes away while the page goes on changing, and it is left: it is frozen from the last look until both are over', () async {
      final gate = Completer<void>();
      Future<void>? held;
      // Something new at each commit: two for each of the five looks, and in the
      // last one the page is read-only. Its save waits until the leave gave up.
      var times = 0;
      nb.current!.addEditorCommit(() {
        if (times > 8) return;
        write('typed ${++times}');
        if (times == 9) held = nb.runOnChainForTest(() => gate.future);
      });
      final locking = lock('gone');
      await realIoUntil(() => nb.current!.readOnly, 'the last look');
      expect(nb.isFrozenForTest, isTrue, reason: 'a change to a box\'s settings waits for it');
      await nb.createPage();
      gate.complete();
      await held;
      await locking;
      expect(nb.isFrozenForTest, isFalse);
    });

    for (final how in ['gone', 'unreadable']) {
      test('$how, with a deletion undone while it is kept: the box is there when the page is opened again', () async {
        final c = nb.current!..commitOpenEditors();
        await nb.flush();
        final was = pageFile().readAsStringSync();
        c.delete(box);
        undoInKeep(nb, c);
        await lock(how);
        expect((c.canRedo, c.readOnly, writePage(c.page) == was), (true, true, true));
        final kept = nb.recoveryStoreForTest!.indexEntries.where((e) => e.pageId == page);
        expect([for (final e in kept) e.page.node(box) != null], [true], reason: 'the page as it locked');
        await nb.createPage();
        if (how == 'gone') {
          Directory(awayFrom(folder.path)).renameSync(folder.path);
          await nb.checkFolders();
        } else {
          pageFile().writeAsStringSync(was);
          await nb.checkFile(pageFile().path);
        }
        await nb.open(page);
        await nb.flush();
        expect(typedIn(nb.current!.page), isTrue);
        expect(nb.current!.hasConflicts, isFalse);
        expect(pageFile().readAsStringSync(), was, reason: 'nothing is replayed');
      });
    }

    test('folder goes away, then another binder holds it: nothing is written there', () async {
      final other = Binder.create(title: 'Other', color: binderPalette[2]).write();
      await lock('gone');
      folder.createSync();
      binderFile().writeAsStringSync(other);
      await nb.checkFolders();
      await nb.createPage();
      await nb.flush();
      expect(files(), {binderFile().path: other});
      expect(keptWith('typed'), 1);
    });

    for (final kind in ['page folder', 'binder']) {
      test('$kind elsewhere goes away: the draft stays open', () async {
        final elsewhere = await Directory('${root.path}${sep}Elsewhere').create();
        kind == 'binder' ? await nb.addBinder(elsewhere.path) : await nb.addStandaloneFolder(elsewhere.path);
        await nb.open(page);
        final c = nb.current!;
        if (!c.hasOpenEditorCommits) draft('typed');
        final was = (c.page, c.canUndo);
        await userMove(elsewhere, awayFrom(elsewhere.path));
        await nb.checkFolders();
        final gone = kind == 'binder'
            ? nb.binders.singleWhere((b) => b.path != folder.path).status == BinderStatus.unavailable
            : !nb.standaloneFolders.singleWhere((f) => f.path.endsWith('Elsewhere')).available;
        expect(gone, isTrue);
        expect(identical(nb.current, c), isTrue);
        expect((c.readOnly, c.hasOpenEditorCommits), (false, true));
        expect(identical(c.page, was.$1), isTrue);
        expect(c.canUndo, was.$2);
        expect(keptWith('typed'), 0);
      });
    }

    test('page is left: it is saved first', () async {
      await nb.createPage();
      expect(typedIn(readPage(pageFile().readAsStringSync())), isTrue);
    });
  });

  test('a page folder goes away: the draft is in recovery before the page is left', () async {
    final w = TroubleWorld();
    await w.init();
    addTearDown(w.dispose);
    final nb = w.make();
    await nb.load();
    await nb.flush();
    final c = nb.current!;
    openDraft(c, () => c.createBoxAt(const Bounds(300, 300, 0, 0)));
    await userMove(w.pages, '${w.pages.path}-away');
    await nb.checkFolders();
    expect((c.readOnly, boxCount(c.page)), (true, 1));
    expect([for (final e in nb.recoveryStoreForTest!.indexEntries) boxCount(e.page)], [1]);
    expect(w.pages.existsSync(), isFalse);
  });

  test('a page folder goes away with a draft opened while the first is kept: the page is not listed again', () async {
    final w = TroubleWorld();
    await w.init();
    addTearDown(w.dispose);
    final nb = w.make();
    await nb.load();
    await nb.flush();
    final c = nb.current!;
    openDraft(c, () => c.createBoxAt(const Bounds(300, 300, 0, 0)));
    final gate = Completer<void>();
    final held = nb.recoveryStoreForTest!.transaction((_) => gate.future);
    await userMove(w.pages, '${w.pages.path}-away');
    final checking = nb.checkFolders();
    await realIoUntil(() => !c.hasOpenEditorCommits, 'the first draft to be committed');
    openDraft(c, () => c.createBoxAt(const Bounds(600, 300, 0, 0)));
    gate.complete();
    await held;
    await checking;
    expect((c.readOnly, boxCount(c.page)), (true, 2));
    expect([for (final e in nb.recoveryStoreForTest!.indexEntries) boxCount(e.page)], [2]);
    expect(nb.tree[c.page.id], isNull);
    await nb.flush();
    expect([for (final e in nb.recoveryStoreForTest!.indexEntries) boxCount(e.page)], [2]);
  });

  test('a page folder goes away with a deletion undone while it is kept: the box is there when it is back', () async {
    final w = TroubleWorld();
    await w.init();
    addTearDown(w.dispose);
    final nb = w.make();
    await nb.load();
    final c = nb.current!..createBoxAt(const Bounds(300, 300, 0, 0));
    await nb.flush();
    final file = w.pageFile(c.page.id), was = file.readAsStringSync();
    c.delete(c.page.nodes.single.id);
    undoInKeep(nb, c);
    w.pages.renameSync('${w.pages.path}-away');
    await nb.checkFolders();
    expect((c.canRedo, c.readOnly, writePage(c.page) == was), (true, true, true));
    expect([for (final e in nb.recoveryStoreForTest!.indexEntries) boxCount(e.page)], [1]);
    Directory('${w.pages.path}-away').renameSync(w.pages.path);
    await nb.checkFolders();
    await nb.flush();
    expect((boxCount(nb.current!.page), file.readAsStringSync()), (1, was));
  });

  // A folder check is at another file when a page is opened, and its folder goes
  // away. The check then waits for the open and for the write queued behind it
  // (an AI's to another page, say), and the page is on screen, and typed in,
  // before that is over.
  for (final kind in ['page folder', 'binder']) {
    test('a $kind goes away while a page of it is opened: a draft opened meanwhile is in recovery', () async {
      final w = TroubleWorld();
      await w.init();
      addTearDown(w.dispose);
      final nb = w.make();
      await nb.load();
      final a = nb.currentId!;
      final held = w.pageFile(await nb.createPage());
      await nb.flush();
      if (kind == 'binder') {
        await nb.addBinder(w.other.path);
      } else {
        await nb.addStandaloneFolder(w.other.path);
      }
      final path = kind == 'binder' ? nb.binders.single.path : nb.standaloneFolders.singleWhere((f) => f.path.endsWith('other')).path;
      final b = await (kind == 'binder' ? nb.createPage(binderPath: path) : nb.createPage(folderPath: path));
      await nb.flush();
      await nb.open(a);
      await nb.flush();
      // Another program holds this file for a moment, so each check reads it again.
      nb.syncHook = (point, file) async {
        if (point == 'check-read') throw accessDenied(file);
      };
      held.writeAsStringSync('\n', mode: FileMode.append);
      await nb.checkFile(held.path);
      final look = Completer<void>(), looking = Completer<void>();
      final read = Completer<void>(), reading = Completer<void>(), write = Completer<void>();
      nb.syncHook = (point, file) async {
        if (point == 'check-start' && File(file).uri.pathSegments.last == held.uri.pathSegments.last && !looking.isCompleted) {
          looking.complete();
          await look.future;
        } else if (point == 'open-read' && file.contains(b) && !reading.isCompleted) {
          reading.complete();
          await read.future;
        }
      };
      final checking = nb.checkFolders();
      await looking.future.timeout(const Duration(seconds: 10));
      final opening = nb.open(b);
      await reading.future;
      final writing = nb.runOnChainForTest(() => write.future);
      w.other.renameSync(awayFrom(w.other.path));
      look.complete();
      await realIoPause(200); // the check waits for both now
      read.complete();
      await opening;
      final c = nb.current!;
      expect((c.page.id, c.readOnly), (b, false), reason: 'the check still waits for the write');
      openDraft(c, () => c.createBoxAt(const Bounds(300, 300, 0, 0)));
      write.complete();
      await writing;
      await checking;
      expect((identical(nb.current, c), c.readOnly, boxCount(c.page)), (true, true, 1));
      expect([
        for (final e in nb.recoveryStoreForTest!.indexEntries)
          if (e.pageId == b) boxCount(e.page),
      ], [1]);
      expect(w.other.existsSync(), isFalse);
    });
  }

  group('discardChanges', () {
    late TroubleWorld w;
    late Notebook nb;
    late String id;

    setUp(() async {
      w = TroubleWorld();
      await w.init();
      nb = w.make(saveDelay: Duration.zero);
      id = await w.editedPage(nb);
    });
    tearDown(() => w.dispose());

    test('throws an open draft away with the rest', () async {
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      w.storeFor(w.pages).failWith = null;
      final c = nb.current!;
      openDraft(c, () => c.createBoxAt(const Bounds(300, 300, 0, 0)));
      await nb.discardChanges();
      await nb.flush();
      expect(identical(nb.current, c), isFalse);
      expect(boxCount(nb.current!.page), 0);
      expect(boxCount(readPage(w.pageFile(id).readAsStringSync())), 0);
      expect(w.recFiles(), isEmpty);
    });

    test('with no trouble leaves an open draft alone', () async {
      await nb.flush();
      final c = nb.current!;
      openDraft(c, () => c.createBoxAt(const Bounds(300, 300, 0, 0)));
      await nb.discardChanges();
      expect(identical(nb.current, c), isTrue);
      expect((c.hasOpenEditorCommits, c.readOnly, boxCount(c.page)), (true, false, 1));
    });
  });

  // A cell typed in, in each box that has cells, when the page locks. A folder
  // renamed beside its old place is found again (0280): the page goes with it.
  for (final (kind, how) in [
    for (final kind in ['flow', 'sheet'])
      for (final how in ['gone', 'unreadable', 'renamed']) (kind, how),
  ]) {
    final name = switch (how) {
      'renamed' => 'a $kind cell typed in when its folder is renamed beside it is saved there',
      _ => 'a $kind cell typed in when its page is $how is in recovery',
    };
    testWidgets(name, (t) async {
      t.view.physicalSize = const Size(1600, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final sep = Platform.pathSeparator;
      late Directory root, folder;
      late Notebook nb;
      late AppSettings settings;
      late String page, box;
      bool typedIn(NotedPage p) => (p.node(box)! as BoxRecord).snapshotText.contains('Typed draft');
      List<bool> kept() => [
        for (final e in nb.recoveryStoreForTest!.indexEntries)
          if (e.pageId == page) typedIn(e.page),
      ];
      await t.runAsync(() async {
        root = await Directory.systemTemp.createTemp('noted_draft_cell');
        folder = await Directory('${root.path}${sep}Work').create();
        settings = AppSettings(File('${root.path}${sep}settings.json'));
        nb = Notebook(
          PageStore(await Directory('${root.path}${sep}pages').create()),
          buildModules(),
          saveDelay: const Duration(minutes: 10),
          bindersFile: File('${root.path}${sep}binders.json'),
          recoveryDirectory: Directory('${root.path}${sep}recovery'),
          backoffFirst: const Duration(minutes: 10),
          settings: settings,
        );
        await nb.load();
        await nb.addBinder(folder.path);
        page = await nb.createPage(binderPath: nb.binders.single.path);
        const bounds = Bounds(20, 20, 1000, 400);
        final made = kind == 'flow' ? createBox(const FlowCodec(), bounds) : createBox(const SheetCodec(), bounds);
        box = made.id;
        final c = nb.current!..insertBox(made);
        if (kind == 'flow') {
          const codec = FlowCodec();
          final data = codec.decode((c.page.node(box)! as BoxRecord).data!.decode(), 1);
          final r = applyFlowOps(data, [
            FlowWireOp.addItem({'id': 'a', 'title': 'Design', 'start': '2026-12-01', 'end': '2026-12-05'}),
          ]);
          c.editBox(box, (r as FlowOpsApplied).data, undo: FlowEdit(r.inverse));
        }
        await nb.flush();
      });
      await t.pumpWidget(MaterialApp(home: Home(notebook: nb, settings: settings)));
      final cell = switch (kind) {
        'flow' => find.byKey(const ValueKey('flow-cell-a-title')),
        _ => find.byKey(const ValueKey('sheet-grid')),
      };
      for (var i = 0; i < 100 && cell.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 50));
        await t.runAsync(() => realIoPause(10));
      }
      // In the sheet, a cell near the top left corner, past the headings.
      final at = kind == 'sheet' ? t.getTopLeft(cell) + const Offset(90, 40) : t.getCenter(cell);
      await t.tapAt(at, kind: PointerDeviceKind.mouse);
      await t.pump(const Duration(milliseconds: 50));
      // A flow cell opens on a second tap; the others on the first key typed.
      if (kind == 'flow') await t.tapAt(at, kind: PointerDeviceKind.mouse);
      await t.pump(const Duration(milliseconds: 400));
      if (kind != 'flow') {
        await t.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'a');
        await t.pump();
      }
      final editor = switch (kind) {
        'flow' => flowCellEditorKey,
        _ => const ValueKey('sheet-cell-editor'),
      };
      await t.enterText(find.byKey(editor), 'Typed draft');
      await t.pump();
      expect(nb.current!.hasOpenEditorCommits, isTrue);
      await t.runAsync(() async {
        if (how == 'renamed') {
          final to = '${folder.path}-renamed';
          File onDisk() => File('$to$sep$page.canvas');
          folder.renameSync(to);
          await nb.checkFolders();
          // Before anything else: this is what a crash now would leave.
          expect(typedIn(readPage(onDisk().readAsStringSync())), isTrue);
          expect(kept(), isEmpty);
          expect((nb.binders.single.path, nb.binders.single.available), (to, true));
          expect((nb.current!.page.id, nb.current!.readOnly, typedIn(nb.current!.page)), (page, false, true));
          await nb.createPage(binderPath: to);
          await nb.flush();
          expect(typedIn(readPage(onDisk().readAsStringSync())), isTrue);
          expect(folder.existsSync(), isFalse);
          return;
        }
        if (how == 'gone') {
          await userMove(folder, awayFrom(folder.path));
          await nb.checkFolders();
        } else {
          final file = File('${folder.path}$sep$page.canvas')..writeAsStringSync('garbage');
          await nb.checkFile(file.path);
        }
        expect((nb.current!.readOnly, typedIn(nb.current!.page)), (true, true));
        expect(kept(), [true], reason: 'before the page is left');
        await nb.createPage();
        expect(kept(), [true]);
      });
      await t.pumpWidget(const SizedBox());
      await settleNotebooks(tester: t, notebooks: [nb]);
      await t.runAsync(() async {
        nb.dispose();
        settings.dispose();
        await deleteTestFolder(root);
      });
    });
  }

  // While recovery can't keep it, a flow cell's draft is only in the open page:
  // the page stays, and its binder isn't followed until the page is left.
  for (final back in [false, true]) {
    final name = back ? 'is gone and comes back: it is saved there' : 'is renamed beside it: the binder is found once the page is left';
    testWidgets('a flow cell typed in that recovery can\'t keep when its folder $name', (t) async {
      t.view.physicalSize = const Size(1600, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      const codec = FlowCodec();
      final sep = Platform.pathSeparator;
      late Directory root, folder;
      late Notebook nb;
      late AppSettings settings;
      late String page, box, other;
      String titleIn(NotedPage p) => codec.decode((p.node(box)! as BoxRecord).data!.decode(), 1).itemsById['a']!.title;
      await t.runAsync(() async {
        root = await Directory.systemTemp.createTemp('noted_draft_held');
        folder = await Directory('${root.path}${sep}Work').create();
        settings = AppSettings(File('${root.path}${sep}settings.json'));
        nb = Notebook(
          PageStore(await Directory('${root.path}${sep}pages').create()),
          buildModules(),
          saveDelay: const Duration(minutes: 10),
          bindersFile: File('${root.path}${sep}binders.json'),
          recoveryDirectory: Directory('${root.path}${sep}recovery'),
          backoffFirst: const Duration(minutes: 10),
          settings: settings,
        );
        await nb.load();
        other = nb.currentId!;
        await nb.addBinder(folder.path);
        page = await nb.createPage(binderPath: nb.binders.single.path);
        final made = createBox(codec, const Bounds(20, 20, 1000, 400));
        box = made.id;
        final c = nb.current!..insertBox(made);
        final r = applyFlowOps(codec.decode((c.page.node(box)! as BoxRecord).data!.decode(), 1), [
          FlowWireOp.addItem({'id': 'a', 'title': 'Design', 'start': '2026-12-01', 'end': '2026-12-05'}),
        ]);
        c.editBox(box, (r as FlowOpsApplied).data, undo: FlowEdit(r.inverse));
        await nb.flush();
      });
      await t.pumpWidget(MaterialApp(home: Home(notebook: nb, settings: settings)));
      final cell = find.byKey(const ValueKey('flow-cell-a-title'));
      for (var i = 0; i < 100 && cell.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 50));
        await t.runAsync(() => realIoPause(10));
      }
      final at = t.getCenter(cell);
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 50));
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 400));
      await t.enterText(find.byKey(flowCellEditorKey), 'Typed draft');
      final c = nb.current!;
      expect(c.hasOpenEditorCommits, isTrue);
      nb.recoveryStoreForTest!.hook = (p) async => throw const FileSystemException('recovery is full');
      final to = back ? awayFrom(folder.path) : '${folder.path}-renamed';
      for (var i = 0; i < 2; i++) {
        await t.runAsync(() async {
          if (i == 0) folder.renameSync(to);
          await nb.checkFolders();
        });
        await t.pump();
        expect(identical(nb.current, c), isTrue);
        expect((c.readOnly, titleIn(c.page)), (true, 'Typed draft'));
        expect((nb.binders.single.path, nb.binders.single.available), (folder.path, false));
      }
      if (back) {
        await t.runAsync(() async {
          Directory(to).renameSync(folder.path);
          await nb.checkFolders();
          await nb.flush();
        });
        expect((nb.current!.readOnly, titleIn(nb.current!.page)), (false, 'Typed draft'));
      } else {
        await t.runAsync(() async {
          nb.recoveryStoreForTest!.hook = null;
          await nb.open(other);
          await realIoUntil(() => nb.binders.single.path == to && nb.binders.single.available, 'the look after the page closed');
          await realIoUntil(() => nb.recoveryStoreForTest!.indexEntries.isEmpty, 'the draft to be saved in the new folder');
        });
      }
      nb.recoveryStoreForTest!.hook = null;
      final onDisk = readPage(File('${back ? folder.path : to}$sep$page.canvas').readAsStringSync());
      expect(titleIn(onDisk), 'Typed draft');
      expect(Directory(back ? to : folder.path).existsSync(), isFalse);
      await t.pumpWidget(const SizedBox());
      await settleNotebooks(tester: t, notebooks: [nb]);
      await t.runAsync(() async {
        nb.dispose();
        settings.dispose();
        await deleteTestFolder(root);
      });
    });
  }

  for (final (name, moved) in [('itself', false), ('by the parent it is moved under', true)]) {
    testWidgets('a flow title too long to take stays open when its page disallows the sheet beside it $name', (t) async {
      t.view.physicalSize = const Size(1600, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      const codec = FlowCodec();
      final sep = Platform.pathSeparator;
      late Directory root;
      late Notebook nb;
      late AppSettings settings;
      late File file;
      late String page, box, sheet;
      var parent = '';
      await t.runAsync(() async {
        root = await Directory.systemTemp.createTemp('noted_draft_flow');
        final folder = await Directory('${root.path}${sep}Work').create();
        settings = AppSettings(File('${root.path}${sep}settings.json'));
        nb = Notebook(
          PageStore(await Directory('${root.path}${sep}pages').create()),
          buildModules(),
          saveDelay: const Duration(minutes: 10),
          bindersFile: File('${root.path}${sep}binders.json'),
          recoveryDirectory: Directory('${root.path}${sep}recovery'),
          backoffFirst: const Duration(minutes: 10),
          settings: settings,
        );
        await nb.load();
        await nb.addBinder(folder.path);
        if (moved) {
          parent = await nb.createPage(binderPath: nb.binders.single.path);
          await nb.setBoxType(parent, SheetCodec.id, false);
        }
        page = await nb.createPage(binderPath: nb.binders.single.path);
        file = File('${folder.path}$sep$page.canvas');
        final flow = createBox(codec, const Bounds(20, 20, 1000, 400));
        final other = createBox(const SheetCodec(), const Bounds(20, 440, 400, 200));
        box = flow.id;
        sheet = other.id;
        final c = nb.current!..insertBox(flow)..insertBox(other);
        final data = codec.decode((c.page.node(box)! as BoxRecord).data!.decode(), 1);
        final r = applyFlowOps(data, [
          FlowWireOp.addItem({'id': 'a', 'title': 'Design', 'start': '2026-12-01', 'end': '2026-12-05'}),
        ]);
        c.editBox(box, (r as FlowOpsApplied).data, undo: FlowEdit(r.inverse));
        await nb.flush();
      });
      await t.pumpWidget(MaterialApp(home: Home(notebook: nb, settings: settings)));
      final cell = find.byKey(const ValueKey('flow-cell-a-title'));
      for (var i = 0; i < 100 && cell.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 50));
        await t.runAsync(() => realIoPause(10));
      }
      final at = t.getCenter(cell);
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 50));
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 400));
      final typed = 'long ' * 101;
      await t.enterText(find.byKey(flowCellEditorKey), typed);
      final c = nb.current!;
      expect(c.hasOpenEditorCommits, isTrue);
      // A draft in the sheet, which goes in the page.
      var inSheet = 0;
      openDraft(c, () => inSheet++, boxId: sheet);
      await t.runAsync(() async {
        final before = readPage(file.readAsStringSync());
        final meta = moved
            ? PageMeta.tryRead(before.meta.fields.set('parentId', RawJson.encode(parent)))!
            : before.meta.withBoxType(SheetCodec.id, false);
        file.writeAsStringSync(writePage(before.withMeta(meta)));
        await nb.checkFile(file.path);
      });
      expect(nb.disallowedBoxTypesFor(page), {SheetCodec.id});
      expect(inSheet, 1);
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(c.hasOpenEditorCommits, isTrue);
      expect(t.widget<TextField>(find.byKey(flowCellEditorKey)).controller!.text, typed);
      // Made shorter, it is taken.
      await t.enterText(find.byKey(flowCellEditorKey), 'short');
      c.commitOpenEditors();
      expect(codec.decode((c.page.node(box)! as BoxRecord).data!.decode(), 1).itemsById['a']!.title, 'short');
      await t.runAsync(nb.flush);
      await t.pumpWidget(const SizedBox());
      await settleNotebooks(tester: t, notebooks: [nb]);
      await t.runAsync(() async {
        nb.dispose();
        settings.dispose();
        await deleteTestFolder(root);
      });
    });
  }

  // A sheet's name that is typed and taken by another one, so it can't be used.
  for (final how in ['gone', 'unreadable', 'left', 'discarded']) {
    testWidgets('a sheet name that can\'t be used, its page $how: ${how == 'discarded' ? 'gone too' : 'its text is kept'}', (t) async {
      t.view.physicalSize = const Size(1600, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      const codec = SheetCodec();
      final w = TroubleWorld();
      late Notebook nb;
      late AppSettings settings;
      late String page, box;
      // The text in the boxes beside the sheet.
      List<String> beside(NotedPage p) => [
        for (final n in p.nodes)
          if (n is BoxRecord && n.id != box) n.snapshotText.trim(),
      ];
      List<List<String>> kept() => [
        for (final e in nb.recoveryStoreForTest!.indexEntries)
          if (e.pageId == page) beside(e.page),
      ];
      await t.runAsync(() async {
        await w.init();
        settings = AppSettings(File('${w.root.path}/settings.json'));
        nb = w.make(
          appSettings: settings,
          saveDelay: how == 'discarded' ? Duration.zero : const Duration(hours: 1),
        );
        await nb.load();
        page = nb.currentId!;
        final two = SheetCommands(codec.create()).addSheet(name: 'Taken') as SheetChanged;
        final sheet = commitBox(createBox(codec, const Bounds(20, 20, 900, 400)), codec, two.data);
        box = sheet.id;
        nb.current!.insertBox(sheet);
        await nb.flush();
      });
      await t.pumpWidget(MaterialApp(home: Home(notebook: nb, settings: settings)));
      final tab = find.byKey(const ValueKey('sheet-tab-0'));
      for (var i = 0; i < 100 && tab.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 50));
        await t.runAsync(() => realIoPause(10));
      }
      final at = t.getCenter(tab);
      for (var i = 0; i < 2 && !nb.current!.hasOpenEditorCommits; i++) {
        await t.tapAt(at);
        await t.pump(const Duration(milliseconds: 50));
        await t.tapAt(at);
        await t.pump(const Duration(milliseconds: 400));
      }
      final field = find.descendant(of: find.byType(ListView), matching: find.byType(TextField));
      await t.enterText(field, 'Taken');
      final c = nb.current!;
      expect(c.hasOpenEditorCommits, isTrue);
      final file = w.pageFile(page), was = file.readAsStringSync();
      await t.runAsync(() async {
        switch (how) {
          case 'gone':
            w.pages.renameSync('${w.pages.path}-away');
            await nb.checkFolders();
          case 'unreadable':
            file.writeAsStringSync('garbage');
            await nb.checkFile(file.path);
          case 'left':
            await nb.createPage();
          default:
            final other = createBox(codec, const Bounds(20, 500, 300, 200));
            c.insertBox(other);
            w.storeFor(w.pages).failWith = accessDenied();
            await nb.flush();
            w.storeFor(w.pages).failWith = null;
            await nb.discardChanges();
        }
        await nb.flush();
      });
      switch (how) {
        case 'left':
          expect(beside(readPage(file.readAsStringSync())), ['Taken']);
        case 'discarded':
          expect([file.readAsStringSync(), beside(nb.current!.page), kept()], [was, isEmpty, isEmpty]);
          expect(identical(nb.current, c), isFalse);
        default:
          expect([c.readOnly, beside(c.page), kept()], [
            true,
            ['Taken'],
            [
              ['Taken'],
            ],
          ]);
      }
      await t.pumpWidget(const SizedBox());
      await settleNotebooks(tester: t, notebooks: [nb]);
      await t.runAsync(() async {
        await w.dispose();
        settings.dispose();
      });
    });
  }

  testWidgets('Discard changes throws it away with the rest', (t) async {
    final w = TroubleWorld();
    late Notebook nb;
    late String id;
    await t.runAsync(() async {
      await w.init();
      nb = w.make(saveDelay: Duration.zero);
      id = await w.editedPage(nb);
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      w.storeFor(w.pages).failWith = null;
    });
    final c = nb.current!;
    nb.questioner = (q, _) async => q == UserQuestion.discardChanges;
    openDraft(c, () => c.createBoxAt(const Bounds(300, 300, 0, 0)));
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(listenable: nb, builder: (_, _) => SaveTroubleBar(notebook: nb)),
        ),
      ),
    );
    await t.runAsync(() async {
      await t.tap(find.byKey(const ValueKey('save-trouble-discard')));
      await until(() => nb.current != null && !identical(nb.current, c), what: 'the page to open again');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await nb.flush();
    });
    await t.pump();
    expect(boxCount(nb.current!.page), 0);
    expect(boxCount(readPage(w.pageFile(id).readAsStringSync())), 0);
    expect(w.recFiles(), isEmpty);
    await t.pumpWidget(const SizedBox());
    await t.runAsync(w.dispose);
  });
}
