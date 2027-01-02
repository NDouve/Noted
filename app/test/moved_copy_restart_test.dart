// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';
import 'support/notebook_folder.dart';
import 'support/same_path.dart';
import 'support/user_move.dart';

void main() {
  late Directory root, pages, extra;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_fb');
    pages = await Directory('${root.path}/pages').create();
    extra = await Directory('${root.path}/Elsewhere').create();
    Notebook.forceCopyMoveForTest = true;
  });
  tearDown(() async {
    Notebook.forceCopyMoveForTest = false;
    await deleteTestFolder(root);
  });

  for (final binder in [false, true]) {
    test('edits after a copy-path move are shown after a restart (binder: $binder)', () async {
      final locks = FolderLocks();
      Notebook make() => Notebook(PageStore(pages), buildModules(),
          saveDelay: Duration.zero, bindersFile: File('${root.path}/app/binders.json'), folderLocks: locks);
      var nb = make();
      await nb.load();
      final a = nb.currentId!;
      await nb.rename(a, 'before the move');
      await nb.flush();
      Directory dest = extra;
      if (binder) {
        dest = Directory('${root.path}/Work')..createSync();
        await nb.addBinder(dest.path);
      } else {
        await nb.addStandaloneFolder(extra.path);
      }
      try {
        binder ? await nb.moveToLocation(a, binderPath: dest.path) : await nb.moveToFolder(a, dest.path);
      } on OriginalsKeptException catch (_) {}
      await nb.rename(a, 'typed after the move');
      await nb.flush();
      expect(File('${dest.path}/$a.canvas').readAsStringSync(), contains('typed after the move'));
      nb.dispose();

      nb = make();
      await nb.load();
      final title = nb.pageTitleOf(a);
      printOnFailure('binders: ${[for (final b in nb.binders) '${b.path} ${[for (final u in b.unreadable) u.reason]} tree ${b.tree.roots.length}']}');
      printOnFailure('shown in ${nb.folderOfPage(a)} binder ${nb.binderOfPage(a)}; unreadable ${[for (final u in nb.unreadable) '${u.path} ${u.reason}']}');
      expect(title, 'typed after the move');
      nb.dispose();
    });
  }

  // Each step moves the page, or renames the folder of the first binder.
  for (final (how, steps) in [
    ('moved twice', ['One', 'Two']),
    ('moved three times', ['One', 'Two', 'Three']),
    ('moved to a binder and back', ['One', 'pages']),
    ('moved to a binder, back, and there again', ['One', 'pages', 'One']),
    ('moved, and the binder folder renamed', ['One', 'rename']),
    ('moved twice, the binder folder renamed between', ['One', 'rename', 'Two']),
    ('moved twice, the binder folder renamed after', ['One', 'Two', 'rename']),
    ('moved, and the binder folder renamed while Noted is closed', ['One']),
  ]) {
    test('a page $how, its originals left behind, is shown from where it is after a restart', () async {
      final locks = FolderLocks();
      Notebook make() => Notebook(PageStore(pages), buildModules(),
          saveDelay: Duration.zero, bindersFile: File('${root.path}/app/binders.json'), folderLocks: locks, folderCheckInterval: Duration.zero);
      var nb = make();
      await nb.load();
      final a = nb.currentId!;
      await nb.rename(a, 'typed 0');
      await nb.flush();
      var one = '${root.path}/One';
      for (final name in ['One', 'Two', 'Three']) {
        await nb.addBinder((Directory('${root.path}/$name')..createSync()).path);
      }
      var at = pages.path;
      var step = 0;
      for (final to in steps) {
        if (to == 'rename') {
          await userMove(Directory(one), '${root.path}/Renamed');
          await nb.checkFolders();
          if (at == one) at = '${root.path}/Renamed';
          one = '${root.path}/Renamed';
        } else {
          final left = File('${root.path}/$to/$a.canvas');
          if (left.existsSync()) {
            await userDelete(left);
            await nb.filesChanged({left.path});
          }
          try {
            await nb.moveToLocation(a, binderPath: to == 'pages' ? null : '${root.path}/$to');
          } on OriginalsKeptException catch (_) {}
          at = '${root.path}/$to';
        }
        await nb.rename(a, 'typed ${++step}');
        await nb.flush();
        expect(File('$at/$a.canvas').readAsStringSync(), contains('typed $step'), reason: 'set-up');
      }
      // One that is open stays as it is until the next start.
      if (how.endsWith('while Noted is closed')) await nb.open(await nb.createPage());
      await nb.flush();
      nb.dispose();
      if (how.endsWith('while Noted is closed')) {
        await userMove(Directory(one), at = '${root.path}/Renamed');
      }

      nb = make();
      await nb.load();
      await nb.checkFolders();
      expect(nb.pageTitleOf(a), 'typed $step');
      expect(nb.folderOfPage(a), isPath(at));
      nb.dispose();
    });
  }
}
