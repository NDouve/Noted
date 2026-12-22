// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A draft open in a box when its page turns read-only, by the routes of the
// notebook: it goes in the page like any typed text, never into a folder that
// holds something else, and Discard doesn't bring it back.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble_bar.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_canvas/noted_canvas.dart' show CanvasController;
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/trouble_world.dart';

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
      final c = nb.current!;
      openDraft(c, () {
        final data = const SheetCodec().decode((c.page.node(box)! as BoxRecord).data!.decode(), 1);
        if (SheetCommands(data).commitText(const CellAddress(0, 0, 0), 'typed') case SheetChanged(
          :final data,
          :final undo,
        )) {
          c.editBox(box, data, undo: undo);
        }
      });
    });

    tearDown(() async {
      nb.dispose();
      await deleteTestFolder(root);
    });

    bool typedIn(NotedPage page) => (page.node(box)! as BoxRecord).snapshotText.contains('typed');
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
      folder.renameSync('${folder.path}-away');
      await nb.checkFolders();
      expect((nb.current!.readOnly, typedIn(nb.current!.page)), (true, true));
      expect(folder.existsSync(), isFalse);
      Directory('${folder.path}-away').renameSync(folder.path);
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

    test('page is left: it is saved first', () async {
      await nb.createPage();
      expect(typedIn(readPage(pageFile().readAsStringSync())), isTrue);
    });
  });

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
