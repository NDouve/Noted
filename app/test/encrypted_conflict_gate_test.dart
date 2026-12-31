// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.


// The app hands the encrypted module's unlock to the canvas, so an encrypted
// box's conflict can't be settled by keeping a version without it (0020).

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/page_save.dart';
import 'support/settle_saves.dart';
import 'support/notebook_folder.dart';

BoxRecord _encrypted(String text) => BoxRecord.create(
  id: 'e',
  typeId: 'noted.encrypted',
  dataVersion: 1,
  bounds: const Bounds(100, 100, 360, 120),
  data: RawJson.encode({'text': text}),
  snapshotText: 'Encrypted box',
  rev: 'r-$text',
);

void main() {
  for (final off in [false, true]) {
  testWidgets(off ? 'a page that disallows encrypted boxes: Keep is off with that reason, the module is not asked' : 'the canvas gets the encrypted module unlock; Keep needs it (no module reason shown)', (t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    late Directory root;
    late Notebook nb;
    await t.runAsync(() async {
      root = await Directory.systemTemp.createTemp('noted_enc_gate');
      final pages = await Directory('${root.path}/pages').create();
      final store = PageStore(pages);
      final page = NotedPage.create(PageMeta.create(id: 'alpha', title: 'Alpha', order: 0)).insertNode(
        _encrypted('mine').withConflict(BoxConflict.other(node: _encrypted('theirs').toRaw(), at: 5, device: 'Laptop')),
      );
      await store.save(page);
      nb = Notebook(
        store,
        buildModules(),
        saveDelay: const Duration(hours: 1),
        bindersFile: File('${root.path}/binders.json'),
      );
      await nb.load();
      await nb.open('alpha');
      if (off) {
        await nb.setBoxType('alpha', 'noted.encrypted', false);
        await nb.flush();
      }
    });
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Home(notebook: nb),
      ),
    );
    await pumpUntil(
      t,
      () => find.byKey(const ValueKey('conflict-keep-blocked')).evaluate().isNotEmpty && t.widget<PageCanvas>(find.byType(PageCanvas)).unlockToKeep != null,
      'the blocked Keep mine',
    );
    expect(t.widget<PageCanvas>(find.byType(PageCanvas)).unlockToKeep, isNotNull);
    expect(find.byKey(const ValueKey('conflict-keep-mine')), findsOneWidget);
    // Wired to the module: the reason comes from it, not "needs the module".
    final reason = t.widget<Text>(find.byKey(const ValueKey('conflict-keep-blocked'))).data!;
    expect(reason, isNot(contains('needs the encrypted box module')));
    if (off) expect(reason, contains('switched off'));
    expect(t.widget<ButtonStyleButton>(find.byKey(const ValueKey('conflict-keep-mine'))).onPressed, isNull);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(milliseconds: 300));
    await settleSaves(t, nb);
    await t.runAsync(() async {
      nb.dispose();
      await deleteTestFolder(root);
    });
  });
  }
}
