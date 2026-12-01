// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Undo and redo after the open page changed from outside (run 2026-11-30-01,
// task 2): one scenario per route an outside change takes into the open
// page. Each ends with the outside version on screen and on disk, nothing of
// it undone, and the notice.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/busy_retry.dart';
import 'support/notebook_folder.dart';
import 'support/page_save.dart';

Map<String, Object?> doc(String text) => {
  'document': {
    'type': 'page',
    'children': [
      {
        'type': 'paragraph',
        'data': {
          'delta': [
            {'insert': text},
          ],
        },
      },
    ],
  },
};

const notUndone = 'Not undone: this was changed elsewhere since.';
const notRedone = 'Not redone: this was changed elsewhere since.';

void main() {
  final sep = Platform.pathSeparator;
  late Directory dir;
  late Directory recDir;
  late Notebook nb;
  late PageStore other; // "the other device"
  late ModuleRegistry modules;
  late List<String> notices;

  Future<void> start() async {
    dir = await Directory.systemTemp.createTemp('noted_undo_outside');
    recDir = Directory('${dir.path}-rec');
    modules = buildModules();
    nb = Notebook(
      PageStore(dir),
      modules,
      saveDelay: const Duration(hours: 1), // saves happen on flush()
      recoveryDirectory: recDir,
      copyRetireAfter: const Duration(hours: 1),
    );
    other = PageStore(dir);
    notices = [];
    nb.attachmentNotices.listen(notices.add);
    await nb.load();
    await other.scan();
  }

  tearDown(() async {
    nb.dispose();
    await deleteTestFolder(dir);
    if (recDir.existsSync()) {
      await busyRetry(() => recDir.delete(recursive: true));
    }
  });

  BoxRecord withText(BoxRecord b, String text) {
    final codec = modules.codecs.codecFor('noted.note')!;
    return commitBox(b, codec, codec.decode(doc(text), 1));
  }

  String pathOf(String id) => other.pathFor(id);
  List<int> bytes(NotedPage p) => utf8.encode(writePage(p));
  Future<void> pump() => Future<void>.delayed(const Duration(milliseconds: 20));

  String shown(String boxId) =>
      (nb.current!.page.node(boxId)! as BoxRecord).snapshotText;
  Future<String> saved(String id, String boxId) async =>
      ((await other.load(id)).node(boxId)! as BoxRecord).snapshotText;

  /// A box made on the open page and saved: its only step is the add.
  Future<BoxRecord> addedBox(String text) async {
    final c = nb.current!;
    final box = c.createBoxAt(const Bounds(10, 10, 0, 0));
    c.commit(
      box.id,
      modules.codecs.codecFor('noted.note')!.decode(doc(text), 1),
    );
    await nb.flush();
    return c.page.node(box.id)! as BoxRecord;
  }

  /// Undo is pressed: the box stays as the outside version, nothing is
  /// written for it, and the notice is shown.
  Future<void> expectUndoRefused(
    String id,
    BoxRecord box,
    String theirs,
  ) async {
    nb.current!.undo();
    await pump();
    expect(nb.current!.page.node(box.id), isNotNull, reason: 'the box is kept');
    expect(shown(box.id), theirs);
    expect(notices, [notUndone]);
    await nb.flush();
    expect(await saved(id, box.id), theirs);
  }

  group('the open page is changed by', () {
    test(
      'another editor of the file (_mergeOpen): Undo of Keep theirs, and Redo',
      () async {
        await start();
        final id = nb.currentId!;
        final c = nb.current!;
        final box = await addedBox('base');

        // Both sides edit the box: conflicted. Keep theirs is one undo step.
        final disk = await other.load(id);
        await other.save(
          disk.replaceNode(withText(disk.node(box.id)! as BoxRecord, 'theirs')),
        );
        c.commit(
          box.id,
          modules.codecs.codecFor('noted.note')!.decode(doc('mine'), 1),
        );
        await nb.checkFile(pathOf(id));
        expect((c.page.node(box.id)! as BoxRecord).isConflicted, isTrue);
        await nb.flush();
        c.resolveKeepTheirs(box.id);
        await nb.flush();
        expect(shown(box.id), 'theirs');

        // Another editor changes the box again.
        final disk2 = await other.load(id);
        await other.save(
          disk2.replaceNode(
            withText(disk2.node(box.id)! as BoxRecord, 'third'),
          ),
        );
        await nb.checkFile(pathOf(id));
        expect(shown(box.id), 'third');
        await expectUndoRefused(id, box, 'third');

        // The refused step is dropped; the add under it expects the same box,
        // which the merge also changed, so it is refused too.
        notices.clear();
        c.undo();
        await pump();
        expect(notices, [notUndone]);
        expect(shown(box.id), 'third');
      },
    );

    test('another editor of the file (_mergeOpen): Redo', () async {
      await start();
      final id = nb.currentId!;
      final c = nb.current!;
      final box = await addedBox('base');
      final disk = await other.load(id);
      await other.save(
        disk.replaceNode(withText(disk.node(box.id)! as BoxRecord, 'theirs')),
      );
      c.commit(
        box.id,
        modules.codecs.codecFor('noted.note')!.decode(doc('mine'), 1),
      );
      await nb.checkFile(pathOf(id));
      await nb.flush();
      c.resolveKeepTheirs(box.id);
      await nb.flush();
      c.undo(); // back to the conflicted box
      await nb.flush();
      expect((c.page.node(box.id)! as BoxRecord).isConflicted, isTrue);

      final disk2 = await other.load(id);
      final onDisk = disk2.node(box.id)! as BoxRecord;
      await other.save(
        disk2.replaceNode(withText(onDisk.withoutConflicts(), 'fourth')),
      );
      await nb.checkFile(pathOf(id));
      final before = shown(box.id);
      c.redo();
      await pump();
      expect(notices, [notRedone]);
      expect(shown(box.id), before, reason: 'nothing was redone');
      expect(c.page.node(box.id), isNotNull);
    });

    test('a box added here, edited by another device and merged: Undo is refused (_Added)', () async {
      await start();
      final id = nb.currentId!;
      final box = await addedBox('base');
      final disk = await other.load(id);
      await other.save(
        disk.replaceNode(withText(disk.node(box.id)! as BoxRecord, 'theirs')),
      );
      await nb.checkFile(pathOf(id));
      await expectUndoRefused(id, box, 'theirs');
    });

    test('an unrelated outside change leaves Undo working', () async {
      await start();
      final id = nb.currentId!;
      final box = await addedBox('base');
      final disk = await other.load(id);
      final codec = modules.codecs.codecFor('noted.note')!;
      await other.save(
        disk.insertNode(
          commitBox(
            createBox(codec, const Bounds(400, 10, 200, 40)),
            codec,
            codec.decode(doc('new'), 1),
          ),
        ),
      );
      await nb.checkFile(pathOf(id));
      nb.current!.undo();
      await pump();
      expect(nb.current!.page.node(box.id), isNull);
      expect(notices, isEmpty);
    });

    test('the remote merge (mergeRemote)', () async {
      await start();
      final id = nb.currentId!;
      final box = await addedBox('base');
      final base = await other.load(id);
      final remote = base.replaceNode(
        withText(base.node(box.id)! as BoxRecord, 'theirs'),
      );
      final r = await nb.mergeRemote(pathOf(id), bytes(base), bytes(remote));
      expect(r.outcome, RemoteMergeOutcome.merged, reason: '$r');
      await expectUndoRefused(id, box, 'theirs');
    });

    test('a conflict copy merged into the open page', () async {
      await start();
      final id = nb.currentId!;
      final box = await addedBox('base');
      final disk = await other.load(id);
      final copy = '${dir.path}$sep$id-DESKTOP-4QK2N8L.canvas';
      await busyRetry(
        () => File(copy).writeAsString(
          writePage(
            disk.replaceNode(
              withText(disk.node(box.id)! as BoxRecord, 'theirs'),
            ),
          ),
        ),
      );
      await nb.checkFile(copy);
      expect(shown(box.id), 'theirs');
      await expectUndoRefused(id, box, 'theirs');
    });

    test(
      'the original arriving for a page open from its own copy (the re-point)',
      () async {
        dir = await Directory.systemTemp.createTemp('noted_undo_outside');
        recDir = Directory('${dir.path}-rec');
        modules = buildModules();
        const id = 'p1';
        final codec = modules.codecs.codecFor('noted.note')!;
        final copy = '${dir.path}$sep$id-NOTED-MCP-0123456789abcdef.canvas';
        final original = '${dir.path}$sep$id.canvas';
        final baseBox = commitBox(
          createBox(codec, const Bounds(10, 10, 200, 40)),
          codec,
          codec.decode(doc('base'), 1),
        );
        File(copy).writeAsStringSync(
          writePage(
            NotedPage.create(PageMeta.create(id: id, title: 'Page', order: 0))
                .insertNode(baseBox),
          ),
        );
        nb = Notebook(
          PageStore(dir),
          modules,
          saveDelay: const Duration(hours: 1),
          recoveryDirectory: recDir,
          copyRetireAfter: const Duration(hours: 1),
        );
        notices = [];
        nb.attachmentNotices.listen(notices.add);
        other = PageStore(dir);
        await nb.load();
        if (nb.currentId != id) await nb.open(id);
        expect(nb.pageFileForTest(id), copy);

        // A box made here, saved to the copy; the original has it edited.
        final box = await addedBox('base');
        expect(nb.pageFileForTest(id), copy);
        final edited = readPage(File(copy).readAsStringSync());
        File(original).writeAsStringSync(
          writePage(
            edited.replaceNode(
              withText(edited.node(box.id)! as BoxRecord, 'theirs'),
            ),
          ),
        );
        await nb.checkFile(copy);
        expect(
          nb.pageFileForTest(id),
          original,
          reason: 'the page was re-pointed to the original',
        );
        expect(shown(box.id), 'theirs');
        nb.current!.undo();
        await pump();
        expect(shown(box.id), 'theirs');
        expect(notices, [notUndone]);
        await nb.flush();
        expect(
          ((readPage(File(original).readAsStringSync()).node(box.id)!)
                  as BoxRecord)
              .snapshotText,
          'theirs',
        );
      },
    );

    test(
      'a header written while the page was being opened (applyExternalMeta)',
      () async {
        await start();
        final id = nb.currentId!;
        await nb.createPage(); // [id] is closed
        await nb.flush();
        nb.syncHook = (point, path) async {
          if (point != 'closed-update-read') return;
          nb.syncHook = null;
          await nb.open(id); // from the file as it is before the write
          nb.current!.setBackground(PageBackground.dots); // an own step
        };
        await nb.setBackground(
          id,
          PageBackground.graph,
        ); // another route's header write
        expect(nb.currentId, id);
        expect(nb.current!.page.meta.background, PageBackground.graph);

        nb.current!.undo();
        await pump();
        expect(nb.current!.page.meta.background, PageBackground.graph);
        expect(notices, [notUndone]);
        await nb.flush();
        expect((await other.load(id)).meta.background, PageBackground.graph);
      },
    );
  });
}
