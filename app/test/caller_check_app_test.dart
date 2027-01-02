// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Run 2026-12-15-01, task 2c: the app callers that decide to sweep or move
// take their coordination check in that step and hand it to the storage call.
// A root released after the decision leaves everything where it was.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/user_move.dart';

/// Runs every call's body at once.
class _PassThrough implements StorageCoordinator {
  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) => body();
}

void main() {
  late Directory root;
  late String real;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_caller_app');
    real = root.resolveSymbolicLinksSync();
    registerCoordinator(real, _PassThrough());
  });
  tearDown(() async {
    debugResetCoordination();
    await deleteTestFolder(root);
  });

  test('sweepAttachmentLeftovers: a root released after the decision puts nothing back', () async {
    final dir = await Directory('$real/from').create();
    File('${dir.path}/x.txt.4242-1a-2b.cas-old').writeAsStringSync('old');
    final r = AttachmentCopy();
    final done = sweepAttachmentLeftovers(dir, r);
    unregisterCoordinator(real);
    await done;
    expect(File('${dir.path}/x.txt.4242-1a-2b.cas-old').existsSync(), isTrue);
    expect(File('${dir.path}/x.txt').existsSync(), isFalse);
  });

  test('a page move across folders with the root released after the decision: the page stays where it was', () async {
    final pages = await Directory('$real/pages').create();
    final extra = await Directory('$real/Elsewhere').create();
    final settings = File('$real/app/binders.json');
    Notebook.pairRetryDelay = const Duration(milliseconds: 10);
    final nb = Notebook(PageStore(pages), buildModules(), saveDelay: Duration.zero, bindersFile: settings);
    addTearDown(() async {
      Notebook.pairRetryDelay = const Duration(milliseconds: 500);
      await nb.flush();
      nb.dispose();
    });
    nb.syncHook = (point, path) async {
      if (point == 'move-before-rename') unregisterCoordinator(real);
    };
    await nb.load();
    final a = nb.currentId!;
    await nb.addStandaloneFolder(extra.path);
    await nb.open(a);
    await nb.flush();
    try {
      await nb.moveToFolder(a, extra.path);
    } on Object {
      // Refused or busy: what matters is what is on disk.
    }
    nb.syncHook = null;
    expect(File('${pages.path}/$a.canvas').existsSync(), isTrue, reason: 'the page was moved with no coordination');
    expect(File('${extra.path}/$a.canvas').existsSync(), isFalse);
  });

  // A page with an attachments folder, in a notebook with a second folder to
  // move it to.
  Future<({Notebook nb, String id, Directory pages, Directory extra})> withAssets() async {
    final pages = await Directory('$real/pages').create();
    final extra = await Directory('$real/Elsewhere').create();
    Notebook.pairRetryDelay = const Duration(milliseconds: 10);
    final nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('$real/app/binders.json'),
    );
    addTearDown(() async {
      Notebook.pairRetryDelay = const Duration(milliseconds: 500);
      nb.syncHook = null;
      await nb.flush();
      nb.dispose();
    });
    await nb.load();
    final a = nb.currentId!;
    await nb.addStandaloneFolder(extra.path);
    await nb.open(a);
    await nb.flush();
    Directory('${pages.path}/$a.assets').createSync();
    File('${pages.path}/$a.assets/x.txt').writeAsStringSync('attachment');
    return (nb: nb, id: a, pages: pages, extra: extra);
  }

  void expectAssetsStayed(Directory pages, Directory extra, String id) {
    expect(File('${pages.path}/$id.assets/x.txt').existsSync(), isTrue, reason: 'the folder was moved with no coordination');
    expect(Directory('${extra.path}/$id.assets').existsSync(), isFalse);
  }

  test('a page move with the root released before its attachments folder moves: the folder stays', () async {
    final w = await withAssets();
    w.nb.syncHook = (point, path) async {
      if (point == 'move-before-assets') unregisterCoordinator(real);
    };
    try {
      await w.nb.moveToFolder(w.id, w.extra.path);
    } on Object {
      // Refused or busy: what matters is what is on disk.
    }
    expectAssetsStayed(w.pages, w.extra, w.id);
  });

  group('a leftover temporary file (R-2)', () {
    final bytes = Uint8List.fromList([1, 2, 3, 4]);
    final name = attachmentFileName(contentHash(bytes), 'txt');

    test('the root released before the source folder is looked at: the complete temporary file is not published', () async {
      final dir = await Directory('$real/from').create();
      final left = File('${dir.path}/$name.1700000000000-1.tmp')..writeAsBytesSync(bytes);
      final done = sweepAttachmentLeftovers(dir, AttachmentCopy());
      unregisterCoordinator(real);
      await done;
      expect(File('${dir.path}/$name').existsSync(), isFalse, reason: 'published with no coordination');
      expect(left.existsSync(), isTrue);
    });

    test('the root released before the folder is looked at: a duplicate temporary file is not deleted', () async {
      final dir = await Directory('$real/from').create();
      File('${dir.path}/$name').writeAsBytesSync(bytes);
      final left = File('${dir.path}/$name.1700000000000-1.tmp')..writeAsBytesSync(bytes);
      final done = sweepAttachmentLeftovers(dir, AttachmentCopy());
      unregisterCoordinator(real);
      await done;
      expect(left.existsSync(), isTrue, reason: 'deleted with no coordination');
    });

    test('copyAttachmentTree: the root released while it waits for the source folder: the sweep of the source does nothing', () async {
      final dir = await Directory('$real/from').create();
      final left = File('${dir.path}/$name.1700000000000-1.tmp')..writeAsBytesSync(bytes);
      final done = copyAttachmentTree(dir, Directory('$real/to'), AttachmentCopy());
      unregisterCoordinator(real);
      try {
        await done;
      } on StorageBusy {
        // The destination's folder is refused too (round 2, R-3): nothing is made there.
      }
      expect(Directory('$real/to').existsSync(), isFalse, reason: 'the destination was made with no coordination');
      expect(File('${dir.path}/$name').existsSync(), isFalse, reason: 'the source was swept with no coordination');
      expect(left.existsSync(), isTrue);
    });
  });

  test('a page delete with the root released before its attachments folder is set aside: the folder stays', () async {
    final w = await withAssets();
    final other = await w.nb.createPage();
    await w.nb.open(other);
    await w.nb.flush();
    w.nb.syncHook = (point, path) async {
      if (point == 'move-dir-before-lock') unregisterCoordinator(real);
    };
    try {
      await w.nb.delete(w.id);
    } on Object {
      // Refused or busy: what matters is what is on disk.
    }
    w.nb.syncHook = null;
    expect(File('${w.pages.path}/${w.id}.assets/x.txt').existsSync(), isTrue, reason: 'the folder was moved with no coordination');
    expect(Directory(w.pages.path).listSync().where((e) => e.path.contains('.deleted-')), isEmpty);
  });

  test('a delete of two pages with the root released after the first page\'s folder was set aside: the second page\'s folder stays', () async {
    final w = await withAssets();
    final child = await w.nb.createPage(parentId: w.id);
    await w.nb.open(w.id);
    await w.nb.flush();
    Directory('${w.pages.path}/$child.assets').createSync();
    File('${w.pages.path}/$child.assets/y.txt').writeAsStringSync('child attachment');
    final c = _ReleaseAfterFirstFolderMove(real);
    unregisterCoordinator(real);
    registerCoordinator(real, c);
    try {
      await w.nb.delete(w.id);
    } on Object {
      // Refused or busy: what matters is what is on disk.
    }
    expect(c.released, isTrue, reason: 'the first folder was moved under the coordinator');
    expect(File('${w.pages.path}/$child.assets/y.txt').existsSync(), isTrue, reason: 'the second folder was moved with no coordination');
  });

  // Round 2 (Codex R-1 to R-3): the decision of an operation rides all of it.

  test('R-1: a delete of a tree whose subpage is in a separately registered folder: its folder move names the files inside', () async {
    final pages = await Directory('$real/pages').create();
    final extra = await Directory('$real/Elsewhere').create();
    unregisterCoordinator(real);
    final rec = _Recording();
    registerCoordinator(extra.path, rec); // the parent's folder and the trash stay under no root
    Notebook.pairRetryDelay = const Duration(milliseconds: 10);
    final nb = Notebook(PageStore(pages), buildModules(), saveDelay: Duration.zero, bindersFile: File('$real/app/binders.json'));
    addTearDown(() async {
      Notebook.pairRetryDelay = const Duration(milliseconds: 500);
      await nb.flush();
      nb.dispose();
    });
    await nb.load();
    await nb.addStandaloneFolder(extra.path);
    final a = await nb.createPage();
    final sub = await nb.createPage(parentId: a);
    await nb.flush();
    await userMove(File('${pages.path}/$sub.canvas'), '${extra.path}/$sub.canvas');
    await nb.checkFile('${pages.path}/$sub.canvas');
    await nb.checkFile('${extra.path}/$sub.canvas');
    Directory('${extra.path}/$sub.assets').createSync();
    File('${extra.path}/$sub.assets/x.txt').writeAsStringSync('attachment');
    rec.paths.clear();
    await nb.delete(a);
    expect(
      rec.moved.any((p) => p.contains('$sub.assets') && p.endsWith('x.txt')),
      isTrue,
      reason: 'the coordinator got the folder without the files whose versions it must check; saw ${rec.moved}',
    );
  });

  test('R-2: a page delete with the root released before its attachments folder is set aside: the page file stays', () async {
    final w = await withAssets();
    final other = await w.nb.createPage();
    await w.nb.open(other);
    await w.nb.flush();
    w.nb.syncHook = (point, path) async {
      if (point == 'move-dir-before-lock') unregisterCoordinator(real);
    };
    try {
      await w.nb.delete(w.id);
    } on Object {
      // Refused or busy: what matters is what is on disk.
    }
    w.nb.syncHook = null;
    expect(File('${w.pages.path}/${w.id}.canvas').existsSync(), isTrue, reason: 'the page was deleted with no coordination');
  });

  test('R-2: a delete of two pages with the root released between their deletions: the second page file stays', () async {
    final w = await withAssets();
    final child = await w.nb.createPage(parentId: w.id);
    await w.nb.open(w.id);
    await w.nb.flush();
    var unlinks = 0;
    w.nb.syncHook = (point, path) async {
      if (point == 'delete-before-unlink' && ++unlinks == 2) unregisterCoordinator(real);
    };
    try {
      await w.nb.delete(w.id);
    } on Object {
      // Refused or busy: what matters is what is on disk.
    }
    w.nb.syncHook = null;
    expect(unlinks, greaterThanOrEqualTo(2), reason: 'the second page was reached');
    expect(File('${w.pages.path}/$child.canvas').existsSync(), isTrue, reason: 'the second page was deleted with no coordination');
  });

  test('R-3: a cross-volume put-back with the root released before a file is published: nothing is published', () async {
    final w = await withAssets();
    final other = await w.nb.createPage();
    await w.nb.open(other);
    await w.nb.flush();
    final deleted = await w.nb.delete(w.id);
    var hit = false;
    Notebook.forcePutBackCannotRenameForTest = true;
    attachmentBeforePublishHook = (target) async {
      hit = true;
      unregisterCoordinator(real);
    };
    addTearDown(() {
      Notebook.forcePutBackCannotRenameForTest = false;
      attachmentBeforePublishHook = null;
    });
    try {
      await w.nb.undoDelete(deleted);
    } on Object {
      // Refused or busy: what matters is what is on disk.
    }
    expect(hit, isTrue, reason: 'the copy reached its publication');
    expect(File('${w.pages.path}/${w.id}.assets/x.txt').existsSync(), isFalse, reason: 'published after the root was released');
  });

  test('a page move with the root released during the first folder rename\'s grant: no retry and no file-by-file move', () async {
    final w = await withAssets();
    final c = _ReleaseOnFolder(real, '${w.id}.assets');
    unregisterCoordinator(real);
    registerCoordinator(real, c);
    try {
      await w.nb.moveToFolder(w.id, w.extra.path);
    } on Object {
      // Refused or busy: what matters is what is on disk.
    }
    expect(c.released, isTrue, reason: 'the folder rename reached its grant');
    expectAssetsStayed(w.pages, w.extra, w.id);
  });

  // 2026-12-18-codex-discovery R-7: the job that puts a binder file's aside back
  // waits for the folder's lock; the binder may be gone by its turn.
  group('a binder file\'s aside whose put-back waits for the folder', () {
    late Notebook nb;
    late Directory work;
    late Completer<void> turn;
    late Future<void> check;
    File aside() => File('${work.path}/$binderFileName.4242-ab12-cd34.cas-old');
    File binderFile() => File('${work.path}/$binderFileName');

    // The check of the binder file has decided to put the aside back, and its
    // job waits behind another one until [turn] completes.
    Future<void> queued() async {
      final pages = await Directory('$real/pages').create();
      work = await Directory('$real/Work').create();
      nb = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('$real/app/binders.json'),
        asideRestoreAfter: Duration.zero,
        binderRecheckDelay: const Duration(hours: 1),
      );
      addTearDown(() async {
        await nb.flush();
        nb.dispose();
      });
      await nb.load();
      await nb.addBinder(work.path);
      binderFile().renameSync(aside().path);
      turn = Completer<void>();
      final waits = Completer<void>();
      // The clock is read in the step that decides, before the job is queued.
      nb.now = () {
        if (!waits.isCompleted) {
          unawaited(nb.folderLocks.run(work, () => turn.future));
          waits.complete();
        }
        return DateTime.now();
      };
      check = nb.checkBinderFile(binderFile().path);
      await waits.future;
      await pumpEventQueue();
    }

    test('the binder removed and its folder released meanwhile: the aside stays', () async {
      await queued();
      await nb.removeBinder(work.path);
      unregisterCoordinator(real);
      turn.complete();
      await check;
      expect(aside().existsSync(), isTrue, reason: 'moved for a binder that is not listed');
      expect(binderFile().existsSync(), isFalse);
    });

    test('the folder released meanwhile, the binder still listed: the aside stays, and the next check puts it back', () async {
      await queued();
      unregisterCoordinator(real);
      turn.complete();
      await check;
      expect(aside().existsSync(), isTrue, reason: 'moved with no coordination');
      expect(binderFile().existsSync(), isFalse);
      await nb.checkBinderFile(binderFile().path);
      expect(binderFile().existsSync(), isTrue);
      expect(aside().existsSync(), isFalse);
    });
  });
}

/// Runs every call at once and records the paths of its moves.
class _Recording implements StorageCoordinator {
  final List<String> paths = [];
  List<String> get moved => paths;

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) {
    for (final i in write.intents) {
      if (i.kind == CoordinationKind.move) paths.add(i.path);
    }
    return body();
  }
}

/// Releases its root as the grant of a call that names [folder] begins, then
/// runs the body.
class _ReleaseOnFolder implements StorageCoordinator {
  _ReleaseOnFolder(this.root, this.folder);

  final String root;
  final String folder;
  var released = false;

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) async {
    if (!released && write.intents.any((i) => i.path.endsWith(folder))) {
      released = true;
      unregisterCoordinator(root);
    }
    return body();
  }
}

/// Runs the first call that names an attachments folder, then releases its
/// root.
class _ReleaseAfterFirstFolderMove implements StorageCoordinator {
  _ReleaseAfterFirstFolderMove(this.root);

  final String root;
  var released = false;

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) async {
    final r = await body();
    if (!released && write.intents.any((i) => i.path.endsWith('.assets'))) {
      released = true;
      unregisterCoordinator(root);
    }
    return r;
  }
}
