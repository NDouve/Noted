// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A page or a binder that is in another place than before: its kept edits are
// found there, and no version of a page is hidden.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/same_path.dart';
import 'support/user_move.dart';

void main() {
  late Directory root, pages, rec;
  final asked = <(UserQuestion, String)>[];
  var answer = true;

  setUp(() async {
    root = Directory((await Directory.systemTemp.createTemp('noted_moved')).resolveSymbolicLinksSync());
    pages = await Directory('${root.path}/pages').create();
    rec = Directory('${root.path}/recovery');
    asked.clear();
    answer = true;
  });
  tearDown(() async {
    Notebook.forceCopyMoveForTest = false;
    await deleteTestFolder(root);
  });

  Future<Notebook> start({Duration saveDelay = Duration.zero}) async {
    final nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: saveDelay,
      bindersFile: File('${root.path}/app/binders.json'),
      recoveryDirectory: rec,
      folderCheckInterval: Duration.zero,
    );
    nb.questioner = (q, title) async {
      asked.add((q, title));
      return answer;
    };
    await nb.load();
    await nb.discoverBinders();
    return nb;
  }

  int kept() => rec.existsSync() ? rec.listSync().where((e) => e.path.endsWith('.entry')).length : 0;
  int boxes(String folder, String id) => readPage(File('$folder/$id.canvas').readAsStringSync()).nodes.length;

  // A binder in [work] whose folder was renamed to [job] while its page had a box
  // that was not saved; the app is closed, and the box is in recovery.
  Future<String> renamed(String work, String job) async {
    final nb = await start(saveDelay: const Duration(hours: 1));
    Directory(work).createSync(recursive: true);
    await nb.addBinder(work);
    final p = await nb.createPage(binderPath: nb.binders.single.path);
    await nb.open(p);
    await nb.flush();
    nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    await userMove(Directory(work), job);
    await nb.flush();
    await nb.checkFolders();
    await nb.flush();
    nb.dispose();
    expect(kept(), 1);
    expect(boxes(job, p), 0);
    return p;
  }

  // The user removes the binder of the old folder and opens the new one.
  Future<Notebook> addedAgain(String job) async {
    final nb = await start();
    await nb.removeBinder(nb.binders.single.path);
    await nb.addBinder(job);
    await nb.flush();
    await nb.checkFolders();
    await nb.flush();
    await settleNotebooks(notebooks: [nb]); // recovery lets the entry go
    return nb;
  }

  group('a binder folder renamed outside Noted while a page had an unsaved box:', () {
    late String work, job;
    setUp(() {
      work = '${root.path}/app/binders/Work';
      // Not beside it, where Noted finds a renamed binder again by itself.
      job = '${root.path}/far/away/Job';
      Directory('${root.path}/far/away').createSync(recursive: true);
    });

    test('beside its old place it is found again, and the box is saved with nothing asked', () async {
      final p = await renamed(work, job);
      final beside = '${root.path}/app/binders/Job';
      Directory(job).renameSync(beside);
      final nb = await start();
      await nb.checkFolders();
      await nb.recoverNowForTest();
      await nb.flush();
      expect(nb.binders.single.path, isPath(beside));
      expect(boxes(beside, p), 1);
      expect((kept(), asked.length), (0, 0));
      nb.dispose();
    });

    test('removing it asks, Cancel keeps it; in the new folder the box is saved', () async {
      final p = await renamed(work, job);
      var nb = await start();
      answer = false;
      await expectLater(nb.removeBinder(nb.binders.single.path), throwsA(isA<LeaveCancelled>()));
      expect(asked, [(UserQuestion.removeWithKeptChanges, '1')]);
      expect(nb.binders, hasLength(1));
      nb.dispose();
      answer = true;
      nb = await addedAgain(job);
      expect(boxes(job, p), 1);
      expect(kept(), 0);
      nb.dispose();
    });

    test('another device changed the page there meanwhile: both are in it', () async {
      final p = await renamed(work, job);
      final file = File('$job/$p.canvas');
      final page = readPage(file.readAsStringSync());
      file.writeAsStringSync(writePage(page.withMeta(page.meta.withTitle('Theirs'))));
      final nb = await addedAgain(job);
      expect(boxes(job, p), 1);
      expect(readPage(file.readAsStringSync()).meta.title, 'Theirs');
      expect(kept(), 0);
      nb.dispose();
    });

    test('renamed to a place Noted does not look in: found by the binder id when it is opened', () async {
      final p = await renamed(work, job);
      final nb = await addedAgain(job);
      expect(boxes(job, p), 1);
      expect(kept(), 0);
      nb.dispose();
    });

    test('the same, with a restart before it is opened', () async {
      final p = await renamed(work, job);
      var nb = await start();
      await nb.removeBinder(nb.binders.single.path);
      nb.dispose();
      nb = await start();
      await nb.addBinder(job);
      await nb.flush();
      expect(boxes(job, p), 1);
      expect(kept(), 0);
      nb.dispose();
    });

    test('the same, kept by a version that didn\'t write whose edits they are: they stay kept, and that is said', () async {
      final p = await renamed(work, job);
      var nb = await start();
      await nb.removeBinder(nb.binders.single.path);
      nb.dispose();
      for (final f in rec.listSync().whereType<File>().where((f) => f.path.endsWith('.entry'))) {
        f.writeAsStringSync(jsonEncode((jsonDecode(f.readAsStringSync()) as Map)..remove('binder')));
      }
      nb = await start();
      await nb.addBinder(job);
      await nb.flush();
      expect(boxes(job, p), 0);
      expect(kept(), 1);
      final row = nb.recoveryDamaged.single;
      expect(row.reason, contains('the edits wait for the folder Work, which is not in the sidebar. If its folder is still there, add it again to save them there; if not, select this row to read them and save a copy elsewhere.'));
      expect(nb.canOpenKept(row.path), isTrue);
      nb.dispose();
    });

    test('its drive is taken out: a copy of the binder gets nothing', () async {
      final p = await renamed(work, job);
      final far = '${root.path}/farther';
      await userMove(Directory(job), far);
      await userDelete(Directory('${root.path}/app/binders'));
      final nb = await start();
      final made = Directory('${root.path}/app/binders');
      if (made.existsSync()) made.deleteSync();
      await nb.removeBinder(nb.binders.single.path);
      await nb.addBinder(far);
      await nb.flush();
      expect(boxes(far, p), 0);
      expect(kept(), 1);
      nb.dispose();
    });

    test('a copy of the binder while its folder is still there gets nothing', () async {
      final p = await renamed(work, job);
      // Sync put the old folder back as well.
      Directory(work).createSync();
      File('$job/$p.canvas').copySync('$work/$p.canvas');
      final far = '${root.path}/farther';
      await userMove(Directory(job), far);
      final nb = await start();
      await nb.removeBinder(nb.binders.single.path);
      await nb.addBinder(far);
      await nb.flush();
      expect(boxes(far, p), 0);
      expect(kept(), 1);
      nb.dispose();
    });
  });

  test('another binder put in the folder of a removed one gets none of its kept edits; the first one does, where it is now', () async {
    final work = '${root.path}/Work', far = '${root.path}/Far';
    final nb = await start();
    Directory(work).createSync();
    await nb.addBinder(work);
    final p = await nb.createPage(binderPath: nb.binders.single.path);
    await nb.flush();
    await nb.open(nb.tree.roots.first.id);
    final page = readPage(File('$work/$p.canvas').readAsStringSync());
    await nb.recoveryStoreForTest!.write(
      folder: nb.binders.single.path,
      page: page.withMeta(page.meta.withTitle('Typed in Work')),
      baseText: writePage(page),
      time: DateTime.utc(2026),
    );
    await nb.removeBinder(nb.binders.single.path);
    await userMove(Directory(work), far);
    // Noted makes no new binder where edits are kept, so this one came with its file.
    Directory(work).createSync();
    await expectLater(nb.addBinder(work), throwsA(isA<NotebookException>()));
    File('$work/$binderFileName').writeAsStringSync(Binder.create(title: 'New one', color: binderPalette.first).write());
    await nb.addBinder(work);
    await nb.recoverNowForTest();
    expect(File('$work/$p.canvas').existsSync(), isFalse, reason: 'the other binder got the page');
    expect(kept(), 1);
    final row = nb.recoveryDamaged.single;
    expect(row.reason, contains('the edits are for the binder Work, and its folder now holds another binder. If the binder Work is in another folder now, open that to save them there; if not, select this row to read them and save a copy elsewhere'));
    // They can be read, and stay so.
    await nb.openKept(row.path);
    await nb.recoverNowForTest();
    expect(nb.current!.page.meta.title, 'Typed in Work');
    expect(nb.current!.readOnly, isTrue);
    expect(nb.keptPlace, 'Work');
    expect(File('$work/$p.canvas').existsSync(), isFalse);
    // The first binder, opened where it is now, takes them.
    await nb.addBinder(far);
    await nb.recoverNowForTest();
    await nb.flush();
    expect(File('$far/$p.canvas').readAsStringSync(), contains('Typed in Work'));
    expect(File('$work/$p.canvas').existsSync(), isFalse);
    expect(kept(), 0);
    expect(nb.recoveryDamaged, isEmpty);
    nb.dispose();
  });

  test('nor when the other binder, with a page of the same id, is found again beside its folder', () async {
    final work = '${root.path}/Work', far = '${root.path}/far/Work', beside = '${root.path}/Beside';
    final nb = await start();
    Directory(work).createSync();
    await nb.addBinder(work);
    final p = await nb.createPage(binderPath: nb.binders.single.path);
    await nb.flush();
    await nb.open(nb.tree.roots.first.id);
    final page = readPage(File('$work/$p.canvas').readAsStringSync());
    await nb.recoveryStoreForTest!.write(
      folder: nb.binders.single.path,
      page: page.withMeta(page.meta.withTitle('Typed in Work')),
      baseText: writePage(page),
      time: DateTime.utc(2026),
    );
    await nb.removeBinder(nb.binders.single.path);
    Directory('${root.path}/far').createSync();
    Directory(work).renameSync(far);
    Directory(work).createSync();
    File('$work/$binderFileName').writeAsStringSync(Binder.create(title: 'New one', color: binderPalette.first).write());
    File('$far/$p.canvas').copySync('$work/$p.canvas');
    await nb.addBinder(work);
    Directory(work).renameSync(beside);
    await nb.checkFolders();
    await nb.recoverNowForTest();
    await nb.flush();
    expect(File('$beside/$p.canvas').readAsStringSync(), isNot(contains('Typed in Work')));
    expect(kept(), 1);
    nb.dispose();
  });

  // Places that hold a file of one page, listed in this order. What each row says,
  // the first place being shown, then the next.
  Future<void> named(List<(bool binder, String path)> places, List<List<String>> said) async {
    final nb = await start();
    final page = NotedPage.create(PageMeta.create(id: 'same', title: 'Same', order: 5));
    final at = <String>[];
    for (final (binder, path) in places) {
      final dir = Directory('${root.path}/$path')..createSync(recursive: true);
      File('${dir.path}/same.canvas').writeAsStringSync(writePage(page));
      binder ? await nb.addBinder(dir.path) : await nb.addStandaloneFolder(dir.path);
      at.add(dir.path);
    }
    List<UnreadablePage> rows() => [
      for (final path in at)
        for (final u in [...nb.unreadable, for (final b in nb.binders) ...b.unreadable])
          if (samePath(File(u.path).parent.path, path)) u,
    ];
    for (final (i, texts) in said.indexed) {
      if (i > 0) await nb.openOtherVersion(rows().firstWhere((u) => samePath(File(u.path).parent.path, at[i])));
      expect([for (final u in rows()) nb.otherVersion(u)?.text], texts);
    }
    await nb.flush();
    nb.dispose();
  }

  group('places with one name are told apart:', () {
    test('a binder and a page folder', () => named([(true, 'a/Work'), (false, 'b/Work')], [
      ['In the folder Work. The one in the binder Work is shown.'],
      ['In the binder Work. The one in the folder Work is shown.'],
    ]));
    test('page folders, by as much of the path as it takes', () => named([(false, 'a/x/Work'), (false, 'b/x/work'), (false, 'Other')], [
      ['In the folder work (b/x/work). The one in the folder Work (a/x/Work) is shown.', 'In Other. The one in the folder Work (a/x/Work) is shown.'],
      ['In the folder Work (a/x/Work). The one in the folder work (b/x/work) is shown.', 'In Other. The one in the folder work (b/x/work) is shown.'],
    ]));
    test('two binders and a page folder: no two rows say the same', () => named([(true, 'a/Work'), (true, 'b/Work'), (false, 'c/Work')], [
      [
        'In the binder Work (b/Work). The one in the binder Work (a/Work) is shown.',
        'In the folder Work. The one in the binder Work (a/Work) is shown.',
      ],
    ]));
    test('a page folder with the name of the default one', () => named([(false, 'a/Pages'), (true, 'b/Pages')], [
      ['In the binder Pages. The one in the folder Pages is shown.'],
    ]));
  });

  test('edits kept for a folder that comes back while another version is shown are saved when its own is shown', () async {
    final nb = await start();
    final page = NotedPage.create(PageMeta.create(id: 'same', title: 'Same', order: 5));
    for (final name in ['One', 'Two']) {
      Directory('${root.path}/$name').createSync();
      File('${root.path}/$name/same.canvas').writeAsStringSync(writePage(page));
      await nb.addStandaloneFolder('${root.path}/$name');
    }
    await nb.recoveryStoreForTest!.write(
      folder: '${root.path}/Two',
      page: page.withMeta(page.meta.withTitle('Typed in Two')),
      baseText: writePage(page),
      time: DateTime.utc(2026),
    );
    // Its folder is away, and comes back while the page of One is open.
    await userMove(Directory('${root.path}/Two'), '${root.path}/away');
    await nb.checkFolders();
    await nb.open('same');
    await userMove(Directory('${root.path}/away'), '${root.path}/Two');
    await nb.checkFolders();
    await nb.recoverNowForTest();
    expect(kept(), 1, reason: 'the page of One is shown');
    final row = nb.unreadable.singleWhere((u) => nb.otherVersion(u) != null);
    expect(await nb.openOtherVersion(row), 'Showing the version in Two until Noted closes.');
    await nb.flush();
    expect(File('${root.path}/Two/same.canvas').readAsStringSync(), contains('Typed in Two'));
    expect(File('${root.path}/One/same.canvas').readAsStringSync(), isNot(contains('Typed in Two')));
    expect(nb.current!.readOnly, isFalse);
    expect(kept(), 0);
    nb.dispose();
  });

  // Page A was moved to [dest] and changed there; [again] is what is in its old
  // place afterwards. After a restart both versions are shown.
  Future<void> bothShown(Directory dest, {required bool copies, required String suffix}) async {
    Notebook.forceCopyMoveForTest = copies;
    var nb = await start();
    final a = nb.currentId!;
    await nb.rename(a, 'old title');
    await nb.flush();
    final source = File('${pages.path}/$a.canvas'), old = source.readAsStringSync();
    await nb.addStandaloneFolder(dest.path);
    try {
      await nb.moveToFolder(a, dest.path);
    } on OriginalsKeptException catch (_) {}
    await nb.rename(a, 'typed after the move');
    await nb.flush();
    final first = File('${pages.path}/$a$suffix.canvas');
    if (!copies) first.writeAsStringSync(old);
    nb.dispose();
    final moved = File('${dest.path}/$a.canvas'), text = moved.readAsStringSync();
    expect(text, contains('typed after the move'));

    nb = await start();
    final row = nb.unreadable.firstWhere((u) => samePath(u.path, moved.path) || samePath(u.path, first.path));
    final other = nb.otherVersion(row);
    expect(other?.text, anyOf('In Elsewhere. The one in Pages is shown.', 'In Pages. The one in Elsewhere is shown.'));
    // The page that was moved is the one shown.
    expect(nb.pageTitleOf(a), 'typed after the move');
    await nb.openOtherVersion(row);
    await nb.flush();
    expect(nb.pageTitleOf(a), 'old title');
    // The other one is offered in turn, and neither file changed.
    expect(nb.unreadable.where((u) => samePath(u.path, moved.path)).map(nb.otherVersion), contains(isNotNull));
    expect(moved.readAsStringSync(), text);
    expect(first.readAsStringSync(), contains('old title'));
    nb.dispose();
  }

  for (final (name, copies, suffix) in [
    ('a move that copied, then an edit', true, ''),
    ('a move, then sync put the old file back', false, ''),
    ('a move, then sync put an old version back under another name', false, '-Laptop'),
  ]) {
    test('$name: after a restart both versions are shown', () async {
      await bothShown(Directory('${root.path}/Elsewhere')..createSync(), copies: copies, suffix: suffix);
    });
  }
}
