// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What is typed while the open page closes, locks or is shown from another
// file is on disk or in recovery afterwards.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart' show TroubleKind;
import 'package:noted_box_note/noted_box_note.dart' show NoteData;
import 'package:noted_canvas/noted_canvas.dart' show CanvasController;
import 'package:noted_core/noted_core.dart';

import 'support/icloud_world.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';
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

VoidCallback addBox(CanvasController c, double x) =>
    () => c.createBoxAt(Bounds(x, 300, 0, 0));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the open page is shown from another file and its own file name reappears', () {
    late Directory top, folder;
    late Notebook nb;
    const id = 'aaaaaaaaaaaaaaaa';
    File at(String name) => File('${folder.path}/$name.canvas');

    Future<void> open({required bool pullOnly}) async {
      top = await Directory.systemTemp.createTemp('noted_draft_other_file');
      folder = Directory('${top.path}/Work')..createSync();
      final page = NotedPage.create(PageMeta.create(id: id, title: 'P', order: 0));
      File('${folder.path}/$binderFileName').writeAsStringSync(Binder.create(title: 'Work', color: binderPalette.first).write());
      at('other').writeAsStringSync(writePage(page));
      File('${top.path}/binders.json').writeAsStringSync(jsonEncode({'binders': [folder.path]}));
      nb = Notebook(
        PageStore(Directory('${top.path}/pages')..createSync()),
        buildModules(),
        saveDelay: const Duration(minutes: 10),
        bindersFile: File('${top.path}/binders.json'),
        recoveryDirectory: Directory('${top.path}/recovery'),
        readOnlyRoots: pullOnly ? [folder.path] : const [],
      );
      addTearDown(() async {
        nb.dispose();
        await deleteTestFolder(top);
      });
      await nb.load();
      await nb.open(id);
      expect(nb.currentId, id);
    }

    test('in a folder that is written: the draft is saved', () async {
      await open(pullOnly: false);
      final c = nb.current!;
      openDraft(c, addBox(c, 300));
      at(id).writeAsStringSync(at('other').readAsStringSync());
      await nb.checkFile(at(id).path);
      expect(nb.current!.readOnly, isFalse);
      await nb.createPage();
      // In the file the page is shown from; the one that appeared is not touched.
      expect(nb.pageFileForTest(id), isPath(at('other').path));
      expect({for (final n in ['other', id]) n: boxCount(readPage(at(n).readAsStringSync()))}, {'other': 1, id: 0});
    });

    test('in a pull-only folder: closed and opened again, and never editable', () async {
      await open(pullOnly: true);
      final c = nb.current!;
      final readOnly = <bool>[c.readOnly];
      nb.addListener(() => readOnly.add(nb.current?.readOnly ?? true));
      at(id).writeAsStringSync(at('other').readAsStringSync());
      await nb.checkFile(at(id).path);
      expect(identical(nb.current, c), isFalse, reason: 'opened again');
      expect(readOnly, everyElement(isTrue));
    });
  });

  group('an iCloud folder that is checked again (chosen again) while its page is open', () {
    late IcloudWorld w;
    late Notebook nb;
    late String page;
    late Completer<void> gate;
    late Future<void> held, picking;
    late File file;

    // The page is open, with or without a draft, and its folder's self-test waits
    // at the gate.
    Future<void> start({bool draft = true}) async {
      w = IcloudWorld();
      await w.init();
      final f = w.make();
      nb = w.notebook(f, pages: Directory('${w.root.path}/pages')..createSync());
      await nb.load();
      await nb.cloudAccessIdle; // it drops the access to a folder no binder is in yet
      await f.pick(pickDirectory: () async => w.drive.path);
      final s = await nb.addBinder((Directory('${w.drive.path}/Work')..createSync()).path);
      page = await nb.createPage(binderPath: s.path);
      await nb.flush();
      file = File('${s.path}/$page.canvas');
      expect(nb.current!.readOnly, isFalse);
      if (draft) openDraft(nb.current!, addBox(nb.current!, 300));
      gate = Completer<void>();
      held = w.locks.run(w.drive, () => gate.future);
      picking = f.pick(pickDirectory: () async => w.drive.path);
      await waitFor(() => !f.accessLost(w.drive.path) && nb.isReadOnlyPage(page), what: 'the folder to be locked');
    }

    tearDown(() async {
      if (!gate.isCompleted) gate.complete();
      await held;
      await picking;
      await w.dispose();
    });

    List<int> kept() => [
      for (final e in nb.recoveryStoreForTest!.indexEntries)
        if (e.pageId == page) boxCount(e.page),
    ];

    Future<void> pass() async {
      gate.complete();
      await held;
      await picking;
      expect(nb.isReadOnlyPage(page), isFalse);
    }

    // What the page's file holds once a new run, in which the folder needs no
    // check, has loaded.
    Future<int> afterRestart() async {
      final pages = Directory('${w.root.path}/pages');
      w.notebooks.remove(nb);
      nb.dispose();
      gate.complete();
      await held;
      await picking;
      final again = Notebook(
        PageStore(pages),
        buildModules(),
        bindersFile: File('${w.root.path}/app/binders.json'),
        recoveryDirectory: Directory('${w.root.path}/app/recovery'),
      );
      w.notebooks.add(again);
      await again.load();
      return boxCount(readPage(file.readAsStringSync()));
    }

    test('the page takes no typing meanwhile, and is editable once the check passed', () async {
      await start(draft: false);
      final c = nb.current!;
      expect(c.readOnly, isTrue);
      expect(addBox(c, 300), throwsStateError);
      await pass();
      expect(c.readOnly, isFalse);
      addBox(c, 300)();
      await nb.flush();
      expect(boxCount(readPage(file.readAsStringSync())), 1);
    });

    test('a draft open as it begins, then left: it is in recovery, once, and lands at the next start', () async {
      await start();
      expect(boxCount(nb.current!.page), 1, reason: 'the draft was committed first');
      await nb.createPage();
      expect(kept(), [1]);
      expect(await afterRestart(), 1);
    });

    test('a draft open as it begins, and the app killed after the save: it lands at the next start', () async {
      await start();
      await nb.flush();
      expect(kept(), [1]);
      expect(await afterRestart(), 1);
    });

    test('a draft open as it begins: the autosave after the check lands it, and its entry goes', () async {
      await start();
      await nb.flush();
      await pass();
      await nb.flush(); // the autosave
      expect(boxCount(readPage(file.readAsStringSync())), 1);
      expect(kept(), isEmpty);
    });
  });

  test('typed while the edits of an unreadable page are kept: it is in recovery too', () async {
    final w = TroubleWorld();
    await w.init();
    addTearDown(w.dispose);
    final nb = w.make();
    await nb.load();
    await nb.flush();
    final c = nb.current!;
    openDraft(c, addBox(c, 300));
    final gate = Completer<void>();
    final held = nb.recoveryStoreForTest!.transaction((_) => gate.future);
    final file = w.pageFile(c.page.id)..writeAsStringSync('garbage');
    final checking = nb.checkFile(file.path);
    await realIoUntil(() => !c.hasOpenEditorCommits, 'the draft to be committed');
    addBox(c, 600)(); // typed in a note: in the page at once, never a draft
    gate.complete();
    await held;
    await checking;
    expect((c.readOnly, boxCount(c.page)), (true, 2));
    await nb.createPage();
    expect([for (final e in nb.recoveryStoreForTest!.indexEntries) boxCount(e.page)], [2]);
  });

  test('typed in a box in the frame after another device deleted it: it is on disk, flagged, after a restart', () async {
    final w = TroubleWorld();
    await w.init();
    addTearDown(w.dispose);
    final nb = w.make();
    await nb.load();
    addBox(nb.current!, 300)();
    final c = nb.current!;
    final id = (c.page.nodes.single as BoxRecord).id;
    NoteData note(String text) => NoteData({
      'document': {
        'type': 'page',
        'children': [
          {
            'type': 'paragraph',
            'data': {'delta': [{'insert': text}]},
          },
        ],
      },
    });
    c.commit(id, note('one'));
    await nb.flush();
    final file = w.pageFile(c.page.id);
    file.writeAsStringSync(writePage(readPage(file.readAsStringSync()).removeNode(id)));
    c.addListener(() {}); // as the canvas that shows the page does
    await nb.checkFile(file.path);
    expect(nb.current!.page.node(id), isNull);
    nb.current!.commit(id, note('one typed')); // no frame since
    await nb.flush();
    w.crash(nb);
    final again = w.make();
    await again.load();
    await again.open(c.page.id);
    final box = again.current!.page.node(id)! as BoxRecord;
    expect(box.data!.text, contains('one typed'));
    expect(box.conflicts.single.deleted, isTrue);
  });

  group('another notebook lists the folder while a save has the page file set aside:', () {
    late TroubleWorld w;
    late Notebook saving;
    late String id;

    setUp(() async {
      w = TroubleWorld();
      await w.init();
      saving = w.make();
      await saving.load();
      await saving.flush();
      id = saving.currentId!;
    });
    tearDown(() {
      debugAfterMoveAside = null;
      return w.dispose();
    });

    int onDisk() => boxCount(readPage(w.pageFile(id).readAsStringSync()));
    List<int> kept() => [for (final e in saving.recoveryStoreForTest!.indexEntries) boxCount(e.page)];

    for (final always in [false, true]) {
      test(always ? 'at every try' : 'once', () async {
        var listed = 0;
        debugAfterMoveAside = (target) async {
          if (!target.endsWith('$id.canvas') || (!always && listed > 0)) return;
          listed++;
          await PageStore(w.pages).scan(); // the sweep puts the file back
        };
        final c = saving.current!;
        addBox(c, 300)();
        await saving.flush();
        expect(listed, greaterThan(0));
        // The flush ends before the change is on disk; it is in recovery, and the
        // bar says so.
        expect((onDisk(), saving.trouble.kind), (0, TroubleKind.failing));
        expect(kept(), [1]);
        debugAfterMoveAside = null;
        await saving.retrySave();
        expect(onDisk(), 1);
      });
    }
  });
}
