// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A page's own file, `<id>.canvas`, goes before a sync client's conflict copy of it
// in another folder; the copy is listed as another version. Nothing is written,
// renamed or deleted for it.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/same_path.dart';
import 'support/trouble_world.dart';

void main() {
  late TroubleWorld w;
  const id = 'moved', copyName = '$id-DESKTOP-1.canvas';
  setUp(() async {
    w = TroubleWorld();
    await w.init();
    addTearDown(w.dispose);
  });

  String text(String title) => writePage(
    NotedPage.create(PageMeta.create(id: id, title: title, order: 5)),
  );

  File put(String dir, String name, String title) {
    Directory('${w.root.path}/$dir').createSync(recursive: true);
    return File('${w.root.path}/$dir/$name')..writeAsStringSync(text(title));
  }

  String at(String dir) => '${w.root.path}/$dir';

  // Every file under the listed places, with its bytes.
  Map<String, List<int>> files(List<String> dirs) => {
    for (final d in dirs)
      for (final f in Directory(at(d)).listSync(recursive: true))
        if (f is File && f.path.contains(id))
          pathKey(f.path): f.readAsBytesSync(),
  };

  List<UnreadablePage> rows(Notebook nb) => [
    ...nb.unreadable,
    for (final b in nb.binders) ...b.unreadable,
  ];

  UnreadablePage row(Notebook nb, File f) =>
      rows(nb).singleWhere((u) => samePath(u.path, f.path));

  // A notebook that lists the places, [binders] and [folders], and is restarted.
  Future<Notebook> restarted({
    List<String> binders = const [],
    List<String> folders = const [],
    void Function()? then,
  }) async {
    final first = w.make();
    await first.load();
    for (final b in binders) {
      Directory(at(b)).createSync(recursive: true);
      await first.addBinder(at(b));
    }
    for (final f in folders) {
      Directory(at(f)).createSync(recursive: true);
      await first.addStandaloneFolder(at(f));
    }
    await first.flush();
    w.crash(first);
    then?.call();
    final nb = w.make();
    await nb.load();
    return nb;
  }

  void shownFromOwn(Notebook nb, File own, List<File> copies) {
    expect(nb.pageTitleOf(id), 'own');
    expect(rows(nb).where((u) => samePath(u.path, own.path)), isEmpty);
    for (final c in copies) {
      expect(
        nb.otherVersion(row(nb, c)),
        isNotNull,
        reason: 'reachable: ${c.path}',
      );
    }
  }

  test('after a restart the page is shown from its binder, and the copy in Pages is another version', () async {
    late File own, copy;
    final nb = await restarted(
      binders: ['binder'],
      then: () {
        own = put('binder', '$id.canvas', 'own');
        copy = put('pages', copyName, 'copy');
      },
    );
    final before = files(['pages', 'binder']);
    shownFromOwn(nb, own, [copy]);
    expect(nb.binders.single.tree[id], isNotNull);
    expect(
      nb.otherVersion(row(nb, copy))!.text,
      'In Pages. The one in binder is shown.',
    );
    await nb.open(id);
    await nb.rename(id, 'own, typed');
    await nb.flush();
    expect(own.readAsStringSync(), contains('own, typed'));
    expect(copy.readAsBytesSync(), before[pathKey(copy.path)]);
    // The user can still choose the copy.
    expect(await nb.openOtherVersion(row(nb, copy)), contains('Pages'));
    expect(nb.pageTitleOf(id), 'copy');
    await nb.open(nb.tree.roots.firstWhere((r) => r.id != id).id);
    await nb.checkFolders();
    expect(
      nb.pageTitleOf(id),
      'copy',
      reason: 'a choice holds until Noted closes',
    );
  });

  test('the same between two page folders, whichever is first, and with copies in several folders', () async {
    late File own;
    late List<File> copies;
    final nb = await restarted(
      binders: ['b1'],
      folders: ['f1', 'f2'],
      then: () {
        own = put('f2', '$id.canvas', 'own');
        copies = [
          put('pages', copyName, 'copy'),
          put('b1', '$id (1).canvas', 'copy'),
          put('f1', copyName, 'copy'),
        ];
      },
    );
    shownFromOwn(nb, own, copies);
    final before = files(['pages', 'b1', 'f1', 'f2']);
    await nb.checkFolders();
    shownFromOwn(nb, own, copies);
    await nb.flush();
    expect(files(['pages', 'b1', 'f1', 'f2']), before);
  });

  test('a copy whose own file is nowhere is the page', () async {
    final nb = await restarted(
      binders: ['binder'],
      folders: ['f1'],
      then: () {
        put('pages', copyName, 'copy');
        put('f1', copyName, 'later copy');
      },
    );
    expect(nb.pageTitleOf(id), 'copy');
    expect(nb.tree[id], isNotNull);
  });

  test('a binder or folder added later that holds the own file shows the page, and says so', () async {
    for (final binder in [true, false]) {
      final dir = binder ? 'binder' : 'folder';
      late File own, copy;
      final nb = await restarted(
        then: () {
          copy = put('pages', copyName, 'copy');
          own = put(dir, '$id.canvas', 'own');
        },
      );
      final said = <String>[];
      final sub = nb.attachmentNotices.listen(said.add);
      expect(nb.pageTitleOf(id), 'copy');
      binder
          ? await nb.addBinder(at(dir))
          : await nb.addStandaloneFolder(at(dir));
      shownFromOwn(nb, own, [copy]);
      await until(() => said.isNotEmpty, what: 'the notice');
      expect(
        said.single,
        '"own" is shown from $dir, where its own file is. The version in Pages is under Other versions.',
      );
      await sub.cancel();
      w.crash(nb);
      own.deleteSync();
      w.settings.deleteSync();
    }
  });

  test('a folder that comes back with the own file shows the page', () async {
    late File own, copy;
    final nb = await restarted(
      folders: ['f1'],
      then: () {
        own = put('f1', '$id.canvas', 'own');
        copy = put('pages', copyName, 'copy');
        Directory(at('f1')).renameSync(at('away'));
      },
    );
    expect(nb.pageTitleOf(id), 'copy');
    Directory(at('away')).renameSync(at('f1'));
    await nb.checkFolders();
    shownFromOwn(nb, own, [copy]);
  });

  test(
    'an own file that arrives while Noted runs, and a copy that does',
    () async {
      final nb = await restarted(
        folders: ['f1'],
        then: () => put('pages', copyName, 'copy'),
      );
      expect(nb.pageTitleOf(id), 'copy');
      final own = put('f1', '$id.canvas', 'own');
      await nb.checkFile(own.path);
      shownFromOwn(nb, own, [File('${w.pages.path}/$copyName')]);
      final second = put('pages', '$id-LAPTOP.canvas', 'second');
      await nb.checkFile(second.path);
      shownFromOwn(nb, own, [second]);
    },
  );

  test(
    'an own file that is damaged while Noted runs is not replaced by the copy',
    () async {
      late File own, copy;
      final nb = await restarted(
        folders: ['f1'],
        then: () {
          own = put('f1', '$id.canvas', 'own');
          copy = put('pages', copyName, 'copy');
        },
      );
      shownFromOwn(nb, own, [copy]);
      own.writeAsStringSync('{"damaged');
      await nb.checkFile(own.path);
      expect(nb.pageTitleOf(id), isNot('copy'));
      expect(nb.otherVersion(row(nb, copy)), isNotNull);
      own.writeAsStringSync(text('own'));
      await nb.checkFile(own.path);
      shownFromOwn(nb, own, [copy]);
    },
  );

  test(
    'a page whose own file is deleted while Noted runs is shown from the copy',
    () async {
      late File own;
      final nb = await restarted(
        folders: ['f1'],
        then: () {
          own = put('f1', '$id.canvas', 'own');
          put('pages', copyName, 'copy');
        },
      );
      own.deleteSync();
      await nb.checkFile(own.path);
      await nb.checkFolders();
      expect(nb.pageTitleOf(id), 'copy');
    },
  );

  for (final removed in [false, true]) {
    test(
      'the copy the user chose is ${removed ? 'in a folder that is removed from the sidebar' : 'deleted'}: another copy does not take the place of a damaged own file',
      () async {
        late File own, chosen, other;
        final nb = await restarted(
          folders: ['f1', 'f2'],
          then: () {
            own = put('f1', '$id.canvas', 'own')
              ..writeAsStringSync('{"damaged');
            chosen = put('f2', copyName, 'chosen');
            other = put('pages', copyName, 'copy');
          },
        );
        await nb.openOtherVersion(row(nb, chosen));
        expect(nb.pageTitleOf(id), 'chosen');
        await nb.open(nb.tree.roots.firstWhere((r) => r.id != id).id);
        if (removed) {
          await nb.removeStandaloneFolder(
            nb.standaloneFolders
                .singleWhere((f) => samePath(f.path, at('f2')))
                .path,
          );
        } else {
          chosen.deleteSync();
          await nb.checkFile(chosen.path);
          await nb.checkFolders();
          await nb.checkFolders();
        }
        expect(nb.pageTitleOf(id), isNull);
        expect(nb.otherVersion(row(nb, other)), isNotNull);
        expect(row(nb, own).duplicateOf, isNull);
      },
    );
  }

  test('an own file in a folder that is only read goes first too, and nothing is written there', () async {
    late File own, copy;
    w.crash(
      await restarted(
        folders: ['f1'],
        then: () {
          own = put('f1', '$id.canvas', 'own');
          copy = put('pages', copyName, 'copy');
        },
      ),
    );
    final before = files(['pages', 'f1']);
    final nb = w.make(readOnlyRoots: [at('f1')]);
    await nb.load();
    shownFromOwn(nb, own, [copy]);
    expect(nb.isReadOnlyPage(id), isTrue);
    await nb.checkFolders();
    await nb.flush();
    shownFromOwn(nb, own, [copy]);
    expect(files(['pages', 'f1']), before);
  });

  test('a copy that is open stays open until Noted restarts', () async {
    final nb = await restarted(
      folders: ['f1'],
      then: () => put('pages', copyName, 'copy'),
    );
    await nb.open(id);
    final own = put('f1', '$id.canvas', 'own');
    await nb.checkFile(own.path);
    await nb.checkFolders();
    expect(nb.pageTitleOf(id), 'copy');
    expect(nb.otherVersion(row(nb, own)), isNotNull);
    expect(nb.tree[id], isNotNull);
    await nb.rename(id, 'copy, typed');
    await nb.flush();
    expect(
      File('${w.pages.path}/$copyName').readAsStringSync(),
      contains('copy, typed'),
    );
    expect(own.readAsStringSync(), text('own'));
    w.crash(nb);
    final again = w.make();
    await again.load();
    shownFromOwn(again, own, [File('${w.pages.path}/$copyName')]);
  });

  for (final (name, damage) in [
    ('damaged', (File f) => f.writeAsStringSync('{"format": 1, "damaged')),
    (
      'not downloaded',
      (File f) {
        File('${f.parent.path}/.$id.canvas.icloud').writeAsStringSync('');
        f.deleteSync();
      },
    ),
  ]) {
    test(
      'an own file that is $name: the copy does not take its place by itself, and both are listed',
      () async {
        late File own, copy;
        final nb = await restarted(
          folders: ['f1'],
          then: () {
            own = put('f1', '$id.canvas', 'own');
            damage(own);
            copy = put('pages', copyName, 'copy');
          },
        );
        void hidden() {
          expect(nb.pageTitleOf(id), isNull);
          expect(row(nb, own).duplicateOf, isNull);
          final v = nb.otherVersion(row(nb, copy))!;
          expect(v.title, 'copy');
          expect(v.text, "In Pages. The one in f1 can't be opened now.");
        }

        hidden();
        await nb.checkFolders();
        hidden();
        // It reads again: the page is shown from it.
        final stub = File('${own.parent.path}/.$id.canvas.icloud');
        if (stub.existsSync()) stub.deleteSync();
        own.writeAsStringSync(text('own'));
        await nb.checkFile(own.path);
        shownFromOwn(nb, own, [copy]);
      },
    );

    test(
      'an own file that is $name: the user can show the copy; with the own file gone it is the page',
      () async {
        late File own, copy;
        void lay() {
          own = put('f1', '$id.canvas', 'own');
          damage(own);
          copy = put('pages', copyName, 'copy');
        }

        final nb = await restarted(folders: ['f1'], then: lay);
        await nb.openOtherVersion(row(nb, copy));
        expect(nb.pageTitleOf(id), 'copy');
        expect(nb.currentId, id);
        await nb.flush();
        w.crash(nb);

        final again = w.make();
        await again.load();
        expect(again.pageTitleOf(id), isNull);
        for (final f in [own, File('${own.parent.path}/.$id.canvas.icloud')]) {
          if (f.existsSync()) f.deleteSync();
        }
        await again.checkFile(own.path);
        await again.checkFolders();
        expect(again.pageTitleOf(id), 'copy');
      },
    );
  }

  test("the copy's attachments stay, and the page moved back beside the copy keeps both", () async {
    late File own, copy;
    final nb = await restarted(
      binders: ['f1'],
      then: () {
        own = put('f1', '$id.canvas', 'own');
        copy = put('pages', copyName, 'copy');
        File('${w.pages.path}/$id.assets/pic.png')
          ..parent.createSync()
          ..writeAsBytesSync([1, 2, 3]);
      },
    );
    await nb.checkFolders();
    final pic = File('${w.pages.path}/$id.assets/pic.png');
    expect(pic.readAsBytesSync(), [1, 2, 3]);
    final copied = copy.readAsBytesSync();
    expect(await nb.moveToLocation(id), isTrue);
    await nb.flush();
    expect(own.existsSync(), isFalse);
    expect(
      File('${w.pages.path}/$id.canvas').readAsStringSync(),
      contains('"own"'),
    );
    expect(pic.readAsBytesSync(), [1, 2, 3]);
    if (copy.existsSync()) expect(copy.readAsBytesSync(), copied);
  });

  test('two files with the own name stay as they were', () async {
    final nb = await restarted(
      folders: ['f1'],
      then: () {
        put('pages', '$id.canvas', 'first');
        put('f1', '$id.canvas', 'second');
      },
    );
    expect(nb.pageTitleOf(id), 'first');
  });
}
