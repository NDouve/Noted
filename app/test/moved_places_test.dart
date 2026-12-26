// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A page or a binder that is in another place than before: its kept edits are
// found there, and no version of a page is hidden.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/same_path.dart';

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
    Directory(work).renameSync(job);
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
    return nb;
  }

  group('a binder folder renamed outside Noted while a page had an unsaved box:', () {
    late String work, job;
    setUp(() {
      work = '${root.path}/app/binders/Work';
      job = '${root.path}/app/binders/Job';
    });

    test('removing it asks, Cancel keeps it; in the new folder the box is saved', () async {
      final p = await renamed(work, job);
      var nb = await start();
      expect(nb.binderMovedTo(nb.binders.single.path), [isPath(job)]);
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
      job = '${root.path}/far/away/Job';
      Directory('${root.path}/far/away').createSync(recursive: true);
      final p = await renamed(work, job);
      final nb = await addedAgain(job);
      expect(boxes(job, p), 1);
      expect(kept(), 0);
      nb.dispose();
    });

    test('the same, with a restart before it is opened: the edits stay kept, and that is said', () async {
      job = '${root.path}/far/away/Job';
      Directory('${root.path}/far/away').createSync(recursive: true);
      final p = await renamed(work, job);
      var nb = await start();
      await nb.removeBinder(nb.binders.single.path);
      nb.dispose();
      nb = await start();
      await nb.addBinder(job);
      await nb.flush();
      expect(boxes(job, p), 0);
      expect(kept(), 1);
      final row = nb.recoveryDamaged.single;
      expect(row.reason, contains('the edits wait for Work'));
      expect(nb.canOpenKept(row.path), isTrue);
      nb.dispose();
    });

    test('its drive is taken out: a copy of the binder gets nothing', () async {
      final p = await renamed(work, job);
      final far = '${root.path}/far';
      Directory(job).renameSync(far);
      Directory('${root.path}/app/binders').deleteSync();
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
      final far = '${root.path}/far';
      Directory(job).renameSync(far);
      final nb = await start();
      await nb.removeBinder(nb.binders.single.path);
      await nb.addBinder(far);
      await nb.flush();
      expect(boxes(far, p), 0);
      expect(kept(), 1);
      nb.dispose();
    });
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
    expect(other?.text, allOf(contains('Another version of this page, in '), contains('Elsewhere'), contains('Pages')));
    await nb.openOtherVersion(row);
    await nb.flush();
    expect(nb.pageTitleOf(a), 'typed after the move');
    // The other one is offered in turn, and neither file changed.
    expect(nb.unreadable.where((u) => samePath(u.path, first.path)).map(nb.otherVersion), contains(isNotNull));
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
