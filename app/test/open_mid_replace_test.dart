// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A page opened while another writer replaces its file (run 2026-12-08-01,
// task 5): the file is absent for a moment, and the open waits for it, outside
// the save chain, instead of failing with the raw PathNotFoundException.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart' show realIoUntil;
import 'support/user_move.dart';

void main() {
  late Directory root;
  late Directory pages;
  late Notebook nb;
  late String a; // the page opened mid-replace
  late String b; // another page, on screen first
  late String target;
  final hooks = <String>[];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_open_mid_replace');
    pages = await Directory('${root.path}/pages').create();
    nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}/app/binders.json'),
      recoveryDirectory: Directory('${root.path}/rec'),
    );
    await nb.load();
    a = nb.currentId!;
    b = await nb.createPage();
    await nb.open(b);
    await nb.flush();
    target = pages
        .listSync()
        .whereType<File>()
        .firstWhere((f) => f.path.endsWith('$a.canvas'))
        .path;
    hooks.clear();
  });

  tearDown(() async {
    await nb.flush();
    nb.dispose();
    await deleteTestFolder(root);
  });

  String aside(String suffix) => '$target.1-aa-bb$suffix';

  List<String> listing() => [for (final f in pages.listSync()) f.path]..sort();

  test(
    'the target is back on the first retry: the page opens, editable',
    () async {
      final moved = aside(asideSuffix);
      await userMove(File(target), moved);
      nb.syncHook = (point, path) async {
        if (point != 'open-absent-retry') return;
        hooks.add(point);
        await userMove(File(moved), target);
      };
      await nb.open(a);
      expect(hooks, ['open-absent-retry']);
      expect(nb.currentId, a);
      expect(nb.current!.readOnly, isFalse);
    },
  );

  test('a slow publish: a set-aside stands for about 3 s, then the target is back (both forms)', () async {
    for (final suffix in [asideSuffix, verifiedSuffix]) {
      final moved = aside(suffix);
      await userMove(File(target), moved);
      Timer(const Duration(seconds: 3), () => userMove(File(moved), target));
      final clock = Stopwatch()..start();
      await nb.open(a);
      expect(
        clock.elapsed,
        greaterThan(const Duration(seconds: 2)),
        reason: suffix,
      );
      expect(nb.currentId, a, reason: suffix);
      expect(nb.current!.readOnly, isFalse, reason: suffix);
      await nb.open(b);
    }
  });

  test('the watcher forgets the page inside the gap: it still opens, registered again', () async {
    final moved = aside(asideSuffix);
    await userMove(File(target), moved);
    Timer(const Duration(seconds: 3), () => userMove(File(moved), target));
    final open = nb.open(a);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await nb.checkFileInChainForTest(target);
    expect(
      nb.pageTitleOf(a),
      isNull,
      reason: 'the check forgot the page inside the gap',
    );
    await open;
    expect(nb.currentId, a);
    expect(nb.current!.readOnly, isFalse);
    expect(
      nb.pageTitleOf(a),
      isNotNull,
      reason: 'registered at its place again',
    );
  });

  test('gone for good: a friendly NotebookException, no raw text, nothing written', () async {
    File(target).deleteSync();
    final before = listing();
    Object? error;
    try {
      await nb.open(a);
    } on Object catch (e) {
      error = e;
    }
    expect(error, isA<NotebookException>());
    expect(
      (error! as NotebookException).message,
      "The page file isn't there. It may have been moved or deleted elsewhere.",
    );
    expect(
      (error as NotebookException).message,
      isNot(contains('PathNotFound')),
    );
    expect(listing(), before);
  });

  test('bounded: a stale verified leftover and no target end within the cap, writing nothing', () async {
    File(target).renameSync(aside(verifiedSuffix));
    final before = listing();
    final clock = Stopwatch()..start();
    await expectLater(nb.open(a), throwsA(isA<NotebookException>()));
    expect(clock.elapsed, lessThan(const Duration(seconds: 7)));
    expect(clock.elapsed, greaterThan(const Duration(seconds: 4)));
    expect(listing(), before);
  });

  test(
    'the folder removed: ends within the cap with the location\'s own message',
    () async {
      final b2 = nb.currentId;
      expect(b2, b);
      final gone = Directory('${root.path}/gone');
      await userMove(pages, gone.path);
      final clock = Stopwatch()..start();
      Object? error;
      try {
        await nb.open(a);
      } on Object catch (e) {
        error = e;
      }
      pages.createSync();
      gone.listSync().forEach(
        (e) => e.renameSync(
          '${pages.path}/${e.uri.pathSegments.where((s) => s.isNotEmpty).last}',
        ),
      );
      expect(clock.elapsed, lessThan(const Duration(seconds: 7)));
      expect(error, isA<NotebookException>());
      expect(
        (error! as NotebookException).message,
        'That folder is not available.',
      );
    },
  );

  test('the chain is not stalled, and settle sees the wait', () async {
    final moved = aside(asideSuffix);
    await userMove(File(target), moved);
    final open = nb.open(a);
    var done = false;
    unawaited(open.then((_) => done = true));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(nb.inFlightForTest, contains('openRetry'));
    var ran = false;
    await nb
        .runOnChainForTest(() async => ran = true)
        .timeout(const Duration(seconds: 2));
    expect(ran, isTrue);
    expect(done, isFalse, reason: 'A is still waiting');
    var settled = false;
    final settle = settleNotebooks(notebooks: [nb]);
    unawaited(settle.then((_) => settled = true));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(settled, isFalse);
    await userMove(File(moved), target);
    await open;
    await settle.timeout(const Duration(seconds: 10));
    expect(nb.currentId, a);
  });

  test(
    'a second open takes the screen: A is never installed and gets no fallback',
    () async {
      final moved = aside(asideSuffix);
      await userMove(File(target), moved);
      final fired = Completer<void>();
      nb.syncHook = (point, path) async {
        if (point == 'open-absent-retry' && !fired.isCompleted) {
          fired.complete();
        }
      };
      final openA = nb.open(a);
      await fired.future.timeout(const Duration(seconds: 5));
      final c = await nb.createPage();
      await nb.open(c);
      expect(nb.currentId, c);
      await userMove(File(moved), target);
      await openA; // superseded: no throw
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(nb.currentId, c);
      expect(nb.current!.page.id, c);
    },
  );

  test('the exit during the wait: nothing is installed', () async {
    final moved = aside(asideSuffix);
    await userMove(File(target), moved);
    final fired = Completer<void>();
    nb.syncHook = (point, path) async {
      if (point == 'open-absent-retry' && !fired.isCompleted) fired.complete();
    };
    final openA = nb.open(a);
    await fired.future.timeout(const Duration(seconds: 5));
    await nb.prepareToExit();
    await userMove(File(moved), target);
    await openA;
    expect(nb.currentId, isNot(a));
  });

  test('a delete of the page being opened is refused in friendly words, and the page then opens', () async {
    final moved = aside(asideSuffix);
    await userMove(File(target), moved);
    final fired = Completer<void>();
    nb.syncHook = (point, path) async {
      if (point == 'open-absent-retry' && !fired.isCompleted) fired.complete();
    };
    final openA = nb.open(a);
    await fired.future.timeout(const Duration(seconds: 5));
    Object? err;
    try {
      await nb.delete(a);
    } on Object catch (e) {
      err = e;
    }
    expect(err, isA<NotebookException>());
    expect(
      (err! as NotebookException).message,
      'That page is still opening. Try again in a moment.',
    );
    await userMove(File(moved), target);
    await openA;
    expect(nb.currentId, a);
  });

  test(
    'reload equivalence: opened mid-replace equals a fresh reload',
    () async {
      final text = File(target).readAsStringSync();
      final moved = aside(asideSuffix);
      await userMove(File(target), moved);
      nb.syncHook = (point, path) async {
        if (point == 'open-absent-retry') await userMove(File(moved), target);
      };
      await nb.open(a);
      final live = nb.current!.page;
      await nb.flush();
      expect(File(target).readAsStringSync(), text);
      final fresh = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/app/binders2.json'),
      );
      await fresh.load();
      await fresh.open(a);
      expect(writePage(fresh.current!.page), writePage(live));
      await fresh.flush();
      fresh.dispose();
    },
  );

  test('the folder removed during the wait: nothing is installed, nothing left registered', () async {
    final extra = await Directory('${root.path}/extra').create();
    await nb.addStandaloneFolder(extra.path);
    final x = await nb.createPage(folderPath: extra.path);
    await nb.open(b);
    await nb.flush();
    final xFile = extra
        .listSync()
        .whereType<File>()
        .firstWhere((f) => f.path.endsWith('$x.canvas'))
        .path;
    final moved = '$xFile.1-aa-bb$asideSuffix';
    await userMove(File(xFile), moved);
    final fired = Completer<void>();
    nb.syncHook = (point, path) async {
      if (point == 'open-absent-retry' && !fired.isCompleted) fired.complete();
    };
    final openX = nb.open(x);
    await fired.future.timeout(const Duration(seconds: 5));
    await nb.removeStandaloneFolder(extra.path);
    await userMove(File(moved), xFile);
    await openX;
    expect(nb.currentId, isNot(x));
    expect(nb.pageTitleOf(x), isNull, reason: 'no page left registered in the removed folder');
    expect(nb.current, isNotNull, reason: 'another page is shown, not the spinner');
  });

  test('a duplicate adopted inside the gap: the original is never installed bound to it', () async {
    final text = File(target).readAsStringSync();
    final dup = '${pages.path}/dup-copy.canvas';
    File(dup).writeAsStringSync(text);
    await nb.checkFile(dup);
    final moved = aside(asideSuffix);
    await userMove(File(target), moved);
    final fired = Completer<void>();
    final adopted = Completer<void>();
    addTearDown(() {
      if (!adopted.isCompleted) adopted.complete();
    });
    nb.syncHook = (point, path) async {
      if (point != 'open-absent-retry') return;
      if (!fired.isCompleted) fired.complete();
      // The open reads again only once the duplicate is adopted and the
      // original is back: the adoption's scan puts the set-aside back itself.
      await adopted.future;
    };
    final openA = nb.open(a);
    await fired.future.timeout(const Duration(seconds: 5));
    await nb.checkFileInChainForTest(target);
    await nb.checkFolders();
    await nb.checkFileInChainForTest(target);
    await nb.checkFolders();
    await nb.checkFile(dup);
    expect(nb.pageFileForTest(a), endsWith('dup-copy.canvas'), reason: 'the duplicate was adopted');
    File(target).writeAsStringSync(text); // the original returns
    adopted.complete();
    Object? error;
    try {
      await openA;
    } on Object catch (e) {
      error = e;
    }
    expect(error, isA<NotebookException>());
    expect(
      (error! as NotebookException).message,
      'That page changed while it was opening. Try again.',
    );
    expect(nb.currentId, isNot(a));
    final stat = File(dup).readAsStringSync();
    await nb.flush();
    expect(File(dup).readAsStringSync(), stat, reason: 'nothing saved to the duplicate');
  });

  // Opens [a] while its file is gone and the duplicate takes its place: the
  // open reads again with the original back and the duplicate registered, but
  // before the scan that points the store at it. [registered] runs just before
  // that read. Returns what the open threw.
  Future<Object?> openBeforeTheScan(String dup, {void Function()? registered}) async {
    await nb.flush();
    nb.dispose();
    final locks = FolderLocks();
    nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}/app/binders4.json'),
      recoveryDirectory: Directory('${root.path}/rec4'),
      folderLocks: locks,
    );
    await nb.load();
    await nb.open(b);
    final text = File(target).readAsStringSync();
    File(dup).writeAsStringSync(text);
    await nb.checkFile(dup);
    File(target).deleteSync();
    final fired = Completer<void>();
    final read = Completer<void>();
    final scan = Completer<void>();
    addTearDown(() {
      if (!read.isCompleted) read.complete();
      if (!scan.isCompleted) scan.complete();
    });
    nb.syncHook = (point, path) async {
      if (point == 'open-absent-retry') {
        if (!fired.isCompleted) fired.complete();
        await read.future;
      }
      // Holds the scan that follows the registration of the duplicate.
      if (point == 'apply-closed') unawaited(locks.run(pages, () => scan.future));
    };
    Object? error;
    final openA = nb.open(a).then<void>((_) {}, onError: (Object e) => error = e);
    await fired.future.timeout(const Duration(seconds: 5));
    await nb.checkFileInChainForTest(target);
    expect(nb.pageTitleOf(a), isNull, reason: 'the check forgot the page inside the gap');
    final check = nb.checkFile(dup);
    await realIoUntil(() => nb.pageTitleOf(a) != null, 'the duplicate to be registered');
    File(target).writeAsStringSync(text); // the original returns
    registered?.call();
    read.complete();
    await openA;
    scan.complete();
    await check;
    nb.syncHook = null;
    return error;
  }

  test('a duplicate registered but not scanned yet, the original back: never installed bound to it', () async {
    final error = await openBeforeTheScan('${pages.path}/dup-copy.canvas');
    expect(nb.currentId, isNot(a));
    expect(error, isA<NotebookException>().having((e) => e.message, 'message', 'That page changed while it was opening. Try again.'));
  });

  test('a file still mapped to a page in no place does not refuse its open', () async {
    final error = await openBeforeTheScan('${pages.path}/dup-copy.canvas', registered: () => nb.debugRelocate(a, null));
    expect(error, isNull);
    expect(nb.currentId, a);
  });

  // The session keeps the page on the duplicate; a restart shows `<id>.canvas`
  // (0223, Limits).
  test('opened again after that refusal, the page is the duplicate; after a restart its edit is in the listed duplicate', () async {
    final dup = '${pages.path}/dup-copy.canvas';
    expect(await openBeforeTheScan(dup), isA<NotebookException>());
    final original = File(target).readAsStringSync();
    await nb.open(a);
    expect(nb.pageFileForTest(a), endsWith('dup-copy.canvas'));
    final box = nb.current!.createBoxAt(const Bounds(40, 40, 0, 0)).id;
    await nb.flush();
    expect(File(target).readAsStringSync(), original, reason: 'the original is not written');
    nb.dispose();

    nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}/app/binders4.json'),
      recoveryDirectory: Directory('${root.path}/rec4'),
    );
    await nb.load();
    await nb.open(a);
    bool edited() => nb.current!.page.nodes.any((n) => n.id == box);
    expect(edited(), isFalse, reason: 'the original is shown');
    expect(nb.unreadable.map((u) => u.reason), ['duplicate page id $a']);
    expect(nb.unreadable.single.path, endsWith('dup-copy.canvas'));
    // Opening the listed file shows the edit.
    await nb.adoptUnlistedPageFile(nb.unreadable.single.path, a);
    await nb.open(a);
    expect(edited(), isTrue);
  });

  test('a failed open falls back to another page, not the spinner', () async {
    File(target).deleteSync();
    await expectLater(nb.open(a), throwsA(isA<NotebookException>()));
    expect(nb.current, isNotNull);
    expect(nb.currentId, isNot(a));
  });

  test('the fallback tries the next page when the first one is gone too', () async {
    final c = await nb.createPage();
    final d = await nb.createPage();
    await nb.open(c);
    await nb.flush();
    File(target).deleteSync();
    File(target.replaceFirst('$a.canvas', '$b.canvas')).deleteSync();
    // The page left is gone too, so it isn't shown again.
    File(target.replaceFirst('$a.canvas', '$c.canvas')).deleteSync();
    await expectLater(nb.open(a), throwsA(isA<NotebookException>()));
    expect(nb.currentId, d);
  });

  test('a newer open during the fallback chain wins', () async {
    final c = await nb.createPage();
    final d = await nb.createPage();
    await nb.open(c);
    await nb.flush();
    final bFile = target.replaceFirst('$a.canvas', '$b.canvas');
    File(target).deleteSync();
    File(bFile).deleteSync();
    File(target.replaceFirst('$a.canvas', '$c.canvas')).deleteSync();
    Future<void>? newer;
    nb.syncHook = (point, path) async {
      if (point == 'open-absent-retry' && path == bFile && newer == null) {
        newer = nb.open(d);
      }
    };
    await expectLater(nb.open(a), throwsA(isA<NotebookException>()));
    await newer;
    expect(nb.currentId, d);
  });

  test('a refused move leaves a waiting open going', () async {
    final moved = aside(asideSuffix);
    await userMove(File(target), moved);
    final fired = Completer<void>();
    nb.syncHook = (point, path) async {
      if (point == 'open-absent-retry' && !fired.isCompleted) fired.complete();
    };
    final openA = nb.open(a);
    await fired.future.timeout(const Duration(seconds: 5));
    // A move that returns false (no such parent) is a refusal before any change.
    expect(await nb.move(a, parentId: 'no-such-page'), isFalse);
    await userMove(File(moved), target);
    await openA;
    expect(nb.currentId, a, reason: 'the refused move did not end the wait');
  });

  // Starts the open of A with its file set aside; returns once it waits.
  Future<(Future<void>, String)> waiting() async {
    final moved = aside(asideSuffix);
    await userMove(File(target), moved);
    final fired = Completer<void>();
    nb.syncHook = (point, path) async {
      if (point == 'open-absent-retry' && !fired.isCompleted) fired.complete();
    };
    final openA = nb.open(a);
    await fired.future.timeout(const Duration(seconds: 5));
    return (openA, moved);
  }

  test('a move that would make a cycle is refused: the wait goes on', () async {
    final (openA, moved) = await waiting();
    expect(await nb.move(a, parentId: a), isFalse);
    expect(await nb.moveRelative(a, a, after: true), isFalse);
    await userMove(File(moved), target);
    await openA;
    expect(nb.currentId, a);
  });

  test('guard: removing a folder that is not listed leaves the wait alone', () async {
    final (openA, moved) = await waiting();
    await nb.removeStandaloneFolder('${root.path}/not-a-folder');
    await userMove(File(moved), target);
    await openA;
    expect(nb.currentId, a);
  });

  test('guard: a rescan in the gap with a copy-named file does not say "changed"', () async {
    await nb.flush();
    nb.dispose();
    final named = '${pages.path}/copy-named.canvas';
    await userMove(File(target), named);
    nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}/app/binders3.json'),
      recoveryDirectory: Directory('${root.path}/rec3'),
    );
    await nb.load();
    await nb.open(await nb.createPage());
    final moved = '$named.1-aa-bb$asideSuffix';
    await userMove(File(named), moved);
    final fired = Completer<void>();
    nb.syncHook = (point, path) async {
      if (point == 'open-absent-retry' && !fired.isCompleted) fired.complete();
    };
    final openA = nb.open(a);
    await fired.future.timeout(const Duration(seconds: 5));
    await nb.checkFileInChainForTest(named);
    await nb.checkFolders();
    await userMove(File(moved), named);
    await openA;
    expect(nb.currentId, a);
    expect(nb.current!.readOnly, isFalse);
  });

  test('a move of the page being opened is refused in friendly words, and the page then opens', () async {
    final (openA, moved) = await waiting();
    Object? err;
    try {
      await nb.move(a, parentId: b);
    } on Object catch (e) {
      err = e;
    }
    expect(err, isA<NotebookException>());
    expect(
      (err! as NotebookException).message,
      'That page is still opening. Try again in a moment.',
    );
    await userMove(File(moved), target);
    await openA;
    expect(nb.currentId, a);
  });

  test('a rename of the page being opened is refused in friendly words, and the page then opens', () async {
    final (openA, moved) = await waiting();
    Object? err;
    try {
      await nb.rename(a, 'New name');
    } on Object catch (e) {
      err = e;
    }
    expect(err, isA<NotebookException>());
    expect((err! as NotebookException).message, 'That page is still opening. Try again in a moment.');
    await userMove(File(moved), target);
    await openA;
    expect(nb.currentId, a);
  });

  test('deleting another page during the wait succeeds, and A then opens', () async {
    final c = await nb.createPage();
    await nb.open(b);
    await nb.flush();
    final (openA, moved) = await waiting();
    await nb.delete(c);
    expect(nb.pageTitleOf(c), isNull);
    await userMove(File(moved), target);
    await openA;
    expect(nb.currentId, a);
  });

  // A normal open (its file is there) held in the chain after its read.
  Future<(Future<void>, Completer<void>)> holding() async {
    final reading = Completer<void>();
    final release = Completer<void>();
    nb.syncHook = (point, path) async {
      if (point == 'open-read' && !reading.isCompleted) {
        reading.complete();
        await release.future;
      }
    };
    final openA = nb.open(a);
    await reading.future.timeout(const Duration(seconds: 5));
    return (openA, release);
  }

  test('a rename of a page whose open is in progress with its file there is not refused', () async {
    final (openA, release) = await holding();
    final rename = nb.rename(a, 'Renamed');
    release.complete();
    await openA;
    await rename; // no refusal
  });

  test('a move of a page whose open is in progress with its file there is not refused', () async {
    final (openA, release) = await holding();
    final move = nb.move(a, parentId: b);
    release.complete();
    await openA;
    expect(await move, isTrue);
  });
}
