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
import 'package:noted/src/recovery_store.dart';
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

/// Hands each call's paths to [before], then runs it.
class _Before implements StorageCoordinator {
  _Before(this.before);

  final void Function(List<String> paths) before;

  @override
  Future<T> coordinate<T>(
    CoordinatedWrite write,
    Future<T> Function() body,
  ) {
    before([for (final i in write.intents) i.path.replaceAll('\\', '/')]);
    return body();
  }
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
    attachmentBeforeRemoveHook = null;
    debugSweepExists = null;
    for (final path in dataless) {
      debugUnmarkDataless(path);
    }
    dataless.clear();
    for (final nb in opened) {
      nb.syncHook = null;
      nb.templateStepHook = null;
      nb.templatePublishedHook = null;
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

  // A conflict copy of page [id] with one box more, and how often the page's
  // file holds that box.
  (File file, File copy, int Function() late) lateCopyOf(String id) {
    final file = File('${pages.path}/$id.canvas');
    final copy = File('${pages.path}/$id-DESKTOP-1.canvas')
      ..writeAsStringSync(
        writePage(
          readPage(file.readAsStringSync()).insertNode(
            BoxRecord.create(
              id: 'late',
              typeId: 'test.other',
              dataVersion: 1,
              bounds: const Bounds(300, 300, 100, 40),
              data: RawJson.encode({'n': 1}),
              snapshotText: 'late',
              rev: 'r-late',
            ),
          ),
        ),
      );
    return (file, copy, () => readPage(file.readAsStringSync()).nodes.where((n) => n.id == 'late').length);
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

  test('R-1 (discovery): a failed copy move keeps the attachments of a destination page that sync renamed', () async {
    release(); // no coordinator: any drive
    final (nb, a, child) = await tree();
    giveAssets('${pages.path}/$a.assets', 1);
    Notebook.forceCopyMoveForTest = true;
    final renamed = File('${extra.path}/Renamed by sync.canvas');
    attachmentAfterPublishHook = (src, target) async {
      File('${extra.path}/$a.canvas').renameSync(renamed.path);
      File('${extra.path}/$child.canvas').writeAsStringSync('in the way'); // the subpage can't be published
    };
    Object? error;
    try {
      await nb.moveToFolder(a, extra.path);
    } on Object catch (e) {
      error = e;
    }
    expect(readPage(renamed.readAsStringSync()).id, a, reason: 'the renamed page survives');
    expect(
      File('${extra.path}/$a.assets/${hashName(1)}').existsSync(),
      isTrue,
      reason: 'the surviving page lost its file',
    );
    expect(
      error,
      isA<NotebookException>().having((e) => e.message, 'message', contains('were kept')),
    );
  });

  test('R-1 (discovery): a failed copy move whose page arrives again between two files keeps the second', () async {
    release();
    final (nb, a, child) = await tree();
    giveAssets('${pages.path}/$a.assets', 2);
    Notebook.forceCopyMoveForTest = true;
    late String text; // the destination page, as it was published
    attachmentAfterPublishHook = (src, target) async {
      text = File('${extra.path}/$a.canvas').readAsStringSync();
      File('${extra.path}/$child.canvas').writeAsStringSync('in the way');
    };
    var looked = 0;
    attachmentBeforeRemoveHook = (path) async {
      if (++looked == 2) File('${extra.path}/$a (1).canvas').writeAsStringSync(text);
    };
    await ignoreFailure(() => nb.moveToFolder(a, extra.path));
    expect(looked, 2, reason: 'both files were looked at');
    expect(filesIn(Directory('${extra.path}/$a.assets')), hasLength(1), reason: 'the first went before the page came');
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

  test('a tree move refused and not put back with the root released: the folder is said to be busy, once', () async {
    final (nb, a, _) = await tree();
    await nb.createPage(parentId: a);
    await nb.open(a);
    await nb.flush();
    var reached = 0;
    nb.syncHook = (point, path) async {
      if (point == 'move-before-rename' && ++reached == 3) release();
    };
    Object? error;
    try {
      await nb.moveToFolder(a, extra.path);
    } on Object catch (e) {
      error = e;
    }
    expect(reached, 3, reason: 'two pages were moved');
    final said = (error! as NotebookException).message;
    expect(
      said,
      contains('2 pages stayed in ${extra.path}: the folder was busy.'),
    );
    expect('the folder was busy'.allMatches(said), hasLength(1));
    expect(said, isNot(contains('put back')));
  });

  test('a chosen page file not put back under its name as the root is released: the folder is said to be busy', () async {
    final (nb, a, child) = await tree();
    final chosen = File('${pages.path}/chosen.canvas')
      ..writeAsStringSync(File('${pages.path}/$a.canvas').readAsStringSync());
    await nb.filesChanged([chosen.path]);
    await nb.adoptUnlistedPageFile(chosen.path, a);
    await nb.checkFile(chosen.path);
    File('${extra.path}/$child.canvas').writeAsStringSync('in the way');
    var reached = 0;
    nb.syncHook = (point, path) async {
      if (point == 'move-before-rename' && ++reached == 2) release();
    };
    Object? error;
    try {
      await nb.moveToFolder(a, extra.path);
    } on Object catch (e) {
      error = e;
    }
    expect(reached, 2, reason: 'the first page was moved');
    expect(
      (error! as NotebookException).message,
      contains('1 page stayed in ${extra.path}: the folder was busy.'),
    );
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
  late DeletedPages letGo; // the delete of [setAside]
  Future<(Notebook, Directory)> setAside() async {
    final nb = await make();
    final a = await nb.createPage();
    await nb.open(a);
    await nb.flush();
    giveAssets('${pages.path}/$a.assets', 2);
    Notebook.forceCopyMoveForTest = true;
    letGo = await nb.delete(a);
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

  test('R-8: expiry with only a file under an aside name, the root released before the sweep: tried again once the root is back', () async {
    final (nb, aside) = await setAside();
    // What an interrupted delete left of the set-aside.
    for (final path in filesIn(aside)) {
      if (path.endsWith(hashName(1))) {
        File(path).renameSync('$path.4242-1a-2b.cas-old');
      } else {
        File(path).deleteSync();
      }
    }
    var released = 0;
    coordinateWith(
      _Before((paths) {
        if (released == 0 && paths.any((p) => p.contains('.deleted-'))) {
          released++;
          release();
        }
      }),
    );
    nb.discardDeleted(letGo);
    await until(() => released == 1, what: 'the sweep');
    await pumpEventQueue(times: 200);
    expect(filesIn(aside), hasLength(1), reason: 'moved with no coordination');
    registerCoordinator(real, _PassThrough());
    await nb.checkFile('${pages.path}/${nb.currentId}.canvas');
    await until(() => !aside.existsSync(), what: 'the expiry to finish');
  });

  // Codex discovery (folder-access) R-3: a refusal while the registration still
  // holds keeps the record, as a release does.
  test('R-3 (discovery): expiry whose sweep is refused once, the registration kept: the next check finishes it', () async {
    final (nb, aside) = await setAside();
    // What an interrupted delete left of the set-aside.
    for (final path in filesIn(aside)) {
      if (path.endsWith(hashName(1))) {
        File(path).renameSync('$path.4242-1a-2b.cas-old');
      } else {
        File(path).deleteSync();
      }
    }
    var refused = 0;
    coordinateWith(
      _Before((paths) {
        if (refused == 0 && paths.any((p) => p.endsWith('.cas-old'))) {
          refused++;
          throw StorageBusy(StorageBusyReason.coordination, paths);
        }
      }),
    );
    nb.discardDeleted(letGo);
    await until(() => refused == 1, what: 'the sweep');
    await pumpEventQueue(times: 200);
    expect(filesIn(aside), hasLength(1), reason: 'refused');
    await nb.checkFile('${pages.path}/${nb.currentId}.canvas');
    await until(() => !aside.existsSync(), what: 'the expiry to finish');
  });

  test('R-3 (discovery): expiry whose folder removal is refused once, the registration kept: the next check finishes it', () async {
    final (nb, aside) = await setAside();
    final folder = aside.parent.path.replaceAll('\\', '/');
    var refused = 0;
    coordinateWith(
      _Before((paths) {
        if (refused == 0 && filesIn(aside).isEmpty && paths.length == 1 && paths.single == folder) {
          refused++;
          throw StorageBusy(StorageBusyReason.coordination, paths);
        }
      }),
    );
    await nb.discardPendingDelete();
    expect(refused, 1, reason: 'the removal of the empty folder');
    expect(aside.existsSync(), isTrue);
    await nb.checkFile('${pages.path}/${nb.currentId}.canvas');
    await until(() => !aside.existsSync(), what: 'the expiry to finish');
  });

  test('R-3 (discovery): expiry whose removal of the folder in deleted-attachments is refused once: the next check finishes it', () async {
    final nb = await make();
    final a = await nb.createPage();
    await nb.open(a);
    await nb.flush();
    giveAssets('${pages.path}/$a.assets', 1);
    await nb.delete(a);
    final held = Directory('$real/app/deleted-attachments').listSync().single as Directory; // of this delete
    final folder = held.parent.path.replaceAll('\\', '/');
    expect(filesIn(held), hasLength(1), reason: 'control: set aside there');
    var refused = 0;
    coordinateWith(
      _Before((paths) {
        if (refused == 0 && held.listSync().isEmpty && paths.length == 1 && paths.single == folder) {
          refused++;
          throw StorageBusy(StorageBusyReason.coordination, paths);
        }
      }),
    );
    await nb.discardPendingDelete();
    expect(refused, 1, reason: 'the removal of the folder that held it');
    expect(held.existsSync(), isTrue);
    await nb.checkFile('${pages.path}/${nb.currentId}.canvas');
    await until(() => !held.existsSync(), what: 'the expiry to finish');
  });

  test('R-8: expiry in a folder removed from the app meanwhile: the set-aside is kept, and nothing is thrown', () async {
    final (nb, a, _) = await tree();
    await nb.moveToFolder(a, extra.path);
    await nb.createPage(); // opens it, so the moved pages are closed
    await nb.flush();
    giveAssets('${extra.path}/$a.assets', 1);
    Notebook.forceCopyMoveForTest = true;
    await nb.delete(a);
    Notebook.forceCopyMoveForTest = false;
    List<Directory> asides() => [
      for (final e in extra.listSync())
        if (e is Directory && e.path.contains('.deleted-')) e,
    ];
    expect(asides(), hasLength(1));
    final expiry = nb.discardPendingDelete(); // waits for the files it held
    await nb.removeStandaloneFolder(extra.path);
    await expiry;
    expect(filesIn(asides().single), hasLength(1));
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

  const templateBusy =
      'The template was deleted; the folder is busy, so any files that are left were kept.';

  test('a template deleted with the root released before its files go: a notice says they were kept', () async {
    final (nb, item, assets) = await template();
    final notices = <String>[];
    final sub = nb.attachmentNotices.listen(notices.add);
    addTearDown(sub.cancel);
    nb.templateStepHook = (step) async {
      if (step == 'assetsSweep') release();
    };
    await nb.deleteTemplate(item); // the file is gone: not an error
    await until(() => notices.isNotEmpty, what: 'the notice');
    expect(notices, [templateBusy]);
    expect(File(item.path).existsSync(), isFalse);
    expect(filesIn(assets), hasLength(2));
  });

  // Codex discovery (folder-access) R-4.
  test('R-4 (discovery): a template deleted with the root released after the first of its files went: the notice says what is left was kept', () async {
    final (nb, item, assets) = await template();
    final notices = <String>[];
    final sub = nb.attachmentNotices.listen(notices.add);
    addTearDown(sub.cancel);
    var reached = 0;
    nb.templateStepHook = (step) async {
      if (step == 'assetDelete' && ++reached == 2) release();
    };
    await nb.deleteTemplate(item);
    await until(() => notices.isNotEmpty, what: 'the notice');
    expect(filesIn(assets), hasLength(1), reason: 'control: one went, one stays');
    expect(notices, [templateBusy]);
  });

  test('a template deleted whose file can not be removed: a notice, not a failed delete', () async {
    final (nb, item, assets) = await template();
    final notices = <String>[];
    final sub = nb.attachmentNotices.listen(notices.add);
    addTearDown(sub.cancel);
    nb.templateStepHook = (step) async {
      if (step == 'assetDelete') {
        throw const FileSystemException(
          'Cannot delete file',
          'x',
          OSError('Access is denied', 5),
        );
      }
    };
    await nb.deleteTemplate(item); // the file is gone: not an error
    await until(() => notices.isNotEmpty, what: 'the notice');
    expect(notices, [
      'The template was deleted; some of its files could not be removed (Access is denied).',
    ]);
    expect(File(item.path).existsSync(), isFalse);
    expect(filesIn(assets), hasLength(2));
  });

  test('a template save that fails with its file changed since: the error does not say it is listed', () async {
    final nb = await make();
    await nb.flush();
    nb.templatePublishedHook = (path) async {
      File(path).writeAsStringSync('not a template');
      throw const FileSystemException('not now');
    };
    await expectLater(
      nb.savePageAsTemplate(nb.currentId!, name: 'T'),
      throwsA(
        isA<NotebookException>().having(
          (e) => e.message,
          'message',
          'Could not save the template: not now. Even so, the template file was saved.',
        ),
      ),
    );
    expect((await nb.listTemplates(TemplateKind.page)).items.where((i) => !i.builtIn), isEmpty);
  });

  test('a template save that fails and is rolled back: the error is the save\'s own', () async {
    final nb = await make();
    await nb.flush();
    nb.templatePublishedHook = (path) async =>
        throw const FileSystemException('not now');
    await expectLater(
      nb.savePageAsTemplate(nb.currentId!, name: 'T'),
      throwsA(
        isA<NotebookException>().having(
          (e) => e.message,
          'message',
          'Could not save the template: not now',
        ),
      ),
    );
    expect(filesIn(Directory('$real/app/templates')), isEmpty);
  });

  // A save that fails after its template file was published, the root released.
  void failPublished(Notebook nb) {
    nb.templatePublishedHook = (path) async {
      release();
      throw const FileSystemException('not now');
    };
  }

  test('a page saved as a template that fails after a release: the template file and its copies stay', () async {
    final nb = await make();
    final a = nb.currentId!;
    await nb.flush();
    giveAssets('${pages.path}/$a.assets', 2);
    failPublished(nb);
    await expectLater(
      nb.savePageAsTemplate(a, name: 'T'),
      throwsA(isA<NotebookException>()),
    );
    final left = filesIn(Directory('$real/app/templates'));
    expect(
      left.where((p) => p.endsWith('.notedtemplate')),
      hasLength(1),
      reason: 'the template file was deleted with no coordination',
    );
    expect(left.where((p) => p.endsWith('.bin')), hasLength(2));
  });

  // A binder of two pages, each with a file of its own.
  Future<(Notebook, BinderSection)> binder() async {
    final nb = await make();
    final section = await nb.addBinder(
      (await Directory('$real/src').create()).path,
    );
    for (var n = 1; n <= 2; n++) {
      final id = await nb.createPage(binderPath: section.path);
      await nb.flush();
      final folder = Directory('${section.path}/$id.assets')..createSync();
      File('${folder.path}/${hashName(n)}').writeAsBytesSync(bytesOf(n));
    }
    return (nb, section);
  }

  test('a binder saved as a template that fails after a release: the template file and its copies stay', () async {
    final (nb, section) = await binder();
    failPublished(nb);
    await expectLater(
      nb.saveBinderAsTemplate(section.path, name: 'T'),
      throwsA(isA<NotebookException>()),
    );
    final left = filesIn(Directory('$real/app/templates'));
    expect(
      left.where((p) => p.endsWith('.notedtemplate')),
      hasLength(1),
      reason: 'the template file was deleted with no coordination',
    );
    expect(left.where((p) => p.endsWith('.bin')), hasLength(2));
  });

  // A save that ended with an error and left its template says why, and that.
  final saysSaved = throwsA(
    isA<NotebookException>().having(
      (e) => e.message,
      'message',
      'Could not save the template: not now. Even so, the template was saved and stays listed.',
    ),
  );

  test('a page or binder saved as a template that fails after a release: the error says the template was saved', () async {
    final (nb, section) = await binder();
    failPublished(nb);
    await expectLater(
      nb.savePageAsTemplate(nb.currentId!, name: 'T'),
      saysSaved,
    );
    registerCoordinator(real, _PassThrough());
    await expectLater(
      nb.saveBinderAsTemplate(section.path, name: 'B'),
      saysSaved,
    );
    nb.templatePublishedHook = null;
    registerCoordinator(real, _PassThrough());
    for (final kind in TemplateKind.values) {
      final listed = (await nb.listTemplates(kind)).items;
      expect(listed.where((i) => !i.builtIn), hasLength(1), reason: '$kind');
    }
  });

  test('a binder saved as a template with the root released after the first page\'s files: the second page\'s are not copied', () async {
    final (nb, section) = await binder();
    var copied = 0;
    attachmentAfterPublishHook = (src, target) async {
      if (++copied == 1) release();
    };
    await expectLater(
      nb.saveBinderAsTemplate(section.path, name: 'T'),
      throwsA(isA<NotebookException>()),
    );
    expect(copied, 1, reason: 'copied with no coordination');
    expect(
      filesIn(Directory('$real/app/templates')).where((p) => p.endsWith('.bin')),
      hasLength(1),
    );
  });

  test('a binder from a template with only the templates released after the first page: the second page\'s leftover is not swept', () async {
    final (nb, section) = await binder();
    final t = await nb.saveBinderAsTemplate(section.path, name: 'T');
    release();
    final templates = '$real/app/templates';
    registerCoordinator(templates, _PassThrough());
    final folders = [
      for (final e in Directory('$templates/${t.id}.assets').listSync())
        if (e is Directory) e,
    ];
    expect(folders, hasLength(2));
    for (final f in folders) {
      File('${f.path}/x.txt.4242-1a-2b.cas-old').writeAsStringSync('old');
    }
    attachmentAfterPublishHook = (src, target) async =>
        unregisterCoordinator(templates);
    final made = await Directory('$real/made').create();
    await ignoreFailure(
      () => nb.createBinderFromTemplate(t, made.path, openCover: false),
    );
    expect(
      filesIn(Directory(templates)).where((p) => p.endsWith('.cas-old')),
      hasLength(1),
      reason: 'the second folder was swept with no coordination',
    );
  });

  test('a new binder from a template whose folder is released before its file is written: the emptied folder stays', () async {
    final (nb, section) = await binder();
    final t = await nb.saveBinderAsTemplate(section.path, name: 'T');
    final folder = Directory('${nb.defaultBinderFolderPath}/T');
    var released = 0;
    coordinateWith(
      _Before((paths) {
        // The first write inside the folder: the binder file.
        if (released == 0 &&
            folder.existsSync() &&
            paths.any((p) => p.contains('/binders/T/'))) {
          released++;
          release();
        }
      }),
    );
    await expectLater(
      nb.createBinderFromTemplateInDefault(t),
      throwsA(isA<NotebookException>()),
    );
    expect(released, 1);
    expect(folder.existsSync(), isTrue, reason: 'removed with no coordination');
    expect(filesIn(folder), isEmpty);
  });

  for (final fromTemplate in [false, true]) {
    test('a new binder${fromTemplate ? ' from a template' : ''} with the root released once its folder is made: busy, and nothing is written into it', () async {
      final (nb, section) = await binder();
      final t = await nb.saveBinderAsTemplate(section.path, name: 'T');
      final folder = Directory('${nb.defaultBinderFolderPath}/T');
      var released = 0;
      coordinateWith(
        _After((_) {
          if (released == 0 && folder.existsSync()) {
            released++;
            release();
          }
        }),
      );
      await expectLater(
        fromTemplate
            ? nb.createBinderFromTemplateInDefault(t)
            : nb.createBinder(name: 'T'),
        throwsA(
          isA<NotebookException>().having(
            (e) => e.message,
            'message',
            'Could not create the binder: the folder is busy. Try again.',
          ),
        ),
      );
      expect(released, 1);
      expect(filesIn(folder), isEmpty, reason: 'written with no coordination');
      expect(folder.existsSync(), isTrue, reason: 'removed with no coordination');
      expect([for (final b in nb.binders) b.path], [section.path]);
    });
  }

  // A deleted page whose folder went to `deleted-attachments`.
  Future<(Notebook, String, DeletedPages, Directory)> trashed() async {
    final nb = await make();
    final a = await nb.createPage();
    await nb.open(a);
    await nb.flush();
    giveAssets('${pages.path}/$a.assets', 1);
    final deleted = await nb.delete(a);
    final trash = Directory('$real/app/deleted-attachments');
    expect(filesIn(trash), hasLength(1));
    return (nb, a, deleted, Directory(trash.listSync().single.path));
  }

  test('an Undo with the root released after its files came back: the page is held, and the emptied folder stays', () async {
    final (nb, a, deleted, trash) = await trashed();
    var released = 0;
    coordinateWith(
      _After((paths) {
        if (released == 0 && filesIn(trash).isEmpty) {
          released++;
          release();
        }
      }),
    );
    await expectLater(
      nb.undoDelete(deleted),
      throwsA(isA<PagesNotRestoredException>()),
    );
    expect(released, 1);
    expect(filesIn(Directory('${pages.path}/$a.assets')), hasLength(1));
    expect(
      File('${pages.path}/$a.canvas').existsSync(),
      isFalse,
      reason: 'written with no coordination',
    );
    expect(trash.existsSync(), isTrue, reason: 'removed with no coordination');
    registerCoordinator(real, _PassThrough());
    await nb.undoDelete(deleted);
    expect(File('${pages.path}/$a.canvas').existsSync(), isTrue);
    expect(filesIn(Directory('${pages.path}/$a.assets')), hasLength(1));
  });

  test('an Undo with the root released before anything came back: the message does not say the page was brought back', () async {
    final (nb, a, deleted, trash) = await trashed();
    coordinateWith(_Before((_) => release()));
    final title = deleted.pages.single.meta.title;
    await expectLater(
      nb.undoDelete(deleted),
      throwsA(
        isA<PagesNotRestoredException>().having(
          (e) => e.message.replaceAll(r'\', '/'), // Windows mixes the two
          'message',
          allOf(
            startsWith('"${title.isEmpty ? 'Untitled' : title}" could not be written back. The attachments of one page could not be restored completely. '),
            contains('What could not be restored is still saved in ${trash.path.replaceAll(r'\', '/')}'),
            isNot(contains('brought back')),
          ),
        ),
      ),
    );
    expect(File('${pages.path}/$a.canvas').existsSync(), isFalse);
    expect(filesIn(trash), hasLength(1));
  });

  test('files put back by the scan with the root released after them: the emptied folder stays', () async {
    final nb = await make();
    final a = nb.currentId!;
    await nb.flush();
    final trash = Directory('$real/app/deleted-attachments/aaaabbbbccccdddd');
    giveAssets('${trash.path}/$a.assets', 1);
    var released = 0;
    coordinateWith(
      _After((paths) {
        if (released == 0 && filesIn(trash).isEmpty) {
          released++;
          release();
        }
      }),
    );
    await nb.checkFolders();
    await until(
      () => filesIn(Directory('${pages.path}/$a.assets')).isNotEmpty,
      what: 'the put-back',
    );
    await nb.checkFolders(); // after the put-back's clean-up
    expect(released, 1);
    expect(trash.existsSync(), isTrue, reason: 'removed with no coordination');
  });

  test('a failed delete with the root released after its files went back: the trash folder stays', () async {
    final nb = await make();
    final a = nb.currentId!;
    await nb.flush();
    giveAssets('${pages.path}/$a.assets', 1);
    final trash = Directory('$real/app/deleted-attachments');
    var failed = 0, released = 0;
    coordinateWith(
      _After((paths) {
        if (failed > 0 && released == 0 && filesIn(trash).isEmpty) {
          released++;
          release();
        }
      }),
    );
    nb.syncHook = (point, path) async {
      if (point != 'delete-before-unlink') return;
      failed++;
      throw const FileSystemException('not now');
    };
    await ignoreFailure(() => nb.delete(a));
    expect((failed, released), (1, 1));
    expect(filesIn(Directory('${pages.path}/$a.assets')), hasLength(1));
    expect(trash.listSync(), hasLength(1), reason: 'removed with no coordination');
  });

  test('a page set aside with the root released and its binder unreadable: the folder made for it stays', () async {
    final (nb, section) = await binder();
    final id = nb.currentId!;
    final file = File('${section.path}/$binderFileName');
    final text = file.readAsStringSync();
    var reached = 0;
    nb.syncHook = (point, path) async {
      if (point != 'move-dir-before-lock' || ++reached > 1) return;
      release();
      file.writeAsStringSync('not a binder');
    };
    await ignoreFailure(() => nb.delete(id));
    nb.syncHook = null;
    file.writeAsStringSync(text);
    expect(reached, greaterThanOrEqualTo(1));
    expect(
      Directory('$real/app/deleted-attachments').listSync(),
      hasLength(1),
      reason: 'removed with no coordination',
    );
  });

  test('a kept edit whose page was spoilt, with the root released before its copy is published: no copy', () async {
    const id = 'aaaabbbbccccdddd';
    final file = File('${pages.path}/$id.canvas');
    final base = NotedPage.create(
      PageMeta.create(id: id, title: 'Base', order: 0),
    );
    file.writeAsStringSync(writePage(base));
    final rec = await Directory('$real/app/recovery').create(recursive: true);
    await RecoveryStore(rec).write(
      folder: pages.path,
      page: base.withMeta(base.meta.withTitle('Mine')),
      baseText: writePage(base),
      time: DateTime.now(),
    );
    final nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('$real/app/binders.json'),
      recoveryDirectory: rec,
    );
    opened.add(nb);
    var reached = 0;
    nb.syncHook = (point, path) async {
      if (point == 'recover-published') file.writeAsStringSync('{ nope');
      if (point == 'undo-copy-before-publish' && ++reached == 1) release();
    };
    await nb.load();
    expect(reached, 1, reason: 'the copy reached its publication');
    expect(undoCopies(), isEmpty, reason: 'published with no coordination');
    expect(
      filesIn(rec).where((p) => p.endsWith('.entry')),
      hasLength(1),
      reason: 'the edit is still kept',
    );
  });

  // A page, and the folder of files kept for it in recovery; they land when a
  // notebook is loaded.
  (String, Directory) keptFor() {
    const id = 'aaaabbbbccccdddd';
    File('${pages.path}/$id.canvas').writeAsStringSync(
      writePage(NotedPage.create(PageMeta.create(id: id, title: 'P', order: 0))),
    );
    return (id, Directory('$real/app/recovery/$id.assets'));
  }

  test('kept files with the root released before their folder is swept: the leftover is not put back', () async {
    final (a, kept) = keptFor();
    kept.createSync(recursive: true);
    final left = File('${kept.path}/x.txt.4242-1a-2b.cas-old')
      ..writeAsStringSync('old');
    var released = 0;
    coordinateWith(
      _After((paths) {
        // The page's folder was just made for the landing.
        if (released == 0 && Directory('${pages.path}/$a.assets').existsSync()) {
          released++;
          release();
        }
      }),
    );
    await make();
    expect(released, 1);
    expect(left.existsSync(), isTrue, reason: 'swept with no coordination');
  });

  test('kept files with the root released after the last one landed: their folder is not removed', () async {
    final (a, kept) = keptFor();
    giveAssets(kept.path, 1);
    var released = 0;
    coordinateWith(
      _After((paths) {
        if (released == 0 && filesIn(kept).isEmpty) {
          released++;
          release();
        }
      }),
    );
    await make();
    expect(released, 1, reason: 'the kept file was deleted under the coordinator');
    expect(filesIn(Directory('${pages.path}/$a.assets')), hasLength(1));
    expect(kept.existsSync(), isTrue, reason: 'removed with no coordination');
  });

  // The page merged with its copy: open on screen, or closed.
  for (final open in [true, false]) {
    test('a conflict copy merged into the ${open ? 'open' : 'closed'} page with the root released after the page is written: the copy stays, and merges once', () async {
      final nb = await make();
      final a = nb.currentId!;
      await nb.flush();
      if (!open) await nb.createPage(); // opens it, so [a] is closed
      await nb.flush();
      final file = File('${pages.path}/$a.canvas');
      final copy = File('${pages.path}/$a-DESKTOP-1.canvas')
        ..writeAsStringSync(
          writePage(
            readPage(file.readAsStringSync()).insertNode(
              BoxRecord.create(
                id: 'late',
                typeId: 'test.other',
                dataVersion: 1,
                bounds: const Bounds(300, 300, 100, 40),
                data: RawJson.encode({'n': 1}),
                snapshotText: 'late',
                rev: 'r-late',
              ),
            ),
          ),
        );
      int late() => readPage(
        file.readAsStringSync(),
      ).nodes.where((n) => n.id == 'late').length;
      var released = 0;
      nb.syncHook = (point, path) async {
        if (point == 'copy-merged' && ++released == 1) release();
      };
      await nb.checkFile(copy.path);
      expect(released, 1);
      expect(late(), 1, reason: 'the page was written before the release');
      expect(copy.existsSync(), isTrue, reason: 'deleted with no coordination');
      registerCoordinator(real, _PassThrough());
      await nb.checkFolders();
      await until(() => !copy.existsSync(), what: 'the copy to be merged again');
      await nb.flush();
      expect(late(), 1);
    });
  }

  // Codex discovery (folder-access) R-2: the merged page rides the merge's own
  // check, so a release before it is written writes nothing.
  test('R-2 (discovery): a conflict copy merged into the closed page with the root released before the page is written: nothing is written', () async {
    final nb = await make();
    final a = nb.currentId!;
    await nb.flush();
    await nb.createPage(); // opens it, so [a] is closed
    await nb.flush();
    final (file, copy, late) = lateCopyOf(a);
    final was = file.readAsStringSync();
    var released = 0;
    nb.syncHook = (point, path) async {
      if (point == 'original-read' && ++released == 1) release();
    };
    await nb.checkFile(copy.path);
    expect(released, 1);
    expect(file.readAsStringSync(), was, reason: 'written with no coordination');
    expect(copy.existsSync(), isTrue);
    expect(nb.pendingReconcileForTest.single.kind, PendingKind.transient, reason: 'as a busy delete of the copy');
    expect(nb.trouble.isTrouble, isFalse);
    registerCoordinator(real, _PassThrough());
    await nb.checkFolders();
    await until(() => !copy.existsSync(), what: 'the copy to be merged again');
    await nb.flush();
    expect(late(), 1);
  });

  // The page on screen is saved by its own save, which also holds what the user
  // typed: an operation of its own, never refused by the merge's check.
  test('R-2 (discovery): a conflict copy merged into the open page with the root released before the page is saved: no edit is lost, and the copy stays', () async {
    final nb = await make();
    final a = nb.currentId!;
    await nb.flush();
    final (file, copy, late) = lateCopyOf(a);
    final typed = nb.current!.createBoxAt(const Bounds(40, 400, 200, 40));
    nb.conflictMergeHook = (merged) {
      nb.conflictMergeHook = null;
      release();
      return merged;
    };
    await nb.checkFile(copy.path);
    expect(nb.conflictMergeHook, isNull, reason: 'control: released between the merge and the save');
    expect(copy.existsSync(), isTrue, reason: 'deleted with no coordination');
    expect(nb.trouble.isTrouble, isFalse);
    registerCoordinator(real, _PassThrough());
    await nb.checkFolders();
    await until(() => !copy.existsSync(), what: 'the copy to be merged again');
    await nb.flush();
    expect(late(), 1);
    expect(nb.current!.page.nodes.map((n) => n.id), containsAll(['late', typed.id]));
  });

  test('a merged conflict copy with the root released while it is kept in recovery: the copy stays', () async {
    final nb = await make();
    final a = nb.currentId!;
    await nb.flush();
    await nb.createPage(); // opens it, so [a] is closed
    await nb.flush();
    final page = readPage(File('${pages.path}/$a.canvas').readAsStringSync());
    final copy = File('${pages.path}/$a-DESKTOP-1.canvas')
      ..writeAsStringSync(
        writePage(
          page.insertNode(
            BoxRecord.create(
              id: 'late',
              typeId: 'test.other',
              dataVersion: 1,
              bounds: const Bounds(300, 300, 100, 40),
              data: RawJson.encode({'n': 1}),
              snapshotText: 'late',
              rev: 'r-late',
            ),
          ),
        ),
      );
    var merged = false, released = 0;
    nb.syncHook = (point, path) async {
      if (point == 'copy-merged') merged = true;
    };
    // The clock is read when the recovery entry of the copy is made.
    nb.now = () {
      if (merged && released == 0) {
        released++;
        release();
      }
      return DateTime.now();
    };
    await nb.checkFile(copy.path);
    expect(released, 1, reason: 'the copy was being kept in recovery');
    expect(copy.existsSync(), isTrue, reason: 'deleted with no coordination');
  });
}
