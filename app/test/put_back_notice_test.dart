// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The exit notice that names the set-aside folders of attachments not back yet
// (B7/B8 part 1): `deleted-attachments` folders say they are put back at the
// next start, in-place ones that they are not put back automatically.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/settle_saves.dart';

class _Refuser implements StorageCoordinator {
  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) {
    if (write.intents.any((i) => i.kind == CoordinationKind.move && (i.path.contains('deleted-attachments') || i.path.contains('.deleted-')))) {
      throw StorageBusy(StorageBusyReason.coordination, const []);
    }
    return body();
  }
}

void main() {
  testWidgets('the notice names both kinds of folder with their paths; none when nothing is owed', (tester) async {
    late Directory root;
    late Notebook nb;
    late List<String> paths;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('noted_put_back_notice');
      final pages = await Directory('${root.path}/pages').create();
      nb = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/app/binders.json'),
        folderCheckInterval: Duration.zero,
      );
      await nb.load();
      final key = nb.currentId!;
      expect(key, isNotEmpty);
      paths = [];
      for (final inPlace in [false, true]) {
        final id = await nb.createPage();
        await nb.flush();
        Directory('${pages.path}/${assetsFolderName(id)}').createSync();
        File('${pages.path}/${assetsFolderName(id)}/notes.txt').writeAsStringSync('x');
        Notebook.forceCopyMoveForTest = inPlace;
        final deleted = await nb.delete(id);
        Notebook.forceCopyMoveForTest = false;
        registerCoordinator(root.path, _Refuser());
        try {
          await nb.undoDelete(deleted);
        } on NotebookException {
          // the attachments could not be put back
        } finally {
          unregisterCoordinator(root.path);
        }
      }
      paths = [for (final o in nb.assetsOwedAtExit) '${o.inPlace}|${o.path}'];
    });
    expect(paths, hasLength(2));
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey: navigator, home: const SizedBox()));
    late Future<void> future;
    await tester.runAsync(() async {
      future = showAttachmentsOwedOnExit(nb, navigator);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('attachments-exit-notice')), findsOneWidget);
    expect(find.text('Some attachments are not back yet'), findsOneWidget);
    for (final p in paths) {
      final inPlace = p.startsWith('true|');
      final path = p.substring(p.indexOf('|') + 1);
      expect(
        find.text(inPlace ? '$path: kept; not put back automatically' : '$path: kept; put back at the next start once its page is there'),
        findsOneWidget,
      );
    }
    await tester.tap(find.byKey(const ValueKey('attachments-exit-ok')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => future);
    // Nothing owed once the folders are put back: no notice.
    await tester.runAsync(() async {
      await nb.checkFolders();
      await nb.checkFile('${root.path}/pages/${nb.tree.roots.last.id}.canvas');
      for (var i = 0; i < 50 && nb.assetsOwedAtExit.isNotEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
    });
    expect(nb.assetsOwedAtExit.where((o) => !o.inPlace), isEmpty);
    await settleSaves(tester, nb);
    await tester.runAsync(() async {
      nb.dispose();
      await deleteTestFolder(root);
    });
  });

  testWidgets('no notice when nothing is owed', (tester) async {
    late Directory root;
    late Notebook nb;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('noted_put_back_notice');
      nb = Notebook(
        PageStore(await Directory('${root.path}/pages').create()),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/app/binders.json'),
      );
      await nb.load();
    });
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey: navigator, home: const SizedBox()));
    await tester.runAsync(() => showAttachmentsOwedOnExit(nb, navigator));
    await tester.pump();
    expect(find.byKey(const ValueKey('attachments-exit-notice')), findsNothing);
    await settleSaves(tester, nb);
    await tester.runAsync(() async {
      nb.dispose();
      await deleteTestFolder(root);
    });
  });
}
