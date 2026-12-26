// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Once the files of a delete are gone, the delete says so and offers Undo, whatever
// fails after it (found by seed 2365 of hung_save_model_test: the default folder went
// away while a binder's only page was deleted). A delete that fails before that puts
// everything back. A move never loses what it has to tell either.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';

import 'support/trouble_world.dart';

void main() {
  late TroubleWorld w;
  late Notebook nb;
  late Directory binder, away;
  late String page, other;

  setUp(() async {
    w = TroubleWorld();
    await w.init();
    binder = Directory('${w.root.path}/binder')..createSync();
    away = Directory('${w.root.path}/away');
    nb = w.make();
    await nb.load();
    other = nb.currentId!;
    await nb.addBinder(binder.path);
    page = await nb.createPage(binderPath: binder.path);
    await nb.flush();
  });

  tearDown(() async {
    Notebook.forceCopyMoveForTest = false;
    nb.syncHook = null;
    await w.dispose();
  });

  Directory assets(String id, [Directory? dir]) => Directory('${(dir ?? binder).path}/$id.assets');
  File attach(String id) => File('${assets(id).path}/files/a.txt')
    ..createSync(recursive: true)
    ..writeAsStringSync('attachment of $id');
  String read(String id, [Directory? dir]) => w.pageFile(id, dir ?? binder).readAsStringSync();

  // [then] runs once, at [point] of a path that has [part] in it.
  void at(String point, FutureOr<void> Function() then, {String part = ''}) {
    var ran = false;
    nb.syncHook = (p, path) async {
      if (ran || p != point || !path.contains(part)) return;
      ran = true;
      await then();
    };
  }

  // Deletes [ids] by its first; what the delete must leave, and Undo bring back.
  Future<void> deletedAndBack(List<String> ids, {void Function()? before}) async {
    final was = {for (final id in ids) id: read(id)};
    final d = await nb.delete(ids.first);
    expect({for (final p in d.pages) p.id}, ids.toSet());
    expect(nb.isPendingDelete(d), isTrue);
    for (final id in ids) {
      expect(w.pageFile(id, binder).existsSync(), isFalse);
      expect(assets(id).existsSync(), isFalse);
    }
    nb.syncHook = null;
    before?.call();
    await nb.undoDelete(d);
    expect({for (final id in ids) id: read(id)}, was);
    for (final id in ids) {
      expect(File('${assets(id).path}/files/a.txt').readAsStringSync(), 'attachment of $id');
    }
  }

  test('the default folder goes away while a page of a binder is deleted: Undo is offered', () async {
    attach(page);
    at('delete-before-unlink', () => w.pages.renameSync(away.path));
    await deletedAndBack([page]);
  });

  test('the same with subpages, each with attachments', () async {
    final children = [for (var i = 0; i < 2; i++) await nb.createPage(parentId: page)];
    await nb.flush();
    [page, ...children].forEach(attach);
    at('delete-before-unlink', () => w.pages.renameSync(away.path));
    await deletedAndBack([page, ...children]);
  });

  for (final (name, error) in [
    ('a file error', accessDenied('x')),
    ('a message', const NotebookException('That binder is not available.')),
    ('any other error', StateError('x')),
  ]) {
    test('the next page fails to open with $name: Undo is offered', () async {
      attach(page);
      at('open-read', () => throw error, part: other);
      await deletedAndBack([page]);
    });
  }

  test('the next page never opens: Undo is offered', () async {
    attach(page);
    final gate = Completer<void>();
    addTearDown(gate.complete);
    at('open-read', () => gate.future, part: other);
    final d = await nb.delete(page).timeout(const Duration(seconds: 20));
    expect((nb.isPendingDelete(d), nb.currentId, w.pageFile(page, binder).existsSync()), (true, null, false));
  });

  test('the page\'s own folder goes away before the file is deleted: nothing is deleted, and it says so', () async {
    final was = read(other, w.pages);
    at('delete-before-unlink', () => w.pages.renameSync(away.path));
    await expectLater(
      nb.delete(other),
      throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('nothing was deleted'))),
    );
    nb.syncHook = null;
    away.renameSync(w.pages.path);
    await nb.checkFolders();
    expect(read(other, w.pages), was);
    expect([for (final p in nb.tree.roots) p.id], [other]);
    await nb.open(other);
    expect(nb.currentId, other);
  });

  test('a step fails while the attachments are set aside: nothing is deleted, and they are back', () async {
    final child = await nb.createPage(parentId: page);
    await nb.flush();
    [page, child].forEach(attach);
    at('move-dir-before-lock', () => throw const NotebookException('That binder is not available.'), part: child);
    await expectLater(nb.delete(page), throwsA(isA<NotebookException>()));
    for (final id in [page, child]) {
      expect(w.pageFile(id, binder).existsSync(), isTrue);
      expect(File('${assets(id).path}/files/a.txt').existsSync(), isTrue, reason: 'attachments of $id');
    }
  });

  group('a move by copy still offers to delete the original', () {
    setUp(() async {
      Notebook.forceCopyMoveForTest = true;
      await nb.open(page);
    });
    final offered = throwsA(isA<OriginalsKeptException>().having((e) => e.move.pending, 'pending', 1));

    test('when the page can not be opened at its new place', () async {
      at('open-read', () => throw accessDenied('x'), part: page);
      await expectLater(nb.moveToLocation(page), offered);
      expect(w.pageFile(page).existsSync(), isTrue);
    });

    test('when the page never opens there', () async {
      final gate = Completer<void>();
      addTearDown(gate.complete);
      at('open-read', () => gate.future, part: page);
      await expectLater(nb.moveToLocation(page).timeout(const Duration(seconds: 20)), offered);
    });
  });

  test('a move that leaves a file behind and can not place the page says both', () async {
    attach(page);
    // The name is taken at the target, and the page there can't be renumbered.
    File('${assets(page, w.pages).path}/files/a.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('another');
    w.pageFile(other).writeAsStringSync('not a page');
    await expectLater(
      nb.moveToLocation(page, index: 0),
      throwsA(
        isA<NotebookException>().having(
          (e) => e.message,
          'message',
          allOf(contains('stayed in'), contains('could not be put at that position'), isNot(contains('null'))),
        ),
      ),
    );
    expect(w.pageFile(page).existsSync(), isTrue);
  });
}
