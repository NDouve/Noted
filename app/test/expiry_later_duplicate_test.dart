// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// B10, Codex R-1 (later arrival): the set-aside of a deleted page is kept when
// the page's duplicate is delivered and listed (or promoted) in another joined
// folder while the expiry is already between two files, not only when the
// record's expiry starts (design `2026-12-01-02-t6-promotion-delete-hold`).

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/user_move.dart';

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

void main() {
  final sep = Platform.pathSeparator;
  late Directory root;
  late Directory dir;
  late Directory rec;
  late Directory app;
  late ModuleRegistry modules;
  late List<Notebook> made;
  Future<void> Function(String, String)? hook;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_expdup');
    dir = await Directory('${root.path}${sep}pages').create();
    app = await Directory('${root.path}${sep}app').create();
    rec = Directory('${root.path}${sep}rec');
    modules = buildModules();
    made = [];
    hook = null;
  });

  tearDown(() async {
    hook = null;
    Notebook.forceCopyMoveForTest = false;
    for (final n in made) {
      if (!n.disposedForTest) n.dispose();
    }
    await deleteTestFolder(root);
  });

  Notebook launch() {
    final nb = Notebook(
      PageStore(Directory(dir.path)),
      modules,
      saveDelay: const Duration(hours: 1),
      leaveSaveLimit: const Duration(seconds: 5),
      recoveryDirectory: rec,
      bindersFile: File('${app.path}${sep}binders.json'),
      folderCheckInterval: Duration.zero,
    );
    nb.syncHook = (point, path) async => hook?.call(point, path);
    made.add(nb);
    return nb;
  }

  void addBox(Notebook n, String text) {
    final c = n.current!;
    final box = c.createBoxAt(const Bounds(10, 10, 0, 0));
    c.commit(
      box.id,
      modules.codecs.codecFor('noted.note')!.decode(doc(text), 1),
    );
  }

  String nameOf(String path) => path.split(RegExp(r'[\\/]')).last;

  Uint8List bytesOf(int n) =>
      Uint8List.fromList(List.generate(30, (i) => n * 7 + i));
  String hashName(int n) => attachmentFileName(contentHash(bytesOf(n)), 'bin');

  void giveAssets(String id, Directory at, {int files = 1}) {
    final d = Directory('${at.path}$sep${assetsFolderName(id)}')
      ..createSync(recursive: true);
    for (var i = 1; i <= files; i++) {
      File('${d.path}$sep${hashName(i)}').writeAsBytesSync(bytesOf(i));
    }
  }

  File asset(String id, Directory at, [int n = 1]) =>
      File('${at.path}$sep${assetsFolderName(id)}$sep${hashName(n)}');

  // Attachment files anywhere under the test root (the set-aside included).
  int copies(int n) => root
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => nameOf(f.path) == hashName(n))
      .length;

  Future<void> until(
    bool Function() ok, {
    int ms = 5000,
    String what = 'the condition',
  }) async {
    final end = DateTime.now().add(Duration(milliseconds: ms) * realIoScale);
    while (!ok()) {
      if (DateTime.now().isAfter(end)) fail('timed out waiting for $what');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  // P is a chosen file B (`chosen.canvas`) in the folder; returns P and P's text.
  Future<(Notebook, String, String)> world() async {
    final nb = launch();
    await nb.load();
    final p = nb.currentId!;
    addBox(nb, 'MARK_P');
    await nb.flush();
    final canonical = '${dir.path}$sep$p.canvas';
    final pText = File(canonical).readAsStringSync();
    final b = '${dir.path}${sep}chosen.canvas';
    await userMove(File(canonical), b);
    await nb.checkFile(canonical);
    await nb.checkFile(b);
    await nb.adoptUnlistedPageFile(b, p);
    await nb.createPage();
    await nb.flush();
    expect(nb.currentId, isNot(p));
    return (nb, p, pText);
  }

  test('a duplicate of P listed in another folder while the expiry is between files: nothing is unlinked, the set-aside stays, the page comes back with its attachments', () async {
    final (nb, p, pText) = await world();
    giveAssets(p, dir, files: 2);
    final x = await Directory('${root.path}${sep}x').create();
    await nb.addStandaloneFolder(x.path);
    final d = await nb.delete(p);
    final paused = Completer<void>();
    final gate = Completer<void>();
    hook = (point, path) async {
      if (point != 'expiry-file' || paused.isCompleted) return;
      paused.complete();
      await gate.future;
    };
    nb.discardDeleted(d);
    await paused.future.timeout(const Duration(seconds: 10));
    // The expiry has passed its start check and waits before the first file.
    final xa = '${x.path}${sep}fromsync.canvas';
    File(xa).writeAsStringSync(pText);
    await nb.checkFile(xa);
    expect(
      nb.unreadable.any((u) => u.reason == 'duplicate page id $p'),
      isTrue,
      reason: 'the duplicate is listed',
    );
    gate.complete();
    hook = null;
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(copies(1), 1, reason: 'attachment 1 is kept');
    expect(copies(2), 1, reason: 'attachment 2 is kept');
    for (var i = 0; i < 6; i++) {
      await nb.checkFolders();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(nb.tree[p], isNotNull, reason: 'the duplicate is promoted');
    await until(
      () => [x, dir].any((d) => asset(p, d).existsSync() && asset(p, d, 2).existsSync()),
      what: 'the attachments beside the promoted page',
    );
    final at = asset(p, x).existsSync() ? x : dir;
    expect(asset(p, at).readAsBytesSync(), bytesOf(1));
    expect(asset(p, at, 2).readAsBytesSync(), bytesOf(2));
  });

  test('a duplicate listed after the first file went: the loop stops, the second file is kept and comes back with the page', () async {
    final (nb, p, pText) = await world();
    giveAssets(p, dir, files: 2);
    final x = await Directory('${root.path}${sep}x').create();
    await nb.addStandaloneFolder(x.path);
    final d = await nb.delete(p);
    final paused = Completer<void>();
    final gate = Completer<void>();
    var n = 0;
    String? first;
    hook = (point, path) async {
      if (point != 'expiry-file') return;
      if (++n == 1) first = nameOf(path);
      if (n != 2) return;
      paused.complete();
      await gate.future;
    };
    nb.discardDeleted(d);
    await paused.future.timeout(const Duration(seconds: 10));
    // The first file is unlinked; the second is about to be.
    final xa = '${x.path}${sep}fromsync.canvas';
    File(xa).writeAsStringSync(pText);
    await nb.checkFile(xa);
    expect(
      nb.unreadable.any((u) => u.reason == 'duplicate page id $p'),
      isTrue,
      reason: 'the duplicate is listed',
    );
    gate.complete();
    hook = null;
    await Future<void>.delayed(const Duration(milliseconds: 600));
    // The listing order is the folder's: which file went first is read from the hook.
    final goneN = first == hashName(1) ? 1 : 2;
    final keptN = 3 - goneN;
    expect(first, anyOf(hashName(1), hashName(2)));
    expect(copies(goneN), 0, reason: 'the first file went before the duplicate');
    expect(copies(keptN), 1, reason: 'the second file is kept');
    for (var i = 0; i < 6; i++) {
      await nb.checkFolders();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(nb.tree[p], isNotNull, reason: 'the duplicate is promoted');
    await until(
      () => asset(p, x, keptN).existsSync() || asset(p, dir, keptN).existsSync(),
      what: 'the kept attachment beside the promoted page',
    );
    final at = asset(p, x, keptN).existsSync() ? x : dir;
    expect(asset(p, at, keptN).readAsBytesSync(), bytesOf(keptN));
  });

  // 0216: waiting for a duplicate does not use up a kept run. The set-aside is in
  // place (kept by two earlier checks), so nothing but its record brings it back.
  test('a duplicate listed during the third attempt of a record kept twice: the record survives and the attachments are restored', () async {
    Notebook.forceCopyMoveForTest = true; // the set-aside is renamed beside the page
    final (nb, p, pText) = await world();
    giveAssets(p, dir, files: 2);
    final x = await Directory('${root.path}${sep}x').create();
    await nb.addStandaloneFolder(x.path);
    final damaged = '${dir.path}$sep$p-damaged.canvas';
    File(damaged).writeAsStringSync('{ not a page'); // may be the page: every run is kept
    final d = await nb.delete(p);
    // Waits until the record is pending again with [n] kept runs and none going.
    Future<void> keptRuns(int n) => until(() {
      final r = nb.asideRunsForTest(p);
      return r != null && !r.running && r.keptRuns == n;
    }, ms: 10000, what: '$n kept runs');
    nb.discardDeleted(d); // run 1
    await keptRuns(1);
    await nb.checkFile(damaged); // run 2
    await keptRuns(2);
    await userDelete(File(damaged)); // the obstruction is gone
    final paused = Completer<void>();
    final gate = Completer<void>();
    hook = (point, path) async {
      if (point != 'expiry-file' || paused.isCompleted) return;
      paused.complete();
      await gate.future;
    };
    await nb.checkFile(damaged); // run 3, paused before its first file
    await paused.future.timeout(const Duration(seconds: 10));
    final xa = '${x.path}${sep}fromsync.canvas';
    File(xa).writeAsStringSync(pText);
    await nb.checkFile(xa);
    expect(
      nb.unreadable.any((u) => u.reason == 'duplicate page id $p'),
      isTrue,
      reason: 'the duplicate is listed',
    );
    gate.complete();
    hook = null;
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(copies(1), 1, reason: 'attachment 1 is kept');
    expect(copies(2), 1, reason: 'attachment 2 is kept');
    for (var i = 0; i < 6; i++) {
      await nb.checkFolders();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(nb.tree[p], isNotNull, reason: 'the duplicate is promoted');
    await until(
      () => [x, dir].any((d) => asset(p, d).existsSync() && asset(p, d, 2).existsSync()),
      what: 'the attachments beside the promoted page',
    );
    final at = asset(p, x).existsSync() ? x : dir;
    expect(asset(p, at).readAsBytesSync(), bytesOf(1));
    expect(asset(p, at, 2).readAsBytesSync(), bytesOf(2));
  });
}
