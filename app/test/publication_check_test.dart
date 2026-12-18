// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Run 2026-12-15-01, task 2c (Codex R-4): a page published into a new binder
// or as a saved copy carries the coordination decision taken in its job. A
// root released while the publication waits for its grant publishes nothing.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

/// Releases its root as the grant of a call that names a page's temporary file begins,
/// then runs the body.
class _ReleaseOnPage implements StorageCoordinator {
  _ReleaseOnPage(this.root, {this.nth = 1});

  final String root;
  final int nth; // the publication to release at
  var seen = 0;
  var released = false;

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) async {
    if (!released && write.intents.any((i) => i.path.contains('.canvas.') && i.path.endsWith('.tmp')) && ++seen >= nth) {
      released = true;
      unregisterCoordinator(root);
    }
    return body();
  }
}


void main() {
  late Directory root;
  late String real;
  late Directory pages;
  late List<Notebook> opened;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_publication');
    real = root.resolveSymbolicLinksSync();
    pages = await Directory('$real/pages').create();
    opened = [];
  });
  tearDown(() async {
    debugResetCoordination();
    for (final nb in opened) {
      await nb.flush();
      nb.dispose();
    }
    await deleteTestFolder(root);
  });

  Notebook make({Future<String?> Function()? pick}) {
    final nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('$real/app/binders.json'),
      templatesDirectory: Directory('$real/app/templates'),
      pickFolder: pick,
    );
    opened.add(nb);
    return nb;
  }

  List<String> canvasFiles(Directory d) => [
    for (final e in d.listSync()) if (e.path.endsWith('.canvas')) e.path,
  ];

  test('save a copy elsewhere: the root released while the copy waits for its grant publishes no page', () async {
    final dest = await Directory('$real/dest').create();
    final nb = make(pick: () async => dest.path);
    await nb.load();
    await nb.flush();
    final c = _ReleaseOnPage(real);
    registerCoordinator(real, c);
    try {
      await nb.saveCopyElsewhere();
    } on Object {
      // Busy: what matters is what is on disk.
    }
    expect(c.released, isTrue, reason: 'the publication reached its grant');
    expect(canvasFiles(dest), isEmpty, reason: 'the copy was published with no coordination');
  });

  test('a binder from a template: the root released while a page waits for its grant publishes no page', () async {
    final nb = make();
    await nb.load();
    final src = await Directory('$real/src').create();
    final section = await nb.addBinder(src.path);
    await nb.createPage(binderPath: section.path);
    await nb.flush();
    final t = await nb.saveBinderAsTemplate(section.path, name: 'Tpl');
    await nb.removeBinder(section.path);
    final target = await Directory('$real/binders/Made').create(recursive: true);
    final c = _ReleaseOnPage(real);
    registerCoordinator(real, c);
    try {
      await nb.createBinderFromTemplate(t, target.path, openCover: false);
    } on Object {
      // Busy: what matters is what is on disk.
    }
    expect(c.released, isTrue, reason: 'the publication reached its grant');
    expect(canvasFiles(target), isEmpty, reason: 'a page was published with no coordination');
  });

  test('a binder from a two-page template: the root released at the second page leaves the rollback deleting nothing', () async {
    final nb = make();
    await nb.load();
    final src = await Directory('$real/src').create();
    final section = await nb.addBinder(src.path);
    await nb.createPage(binderPath: section.path);
    await nb.createPage(binderPath: section.path);
    await nb.flush();
    final t = await nb.saveBinderAsTemplate(section.path, name: 'Tpl');
    await nb.removeBinder(section.path);
    final target = await Directory('$real/binders/Made').create(recursive: true);
    final c = _ReleaseOnPage(real, nth: 2);
    registerCoordinator(real, c);
    try {
      await nb.createBinderFromTemplate(t, target.path, openCover: false);
    } on Object {
      // Busy: what matters is what is on disk.
    }
    expect(c.released, isTrue, reason: 'the second publication reached its grant');
    expect(canvasFiles(target), hasLength(1), reason: 'the first page was deleted with no coordination');
    expect(File('${target.path}/$binderFileName').existsSync(), isTrue, reason: 'the binder file was deleted with no coordination');
  });

  // R-8: the root is released before the page publish enters coordination (not in
  // the coordinator's grant, which protects a call on its own), so only the
  // caller's earlier decision can refuse it.
  test('a binder from a template: the root released before a page publish is entered: no page is published', () async {
    final nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('$real/app/binders.json'),
      templatesDirectory: Directory('$real/app/templates'),
      storeFactory: (d) => _ReleasingStore(d, real),
    );
    opened.add(nb);
    await nb.load();
    final src = await Directory('$real/src').create();
    final section = await nb.addBinder(src.path);
    await nb.createPage(binderPath: section.path);
    await nb.flush();
    final t = await nb.saveBinderAsTemplate(section.path, name: 'Tpl');
    await nb.removeBinder(section.path);
    final target = await Directory('$real/binders/Made').create(recursive: true);
    registerCoordinator(real, _PassThrough());
    _ReleasingStore.armed = true;
    addTearDown(() => _ReleasingStore.armed = false);
    try {
      await nb.createBinderFromTemplate(t, target.path, openCover: false);
    } on Object {
      // Busy: what matters is what is on disk.
    }
    expect(canvasFiles(target), isEmpty, reason: 'a page was published with no coordination');
  });

  test('a binder from a template whose pages have attachments: the root released after the first page\'s rollback delete keeps the copies', () async {
    final nb = make();
    await nb.load();
    final src = await Directory('$real/src').create();
    final section = await nb.addBinder(src.path);
    for (var n = 1; n <= 2; n++) {
      final id = await nb.createPage(binderPath: section.path);
      final bytes = [n, 2, 3];
      final dir = await Directory('${src.path}/${assetsFolderName(id)}').create();
      File('${dir.path}/${attachmentFileName(contentHash(Uint8List.fromList(bytes)), 'bin')}').writeAsBytesSync(bytes);
    }
    await nb.flush();
    final t = await nb.saveBinderAsTemplate(section.path, name: 'Tpl');
    await nb.removeBinder(section.path);
    final target = await Directory('$real/binders/Made').create(recursive: true);
    registerCoordinator(real, _PassThrough());
    var publishes = 0;
    var removes = 0;
    attachmentBeforePublishHook = (path) async {
      if (++publishes == 2) throw const FileSystemException('the second copy fails');
    };
    attachmentBeforeRemoveHook = (path) async {
      if (++removes == 1) unregisterCoordinator(real); // after the first page's rollback delete
    };
    addTearDown(() {
      attachmentBeforePublishHook = null;
      attachmentBeforeRemoveHook = null;
    });
    try {
      await nb.createBinderFromTemplate(t, target.path, openCover: false);
    } on Object {
      // The second copy failed: what matters is what is on disk.
    }
    expect(removes, greaterThan(0), reason: 'the rollback reached the first copy');
    final left = [for (final e in target.listSync(recursive: true)) if (e is File && e.path.endsWith('.bin')) e.path];
    expect(left, isNotEmpty, reason: 'the copies were deleted with no coordination');
  });
}

/// A page store that releases its root just before a new page's publish call.
class _ReleasingStore extends PageStore {
  _ReleasingStore(super.directory, this.root);

  static var armed = false;
  final String root;

  @override
  Future<bool> saveNew(
    NotedPage page, {
    Future<void> Function()? beforePublish,
    void Function(FileStamp?)? onPublishStamp,
    String? at,
    bool Function()? stillAllowed,
    CoordinationCheck? expect,
  }) {
    if (armed) unregisterCoordinator(root);
    return super.saveNew(page, beforePublish: beforePublish, onPublishStamp: onPublishStamp, at: at, stillAllowed: stillAllowed, expect: expect);
  }
}

/// Runs every call's body at once.
class _PassThrough implements StorageCoordinator {
  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) => body();
}
