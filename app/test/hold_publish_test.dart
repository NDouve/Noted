// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A conflict-copy merge into a closed page that is already waiting for the
// folder lock when a delete of the page starts must not publish (0143, 0216,
// run 2026-12-03 R-1): the hold is checked again inside the locked turn.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

const _doc = 'MARK_P_pre_delete';

Map<String, Object?> _body(String text) => {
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

void main() {
  final sep = Platform.pathSeparator;
  late Directory root;
  late Directory dir;
  late Directory app;
  late ModuleRegistry modules;
  late Notebook nb;
  Future<void> Function(String, String)? hook;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_holdpub');
    dir = await Directory('${root.path}${sep}pages').create();
    app = await Directory('${root.path}${sep}app').create();
    modules = buildModules();
    hook = null;
    nb = Notebook(
      PageStore(Directory(dir.path)),
      modules,
      saveDelay: const Duration(hours: 1),
      recoveryDirectory: Directory('${root.path}${sep}rec'),
      bindersFile: File('${app.path}${sep}binders.json'),
      folderCheckInterval: Duration.zero,
    );
    nb.syncHook = (point, path) async => hook?.call(point, path);
  });

  tearDown(() async {
    if (!nb.disposedForTest) nb.dispose();
    await deleteTestFolder(root);
  });

  NotedPage withBox(NotedPage base, String text, double y) {
    final codec = modules.codecs.codecFor('noted.note')!;
    final b = commitBox(
      createBox(codec, Bounds(10, y, 200, 40)),
      codec,
      codec.decode(_body(text), 1),
    );
    return base.insertNode(b);
  }

  test('a delete that starts while the copy merge waits for the folder lock: nothing is published, the copy stays; after the hold it is merged', () async {
    await nb.load();
    final p = nb.currentId!;
    final c0 = nb.current!;
    final box = c0.createBoxAt(const Bounds(10, 10, 0, 0));
    c0.commit(box.id, modules.codecs.codecFor('noted.note')!.decode(_body(_doc), 1));
    await nb.flush();
    final pText = File('${dir.path}$sep$p.canvas').readAsStringSync();
    await nb.createPage(); // another page stays open
    await nb.flush();

    // A: another file of P's id (not registered), and its conflict copy.
    final meta = readPage(pText).meta;
    final aText = writePage(withBox(NotedPage.create(meta), 'MARK_A', 100));
    final cText = writePage(withBox(NotedPage.create(meta), 'MARK_C', 200));
    final a = '${dir.path}${sep}dupB.canvas';
    final c = '${dir.path}${sep}dupB-HOST.canvas';
    File(a).writeAsStringSync(aText);
    File(c).writeAsStringSync(cText);

    final gate = Completer<void>();
    Future<void>? holding;
    Future<DeletedPages>? deleting;
    var fired = false;
    hook = (point, path) async {
      if (point != 'original-read' || fired) return;
      fired = true;
      hook = null;
      // The merge's own check passes right after this hook; then it queues for
      // the folder lock behind this job. The delete starts after that.
      holding = nb.folderLocks.run(Directory(dir.path), () => gate.future);
      Timer.run(() {
        deleting = nb.delete(p);
        () async {
          for (var i = 0; i < 200 && !nb.deleteHoldsForTest(p); i++) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          gate.complete();
        }();
      });
    };
    await nb.checkFile(c);
    await holding;
    final d = await deleting!;
    expect(fired, isTrue);
    expect(nb.deleteHoldsForTest(p), isTrue);

    expect(File(a).readAsStringSync(), aText, reason: 'A is byte-identical');
    expect(File(c).readAsStringSync(), cText, reason: 'the copy stays');
    expect(nb.tree[p], isNull, reason: 'P is deleted, A is not registered');

    // Let go of the delete: the copy is merged into A as the held route does.
    nb.discardDeleted(d);
    for (var i = 0; i < 6 && nb.tree[p] == null; i++) {
      await nb.checkFolders();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(nb.tree[p], isNotNull, reason: 'A listed as P');
    await nb.checkFolders();
    await nb.flush();
    expect(File(c).existsSync(), isFalse, reason: 'the copy is merged into A');
    final merged = File(a).readAsStringSync();
    expect(merged, contains('MARK_A'));
    expect(merged, contains('MARK_C'));
  });
}
