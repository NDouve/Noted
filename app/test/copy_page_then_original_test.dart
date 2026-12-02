// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Seed 38 of the iCloud reload-equivalence harness (CI run 46839234470, Linux):
// a page whose own file is missing at a scan is shown from a file named as a
// conflict copy of it; then the original arrives. A live notebook must end as a
// reload does: the original is the page, and the copies are merged into it.
//
// Pinned: the harness reaches this state through a kill at the publish of a
// page's replace (the page file is aside, the copies are alone), then a sync
// daemon writing the original again. Whether the kill falls in that replace
// depends on timing, which is why only Linux CI hit it.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

Map<String, Object?> _doc(String text) => {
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
  late Directory root;
  late Directory dir;
  late Directory rec;
  late ModuleRegistry modules;
  final sep = Platform.pathSeparator;
  final made = <Notebook>[];

  Notebook launch() {
    final nb = Notebook(
      PageStore(dir),
      modules,
      saveDelay: const Duration(hours: 1),
      recoveryDirectory: rec,
      backoffFirst: const Duration(hours: 1),
      folderCheckInterval: Duration.zero,
      copyRetireAfter: const Duration(hours: 1),
      leaveSaveLimit: const Duration(seconds: 5),
    );
    made.add(nb);
    return nb;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_cpo');
    dir = await Directory('${root.path}${sep}pages').create();
    rec = Directory('${root.path}${sep}rec');
    modules = buildModules();
  });

  tearDown(() async {
    for (final n in made) {
      n.dispose();
    }
    made.clear();
    await deleteTestFolder(root);
  });

  BoxRecord box(String text, double y) {
    final codec = modules.codecs.codecFor('noted.note')!;
    return commitBox(
      createBox(codec, Bounds(10, y, 200, 40)),
      codec,
      codec.decode(_doc(text), 1),
    );
  }

  String pathOf(String name) => '${dir.path}$sep$name';
  NotedPage read(String name) =>
      readPage(File(pathOf(name)).readAsStringSync());

  // The page's boxes, as a fresh notebook (a reload) shows them.
  Future<Set<String>> reloaded(String id) async {
    final nb = launch();
    await nb.load();
    await nb.open(id);
    final ids = {
      for (final n in nb.current!.page.nodes)
        if (n is BoxRecord) n.id,
    };
    nb.dispose();
    return ids;
  }

  for (final open in [false, true]) {
    test('[seed 38 repro: fails until fixed] the page is shown from a copy, then its original arrives: it is merged '
        '(${open ? 'the page is open' : 'the page is closed'})', () async {
      // A page with one box; a second page, so the first can be closed.
      final first = launch();
      await first.load();
      final id = first.currentId!;
      await first.createPage();
      await first.flush();
      final base = read('$id.canvas');
      final inCopy = box('only in the icloud copy', 100);
      final inOriginal = box('only in the original', 200);
      final inRecovered = box('only in the recovered copy', 300);
      first.dispose();
      // The state a crash in the page's replace leaves: no file of its own
      // name, and its copies.
      File(pathOf('$id.canvas')).deleteSync();
      File(pathOf('$id-icloud-c0ffee01.canvas'))
          .writeAsStringSync(writePage(base.insertNode(inCopy)));
      File(pathOf('$id-recovered-c0ffee02.canvas'))
          .writeAsStringSync(writePage(base.insertNode(inRecovered)));

      final nb = launch();
      await nb.load();
      if (open) await nb.open(id);
      await nb.flush();
      // The sync client brings the original back, edited elsewhere.
      File(pathOf('$id.canvas'))
          .writeAsStringSync(writePage(base.insertNode(inOriginal)));
      await nb.checkFile(pathOf('$id.canvas'));
      await nb.checkFolders();
      await nb.checkFolders();
      await nb.flush();

      final rows = [
        for (final u in nb.unreadable) '${u.path.split(sep).last}: ${u.reason}',
      ];
      await nb.open(id);
      final live = {
        for (final n in nb.current!.page.nodes)
          if (n is BoxRecord) n.id,
      };
      final files = [for (final e in dir.listSync()) e.path.split(sep).last]
        ..sort();
      final inFile = {
        for (final f in files)
          if (f.endsWith('.canvas'))
            f: [
              for (final n in read(f).nodes)
                if (n is BoxRecord)
                  n.id == inCopy.id
                      ? 'copy'
                      : n.id == inOriginal.id
                      ? 'orig'
                      : n.id == inRecovered.id
                      ? 'recovered'
                      : 'base',
            ],
      };
      nb.dispose();
      final after = await reloaded(id);
      // Nothing is lost either way (every box is in some file); the live
      // notebook must also end as a reload does.
      final problems = [
        if (rows.any((r) => r.contains('duplicate'))) 'rows: $rows',
        if (live.length != after.length || !live.containsAll(after))
          'live ${live.length} boxes, reload ${after.length}',
      ];
      expect(problems, isEmpty, reason: 'files: $inFile');
    });
  }
}
