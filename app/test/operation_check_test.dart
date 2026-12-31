// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Codex run-diff 2026-12-16-8, R-1 to R-9: the check an operation takes when it
// decides holds for every later step of it. Each test releases the root (or, for
// R-3, lets sync change a file) partway and checks what is on disk.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart'
    show debugMarkDataless, debugUnmarkDataless;

import 'support/notebook_folder.dart';
import 'support/trouble_world.dart' show until;

/// Runs every call's body at once.
class _PassThrough implements StorageCoordinator {
  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) =>
      body();
}

/// Runs each call, and hands its paths to [after] once the body has run.
class _After implements StorageCoordinator {
  _After(this.after);

  final void Function(List<String> paths) after;

  @override
  Future<T> coordinate<T>(
    CoordinatedWrite write,
    Future<T> Function() body,
  ) async {
    final r = await body();
    after([for (final i in write.intents) i.path.replaceAll('\\', '/')]);
    return r;
  }
}

void main() {
  late Directory root;
  late String real;
  late Directory pages;
  late Directory extra;
  final opened = <Notebook>[];
  final dataless = <String>[];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_operation_check');
    real = root.resolveSymbolicLinksSync();
    pages = await Directory('$real/pages').create();
    extra = await Directory('$real/Elsewhere').create();
    registerCoordinator(real, _PassThrough());
    Notebook.pairRetryDelay = const Duration(milliseconds: 10);
  });
  tearDown(() async {
    Notebook.pairRetryDelay = const Duration(milliseconds: 500);
    Notebook.forceCopyMoveForTest = false;
    attachmentAfterPublishHook = null;
    debugSweepExists = null;
    for (final path in dataless) {
      debugUnmarkDataless(path);
    }
    dataless.clear();
    for (final nb in opened) {
      nb.syncHook = null;
      nb.templateStepHook = null;
      await nb.flush();
      nb.dispose();
    }
    opened.clear();
    debugResetCoordination();
    await deleteTestFolder(root);
  });

  Future<Notebook> make({Future<String?> Function()? pick}) async {
    final nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('$real/app/binders.json'),
      templatesDirectory: Directory('$real/app/templates'),
      pickFolder: pick,
    );
    opened.add(nb);
    await nb.load();
    return nb;
  }

  void release() => unregisterCoordinator(real);

  /// Replaces the registered coordinator with [c].
  void coordinateWith(StorageCoordinator c) {
    unregisterCoordinator(real);
    registerCoordinator(real, c);
  }

  Uint8List bytesOf(int n) =>
      Uint8List.fromList(List.generate(30, (i) => n * 7 + i));
  String hashName(int n) => attachmentFileName(contentHash(bytesOf(n)), 'bin');

  void giveAssets(String folder, int files) {
    Directory(folder).createSync(recursive: true);
    for (var n = 1; n <= files; n++) {
      File('$folder/${hashName(n)}').writeAsBytesSync(bytesOf(n));
    }
  }

  List<String> filesIn(Directory d) => d.existsSync()
      ? [
          for (final e in d.listSync(recursive: true))
            if (e is File) e.path.replaceAll('\\', '/'),
        ]
      : [];

  List<String> undoCopies() => [
    for (final path in filesIn(pages))
      if (path.contains('-undo-') && !path.endsWith('.tmp')) path,
  ];

  // A page with a subpage, and a second folder to move them to.
  Future<(Notebook, String, String)> tree() async {
    final nb = await make();
    final a = nb.currentId!;
    final child = await nb.createPage(parentId: a);
    await nb.addStandaloneFolder(extra.path);
    await nb.open(a);
    await nb.flush();
    return (nb, a, child);
  }

  Future<void> ignoreFailure(Future<Object?> Function() run) async {
    try {
      await run();
    } on Object {
      // What matters is what is on disk.
    }
  }

  test('R-1: Save a copy whose page is evicted before the read-back keeps its attachments', () async {
    final dest = await Directory('$real/dest').create();
    final nb = await make(pick: () async => dest.path);
    final a = nb.currentId!;
    await nb.flush();
    giveAssets('${pages.path}/$a.assets', 1);
    var evicted = 0;
    coordinateWith(
      // The publish names the folder and its temporary file, so look for the page.
      _After((_) {
        for (final path in filesIn(dest)) {
          if (evicted == 0 && path.endsWith('.canvas')) {
            evicted++;
            dataless.add(path);
            debugMarkDataless(path);
          }
        }
      }),
    );
    await ignoreFailure(nb.saveCopyElsewhere);
    expect(evicted, 1, reason: 'the page was published and then evicted');
    expect(filesIn(dest).where((p) => p.endsWith('.canvas')), hasLength(1));
    expect(
      filesIn(dest).where((p) => p.endsWith(hashName(1))),
      hasLength(1),
      reason: 'the published page lost its file',
    );
  });

  test('R-2: a refused delete rollback: the set-aside comes back once the root is registered and checked', () async {
    final nb = await make();
    final a = nb.currentId!;
    final other = await nb.createPage();
    await nb.open(other);
    await nb.flush();
    final asset = File('${pages.path}/$a.assets/x.txt')
      ..createSync(recursive: true);
    asset.writeAsStringSync('attachment');
    Notebook.forceCopyMoveForTest = true; // set aside in place, beside the page
    var reached = 0;
    nb.syncHook = (point, path) async {
      if (point == 'delete-before-unlink') {
        reached++;
        release();
      }
    };
    await ignoreFailure(() => nb.delete(a));
    nb.syncHook = null;
    Notebook.forceCopyMoveForTest = false;
    expect(reached, 1);
    expect(
      File('${pages.path}/$a.canvas').existsSync(),
      isTrue,
      reason: 'the delete was refused',
    );
    expect(asset.existsSync(), isFalse, reason: 'the rollback was refused too');
    registerCoordinator(real, _PassThrough());
    await nb.checkFolders();
    await until(
      asset.existsSync,
      what: 'the set-aside attachment to come back',
    );
    expect(asset.readAsStringSync(), 'attachment');
  });

  test('R-3: a failed copy move keeps the attachments of a destination page that sync edited', () async {
    release(); // no coordinator: any drive
    final (nb, a, child) = await tree();
    giveAssets('${pages.path}/$a.assets', 1);
    Notebook.forceCopyMoveForTest = true;
    var edited = 0;
    attachmentAfterPublishHook = (src, target) async {
      edited++;
      final page = File('${extra.path}/$a.canvas');
      page.writeAsStringSync(
        '${page.readAsStringSync()} ',
      ); // sync changes the destination page
      File('${extra.path}/$child.canvas')
          .writeAsStringSync('in the way'); // the subpage can't be published
    };
    await ignoreFailure(() => nb.moveToFolder(a, extra.path));
    expect(edited, 1, reason: 'the copy published its attachment');
    expect(
      File('${extra.path}/$child.canvas').readAsStringSync(),
      'in the way',
    );
    expect(
      File('${extra.path}/$a.canvas').existsSync(),
      isTrue,
      reason: 'the edited page survives',
    );
    expect(
      File('${extra.path}/$a.assets/${hashName(1)}').existsSync(),
      isTrue,
      reason: 'the surviving page lost its file',
    );
  });

  test('R-4: Save a copy with only the source released at the sweep: the source leftover is not swept', () async {
    final dest = await Directory('$real/dest').create();
    release();
    registerCoordinator(
      pages.path,
      _PassThrough(),
    ); // the destination is under no root
    final nb = await make(pick: () async => dest.path);
    final a = nb.currentId!;
    await nb.flush();
    final left = File('${pages.path}/$a.assets/x.txt.4242-1a-2b.cas-old')
      ..createSync(recursive: true);
    left.writeAsStringSync('old');
    var sweeps = 0;
    debugSweepExists = () async {
      if (++sweeps == 1) unregisterCoordinator(pages.path);
    };
    await ignoreFailure(nb.saveCopyElsewhere);
    expect(sweeps, greaterThanOrEqualTo(1), reason: 'a sweep was reached');
    expect(left.existsSync(), isTrue, reason: 'swept with no coordination');
    expect(File('${pages.path}/$a.assets/x.txt').existsSync(), isFalse);
  });

  test('R-5a: a tree move with the root released after the parent moved: the child is not moved', () async {
    final (nb, a, child) = await tree();
    var moved = 0;
    nb.syncHook = (point, path) async {
      if (point == 'move-after-rename' && ++moved == 1) release();
    };
    await ignoreFailure(() => nb.moveToFolder(a, extra.path));
    expect(
      moved,
      greaterThanOrEqualTo(1),
      reason: 'the parent was moved under the coordinator',
    );
    expect(
      File('${pages.path}/$child.canvas').existsSync(),
      isTrue,
      reason: 'the child was moved with no coordination',
    );
    expect(File('${extra.path}/$child.canvas').existsSync(), isFalse);
  });

  test('R-5b: a tree move with the root released before the child moves: the parent is not renamed back', () async {
    final (nb, a, _) = await tree();
    var reached = 0;
    nb.syncHook = (point, path) async {
      if (point == 'move-before-rename' && ++reached == 2) release();
    };
    await ignoreFailure(() => nb.moveToFolder(a, extra.path));
    expect(reached, 2, reason: 'the second page was reached');
    expect(
      File('${pages.path}/$a.canvas').existsSync(),
      isFalse,
      reason: 'renamed back with no coordination',
    );
    expect(File('${extra.path}/$a.canvas').existsSync(), isTrue);
  });

  test('R-6: Delete the original with the root released after the parent was deleted: the child stays', () async {
    final (nb, a, child) = await tree();
    await nb.createPage(
      folderPath: extra.path,
    ); // opens it, so the moved pages are closed
    Notebook.forceCopyMoveForTest = true;
    CopiedMove? kept;
    try {
      await nb.moveToFolder(a, extra.path);
    } on OriginalsKeptException catch (e) {
      kept = e.move;
    }
    expect(kept, isNotNull);
    var released = 0;
    coordinateWith(
      _After((paths) {
        if (released == 0 && paths.any((p) => p.endsWith('/pages/$a.canvas'))) {
          released++;
          release();
        }
      }),
    );
    await ignoreFailure(() => nb.deleteOriginals(kept!));
    expect(released, 1);
    expect(
      File('${pages.path}/$a.canvas').existsSync(),
      isFalse,
      reason: 'the parent was deleted under the coordinator',
    );
    expect(
      File('${pages.path}/$child.canvas').existsSync(),
      isTrue,
      reason: 'deleted with no coordination',
    );
  });

  // Deletes a page and puts another file at its path: not a page, so a copy published
  // beside it is not merged into it and stays there to be seen.
  Future<(Notebook, DeletedPages)> deletedAndReplaced() async {
    final nb = await make();
    final a = nb.currentId!;
    final other = await nb.createPage();
    await nb.open(other);
    await nb.flush();
    final deleted = await nb.delete(a);
    File('${pages.path}/$a.canvas').writeAsStringSync('another file');
    return (nb, deleted);
  }

  test('R-7: an Undo beside another file with the root released before the copy is published: no copy', () async {
    final (nb, deleted) = await deletedAndReplaced();
    var reached = 0;
    nb.syncHook = (point, path) async {
      if (point == 'undo-copy-before-publish' && ++reached == 1) release();
    };
    await ignoreFailure(() => nb.undoDelete(deleted));
    expect(
      reached,
      greaterThanOrEqualTo(1),
      reason: 'the copy reached its publication',
    );
    expect(undoCopies(), isEmpty, reason: 'published with no coordination');
  });

  test('R-7: a held page saved at exit with the root released before its copy is published: no copy', () async {
    final (nb, deleted) = await deletedAndReplaced();
    nb.syncHook = (point, path) async {
      if (point == 'undo-copy-before-publish') {
        throw const FileSystemException('not now');
      }
    };
    await ignoreFailure(() => nb.undoDelete(deleted));
    expect(nb.isHeldDelete(deleted), isTrue);
    expect(undoCopies(), isEmpty);
    var reached = 0;
    nb.syncHook = (point, path) async {
      if (point == 'undo-copy-before-publish' && ++reached == 1) release();
    };
    nb.questioner = (question, title) async => true;
    await nb.prepareToExit();
    expect(
      reached,
      greaterThanOrEqualTo(1),
      reason: 'the exit copy reached its publication',
    );
    expect(undoCopies(), isEmpty, reason: 'published with no coordination');
  });

  // A page with two hash-named files, deleted with its folder set aside in place.
  Future<(Notebook, Directory)> setAside() async {
    final nb = await make();
    final a = await nb.createPage();
    await nb.open(a);
    await nb.flush();
    giveAssets('${pages.path}/$a.assets', 2);
    Notebook.forceCopyMoveForTest = true;
    await nb.delete(a);
    final aside = [
      for (final e in pages.listSync())
        if (e is Directory && e.path.contains('$a.deleted-')) e,
    ].single;
    expect(filesIn(aside), hasLength(2));
    return (nb, aside);
  }

  test('R-8: expiry with the root released before the second file: the second file stays', () async {
    final (nb, aside) = await setAside();
    var reached = 0;
    nb.syncHook = (point, path) async {
      if (point == 'expiry-file' && ++reached == 2) release();
    };
    await nb.discardPendingDelete();
    expect(reached, 2, reason: 'the second file was reached');
    expect(
      filesIn(aside),
      hasLength(1),
      reason: 'deleted with no coordination',
    );
  });

  test('R-8: expiry with the root released after the last file: the folder is not removed', () async {
    final (nb, aside) = await setAside();
    var released = 0;
    coordinateWith(
      _After((paths) {
        if (released == 0 &&
            paths.any((p) => p.contains('.deleted-')) &&
            filesIn(aside).isEmpty) {
          released++;
          release();
        }
      }),
    );
    await nb.discardPendingDelete();
    expect(
      released,
      1,
      reason: 'both files were deleted under the coordinator',
    );
    expect(aside.existsSync(), isTrue, reason: 'removed with no coordination');
  });

  // A page template with two hash-named files.
  Future<(Notebook, TemplateItem, Directory)> template() async {
    final nb = await make();
    await nb.flush();
    final t = await nb.savePageAsTemplate(nb.currentId!, name: 'T');
    final assets = Directory('$real/app/templates/${t.id}.assets');
    giveAssets('${assets.path}/${t.page.id}', 2);
    final item = (await nb.listTemplates(TemplateKind.page)).items.single;
    return (nb, item, assets);
  }

  test('R-9: a template delete with the root released before the second file: the second file stays', () async {
    final (nb, item, assets) = await template();
    var reached = 0;
    nb.templateStepHook = (step) async {
      if (step == 'assetDelete' && ++reached == 2) release();
    };
    await ignoreFailure(() => nb.deleteTemplate(item));
    expect(reached, 2, reason: 'the second file was reached');
    expect(
      filesIn(assets),
      hasLength(1),
      reason: 'deleted with no coordination',
    );
  });

  test('R-9: a template delete with the root released after the template file went: its files stay', () async {
    final (nb, item, assets) = await template();
    final file = File(item.path);
    var released = 0;
    coordinateWith(
      _After((paths) {
        // Gone under its own name and under any aside name.
        bool left() => file.parent.listSync().any(
          (e) => e is File && e.path.contains('.notedtemplate'),
        );
        if (released == 0 &&
            paths.any((p) => p.contains('.notedtemplate')) &&
            !left()) {
          released++;
          release();
        }
      }),
    );
    await ignoreFailure(() => nb.deleteTemplate(item));
    expect(
      released,
      1,
      reason: 'the template file was deleted under the coordinator',
    );
    expect(file.existsSync(), isFalse);
    expect(
      filesIn(assets),
      hasLength(2),
      reason: 'deleted with no coordination',
    );
  });
}
