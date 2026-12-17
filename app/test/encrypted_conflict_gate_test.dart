// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.


// The app hands the encrypted module's unlock to the canvas, so an encrypted
// box's conflict can't be settled by keeping a version without it (0020).

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/page_save.dart';
import 'support/real_io.dart';
import 'support/settle_saves.dart';
import 'support/notebook_folder.dart';

BoxRecord _encrypted(String text) => BoxRecord.create(
  id: 'e',
  typeId: 'noted.encrypted',
  dataVersion: 1,
  bounds: const Bounds(100, 100, 360, 120),
  data: RawJson.encode({'text': text}),
  snapshotText: 'Encrypted box',
  rev: 'r-$text',
);

// The same box under the same rev with other bytes (sync replaced it).
BoxRecord _replaced(BoxRecord b) => BoxRecord.create(
  id: b.id,
  typeId: b.typeId,
  dataVersion: b.dataVersion,
  bounds: b.bounds,
  data: RawJson.encode({'text': 'replaced ciphertext'}),
  snapshotText: b.snapshotText,
  rev: b.rev!,
);

void main() {
  // Run 2026-12-16-01, task 2b (R-4): the file is replaced (the same rev, other
  // ciphertext, the same recorded version) while the passphrase prompt is open.
  // The unlock checked the old bytes: nothing is settled against the new ones.
  for (final watcherSeesIt in [false, true]) {
    testWidgets(
      watcherSeesIt
          ? 'a file replaced during the prompt and seen by the watcher: nothing is settled, Choose again'
          : 'a file replaced during the prompt, merged only when the keep is saved: the file still records the other version',
      (t) async {
        t.view.physicalSize = const Size(1400, 900);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        late Directory root;
        late Notebook nb;
        late PageStore store;
        final conflict = BoxConflict.other(node: _encrypted('theirs').toRaw(), at: 5, device: 'Laptop');
        final mine = _encrypted('mine').withConflict(conflict);
        final replaced = _replaced(mine).withConflict(conflict);
        await t.runAsync(() async {
          root = await Directory.systemTemp.createTemp('noted_enc_gate_race');
          final pages = await Directory('${root.path}/pages').create();
          store = PageStore(pages);
          await store.save(NotedPage.create(PageMeta.create(id: 'alpha', title: 'Alpha', order: 0)).insertNode(mine));
          nb = Notebook(
            store,
            buildModules(),
            saveDelay: const Duration(hours: 1),
            bindersFile: File('${root.path}/binders.json'),
          );
          await nb.load();
          await nb.open('alpha');
        });
        final gate = Completer<bool>();
        await t.pumpWidget(
          MaterialApp(
            theme: notedThemeData(Brightness.light),
            home: Scaffold(
              body: PageCanvas(
                controller: nb.current!,
                unlockToKeep: ConflictUnlock(blocker: (_) => null, unlock: (m, o, {required keepTheirs}) => gate.future),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('conflict-keep-mine')));
        await t.pump();
        await t.runAsync(() async {
          await store.save(NotedPage.create(PageMeta.create(id: 'alpha', title: 'Alpha', order: 0)).insertNode(replaced));
          if (watcherSeesIt) await nb.checkFile(store.pathFor('alpha'));
        });
        gate.complete(true);
        await t.pumpAndSettle();
        late NotedPage onDisk;
        await t.runAsync(() async {
          await nb.flush();
          onDisk = readPage(File(store.pathFor('alpha')).readAsStringSync());
        });
        final saved = onDisk.node('e')! as BoxRecord;
        expect(saved.conflicts, [conflict], reason: 'the other version is still recorded in the file');
        expect(saved.data!.text, replaced.data!.text);
        if (watcherSeesIt) {
          expect(nb.current!.hasConflicts, isTrue);
          expect(find.text('The box changed. Choose again.'), findsOneWidget);
        }
        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(milliseconds: 300));
        await t.runAsync(() async {
          nb.dispose();
          await deleteTestFolder(root);
        });
      },
    );
  }

  // The note's table of actions while the prompt is open (task 2b): the page
  // deleted, the app ended, the page moved to another binder.
  for (final action in ['delete, then Undo', 'exit', 'move to another binder (the page is reopened)']) {
    testWidgets('an action during the prompt: $action', (t) async {
      t.view.physicalSize = const Size(1400, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      late Directory root;
      late Notebook nb;
      late PageStore store;
      final conflict = BoxConflict.other(node: _encrypted('theirs').toRaw(), at: 5, device: 'Laptop');
      final mine = _encrypted('mine').withConflict(conflict);
      NotedPage page(String id) => NotedPage.create(PageMeta.create(id: id, title: id, order: id == 'alpha' ? 0 : 1));
      BoxConflict? recorded(NotedPage p) => (p.node('e') as BoxRecord?)?.conflicts.singleOrNull;
      NotedPage readAlpha() {
        final f = root
            .listSync(recursive: true)
            .whereType<File>()
            .singleWhere((f) => f.path.endsWith('alpha.canvas'));
        return readPage(f.readAsStringSync());
      }

      await t.runAsync(() async {
        root = await Directory.systemTemp.createTemp('noted_enc_gate_act');
        final pages = await Directory('${root.path}/pages').create();
        store = PageStore(pages);
        await store.save(page('alpha').insertNode(mine));
        await store.save(page('beta'));
        nb = Notebook(
          store,
          buildModules(),
          saveDelay: const Duration(hours: 1),
          bindersFile: File('${root.path}/binders.json'),
        );
        await nb.load();
        await nb.open('alpha');
      });
      final controller = nb.current!;
      final gate = Completer<bool>();
      await t.pumpWidget(
        MaterialApp(
          theme: notedThemeData(Brightness.light),
          home: Scaffold(
            body: PageCanvas(
              controller: controller,
              unlockToKeep: ConflictUnlock(blocker: (_) => null, unlock: (m, o, {required keepTheirs}) => gate.future),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('conflict-keep-mine')));
      await t.pump();
      // The app rebuilds the canvas around the open page's controller.
      Future<void> show(CanvasController c) => t.pumpWidget(
        MaterialApp(
          theme: notedThemeData(Brightness.light),
          home: Scaffold(
            body: PageCanvas(
              controller: c,
              unlockToKeep: ConflictUnlock(blocker: (_) => null, unlock: (m, o, {required keepTheirs}) => gate.future),
            ),
          ),
        ),
      );
      switch (action) {
        case 'delete, then Undo':
          late DeletedPages deleted;
          await t.runAsync(() async => deleted = await nb.delete('alpha'));
          await show(nb.current!); // the page closed: another page is shown
          await t.pump();
          gate.complete(true);
          await t.pumpAndSettle();
          expect(find.text('The box changed. Choose again.'), findsNothing);
          expect(controller.hasConflicts, isTrue, reason: 'nothing settled on the closed page\'s controller');
          await t.runAsync(() async {
            expect(File(store.pathFor('alpha')).existsSync(), isFalse, reason: 'nothing was saved back');
            await nb.undoDelete(deleted);
            await nb.open('alpha');
            expect(recorded(nb.current!.page), conflict, reason: 'both versions are back');
            expect(recorded(readAlpha()), conflict);
          });
        case 'exit':
          await t.pumpWidget(const SizedBox());
          await t.runAsync(() async {
            await nb.flush();
            nb.dispose();
          });
          gate.complete(true);
          await t.pumpAndSettle();
          expect(controller.hasConflicts, isTrue, reason: 'nothing settled on the open page controller');
          await t.runAsync(() async {
            expect(recorded(readAlpha()), conflict, reason: 'the file keeps both versions');
          });
        default:
          await t.runAsync(() async {
            final b = await nb.addBinder((await Directory('${root.path}/binder').create()).path);
            await nb.moveToLocation('alpha', binderPath: b.path);
          });
          // The move reopened the page: the app shows the new controller.
          expect(identical(nb.current, controller), isFalse, reason: 'the move reopened the page');
          await show(nb.current!);
          await t.pump();
          gate.complete(true);
          await t.pumpAndSettle();
          expect(nb.current!.hasConflicts, isTrue, reason: 'nothing settled');
          expect(controller.hasConflicts, isTrue, reason: 'nothing settled on the old controller');
          expect(find.text('The box changed. Choose again.'), findsNothing);
          await t.runAsync(() async {
            await nb.flush();
            expect(nb.current?.page.id, 'alpha');
            expect(recorded(readAlpha()), conflict, reason: 'the file in the new binder keeps both versions');
          });
      }
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(milliseconds: 300));
      await t.runAsync(() async {
        if (action != 'exit') nb.dispose();
        await deleteTestFolder(root);
      });
    });
  }

  for (final off in [false, true]) {
  testWidgets(off ? 'a page that disallows encrypted boxes: Keep is off with that reason, the module is not asked' : 'the canvas gets the encrypted module unlock; Keep needs it (no module reason shown)', (t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    late Directory root;
    late Notebook nb;
    await t.runAsync(() async {
      root = await Directory.systemTemp.createTemp('noted_enc_gate');
      final pages = await Directory('${root.path}/pages').create();
      final store = PageStore(pages);
      final page = NotedPage.create(PageMeta.create(id: 'alpha', title: 'Alpha', order: 0)).insertNode(
        _encrypted('mine').withConflict(BoxConflict.other(node: _encrypted('theirs').toRaw(), at: 5, device: 'Laptop')),
      );
      await store.save(page);
      nb = Notebook(
        store,
        buildModules(),
        saveDelay: const Duration(hours: 1),
        bindersFile: File('${root.path}/binders.json'),
      );
      await nb.load();
      await nb.open('alpha');
      if (off) {
        await nb.setBoxType('alpha', 'noted.encrypted', false);
        await nb.flush();
      }
    });
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Home(notebook: nb),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 100));
      await t.runAsync(() => realIoPause(30));
    }
    expect(t.widget<PageCanvas>(find.byType(PageCanvas)).unlockToKeep, isNotNull);
    expect(find.byKey(const ValueKey('conflict-keep-mine')), findsOneWidget);
    // Wired to the module: the reason comes from it, not "needs the module".
    final reason = t.widget<Text>(find.byKey(const ValueKey('conflict-keep-blocked'))).data!;
    expect(reason, isNot(contains('needs the encrypted box module')));
    if (off) expect(reason, contains('switched off'));
    expect(t.widget<ButtonStyleButton>(find.byKey(const ValueKey('conflict-keep-mine'))).onPressed, isNull);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(milliseconds: 300));
    await settleSaves(t, nb);
    await t.runAsync(() async {
      nb.dispose();
      await deleteTestFolder(root);
    });
  });
  }
}
