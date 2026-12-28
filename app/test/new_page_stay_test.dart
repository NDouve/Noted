// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A new page is opened, and so the page on screen is left. When the user
// declines to leave it (its save and its recovery both fail), the new page's file
// is written already: it is listed under its parent all the same, and a delete of
// the parent takes it along.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/trouble_world.dart';

void main() {
  late TroubleWorld w;

  setUp(() async {
    w = TroubleWorld();
    await w.init();
  });

  tearDown(() => w.dispose());

  final template = NotedTemplate.forPage(
    name: 'Plan',
    page: NotedPage.create(PageMeta.create(id: newId(), title: 'Plan', order: 0)),
  );

  for (final (name, create) in <(String, Future<String> Function(Notebook nb, String parent))>[
    ('a new page', (nb, parent) => nb.createPage(parentId: parent)),
    ('a new page from a template', (nb, parent) => nb.createPageFromTemplate(template, parentId: parent)),
  ]) {
    test('$name is listed when the user stays on the page on screen', () async {
      final nb = w.make();
      await nb.load();
      final parent = nb.currentId!;
      // The page on screen is in another folder, which takes no writes.
      final stuck = await Directory('${w.root.path}/stuck').create();
      final here = await nb.createPage(folderPath: stuck.path);
      await nb.flush();
      await w.rec.parent.create(recursive: true);
      File(w.rec.path).writeAsStringSync('in the way');
      nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      w.storeFor(stuck).failWith = accessDenied();
      var asked = 0;
      nb.questioner = (q, title) async => ++asked < 0; // stay

      final made = await create(nb, parent);
      expect((asked, nb.currentId), (1, here), reason: 'the user stayed');
      expect(w.pageFile(made).existsSync(), isTrue);
      expect(nb.tree.childrenOf(parent).map((p) => p.id), [made]);

      await nb.delete(parent);
      expect(w.pageFile(made).existsSync(), isFalse, reason: 'it goes with its parent');

      w.storeFor(stuck).failWith = null;
      File(w.rec.path).deleteSync();
    });
  }
}
