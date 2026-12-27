// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// B10 (run 2026-12-02-02, task 2a): what can it cost? While a delete of page P
// can still be undone, another file A holding P's id is registered or promoted
// as P. Page P has its own edit (MARK_P); A has its own content (MARK_A, a
// duplicate copy the user accepted); after Undo P gets another edit (MARK_POST).
// The app is then force-stopped (no prepareToExit) and a fresh notebook is
// launched on the same folder. Every marker must be somewhere the user can
// reach: a listed page, a listed duplicate, a conflict copy or recovery.
// Observed at 9d03964 (nothing lost in either set-up; the hold is not honoured):
// (i) A (<id>.canvas) was registered as P during the hold; Undo found A in
//     P's place and merged P into A box by box (message says so); the chosen
//     file B is gone; one file holds MARK_P + MARK_A (+ MARK_POST after the
//     post-Undo save); after restart P is listed from it.
// (ii) A (!dupA.canvas) was registered as P during the hold; Undo kept P beside
//     it as <id>-undo-*.canvas (not merged yet); the post-Undo edit was saved
//     into !dupA.canvas (A); after restart P is listed from the -undo- copy,
//     !dupA.canvas is a listed duplicate holding MARK_A + MARK_POST.
// Since scan ranks <id>.canvas first (design-review-3 R-2) the restart shows P
// from <id>.canvas in either set-up: from A in (i), from B in (ii); the test
// asserts that below.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/io_trace.dart';
import 'support/notebook_folder.dart';
import 'support/user_move.dart';

