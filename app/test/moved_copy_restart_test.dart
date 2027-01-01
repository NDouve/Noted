// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';
import 'support/notebook_folder.dart';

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
}
