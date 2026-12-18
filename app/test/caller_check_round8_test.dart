// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Run 2026-12-18-01, task 1b (Codex run-diff 8, the findings the t2c branch
// introduced): a rollback or a later step of an operation runs under the check
// the operation took when it decided, and never removes what a published page
// refers to. Each test changes the registration or the file after the decision
// and checks what is on disk.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths, debugMarkDataless;

import 'support/notebook_folder.dart';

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

  Future<Notebook> make({Future<String?> Function()? pick, Duration? backoff}) async {
    final nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('$real/app/binders.json'),
      templatesDirectory: Directory('$real/app/templates'),
      pickFolder: pick,
      backoffFirst: backoff ?? const Duration(seconds: 2),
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
  });
}
