// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Typing on a binder's cover while its folder is renamed (task 6, R-2): the
// real Home replaces the cover widget when the folder's name changes, and the
// old widget's disposal sends what was typed.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/settle_saves.dart';

void main() {
  late Directory root;
  late Notebook nb;
  late AppSettings settings;

  testWidgets('what was typed on the cover while the folder is renamed lands in the binder', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late String path;
    late String id;
    final gate = Completer<void>();
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('noted_cover_rename');
      settings = AppSettings(File('${root.path}/app/settings.json'));
      nb = Notebook(
        PageStore(Directory('${root.path}/pages')),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/app/binders.json'),
        settings: settings,
        folderCheckInterval: Duration.zero,
      );
      await nb.load();
      final a = await nb.createBinder();
      path = a.path;
      id = a.binder!.id;
      await nb.createPage(binderPath: path);
      await nb.createPage(); // the page on screen is another one
      await nb.flush();
      nb.showCover(path);
    });
    await tester.pumpWidget(MaterialApp(home: Home(notebook: nb)));
    await tester.pump();
    final description = find.byKey(const ValueKey('cover-description'));
    expect(description, findsOneWidget);
    // The title is submitted: the folder's rename starts and stops after the move.
    await tester.runAsync(() async {
      nb.binderHook = (point, p) async {
        if (point == 'renamed-moved') await gate.future;
      };
      expect(await nb.updateBinder(path, title: 'Work'), isTrue);
      await realIoUntil(() => Directory('${File(path).parent.path}/Work').existsSync(), 'the folder to move');
    });
    // Typed in the description, without leaving the field, while the swap is pending.
    await tester.enterText(description, 'typed during the rename');
    await tester.pump();
    await tester.runAsync(() async {
      gate.complete();
      await nb.settleRenamesForTest();
    });
    // Home replaced the cover (its key holds the path); the old one sent its text.
    for (var i = 0; i < 100 && (nb.binders.single.binder?.description ?? '') != 'typed during the rename'; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      // no-fixed-wait: a bounded poll for the description to land, alternating the test clock and real IO
      await tester.runAsync(() => realIoPause(30));
    }
    expect(nb.binders.single.binder!.id, id);
    expect(nb.binders.single.binder!.description, 'typed during the rename');
    await tester.pump();
    final shown = tester.widget<TextField>(find.byKey(const ValueKey('cover-description')));
    expect(shown.controller!.text, 'typed during the rename', reason: 'the replacement cover shows it');
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() => realIoPause(30));
    }
    await settleSaves(tester, nb);
    await tester.runAsync(() async {
      nb.binderHook = null;
      nb.dispose();
      settings.dispose();
      await deleteTestFolder(root);
    });
  });
}
