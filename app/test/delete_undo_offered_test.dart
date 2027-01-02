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
import 'package:noted/main.dart' show saveBeforeExit;
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';

import 'support/same_path.dart';
import 'support/trouble_world.dart';
import 'support/user_move.dart';

// A page folder whose drive stops answering whether it is there.
class _HungStore extends FailStore {
  _HungStore(super.directory);
  Completer<void>? hang;
  @override
  Directory get directory => hang == null ? super.directory : _HungFolder(super.directory, this);
}

class _HungFolder implements Directory {
  _HungFolder(this._real, this._store);
  final Directory _real;
  final _HungStore _store;
  @override
  String get path => _real.path;
  @override
  Directory get parent => _real.parent;
  @override
  bool existsSync() => throw StateError('the window would wait for the drive');
  @override
  Future<bool> exists() async {
    await _store.hang?.future;
    return _real.exists();
  }

  @override
  Object? noSuchMethod(Invocation invocation) => throw UnsupportedError('${invocation.memberName}');
}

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
      if (ran || p != point || !pathKey(path).contains(pathKey(part))) return;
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
    at('delete-before-unlink', () => userMove(w.pages, away.path));
    await deletedAndBack([page]);
  });

  test('the same with subpages, each with attachments', () async {
    final children = [for (var i = 0; i < 2; i++) await nb.createPage(parentId: page)];
    await nb.flush();
    [page, ...children].forEach(attach);
    at('delete-before-unlink', () => userMove(w.pages, away.path));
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
    at('delete-before-unlink', () => userMove(w.pages, away.path));
    await expectLater(
      nb.delete(other),
      throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('nothing was deleted'))),
    );
    nb.syncHook = null;
    await userMove(away, w.pages.path);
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

  // Undo that can't write now: it says so, and the delete stays for the next try.
  Future<void> refused(DeletedPages d, {String why = 'not available'}) async {
    await expectLater(
      nb.undoDelete(d),
      throwsA(isA<PagesNotRestoredException>().having((e) => e.message, 'message', allOf(contains(why), contains('Choose Undo')))),
    );
    expect((nb.isPendingDelete(d), nb.isHeldDelete(d)), (true, true));
  }

  group('the place goes away while Undo is offered: it says so, stays, and works once the place is back,', () {
    late Directory place;

    // [id] is deleted from [dir], which then goes away, and comes back.
    Future<void> run(String id, Directory dir, {required bool noticed}) async {
      place = dir;
      File('${assets(id, dir).path}/files/a.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('attachment of $id');
      final was = read(id, dir);
      final d = await nb.delete(id);
      await userMove(dir, away.path);
      if (noticed) await nb.checkFolders();
      await refused(d);
      await refused(d);
      expect(place.existsSync(), isFalse, reason: 'nothing is made in its place');
      await userMove(away, dir.path);
      await nb.checkFolders();
      await nb.undoDelete(d);
      expect(read(id, dir), was);
      expect(File('${assets(id, dir).path}/files/a.txt').readAsStringSync(), 'attachment of $id');
      expect(nb.isPendingDelete(d), isFalse);
      expect([for (final f in dir.listSync()) if (f.path.endsWith('.canvas') && f.path.contains(id)) f], hasLength(1));
    }

    for (final noticed in [true, false]) {
      final when = noticed ? 'after a folder check' : 'before any folder check';
      test('the default folder, $when', () => run(other, w.pages, noticed: noticed));
      test('a binder, $when', () => run(page, binder, noticed: noticed));
      test('another page folder, $when', () async {
        final id = await nb.createPage(folderPath: w.other.path);
        await nb.flush();
        await run(id, w.other, noticed: noticed);
      });
    }
  });

  test('several pages, and the place goes away after the first is back: the others stay, with their attachments', () async {
    final children = [for (var i = 0; i < 2; i++) await nb.createPage(parentId: page)];
    await nb.flush();
    final ids = [page, ...children]..forEach(attach);
    final was = {for (final id in ids) id: read(id)};
    final d = await nb.delete(page);
    var writes = 0;
    nb.syncHook = (p, path) async {
      if (p == 'new-before-publish' && ++writes == 2) await userMove(binder, away.path);
    };
    await expectLater(nb.undoDelete(d), throwsA(isA<PagesNotRestoredException>()));
    nb.syncHook = null;
    expect(nb.isHeldDelete(d), isTrue);
    await userMove(away, binder.path);
    await nb.checkFolders();
    await nb.undoDelete(d);
    expect({for (final id in ids) id: read(id)}, was);
    for (final id in ids) {
      expect(File('${assets(id).path}/files/a.txt').readAsStringSync(), 'attachment of $id');
    }
  });

  test('attachments that can not go back yet: the page is back, the others are, and they follow', () async {
    final child = await nb.createPage(parentId: page);
    await nb.flush();
    [page, child].forEach(attach);
    final d = await nb.delete(page);
    var refuse = true;
    nb.syncHook = (p, path) async {
      if (refuse && p == 'move-dir-before-lock' && pathKey(path).contains(pathKey(child))) throw accessDenied(path);
    };
    await expectLater(nb.undoDelete(d), throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('still saved in'))));
    expect((w.pageFile(page, binder).existsSync(), w.pageFile(child, binder).existsSync()), (true, true));
    expect((assets(page).existsSync(), assets(child).existsSync()), (true, false));
    refuse = false;
    await nb.checkFolders();
    expect(File('${assets(child).path}/files/a.txt').readAsStringSync(), 'attachment of $child');
  });

  for (final quit in [false, true]) {
    test('the drive hangs while Undo is offered: ${quit ? 'a quit keeps the page, too' : 'it says so in time, and works once it answers'}', () async {
      nb.syncHook = null;
      w.crash(nb);
      final store = w.stores[w.pages.path] = _HungStore(w.pages);
      // Long enough for a busy machine to answer in, once the drive does.
      nb = w.make(leaveLimit: const Duration(seconds: 4));
      await nb.load();
      final id = await nb.createPage();
      await nb.flush();
      final was = read(id, w.pages);
      final d = await nb.delete(id);
      final gate = store.hang = Completer<void>();
      await refused(d, why: "isn't responding"); // while the drive still hangs
      expect(gate.isCompleted, isFalse);
      if (quit) {
        nb.questioner = (q, title) async => fail('asked $q');
        expect(await saveBeforeExit(nb), isTrue);
      }
      store.hang = null;
      gate.complete();
      if (quit) {
        w.crash(nb);
        nb = w.make();
        await nb.load();
        await until(() => w.pageFile(id).existsSync(), what: 'the page to be written back');
      } else {
        await until(() => nb.inFlightForTest == null, what: 'the late answer');
        await nb.undoDelete(d);
      }
      expect(read(id, w.pages), was);
    });
  }

  test('the binder is removed from Noted while Undo is offered: it says so, and works once it is added again', () async {
    attach(page);
    final was = read(page);
    final d = await nb.delete(page);
    await nb.removeBinder(binder.path);
    await refused(d);
    await nb.addBinder(binder.path);
    await nb.undoDelete(d);
    expect((read(page), File('${assets(page).path}/files/a.txt').existsSync()), (was, true));
  });

  test('another binder takes the folder while Undo is offered: the page is never put into it', () async {
    final d = await nb.delete(page);
    await userMove(binder, away.path);
    await nb.checkFolders();
    final was = File('${away.path}/$binderFileName').readAsStringSync();
    File('${binder.path}/$binderFileName')
      ..createSync(recursive: true)
      ..writeAsStringSync(was.replaceAll(Binder.parse(was).id, 'anotherbinder'));
    await nb.checkFolders();
    await nb.useThisBinder(binder.path);
    expect(nb.binders.single.available, isTrue);
    await refused(d, why: 'another binder');
    final asked = <UserQuestion>[];
    nb.questioner = (q, title) async {
      asked.add(q);
      return false;
    };
    expect(await saveBeforeExit(nb), isFalse);
    expect(asked, [UserQuestion.leaveAndLose]);
    expect([for (final f in binder.listSync()) if (f.path.contains(page)) f], isEmpty);
  });

  group('quitting after an Undo that could not write the page back', () {
    late DeletedPages d;
    late String was;
    late List<UserQuestion> asked;

    Future<void> failedUndo() async {
      attach(page);
      was = read(page);
      d = await nb.delete(page);
      await userMove(binder, away.path);
      await nb.checkFolders();
      await refused(d);
      asked = [];
      nb.questioner = (q, title) async {
        asked.add(q);
        return false;
      };
    }

    test('recovery keeps it: nothing is asked, and it is back after the next start, with its attachments', () async {
      await failedUndo();
      expect(await saveBeforeExit(nb), isTrue);
      expect(asked, isEmpty);
      nb.discardDeleted(d); // its bar closes with the window
      await pumpEventQueue();
      w.crash(nb);
      // Still away at the next start, then back.
      nb = w.make();
      await nb.load();
      expect(binder.existsSync(), isFalse);
      await userMove(away, binder.path);
      await nb.checkFolders();
      await until(() => w.pageFile(page, binder).existsSync(), what: 'the page to be written back');
      expect(read(page), was);
      await nb.checkFolders();
      expect(File('${assets(page).path}/files/a.txt').readAsStringSync(), 'attachment of $page');
    });

    test('recovery takes nothing: the user is asked, and staying keeps Undo', () async {
      await failedUndo();
      nb.recoveryStoreForTest!.hook = (p) async => throw const FileSystemException('recovery is full');
      expect(await saveBeforeExit(nb), isFalse);
      expect(asked, [UserQuestion.leaveAndLose]);
      nb.recoveryStoreForTest!.hook = null;
      await userMove(away, binder.path);
      await nb.checkFolders();
      await nb.undoDelete(d);
      expect(read(page), was);
    });
  });

  group('kept edits that recovery can not delete with the page', () {
    for (final marks in [true, false]) {
      test('are named, and that the page may come back${marks ? ', unless they are marked done' : ''}', () async {
        final base = readPage(read(page));
        final out = await nb.keepClosedForTest(base.withMeta(base.meta.withTitle('mine')), base, binder.path);
        expect(out.kind, KeepKind.kept, reason: out.why);
        nb.questioner = (q, title) async => true;
        final notices = <String>[];
        final sub = nb.attachmentNotices.listen(notices.add);
        addTearDown(sub.cancel);
        nb.recoveryStoreForTest!.hook = (p) async {
          if (p == 'delete' || (!marks && p != 'list')) throw const FileSystemException('the drive is gone');
        };
        final d = await nb.delete(page);
        await pumpEventQueue();
        nb.discardDeleted(d);
        final said = notices.any((n) => n.contains('may come back'));
        w.crash(nb);
        nb = w.make();
        await nb.load();
        await nb.checkFolders();
        expect(said, w.pageFile(page, binder).existsSync(), reason: '$notices');
        expect(said, !marks);
      });
    }
  });

  group('removing a place whose page was open, with no page left to open', () {
    test('a binder: it is removed, and the message says so', () async {
      await nb.open(page);
      await userMove(w.pages, away.path);
      await expectLater(
        nb.removeBinder(binder.path),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', startsWith('The binder was removed from Noted, but'))),
      );
      expect(nb.binders, isEmpty);
    });

    test('a page folder: it is removed, and the message says so', () async {
      final id = await nb.createPage(folderPath: w.other.path);
      await nb.flush();
      await nb.open(id);
      await userMove(w.pages, away.path);
      await expectLater(
        nb.removeStandaloneFolder(w.other.path),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', startsWith('The folder was removed from Noted, but'))),
      );
      expect(nb.standaloneFolders.map((f) => f.path), isNot(contains(isPath(w.other.path))));
    });
  });

  test('a drive that hangs before the file is removed: nothing is gone meanwhile, and Undo comes when it answers', () async {
    attach(page);
    final was = read(page), gate = Completer<void>();
    at('delete-before-unlink', () => gate.future);
    var ended = false;
    final work = nb.delete(page).whenComplete(() => ended = true);
    await Future<void>.delayed(const Duration(seconds: 1));
    expect((ended, read(page)), (false, was));
    // Work on another page goes on.
    await nb.open(other);
    nb.current!.updateMeta(nb.current!.page.meta.withTitle('meanwhile'));
    await nb.flush();
    expect(read(other, w.pages), contains('meanwhile'));
    gate.complete();
    final d = await work;
    expect(w.pageFile(page, binder).existsSync(), isFalse);
    await nb.undoDelete(d);
    expect((read(page), File('${assets(page).path}/files/a.txt').existsSync()), (was, true));
  });

  test('Noted dies while such a drive hangs: the page and its attachments are there at the next start', () async {
    attach(page);
    final was = read(page), gate = Completer<void>();
    at('delete-before-unlink', () => gate.future);
    unawaited(nb.delete(page).then<void>((_) {}, onError: (Object _) {}));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    nb.syncHook = null;
    w.crash(nb);
    gate.completeError(accessDenied('killed'));
    nb = w.make();
    await nb.load();
    await nb.checkFolders();
    expect((read(page), File('${assets(page).path}/files/a.txt').existsSync()), (was, true));
  });

  group('the same attachment on another page', () {
    test('has its own file there, which neither the delete nor Undo touches', () async {
      final b = await nb.createPage(binderPath: binder.path);
      await nb.flush();
      File file(String id) => File('${assets(id).path}/a.txt');
      for (final id in [page, b]) {
        file(id)
          ..createSync(recursive: true)
          ..writeAsStringSync('one content');
      }
      final stat = file(b).statSync();
      void untouched() => expect((file(b).readAsStringSync(), file(b).statSync().modified), ('one content', stat.modified));
      final d = await nb.delete(page);
      untouched();
      await nb.undoDelete(d);
      untouched();
      expect(file(page).existsSync(), isTrue);
      nb.discardDeleted(await nb.delete(page));
      await until(() => nb.inFlightForTest == null, what: 'the expiry');
      untouched();
    });

    // Two files with one page id share `<id>.assets`.
    test('and a duplicate file of the page gets the shared folder back when the delete is let go', () async {
      attach(page);
      final twin = File('${binder.path}/twin.canvas')..writeAsStringSync(read(page));
      await nb.checkFolders();
      await nb.checkFile(twin.path);
      final d = await nb.delete(page);
      expect(twin.existsSync(), isTrue);
      nb.discardDeleted(d);
      await until(() => nb.inFlightForTest == null, what: 'the expiry');
      await nb.checkFolders();
      expect(nb.binderOfPage(page), binder.path);
      final file = File('${assets(page).path}/files/a.txt');
      await until(file.existsSync, what: 'the attachments to go back');
      expect(file.readAsStringSync(), 'attachment of $page');
    });
  });
}
