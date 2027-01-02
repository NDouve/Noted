// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Run 2026-12-18-01, task 1b (Codex run-diff 8, the findings the t2c branch
// introduced): a rollback or a later step of an operation runs under the check
// the operation took when it decided, and never removes what a published page
// refers to. Each test changes the registration or the file after the decision
// and checks what is on disk.

import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths, debugMarkDataless;

import 'support/notebook_folder.dart';
import 'support/user_move.dart';

/// Runs every call's body at once.
class _PassThrough implements StorageCoordinator {
  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) => body();
}

/// Runs each call; after one whose intent names a file with [suffix] has run, marks that
/// file as not downloaded (a page that went dataless right after its publish).
class _DatalessAfter implements StorageCoordinator {
  _DatalessAfter(this.suffix);

  final String suffix;

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) async {
    final r = await body();
    for (final i in write.intents) {
      final at = i.path.indexOf(suffix);
      if (at < 0) continue;
      final target = i.path.substring(0, at + suffix.length); // the temporary name starts with the target
      if (File(target).existsSync()) debugMarkDataless(target);
    }
    return r;
  }
}

/// A store whose page deletes run [onFinalRead] during the verification read of the
/// moved-aside file (the root released after the move aside, before the unlink).
class _ReleasingStore extends PageStore {
  _ReleasingStore(super.directory, this.onFinalRead);

  final void Function() onFinalRead;

  @override
  Future<DeleteResult> deleteIfUnchanged(
    String pageId,
    String expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    Future<void> Function()? beforeDelete,
    void Function()? beforeRestore,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    CoordinationCheck? expect,
  }) => super.deleteIfUnchanged(
    pageId,
    expectedText,
    beforeMoveAside: beforeMoveAside,
    afterRead: afterRead,
    beforeDelete: beforeDelete,
    beforeRestore: beforeRestore,
    beforeAsideDelete: beforeAsideDelete,
    beforeFinalCheck: beforeFinalCheck,
    afterFinalRead: (path) async {
      onFinalRead();
      await afterFinalRead?.call(path);
    },
    expect: expect,
  );
}

