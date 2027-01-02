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
  late Directory root, pages, work;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_fb2');
    pages = await Directory('${root.path}/pages').create();
    work = await Directory('${root.path}/Work').create();
  });
  tearDown(() async => deleteTestFolder(root));

  for (final suffix in ['', '-Laptop']) {
    test('a late old version in the source folder does not replace a moved page (name $suffix)', () async {
      final locks = FolderLocks();
      Notebook make() => Notebook(PageStore(pages), buildModules(),
          saveDelay: Duration.zero, bindersFile: File('${root.path}/app/binders.json'), folderLocks: locks);
      var nb = make();
      await nb.load();
      final a = nb.currentId!;
      await nb.rename(a, 'old title');
      await nb.flush();
      final old = File('${pages.path}/$a.canvas').readAsStringSync();
      await nb.addBinder(work.path);
      await nb.moveToLocation(a, binderPath: work.path);
      await nb.rename(a, 'typed after the move');
      await nb.flush();
      // Sync brings the other device's version of the file back to the old folder.
      final late = File('${pages.path}/$a$suffix.canvas')..writeAsStringSync(old);
      await nb.checkFile(late.path);
      expect(nb.pageTitleOf(a), 'typed after the move', reason: 'in the running app');
      nb.dispose();

      nb = make();
      await nb.load();
      printOnFailure('binder ${nb.binderOfPage(a)}; folder ${nb.folderOfPage(a)}');
      expect(nb.pageTitleOf(a), 'typed after the move');
      nb.dispose();
    });
  }
}
