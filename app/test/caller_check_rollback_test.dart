// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Run 2026-12-16-01, task 1a (Codex run-diff 3, R-1 to R-7): the check an
// operation took when it decided reaches every write, delete and rollback it
// makes, attachments included. Each test releases the root after the decision
// and checks what is on disk.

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

/// Runs each call, then releases its root once a call has named [suffix].
class _ReleaseAfter implements StorageCoordinator {
  _ReleaseAfter(this.root, this.suffix);

  final String root;
  final String suffix;
  var released = false;

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) async {
    final r = await body();
    if (!released && write.intents.any((i) => i.path.replaceAll('\\', '/').endsWith(suffix))) {
      released = true;
      unregisterCoordinator(root);
    }
    return r;
  }
}

/// A temporary file whose stream gives one chunk, releases the root, gives a second chunk, then fails.
class _FailingFill implements File {
  _FailingFill(this.path, this.onFirstChunkDone);

  @override
  final String path;
  final void Function() onFirstChunkDone;

  @override
  Stream<List<int>> openRead([int? start, int? end]) async* {
    yield [1, 2, 3];
    if (start != null) return; // the look at what was written so far
    onFirstChunkDone();
    yield [4, 5, 6]; // a second chunk: the fill must not write it once the root is released
    throw const FileSystemException('the fill failed');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

void main() {
  late Directory root;
  late String real;
  late Directory pages;
  late Directory extra;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_rollback_check');
    real = root.resolveSymbolicLinksSync();
    pages = await Directory('$real/pages').create();
    extra = await Directory('$real/Elsewhere').create();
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

  List<String> binFiles(Directory d) => [
    for (final e in d.listSync(recursive: true)) if (e is File && e.path.endsWith('.bin')) e.path,
  ];

  test('R-1: a failed delete with the root released: the set-aside attachments are not put back', () async {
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
      // Refused: what matters is what is on disk.
    }
    nb.syncHook = null;
    expect(File('${pages.path}/$a.assets/x.txt').existsSync(), isFalse, reason: 'put back with no coordination');
    expect(txtFiles(pages), isNotEmpty, reason: 'the files are kept beside the page');
  });

  test('R-2: Delete the original with the root released after the page delete: the attachments stay', () async {
    final nb = await make();
    final a = nb.currentId!;
    await nb.createPage(parentId: a);
    await nb.flush();
    Directory('${pages.path}/$a.assets').createSync();
    File('${pages.path}/$a.assets/one.bin').writeAsBytesSync([1, 2, 3]);
    await nb.addStandaloneFolder(extra.path);
    await nb.createPage(folderPath: extra.path); // opens it, so the moved pages are closed
    Notebook.forceCopyMoveForTest = true;
    CopiedMove? kept;
    try {
      await nb.moveToFolder(a, extra.path);
    } on OriginalsKeptException catch (e) {
      kept = e.move;
    }
    expect(kept, isNotNull);
    unregisterCoordinator(real);
    registerCoordinator(real, _ReleaseAfter(real, '/pages/$a.canvas'));
    try {
      await nb.deleteOriginals(kept!);
    } on Object {
      // Kept in part: what matters is what is on disk.
    }
    expect(File('${pages.path}/$a.canvas').existsSync(), isFalse, reason: 'the page was deleted under the coordinator');
    expect(File('${pages.path}/$a.assets/one.bin').existsSync(), isTrue, reason: 'deleted with no coordination');
  });

  test('R-3: a failed cross-volume move with the destination released during the copy: nothing is rolled back', () async {
    final nb = await make();
    final a = nb.currentId!;
    await nb.flush();
    Directory('${pages.path}/$a.assets').createSync();
    for (var n = 1; n <= 2; n++) {
      File('${pages.path}/$a.assets/f$n.bin').writeAsBytesSync([n, n, n]);
    }
    await nb.addStandaloneFolder(extra.path);
    await nb.createPage(folderPath: extra.path);
    Notebook.forceCopyMoveForTest = true;
    var publishes = 0;
    attachmentBeforePublishHook = (target) async {
      if (++publishes == 2) unregisterCoordinator(real);
    };
    try {
      await nb.moveToFolder(a, extra.path);
    } on Object {
      // Refused: what matters is what is on disk.
    }
    expect(publishes, 2, reason: 'the copy reached its second file');
    expect(File('${extra.path}/$a.canvas').existsSync(), isTrue, reason: 'the page copy was deleted with no coordination');
    expect(binFiles(extra), hasLength(1), reason: 'the first attachment copy was deleted with no coordination');
  });

  test('R-4: Save a copy with the destination released during an attachment publish: no page is published', () async {
    final dest = await Directory('$real/dest').create();
    final nb = await make(pick: () async => dest.path);
    final a = nb.currentId!;
    await nb.flush();
    Directory('${pages.path}/$a.assets').createSync();
    File('${pages.path}/$a.assets/f.bin').writeAsBytesSync([1, 2, 3]);
    attachmentBeforePublishHook = (target) async => unregisterCoordinator(real);
    try {
      await nb.saveCopyElsewhere();
    } on Object {
      // Busy: what matters is what is on disk.
    }
    expect([for (final e in dest.listSync()) if (e.path.endsWith('.canvas')) e.path], isEmpty, reason: 'a page was published with no coordination');
  });

  test('R-5: a binder from a template with the destination released between two attachment copies: the second is refused', () async {
    final nb = await make();
    final src = await Directory('$real/src').create();
    final section = await nb.addBinder(src.path);
    for (var n = 1; n <= 2; n++) {
      final id = await nb.createPage(binderPath: section.path);
      final dir = await Directory('${src.path}/${assetsFolderName(id)}').create();
      final bytes = [n, 2, 3];
      File('${dir.path}/${attachmentFileName(contentHash(Uint8List.fromList(bytes)), 'bin')}').writeAsBytesSync(bytes);
    }
    await nb.flush();
    final t = await nb.saveBinderAsTemplate(section.path, name: 'Tpl');
    await nb.removeBinder(section.path);
    final target = await Directory('$real/binders/Made').create(recursive: true);
    var published = 0;
    attachmentAfterPublishHook = (src, target) async {
      if (++published == 1) unregisterCoordinator(real); // after the first page's copy
    };
    try {
      await nb.createBinderFromTemplate(t, target.path, openCover: false);
    } on Object {
      // Refused: what matters is what is on disk.
    }
    expect(binFiles(target), hasLength(1), reason: 'the second attachment was copied with no coordination');
  });

  test('review 1: a failed delete with the root released after page 1 was deleted: page 1 is not republished, recovery holds it', () async {
    final nb = await make();
    final a = nb.currentId!;
    await nb.createPage(parentId: a);
    final other = await nb.createPage();
    await nb.open(other);
    await nb.flush();
    var unlinks = 0;
    nb.syncHook = (point, path) async {
      if (point == 'delete-before-unlink' && ++unlinks == 2) unregisterCoordinator(real);
    };
    try {
      await nb.delete(a);
    } on Object {
      // Refused: what matters is what is on disk.
    }
    nb.syncHook = null;
    expect(unlinks, 2, reason: 'the second page was reached');
    expect(File('${pages.path}/$a.canvas').existsSync(), isFalse, reason: 'page 1 was republished with no coordination');
    final held = [for (final e in Directory('$real/app/recovery').listSync(recursive: true)) if (e is File) e.path];
    expect(held, isNotEmpty, reason: 'recovery holds the deleted page');
  });

  test('review 2 and 4: Save a copy refused after a first attachment copy says the copy is kept, and why', () async {
    final dest = await Directory('$real/dest').create();
    final nb = await make(pick: () async => dest.path);
    final a = nb.currentId!;
    await nb.flush();
    Directory('${pages.path}/$a.assets').createSync();
    for (var n = 1; n <= 2; n++) {
      File('${pages.path}/$a.assets/f$n.bin').writeAsBytesSync([n, n, n]);
    }
    var publishes = 0;
    attachmentBeforePublishHook = (target) async {
      if (++publishes == 2) unregisterCoordinator(real);
    };
    Object? error;
    try {
      await nb.saveCopyElsewhere();
    } on NotebookException catch (e) {
      error = e;
    }
    expect(binFiles(dest), hasLength(1), reason: 'the first copy is kept');
    expect(error, isA<NotebookException>().having((e) => e.message, 'message', allOf(contains('is kept'), contains('was released or changed'), isNot(contains('another copy of the template')))));
  });

  test('review 3: a copy into a folder of its own is rolled back after the source folder was released', () async {
    unregisterCoordinator(real);
    final pt = _PassThrough();
    final from = await Directory('$real/from').create();
    final to = '$real/to';
    registerCoordinator(from.path, pt);
    registerCoordinator(to.startsWith(real) ? (await Directory(to).create()).resolveSymbolicLinksSync() : to, pt);
    File('${from.path}/f.bin').writeAsBytesSync([1, 2, 3]);
    final r = AttachmentCopy();
    await copyAttachmentTree(from, Directory('$to/assets'), r);
    expect(File('$to/assets/f.bin').existsSync(), isTrue);
    unregisterCoordinator(from.path); // the source folder is released; the destination is not
    final complete = await removeCreated(r);
    expect(complete, isTrue, reason: 'a rollback in an unaffected destination was refused: ${r.retained}');
    expect(File('$to/assets/f.bin').existsSync(), isFalse);
  });

  test('R-6: restoring a replaced file after a set-aside with the root released: it is not moved back', () async {
    final dir = await Directory('$real/att').create();
    final file = File('${dir.path}/x.bin')..writeAsBytesSync([9, 9, 9]); // sync replaced it since the check
    final found = ContentIdentity(3, contentHash(Uint8List.fromList([1, 2, 3])));
    final check = captureCoordinationCheck([file.path]);
    attachmentAfterSetAsideHook = (aside) => unregisterCoordinator(real);
    final res = await setAsideDamaged(file, found, expect: check);
    expect(file.existsSync(), isFalse, reason: 'moved back with no coordination');
    expect(res.leftAt, isNot('x.bin'), reason: 'the replacement stays under its aside name');
    expect([for (final e in dir.listSync()) e.path].length, 1);
  });

  test('R-7: the no-hard-link fallback with the root released during the fill: the partial file is kept', () async {
    final dir = await Directory('$real/att').create();
    final target = '${dir.path}/y.bin';
    attachmentPublishHook = (tmp, to) async => throw const FileSystemException('no hard links here');
    final check = captureCoordinationCheck([target]);
    final tmp = _FailingFill('${dir.path}/y.tmp', () => unregisterCoordinator(real));
    await expectLater(publishAttachment(tmp, target, expect: check), throwsA(isA<FileSystemException>()));
    expect(File(target).existsSync(), isTrue, reason: 'the partial file was deleted with no coordination');
    expect(File(target).readAsBytesSync(), [1, 2, 3], reason: 'a chunk was written after the root was released');
  });
}

List<String> txtFiles(Directory d) => [
  for (final e in d.listSync(recursive: true)) if (e is File && e.path.endsWith('x.txt')) e.path,
];
