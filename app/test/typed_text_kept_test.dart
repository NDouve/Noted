// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What is typed while the open page closes, locks or is shown from another
// file is on disk or in recovery afterwards.

import 'dart:io';

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart' show TroubleKind;
import 'package:noted_box_note/noted_box_note.dart' show NoteData;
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
      File('${top.path}/binders.json').writeAsStringSync('{"binders":["${folder.path}"]}');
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
      expect([for (final n in [id, 'other']) boxCount(readPage(at(n).readAsStringSync()))], contains(1));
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
