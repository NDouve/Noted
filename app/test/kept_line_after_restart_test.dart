// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Edits kept for a binder whose folder is away are still counted after a restart:
// under the binder in the sidebar, and in the question that removes it.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';

import 'support/real_io.dart';
import 'support/settle_saves.dart';
import 'support/trouble_world.dart';

void main() {
  late TroubleWorld w;
  late Notebook nb;
  late String page;
  // Not beside where it was: there the binder would follow its renamed folder.
  String away() => '${w.root.path}/elsewhere/away';

  // Types on a binder page, takes its folder away, quits and starts again.
  Future<void> restartWithout(WidgetTester t, {bool edited = true}) => t.runAsync(() async {
    w = TroubleWorld();
    await w.init();
    final first = w.make();
    await first.load();
    final s = await first.addBinder(w.other.path);
    page = await first.createPage(binderPath: s.path);
    await first.flush();
    if (edited) first.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    await Directory(away()).parent.create();
    await w.other.rename(away());
    await first.checkFolders();
    expect(first.heldPagesFor(s.path), edited ? 1 : 0);
    await first.flush();
    w.crash(first);
    nb = w.make();
    await nb.load();
    expect(nb.binders.single.available, isFalse);
  });

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 100));
      await t.runAsync(() => realIoPause(20));
    }
  }

  Future<void> show(WidgetTester t) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: Home(notebook: nb)));
    await settle(t);
  }

  Future<void> end(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settleSaves(t, nb);
    await t.runAsync(w.dispose);
  }

  // It goes on to say where the folder has to be back.
  final line = find.textContaining('Changes to 1 page kept');

  testWidgets('the line shows after a restart without the folder, and goes when the text has landed', (t) async {
    await restartWithout(t);
    await show(t);
    expect(line, findsOneWidget);
    await t.runAsync(() async {
      await Directory(away()).rename(w.other.path);
      await nb.checkFolders();
    });
    await settle(t);
    expect(line, findsNothing);
    expect(boxCount(readPage(w.pageFile(page, w.other).readAsStringSync())), 1);
    await end(t);
  });

  testWidgets('no line when nothing is kept', (t) async {
    await restartWithout(t, edited: false);
    await show(t);
    expect(find.textContaining('kept'), findsNothing);
    await end(t);
  });

  testWidgets('removing the binder says that its changes are kept, and Cancel keeps it', (t) async {
    await restartWithout(t);
    final asked = <(UserQuestion, String)>[];
    nb.questioner = (q, title) async {
      asked.add((q, title));
      return false;
    };
    await t.runAsync(() async {
      await expectLater(nb.removeBinder(nb.binders.single.path), throwsA(isA<LeaveCancelled>()));
    });
    expect(asked, [(UserQuestion.removeWithKeptChanges, '1')]);
    expect(nb.binders, hasLength(1));
    expect(w.recFiles(), hasLength(1));
    await end(t);
  });
}
