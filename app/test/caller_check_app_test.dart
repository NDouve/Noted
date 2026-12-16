// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Run 2026-12-15-01, task 2c: the app callers that decide to sweep or move
// take their coordination check in that step and hand it to the storage call.
// A root released after the decision leaves everything where it was.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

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
      await done;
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
