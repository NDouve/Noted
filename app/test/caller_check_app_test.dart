// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Run 2026-12-15-01, task 2c: the app callers that decide to sweep or move
// take their coordination check in that step and hand it to the storage call.
// A root released after the decision leaves everything where it was.

import 'dart:io';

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
}
