// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A draft open in a box when its page turns read-only, by the routes of the
// notebook: it goes in the page like any typed text, never into a folder that
// holds something else, and Discard doesn't bring it back.

import 'dart:async';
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
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_canvas/noted_canvas.dart' show CanvasController;
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/trouble_world.dart';
import 'support/user_move.dart';

/// Opens a draft in [c], as an editor does; it ends when it is committed.
void openDraft(CanvasController c, VoidCallback write) {
  late final VoidCallback commit;
  commit = () {
    c.removeEditorCommit(commit);
    write();
  };
  c.addEditorCommit(commit);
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

    // A draft of [text] in the first row of the open page's sheet box.
    void draft(String text, {int column = 0}) {
      final c = nb.current!;
      openDraft(c, () {
        final data = const SheetCodec().decode((c.page.node(box)! as BoxRecord).data!.decode(), 1);
        if (SheetCommands(data).commitText(CellAddress(0, 0, column), text) case SheetChanged(:final data, :final undo)) {
          c.editBox(box, data, undo: undo);
        }
      });
    }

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
    expect(nb.tree[c.page.id], isNull);
    await nb.flush();
    expect([for (final e in nb.recoveryStoreForTest!.indexEntries) boxCount(e.page)], [2]);
  });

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
    for (final kind in ['flow', 'sheet', 'collection'])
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
      var row = '';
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
        final BoxRecord made;
        switch (kind) {
          case 'flow':
            const codec = FlowCodec();
            made = createBox(codec, bounds);
          case 'sheet':
            made = createBox(const SheetCodec(), bounds);
          default:
            const codec = CollectionCodec();
            final added = CollectionCommands(emptyStart()).addRecord() as CollectionChanged;
            row = added.data.records.single.id;
            made = commitBox(createBox(codec, bounds), codec, added.data);
        }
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
        'sheet' => find.byKey(const ValueKey('sheet-grid')),
        _ => find.byKey(ValueKey('collection-cell-$row-a00001')),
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
        'sheet' => const ValueKey('sheet-cell-editor'),
        _ => const ValueKey('collection-cell-editor'),
      };
      await t.enterText(find.byKey(editor), 'Typed draft');
      await t.pump();
      expect(nb.current!.hasOpenEditorCommits, isTrue);
      await t.runAsync(() async {
        if (how == 'renamed') {
          final to = '${folder.path}-renamed';
          File onDisk() => File('$to$sep$page.canvas');
          await userMove(folder, to);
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
