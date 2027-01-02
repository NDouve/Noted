// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The file the user chose for a page that was moved is shown until Noted closes
// (0137, 0149), whatever binder comes back; and a page that is open while its
// binder's folder gets a new name.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/open_files.dart';
import 'package:noted_core/noted_core.dart';
import 'support/notebook_folder.dart';
import 'support/same_path.dart';
import 'support/user_move.dart';

void main() {
  late Directory root, pages;
  late Notebook nb;
  late String p;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_chosen');
    pages = await Directory('${root.path}/pages').create();
    await Directory('${root.path}/app/off/deep').create(recursive: true);
    Notebook.forceCopyMoveForTest = true;
  });
  tearDown(() async {
    Notebook.forceCopyMoveForTest = false;
    nb.dispose();
    await deleteTestFolder(root);
  });

  Future<void> start() async {
    nb = Notebook(PageStore(pages), buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/app/binders.json'),
        recoveryDirectory: Directory('${root.path}/recovery'),
        folderLocks: FolderLocks(),
        folderCheckInterval: Duration.zero);
    await nb.load();
  }

  File file(String folder) => File('${root.path}/$folder/$p.canvas');
  String folderOf(String path) => '${root.path}/$path';

  Future<void> away(String binder) async {
    await userMove(Directory(folderOf(binder)), folderOf('app/off/deep/$binder'));
    await nb.checkFolders();
    expect(nb.binders.singleWhere((b) => b.title == binder).available, isFalse, reason: 'set-up');
  }

  Future<void> back(String binder) async {
    await userMove(Directory(folderOf('app/off/deep/$binder')), folderOf(binder));
    await nb.checkFolders();
    expect(nb.binders.singleWhere((b) => b.title == binder).available, isTrue, reason: 'set-up');
  }

  // P, 'moved' in the binder To, whose original, 'original', stays in the binder From. Another page is open.
  Future<void> moved() async {
    await start();
    for (final name in ['From', 'To', 'Third']) {
      await nb.addBinder((Directory(folderOf(name))..createSync()).path);
    }
    p = await nb.createPage(binderPath: folderOf('From'));
    await nb.rename(p, 'original');
    await nb.flush();
    try {
      await nb.moveToLocation(p, binderPath: folderOf('To'));
    } on OriginalsKeptException catch (_) {}
    await nb.rename(p, 'moved');
    await nb.flush();
    expect(file('From').readAsStringSync(), contains('"original"'), reason: 'set-up');
    expect(file('To').readAsStringSync(), contains('"moved"'), reason: 'set-up');
    await nb.open(await nb.createPage(binderPath: folderOf('Third')));
  }

  UnreadablePage row(String folder) => [for (final b in nb.binders) ...b.unreadable].singleWhere((u) => samePath(u.path, file(folder).path));

  Future<void> leave() async => nb.open(await nb.createPage(binderPath: nb.binders.firstWhere((b) => b.available).path));

  // P opens from [folder], and the next edit goes there and nowhere else.
  Future<void> shownFrom(String folder, {required String title}) async {
    final other = folder == 'From' ? 'To' : 'From', before = file(other).readAsStringSync();
    expect(nb.folderOfPage(p), isPath(folderOf(folder)));
    await nb.open(p);
    expect(nb.current!.page.meta.title, title);
    await nb.rename(p, 'typed next');
    await nb.flush();
    expect(file(folder).readAsStringSync(), contains('typed next'));
    expect(file(other).readAsStringSync(), before);
  }

  for (final (how, choose) in [
    ('through its row', () => nb.openOtherVersion(row('From'))),
    ('by opening the file', () => openExistingFile(nb, file('From').path)),
  ]) {
    for (final binder in ['Third', 'From', 'To']) {
      test('the original chosen $how stays the page when the binder $binder comes back', () async {
        await moved();
        await choose();
        expect(nb.folderOfPage(p), isPath(folderOf('From')), reason: 'set-up');
        await leave();
        await away(binder);
        await back(binder);
        await shownFrom('From', title: 'original');
      });
    }
  }

  test('the original chosen stays the page when its binder folder gets a new name, and another binder comes back', () async {
    await moved();
    await nb.openOtherVersion(row('From'));
    await leave();
    await userMove(Directory(folderOf('From')), folderOf('Renamed'));
    await nb.checkFolders();
    expect(nb.folderOfPage(p), isPath(folderOf('Renamed')));
    await away('Third');
    await back('Third');
    expect(nb.folderOfPage(p), isPath(folderOf('Renamed')));
    await nb.open(p);
    await nb.rename(p, 'typed next');
    await nb.flush();
    expect(file('Renamed').readAsStringSync(), contains('typed next'));
    expect(file('To').readAsStringSync(), contains('"moved"'));
  });

  test('a file that is listed already and is opened is chosen too: the binder the page was moved to comes back', () async {
    await moved();
    await nb.flush();
    nb.dispose();
    await userMove(Directory(folderOf('To')), folderOf('app/off/deep/To'));
    await start();
    expect(nb.folderOfPage(p), isPath(folderOf('From')), reason: 'set-up');
    await openExistingFile(nb, file('From').path);
    await leave();
    await back('To');
    await shownFrom('From', title: 'original');
  });

  test('a file of a folder that its opening adds is chosen too', () async {
    await moved();
    await nb.removeBinder(folderOf('From'));
    await away('To');
    nb.dispose();
    await start();
    await openExistingFile(nb, file('From').path);
    expect(nb.folderOfPage(p), isPath(folderOf('From')), reason: 'set-up');
    await leave();
    await back('To');
    await shownFrom('From', title: 'original');
  });

  test('a page that is shown from the original only because the other was away is shown from that again', () async {
    await moved();
    await nb.flush();
    nb.dispose();
    await userMove(Directory(folderOf('To')), folderOf('app/off/deep/To'));
    await start();
    expect(nb.folderOfPage(p), isPath(folderOf('From')), reason: 'set-up');
    await nb.open(p);
    await leave();
    await back('To');
    await shownFrom('To', title: 'moved');
  });

  test('the choice ends when Noted closes', () async {
    await moved();
    await nb.openOtherVersion(row('From'));
    await leave();
    nb.dispose();
    await start();
    await shownFrom('To', title: 'moved');
  });

  for (final typed in [false, true]) {
    test('a page that is open while its binder\'s folder gets a new name (typed in meanwhile: $typed): nothing typed is lost, and the next start shows the right file', () async {
      await moved();
      await nb.open(p);
      await nb.rename(p, 'typed before');
      await nb.flush();
      await userMove(Directory(folderOf('To')), folderOf('Renamed'));
      if (typed) await nb.rename(p, 'typed while it was gone');
      await nb.checkFolders();
      if (nb.readOnlyReason == null) await nb.rename(p, 'typed after');
      await nb.flush();
      final last = nb.readOnlyReason == null ? 'typed after' : typed ? 'typed while it was gone' : 'typed before';
      nb.dispose();
      await start();
      await nb.checkFolders();
      await nb.recoverNowForTest();
      expect(nb.folderOfPage(p), isPath(folderOf('Renamed')));
      await nb.open(p);
      expect(nb.current!.page.meta.title, last);
    });
  }

  test('a page open from what its move left behind while the renamed folder is found: what is typed is kept there, and the next start shows the moved one and offers the other', () async {
    await start();
    p = nb.currentId!;
    await nb.rename(p, 'original');
    await nb.addBinder((Directory(folderOf('To'))..createSync()).path);
    await nb.flush();
    try {
      await nb.moveToLocation(p, binderPath: folderOf('To'));
    } on OriginalsKeptException catch (_) {}
    await nb.rename(p, 'moved');
    await nb.flush();
    nb.dispose();
    await userMove(Directory(folderOf('To')), folderOf('Renamed'));

    await start();
    await nb.open(p);
    expect(nb.current!.page.meta.title, 'original', reason: 'set-up: what is left is shown');
    await nb.rename(p, 'typed before it is found');
    await nb.checkFolders();
    expect(nb.binders.single.available, isTrue, reason: 'set-up');
    expect(nb.folderOfPage(p), isPath(pages.path), reason: 'set-up: an open page is not exchanged');
    expect(nb.readOnlyReason, isNull);
    await nb.rename(p, 'typed after it is found');
    await nb.flush();
    nb.dispose();

    await start();
    await nb.checkFolders();
    expect(nb.folderOfPage(p), isPath(folderOf('Renamed')));
    await nb.open(p);
    expect(nb.current!.page.meta.title, 'moved');
    await nb.openOtherVersion(nb.unreadable.singleWhere((u) => u.duplicateOf == p));
    expect(nb.current!.page.meta.title, 'typed after it is found');
    expect(nb.folderOfPage(p), isPath(pages.path));
  });
}