const markP = 'MARK_P_pre_delete';
const markA = 'MARK_A_duplicate_content';
const markPost = 'MARK_POST_after_undo';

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
  late ModuleRegistry modules;
  late Notebook nb;

  Notebook make({Directory? at}) => Notebook(
    PageStore(at ?? dir),
    modules,
    saveDelay: const Duration(hours: 1),
    recoveryDirectory: rec,
    folderCheckInterval: Duration.zero,
  );

  tearDown(() async {
    listOrderForTest = null;
    nb.dispose();
    await deleteTestFolder(root);
  });

  void addBox(Notebook n, String text) {
    final c = n.current!;
    final box = c.createBoxAt(const Bounds(10, 10, 0, 0));
    c.commit(
      box.id,
      modules.codecs.codecFor('noted.note')!.decode(doc(text), 1),
    );
  }

  // Every .canvas file under the folder (page files, duplicates, copies) with
  // the markers it holds.
  Map<String, List<String>> filesWithMarkers() {
    final out = <String, List<String>>{};
    for (final f in dir.listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.canvas')) continue;
      final text = f.readAsStringSync();
      final name = f.path.substring(dir.path.length + 1);
      out[name] = [
        for (final m in [markP, markA, markPost])
          if (text.contains(m)) m,
      ];
    }
    return out;
  }

  Future<List<String>> recoveryMarkers() async {
    final found = <String>[];
    for (final e in (await nb.pendingRecovery()).entries) {
      final text = writePage(e.page);
      for (final m in [markP, markA, markPost]) {
        if (text.contains(m)) found.add('$m@recovery(${e.pageId})');
      }
    }
    return found;
  }

  Set<String> allIds() {
    final out = <String>{};
    void walk(List<PageMeta> l) {
      for (final p in l) {
        out.add(p.id);
        walk(nb.tree.childrenOf(p.id));
      }
    }

    walk(nb.tree.roots);
    return out;
  }

  for (final chosen in [true, false]) {
    final label = chosen
        ? 'set-up (i): P at a chosen file, A at <id>.canvas'
        : 'set-up (ii): P at <id>.canvas, A another name';
    test('B10 cost, $label', () async {
      root = await Directory.systemTemp.createTemp('noted_b10');
      dir = await Directory('${root.path}${sep}pages').create();
      rec = Directory('${root.path}${sep}rec');
      modules = buildModules();
      nb = make();
      await nb.load();
      final p = nb.currentId!;
      addBox(nb, markP);
      await nb.flush();
      final canonical = '${dir.path}$sep$p.canvas';
      final pText = File(canonical).readAsStringSync();
      expect(pText, contains(markP));

      final String aPath;
      final String bPath;
      if (chosen) {
        bPath = '${dir.path}$sep!chosen.canvas';
        await userMove(File(canonical), bPath);
        await nb.checkFile(canonical);
        await nb.checkFile(bPath);
        await nb.adoptUnlistedPageFile(bPath, p);
        aPath = canonical;
      } else {
        bPath = canonical;
        aPath = '${dir.path}$sep!dupA.canvas';
      }
      final aPage = NotedPage.create(readPage(pText).meta);
      final aBox = modules.codecs.codecFor('noted.note')!;
      final ab = commitBox(
        createBox(aBox, const Bounds(10, 10, 200, 40)),
        aBox,
        aBox.decode(doc(markA), 1),
      );
      final aText = writePage(aPage.insertNode(ab));
      File(aPath).writeAsStringSync(aText);
      await nb.checkFile(aPath);
      expect(nb.tree[p], isNotNull, reason: 'P is listed from B');
      expect(
        nb.unreadable.map((u) => u.path),
        contains(aPath),
        reason: 'A is a listed duplicate',
      );

      await nb.createPage(); // another page stays open
      await nb.flush();
      expect(nb.currentId, isNot(p));

      final deleted = await nb.delete(p);
      expect(nb.isPendingDelete(deleted), isTrue);
      expect(File(bPath).existsSync(), isFalse);
      expect(nb.tree[p], isNull, reason: 'deleted: P is not listed');

      // The hold: drive whatever can promote or register A as P.
      await nb.checkFile(aPath);
      await nb.checkFolders();
      await nb.checkFolders();
      await nb.checkFile(aPath);
      final registeredDuringHold = nb.tree[p] != null;
      final aStillDuplicate = nb.unreadable.any((u) => u.path == aPath);
      // ignore: avoid_print
      print(
        'OBSERVED $label: A registered/promoted as P during the hold: $registeredDuringHold; A still a listed duplicate=$aStillDuplicate; '
        'A bytes unchanged=${File(aPath).readAsStringSync() == aText}; pending=${nb.isPendingDelete(deleted)}',
      );

      // B10 (fixed): the delete holds P's id, so A stays a listed duplicate and is
      // neither registered nor written.
      expect(
        registeredDuringHold,
        isFalse,
        reason: 'A is not registered as P during the hold',
      );
      expect(aStillDuplicate, isTrue);
      expect(
        File(aPath).readAsStringSync(),
        aText,
        reason: 'A is byte-identical',
      );

      Object? undoError;
      try {
        await nb.undoDelete(deleted);
      } on Object catch (e) {
        undoError = e;
      }
      await nb.checkFolders();
      final afterUndo = filesWithMarkers();
      // ignore: avoid_print
      print(
        'OBSERVED $label: undo error=$undoError; files after Undo: $afterUndo; B exists=${File(bPath).existsSync()}, '
        'tree[P]=${nb.tree[p] != null}',
      );
      expect(nb.tree[p], isNotNull, reason: 'Undo lists P');
      expect(
        File(aPath).readAsStringSync(),
        aText,
        reason: 'A is byte-identical after Undo',
      );
      expect(File(bPath).existsSync(), isTrue, reason: 'P is back at B');

      await nb.open(p);
      addBox(nb, markPost);
      await nb.flush();
      // The edit lands in P's own file, never in A.
      expect(
        File(bPath).readAsStringSync(),
        contains(markPost),
        reason: 'the post-Undo edit is saved in P at B',
      );
      expect(
        File(aPath).readAsStringSync(),
        aText,
        reason: 'A is byte-identical after the post-Undo save',
      );
      final beforeStop = filesWithMarkers();
      final recBefore = await recoveryMarkers();
      // ignore: avoid_print
      print(
        'OBSERVED $label: files after the post-Undo save: $beforeStop; recovery: $recBefore',
      );

      // Force-stop: dispose without prepareToExit, then launch fresh. The store is made in
      // the tracing zone, so its listings come in name order on every filesystem, and the
      // test names sort before the id, so only the `<id>.canvas` ranking decides.
      nb.dispose();
      listOrderForTest = 'sort';
      await IOOverrides.runWithIOOverrides(() {
        nb = make(at: Directory(dir.path));
        return nb.load();
      },
        TracingIoOverrides(),
      );
      final listed = <String, List<String>>{};
      for (final id in allIds()) {
        await nb.open(id);
        final text = writePage(nb.current!.page);
        listed['page $id${id == p ? ' (P)' : ''}'] = [
          for (final m in [markP, markA, markPost])
            if (text.contains(m)) m,
        ];
      }
      final afterFiles = filesWithMarkers();
      final dups = nb.unreadable
          .map((u) => '${u.path.substring(dir.path.length + 1)}: ${u.reason}')
          .toList();
      final recAfter = await recoveryMarkers();
      // ignore: avoid_print
      print(
        'OBSERVED $label: after restart listed pages: $listed; duplicates/unreadable: $dups; files: $afterFiles; recovery: $recAfter',
      );

      // After the restart P shows its edits, and A's content is not P.
      final pListed = listed['page $p (P)'] ?? const <String>[];
      // The scan ranks `<id>.canvas` first among files with one id, whatever the
      // listing order (design-review-3 R-2). Set-up (i): A is `<id>.canvas`, so a
      // restart (the choice of B is forgotten, 0137) shows P from A and lists B as
      // a duplicate; set-up (ii): B is `<id>.canvas`, so P shows from B and A is
      // the listed duplicate. Either way nothing is lost: B keeps P's edits.
      final bName = bPath.substring(dir.path.length + 1);
      final aName = aPath.substring(dir.path.length + 1);
      expect(
        filesWithMarkers()[bName],
        containsAll([markP, markPost]),
        reason: "P's edits are in B after a restart",
      );
      if (chosen) {
        expect(pListed, contains(markA), reason: 'A is <id>.canvas: shown as P');
        expect(
          dups.any((d) => d.startsWith(bName)),
          isTrue,
          reason: 'B is a listed duplicate when A is shown as P',
        );
      } else {
        expect(
          pListed,
          containsAll([markP, markPost]),
          reason: 'B is <id>.canvas: after a restart P shows the post-Undo edit',
        );
        expect(pListed, isNot(contains(markA)), reason: 'A is not P');
        expect(
          dups.any((d) => d.startsWith(aName)),
          isTrue,
          reason: 'A is a listed duplicate',
        );
      }
      for (final m in [markP, markA, markPost]) {
        final inListed = listed.values.any((v) => v.contains(m));
        final inFiles = afterFiles.values.any((v) => v.contains(m));
        final inRecovery = recAfter.any((r) => r.startsWith(m));
        // ignore: avoid_print
        print(
          'OBSERVED $label: $m listed=$inListed inAFile=$inFiles inRecovery=$inRecovery',
        );
        expect(
          inListed || inFiles || inRecovery,
          isTrue,
          reason: '$m is lost: in no listed page, file or recovery entry',
        );
      }
    });
  }
}