void main() {
  late Directory root;
  late String real;
  late Directory pages;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_round8_check');
    real = root.resolveSymbolicLinksSync();
    pages = await Directory('$real/pages').create();
    registerCoordinator(real, _PassThrough());
    Notebook.pairRetryDelay = const Duration(milliseconds: 10);
  });
  tearDown(() async {
    Notebook.pairRetryDelay = const Duration(milliseconds: 500);
    Notebook.forceCopyMoveForTest = false;
    attachmentBeforePublishHook = null;
    attachmentAfterPublishHook = null;
    attachmentAfterSetAsideHook = null;
    attachmentPublishHook = null;
    debugDatalessPaths = null;
    debugResetCoordination();
    await deleteTestFolder(root);
  });

  final opened = <Notebook>[];
  tearDown(() async {
    for (final nb in opened) {
      nb.syncHook = null;
      await nb.flush();
      nb.dispose();
    }
    opened.clear();
  });

  Future<Notebook> make({Future<String?> Function()? pick, Duration? backoff, PageStore? store}) async {
    final nb = Notebook(
      store ?? PageStore(pages),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('$real/app/binders.json'),
      templatesDirectory: Directory('$real/app/templates'),
      pickFolder: pick,
      backoffFirst: backoff ?? const Duration(seconds: 2),
      cacheDirectory: Directory('$real/cache'),
    );
    opened.add(nb);
    await nb.load();
    return nb;
  }

  List<String> binFiles(Directory d) => [
    for (final e in d.listSync(recursive: true)) if (e is File && e.path.endsWith('.bin')) e.path,
  ];

  test('R-1: Save a copy whose published page can not be read back keeps the attachments of that page', () async {
    final dest = await Directory('$real/dest').create();
    final nb = await make(pick: () async => dest.path);
    final a = nb.currentId!;
    await nb.flush();
    Directory('${pages.path}/$a.assets').createSync();
    File('${pages.path}/$a.assets/f.bin').writeAsBytesSync([1, 2, 3]);
    unregisterCoordinator(real);
    registerCoordinator(real, _DatalessAfter('.canvas'));
    try {
      await nb.saveCopyElsewhere();
    } on Object {
      // Busy: what matters is what is on disk.
    }
    final canvases = [for (final e in dest.listSync()) if (e.path.endsWith('.canvas')) e.path];
    expect(canvases, isNotEmpty, reason: 'the page was published');
    expect(binFiles(dest), hasLength(1), reason: 'the published page lost its attachment');
  });

  test('R-4: Save a copy with only the source released before its sweep: the source folder is not swept', () async {
    final outside = await Directory.systemTemp.createTemp('noted_round8_dest');
    addTearDown(() => deleteTestFolder(outside));
    final nb = await make(pick: () async => outside.path);
    final a = nb.currentId!;
    await nb.flush();
    final bytes = Uint8List.fromList([1, 2, 3, 4]);
    final name = attachmentFileName(contentHash(bytes), 'txt');
    Directory('${pages.path}/$a.assets').createSync();
    final left = File('${pages.path}/$a.assets/$name.1700000000000-1.tmp')..writeAsBytesSync(bytes);
    debugSweepExists = () async {
      debugSweepExists = null;
      unregisterCoordinator(real); // the source only: the destination is under no root
    };
    try {
      await nb.saveCopyElsewhere();
    } on Object {
      // Busy or not: what matters is the source folder.
    }
    debugSweepExists = null;
    expect(File('${pages.path}/$a.assets/$name').existsSync(), isFalse, reason: 'the source was swept with no coordination');
    expect(left.existsSync(), isTrue);
  });

  test('R-3 (discovery): a published copy that can not be read back names the attachment that did not arrive', () async {
    final dest = await Directory('$real/dest').create();
    final nb = await make(pick: () async => dest.path);
    final a = nb.currentId!;
    final bytes = Uint8List.fromList(utf8.encode('a file to attach'));
    final made = await const FileModule().createFromFile(IncomingFile('a.txt', bytes), nb.attachments!);
    final (data, size) = made!;
    const codec = FileCodec();
    nb.current!.insertBox(commitBox(createBox(codec, Bounds(10, 10, size.width, size.height)), codec, data));
    await nb.flush();
    final name = '${contentHash(bytes)}.txt';
    Directory('${pages.path}/$a.assets').deleteSync(recursive: true); // the original's file is gone
    unregisterCoordinator(real);
    registerCoordinator(real, _DatalessAfter('.canvas'));
    String said = '';
    try {
      said = await nb.saveCopyElsewhere();
    } on NotebookException catch (e) {
      said = e.message;
    }
    expect(said, contains(name), reason: 'the missing attachment is not named');
    expect(said, contains("couldn't be checked"), reason: 'the busy read-back is not said');
  });


  test('V-1: a binder from a template with only the template folder released before its sweep: it is not swept', () async {
    final nb = await make();
    final src = await Directory('$real/src').create();
    final section = await nb.addBinder(src.path);
    final id = await nb.createPage(binderPath: section.path);
    await nb.flush();
    final t = await nb.saveBinderAsTemplate(section.path, name: 'Tpl');
    await nb.removeBinder(section.path);
    final bytes = Uint8List.fromList([1, 2, 3, 4]);
    final name = attachmentFileName(contentHash(bytes), 'txt');
    final assetsOfTemplate = await Directory('$real/app/templates/${t.id}.assets/${t.pages.first.id}').create(recursive: true);
    final left = File('${assetsOfTemplate.path}/$name.1700000000000-1.tmp')..writeAsBytesSync(bytes);
    final outside = await Directory.systemTemp.createTemp('noted_round8_made');
    addTearDown(() => deleteTestFolder(outside));
    debugSweepExists = () async {
      debugSweepExists = null;
      unregisterCoordinator(real); // the template folder only: the new binder is under no root
    };
    try {
      await nb.createBinderFromTemplate(t, outside.path, openCover: false);
    } on Object {
      // Busy or not: what matters is the template folder.
    }
    debugSweepExists = null;
    expect(id, isNotEmpty);
    expect(File('${assetsOfTemplate.path}/$name').existsSync(), isFalse, reason: 'the template folder was swept with no coordination');
    expect(left.existsSync(), isTrue);
  });

  // A subpage of `a` stored in the other standalone folder, each with an attachment in its folder.
  Future<(Notebook, String, String, Directory)> splitTree() async {
    final extra = await Directory('$real/Elsewhere').create();
    final nb = await make(backoff: const Duration(milliseconds: 50));
    await nb.addStandaloneFolder(extra.path);
    final a = await nb.createPage();
    final sub = await nb.createPage(parentId: a);
    await nb.flush();
    await userMove(File('${pages.path}/$sub.canvas'), '${extra.path}/$sub.canvas');
    await nb.checkFile('${pages.path}/$sub.canvas');
    await nb.checkFile('${extra.path}/$sub.canvas');
    Directory('${pages.path}/$a.assets').createSync();
    File('${pages.path}/$a.assets/p.txt').writeAsStringSync('parent attachment');
    Directory('${extra.path}/$sub.assets').createSync();
    File('${extra.path}/$sub.assets/c.txt').writeAsStringSync('child attachment');
    return (nb, a, sub, extra);
  }

  test('V R-1: the child\'s folder removed and released during its final read: the parent\'s Undo still works', () async {
    final (nb, a, sub, extra) = await splitTree();
    Notebook.forceCopyMoveForTest = true; // set aside in place
    debugBeforeCompare = (target) {
      if (!target.endsWith('$sub.canvas')) return;
      debugBeforeCompare = null;
      File(target).writeAsStringSync('${File(target).readAsStringSync()} '); // changed on another device
      unawaited(nb.removeStandaloneFolder(extra.path));
      unregisterCoordinator(real);
    };
    DeletedPages? deleted;
    try {
      deleted = await nb.delete(a);
    } on NotebookException {
      // Refused for the child: the parent was deleted before.
    }
    debugBeforeCompare = null;
    Notebook.forceCopyMoveForTest = false;
    expect(File('${pages.path}/$a.canvas').existsSync(), isFalse, reason: 'the parent was deleted');
    expect(deleted, isNotNull, reason: 'the delete left before the parent had an Undo record');
    final owed = nb.assetsOwedAtExit.where((o) => o.path.startsWith(extra.path)).toList();
    expect(owed, hasLength(1), reason: 'the child\'s refused folder is owed and named at quit');
    expect(File('${owed.single.path}/c.txt').existsSync(), isTrue, reason: 'the owed folder is never deleted');
    registerCoordinator(real, _PassThrough());
    await nb.undoDelete(deleted!);
    expect(File('${pages.path}/$a.canvas').existsSync(), isTrue, reason: 'the parent is back');
  });

  test('V R-2: the child\'s folder removed between the attachment restorations: the parent is written back, the child stays held', () async {
    final (nb, a, sub, extra) = await splitTree();
    Notebook.forceCopyMoveForTest = true;
    final deleted = await nb.delete(a);
    Notebook.forceCopyMoveForTest = false;
    debugSweepExists = () async {
      debugSweepExists = null; // the first put-back's sweep
      await nb.removeStandaloneFolder(extra.path);
    };
    try {
      await nb.undoDelete(deleted);
    } on Object {
      // The child is not restored: what matters is the parent.
    }
    debugSweepExists = null;
    expect(File('${pages.path}/$a.canvas').existsSync(), isTrue, reason: 'Undo aborted before the parent was written back');
    expect(nb.isHeldDelete(deleted), isTrue, reason: 'the child is not restored, so the delete stays held');
    final kept = extra.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('c.txt'));
    expect(kept, isNotEmpty, reason: 'the child\'s set-aside attachments still exist');
  });

  test('V-1: a busy Save a copy before the page is published names the copy it kept', () async {
    final dest = await Directory('$real/dest').create();
    final nb = await make(pick: () async => dest.path);
    final a = nb.currentId!;
    await nb.flush();
    Directory('${pages.path}/$a.assets').createSync();
    File('${pages.path}/$a.assets/f.bin').writeAsBytesSync([1, 2, 3]);
    attachmentAfterPublishHook = (src, target) async {
      attachmentAfterPublishHook = null;
      unregisterCoordinator(real); // after the copy was made: the page's publish is refused
    };
    Object? error;
    try {
      await nb.saveCopyElsewhere();
    } on NotebookException catch (e) {
      error = e;
      expect(e.message, contains('the folder is busy'));
      expect(e.message, contains('"f.bin"'), reason: 'the kept copy is not named');
    }
    expect(error, isNotNull);
  });

  test('R-2: a delete rollback that is refused its restore owes the in-place attachments for the session', () async {
    final nb = await make();
    final a = nb.currentId!;
    final other = await nb.createPage();
    await nb.open(other);
    await nb.flush();
    Directory('${pages.path}/$a.assets').createSync();
    File('${pages.path}/$a.assets/x.txt').writeAsStringSync('attachment');
    Notebook.forceCopyMoveForTest = true; // set aside in place, beside the page
    nb.syncHook = (point, path) async {
      if (point == 'delete-before-unlink') unregisterCoordinator(real);
    };
    try {
      await nb.delete(a);
    } on Object {
      // Refused: what matters is what the notebook owes.
    }
    nb.syncHook = null;
    Notebook.forceCopyMoveForTest = false;
    expect(File('${pages.path}/$a.assets/x.txt').existsSync(), isFalse);
    expect(nb.assetsOwedAtExit, hasLength(1), reason: 'the refused restoration is not recorded');
    registerCoordinator(real, _PassThrough());
    await nb.checkFolders();
    expect(File('${pages.path}/$a.assets/x.txt').existsSync(), isTrue, reason: 'put back once the root is registered again');
    expect(nb.assetsOwedAtExit, isEmpty);
  });

  test('R-2: a refused put-back from deleted-attachments of a page still listed is owed and returns', () async {
    final nb = await make();
    final a = nb.currentId!;
    final other = await nb.createPage();
    await nb.open(other);
    await nb.flush();
    Directory('${pages.path}/$a.assets').createSync();
    File('${pages.path}/$a.assets/x.txt').writeAsStringSync('attachment');
    nb.syncHook = (point, path) async {
      if (point == 'delete-before-unlink') unregisterCoordinator(real);
    };
    try {
      await nb.delete(a);
    } on Object {
      // Refused: what matters is what the notebook owes.
    }
    nb.syncHook = null;
    expect(File('${pages.path}/$a.assets/x.txt').existsSync(), isFalse);
    expect(nb.assetsOwedAtExit, hasLength(1), reason: 'the refused put-back is not recorded');
    registerCoordinator(real, _PassThrough());
    await nb.checkFolders();
    expect(File('${pages.path}/$a.assets/x.txt').existsSync(), isTrue, reason: 'put back once the root is registered again');
    expect(nb.assetsOwedAtExit, isEmpty);
  });

  test('R-1 (discovery): a delete refused at the final unlink (the page kept) owes the in-place attachments', () async {
    final nb = await make(store: _ReleasingStore(pages, () => unregisterCoordinator(real)));
    final a = nb.currentId!;
    final other = await nb.createPage();
    await nb.open(other);
    await nb.flush();
    Directory('${pages.path}/$a.assets').createSync();
    File('${pages.path}/$a.assets/x.txt').writeAsStringSync('attachment');
    Notebook.forceCopyMoveForTest = true; // set aside in place, beside the page
    try {
      await nb.delete(a);
    } on Object {
      // Kept or refused: what matters is what the notebook owes.
    }
    expect(File('${pages.path}/$a.assets/x.txt').existsSync(), isFalse, reason: 'put back with no coordination');
    expect(nb.assetsOwedAtExit, hasLength(1), reason: 'the refused restoration is not recorded');
    registerCoordinator(real, _PassThrough());
    await nb.checkFolders();
    final left = [for (final e in pages.listSync(recursive: true)) if (e is File && e.path.endsWith('x.txt')) e.path];
    expect(left, hasLength(1), reason: 'the set-aside folder is never deleted by the owed record');
    expect(nb.assetsOwedAtExit, hasLength(1), reason: 'still owed while the page is not back');
  });

  test('R-2 (discovery): an Undo whose root is released during the put-back sweep moves nothing', () async {
    final nb = await make();
    final a = nb.currentId!;
    final other = await nb.createPage();
    await nb.open(other);
    await nb.flush();
    Directory('${pages.path}/$a.assets').createSync();
    File('${pages.path}/$a.assets/x.txt').writeAsStringSync('attachment');
    Notebook.forceCopyMoveForTest = true; // set aside in place, beside the page
    final deleted = await nb.delete(a);
    Notebook.forceCopyMoveForTest = false;
    debugSweepExists = () async {
      debugSweepExists = null;
      unregisterCoordinator(real); // the registration that stopped the sweep
    };
    try {
      await nb.undoDelete(deleted);
    } on Object {
      // Refused or incomplete: what matters is what is on disk.
    }
    debugSweepExists = null;
    expect(File('${pages.path}/$a.assets/x.txt').existsSync(), isFalse, reason: 'the folder was moved with no coordination');
    expect(File('${pages.path}/$a.canvas').existsSync(), isFalse, reason: 'the page was written with no coordination');
    expect(nb.isHeldDelete(deleted), isTrue, reason: 'the refused Undo keeps the whole delete held');
    final aside = [for (final e in pages.listSync()) if (e is Directory && e.path.contains('$a.deleted-')) e].single;
    expect(File('${aside.path}/x.txt').existsSync(), isTrue, reason: 'the set-aside is still there');
    registerCoordinator(real, _PassThrough());
    await nb.undoDelete(deleted);
    expect(nb.isHeldDelete(deleted), isFalse);
    expect(File('${pages.path}/$a.canvas').existsSync(), isTrue, reason: 'a second Undo restores the page');
    expect(File('${pages.path}/$a.assets/x.txt').readAsStringSync(), 'attachment');
  });

  test('R-2: a parent deleted, the root released at the child: the hand-off of the parent\'s attachments is owed and returns after the replay', () async {
    final nb = await make(backoff: const Duration(milliseconds: 50));
    final a = nb.currentId!;
    await nb.createPage(parentId: a);
    final other = await nb.createPage();
    await nb.open(other);
    await nb.flush();
    Directory('${pages.path}/$a.assets').createSync();
    File('${pages.path}/$a.assets/x.txt').writeAsStringSync('attachment');
    Notebook.forceCopyMoveForTest = true;
    var unlinks = 0;
    nb.syncHook = (point, path) async {
      if (point == 'delete-before-unlink' && ++unlinks == 2) unregisterCoordinator(real);
    };
    try {
      await nb.delete(a);
    } on Object {
      // Refused: what matters is what is owed and what comes back.
    }
    nb.syncHook = null;
    Notebook.forceCopyMoveForTest = false;
    expect(File('${pages.path}/$a.canvas').existsSync(), isFalse, reason: 'the parent was deleted before the release');
    expect(nb.assetsOwedAtExit, isNotEmpty, reason: 'the refused hand-off is not recorded');
    registerCoordinator(real, _PassThrough());
    final back = File('${pages.path}/$a.assets/x.txt');
    for (var i = 0; i < 100 && !back.existsSync(); i++) {
      await nb.checkFolders();
      // no-fixed-wait: a bounded poll (5 s) for the replay to write the page back, not a pause before an assertion
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(back.existsSync(), isTrue, reason: 'the attachments never returned after the replay');
    expect(nb.assetsOwedAtExit, isEmpty, reason: 'nothing is owed once the attachments are back');
  });
}
