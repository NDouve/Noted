// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A page's own file, `<id>.canvas`, goes before a sync client's conflict copy of it
// in another folder; the copy is listed as another version. Nothing is written,
// renamed or deleted for it.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/counting_io.dart';
import 'support/same_path.dart';
import 'support/trouble_world.dart';
import 'support/user_move.dart';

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
  // Not beside the binders, where Noted finds a renamed one again by itself.
  String away() => '${(Directory(at('drive'))..createSync()).path}/away';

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
    FutureOr<void> Function()? then,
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
    await then?.call();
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
      await userDelete(own);
      await userDelete(w.settings);
    }
  });

  test('a folder that comes back with the own file shows the page', () async {
    late File own, copy;
    final nb = await restarted(
      folders: ['f1'],
      then: () async {
        own = put('f1', '$id.canvas', 'own');
        copy = put('pages', copyName, 'copy');
        await userMove(Directory(at('f1')), away());
      },
    );
    expect(nb.pageTitleOf(id), 'copy');
    await userMove(Directory(away()), at('f1'));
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
      await userDelete(own);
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
          await userDelete(chosen);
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

  for (final (name, says, damage) in [
    (
      'damaged',
      "can't be read now",
      (File f) => f.writeAsStringSync('{"format": 1, "damaged'),
    ),
    (
      'not downloaded',
      "isn't downloaded yet",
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
          expect(v.text, 'In Pages. The page itself is in f1 and $says.');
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
          if (f.existsSync()) await userDelete(f);
        }
        await again.checkFile(own.path);
        await again.checkFolders();
        expect(again.pageTitleOf(id), 'copy');
      },
    );
  }

  for (final (kind, live, two) in [
    for (final kind in ['binder', 'folder'])
      for (final live in [true, false]) ...[
        (kind, live, false),
        (kind, live, true),
      ],
  ]) {
    test(
      'the $kind with the own file goes offline ${live ? 'while Noted runs' : 'before the start'}${two ? ', with two copies' : ''}: the copy can be opened, and the page is back when that is',
      () async {
        late File own, copy;
        File? second;
        void lay() {
          own = put('own', '$id.canvas', 'own');
          copy = put('f1', copyName, 'copy');
          if (two) second = put('pages', '$id-LAPTOP.canvas', 'second');
        }

        Future<void> leave() => userMove(Directory(at('own')), away());
        final said = <String>[];
        w.onMake = (nb) => nb.attachmentNotices.listen(said.add);
        final nb = await restarted(
          binders: [if (kind == 'binder') 'own'],
          folders: ['f1', if (kind == 'folder') 'own'],
          then: () async {
            lay();
            if (!live) await leave();
          },
        );
        final copies = [copy, ?second];
        if (live) {
          shownFromOwn(nb, own, copies);
          await leave();
          await nb.checkFolders();
          await nb.checkFolders();
          for (final c in copies) {
            final v = nb.otherVersion(row(nb, c))!;
            expect(v.title, 'own');
            expect(
              v.text,
              'In ${c == copy ? 'f1' : 'Pages'}. The page itself is in own, which can\'t be reached now.',
            );
          }
          // A copy that arrives meanwhile is listed too.
          final late = put('f1', '$id-TABLET.canvas', 'late');
          await nb.checkFile(late.path);
          expect(nb.otherVersion(row(nb, late)), isNotNull);
          expect(nb.pageTitleOf(id), kind == 'binder' ? 'own' : isNull);
          copies.add(late);
          final told = await nb.openOtherVersion(row(nb, copy));
          expect(
            told,
            'Showing the version in f1. The page itself is listed again once it can be opened.',
          );
        } else {
          expect(
            nb.pageTitleOf(id),
            two ? 'second' : 'copy',
            reason: 'what is in the folder is not known',
          );
          expect(said, [
            '"${two ? 'second' : 'copy'}" is shown from a conflict copy in ${two ? 'Pages' : 'f1'}. own can\'t be reached now; if the page itself is there, it is shown again once that can be.',
          ]);
          if (two) await nb.openOtherVersion(row(nb, copy));
          if (!two) await nb.open(id);
        }
        expect(nb.pageTitleOf(id), 'copy');
        await nb.checkFolders();
        expect(nb.pageTitleOf(id), 'copy');

        // Back while the copy is open: that stays, and nothing else is claimed.
        said.clear();
        await userMove(Directory(away()), at('own'));
        await nb.checkFolders();
        await nb.checkFolders();
        expect(nb.currentId, id);
        expect(nb.pageTitleOf(id), 'copy');
        expect(
          nb.otherVersion(row(nb, own))!.text,
          'In own. The one in f1 is shown.',
        );
        expect(said, isEmpty);
        final before = files(['pages', 'f1', 'own']);
        await nb.open(nb.tree.roots.firstWhere((r) => r.id != id).id);
        await nb.checkFolders();
        shownFromOwn(nb, own, copies);
        expect(
          said.single,
          '"own" is shown from own, where its own file is. The version in f1 is under Other versions.',
        );
        await nb.flush();
        expect(files(['pages', 'f1', 'own']), before);
      },
    );
  }

  test('the own file is back, but its drive does not answer: it is not read until it does', () async {
    final io = IoLog();
    await countingIo(io, () async {
      late File own, copy;
      final nb = await restarted(
        folders: ['f1', 'own'],
        then: () {
          own = put('own', '$id.canvas', 'own');
          copy = put('f1', copyName, 'copy');
        },
      );
      await userMove(Directory(at('own')), away());
      await nb.checkFolders();
      await nb.checkFolders();
      await nb.openOtherVersion(row(nb, copy));
      await userMove(Directory(away()), at('own'));
      await nb.checkFolders();
      await nb.checkFolders();
      await nb.open(nb.tree.roots.firstWhere((r) => r.id != id).id);
      final answer = Completer<Object?>();
      nb.driveGateForTest
        ..limit = const Duration(milliseconds: 60)
        ..question = (f) => samePath(f, at('own')) ? answer.future : Future.value();
      io.blocking.clear();
      Directory(at('f2')).createSync();
      await nb.addStandaloneFolder(at('f2'));
      expect(io.blockingIn(at('own')), isEmpty);
      expect(nb.pageTitleOf(id), 'copy');
      answer.complete(null);
      await nb.checkFolders();
      shownFromOwn(nb, own, [copy]);
    });
  });

  test('the folder with the own file is offline, and comes back without it: the copy is the page', () async {
    late File own;
    final nb = await restarted(
      folders: ['f1'],
      then: () {
        own = put('f1', '$id.canvas', 'own');
        put('pages', copyName, 'copy');
      },
    );
    await userMove(Directory(at('f1')), away());
    // The watcher may name the file before the folder is seen to be gone.
    await nb.checkFile(own.path);
    await nb.checkFolders();
    expect(nb.pageTitleOf(id), isNull);
    File('${away()}/$id.canvas').deleteSync();
    await userMove(Directory(away()), at('f1'));
    await nb.checkFolders();
    await nb.checkFolders();
    expect(nb.pageTitleOf(id), 'copy');
  });

  for (final (kind, gone) in [
    for (final kind in ['folder', 'binder'])
      for (final gone in [true, false]) (kind, gone),
  ]) {
    test(
      'a page that has only copies, and the $kind of the shown one goes offline${gone ? ', its file seen gone first' : ''}: the other copy is listed, and no own file is claimed',
      () async {
        late File shown, other;
        final nb = await restarted(
          binders: [if (kind == 'binder') 'f1'],
          folders: [if (kind == 'folder') 'f1', 'f2'],
          then: () {
            shown = put('f1', copyName, 'shown');
            other = put('f2', '$id-LAPTOP.canvas', 'other');
          },
        );
        // The first place listed gives the page; the other one waits as a row.
        if (nb.pageTitleOf(id) != 'shown') {
          await nb.openOtherVersion(row(nb, shown));
          await nb.open(nb.tree.roots.firstWhere((r) => r.id != id).id);
        }
        expect(nb.pageTitleOf(id), 'shown', reason: 'set-up');
        await userMove(Directory(at('f1')), away());
        if (gone) await nb.checkFile(shown.path);
        await nb.checkFolders();
        await nb.checkFolders();
        final listed = rows(nb).where((u) => samePath(u.path, other.path));
        for (final u in listed) {
          expect(nb.otherVersion(u)!.text, isNot(contains('The page itself')));
          expect(
            nb.otherVersion(u)!.text,
            'In f2. Another version is in f1, which can\'t be reached now.',
          );
          expect(
            await nb.openOtherVersion(u),
            'Showing the version in f2 until Noted closes.',
          );
        }
        if (kind == 'folder') expect(listed, isEmpty);
        expect(nb.pageTitleOf(id), 'other');
      },
    );
  }

  test('an own file in a binder folder that now holds another binder stays the page, and the copy is not shown for it', () async {
    late File own, copy;
    final nb = await restarted(
      binders: ['binder'],
      then: () {
        own = put('binder', '$id.canvas', 'own');
        copy = put('pages', copyName, 'copy');
      },
    );
    final file = File('${at('binder')}/$binderFileName');
    final mine = file.readAsStringSync();
    file.writeAsStringSync(
      Binder.create(title: 'Other', color: binderPalette[2]).write(),
    );
    await nb.checkBinderFile(file.path);
    await nb.checkFolders();
    expect(nb.binders.single.hold, isNotNull, reason: 'set-up: held');
    expect(nb.pageTitleOf(id), 'own');
    final v = nb.otherVersion(row(nb, copy));
    expect(v!.text, startsWith('In Pages. The one in'));
    file.writeAsStringSync(mine);
    await nb.checkBinderFile(file.path);
    await nb.checkFolders();
    shownFromOwn(nb, own, [copy]);
  });

  test('a damaged own file whose folder then goes offline: the copy still waits for the user, who opens it and gets the page back', () async {
    late File own, copy;
    final nb = await restarted(
      folders: ['f1'],
      then: () {
        own = put('f1', '$id.canvas', 'own');
        copy = put('pages', copyName, 'copy');
      },
    );
    own.writeAsStringSync('{"damaged');
    await nb.checkFile(own.path);
    expect(nb.otherVersion(row(nb, copy))!.title, 'own');
    await userMove(Directory(at('f1')), away());
    await nb.checkFolders();
    await nb.checkFolders();
    expect(nb.pageTitleOf(id), isNull);
    expect(
      nb.otherVersion(row(nb, copy))!.text,
      "In Pages. The page itself is in f1, which can't be reached now.",
    );
    await nb.openOtherVersion(row(nb, copy));
    await nb.open(nb.tree.roots.firstWhere((r) => r.id != id).id);
    // Back, and still damaged: what the user opened stays.
    await userMove(Directory(away()), at('f1'));
    await nb.checkFolders();
    expect(nb.pageTitleOf(id), 'copy');
    own.writeAsStringSync(text('own'));
    await nb.checkFile(own.path);
    await nb.checkFolders();
    shownFromOwn(nb, own, [copy]);
  });

  for (final (name, change, says) in <(String, FutureOr<void> Function(File), String)>[
    (
      'is gone',
      userDelete,
      "The page itself is in own, which can't be reached now.",
    ),
    (
      "is another binder's",
      (f) => f.writeAsStringSync(
        Binder.create(
          id: newId(),
          title: 'Other',
          color: binderPalette.first,
        ).write(),
      ),
      'is shown.',
    ),
  ]) {
    test(
      'the binder file beside the own file $name: the copy can be opened, and the page is back when that is',
      () async {
        late File own, copy;
        final nb = await restarted(
          binders: ['own'],
          then: () {
            own = put('own', '$id.canvas', 'own');
            copy = put('pages', copyName, 'copy');
          },
        );
        final file = File('${at('own')}/$binderFileName'),
            was = file.readAsStringSync();
        await change(file);
        await nb.reopenForTest(nb.binders.single.path);
        expect(nb.otherVersion(row(nb, copy))!.text, endsWith(says));
        await nb.openOtherVersion(row(nb, copy));
        expect(nb.pageTitleOf(id), 'copy');
        file.writeAsStringSync(was);
        await nb.reopenForTest(nb.binders.single.path);
        expect(nb.pageTitleOf(id), 'copy');
        await nb.open(nb.tree.roots.firstWhere((r) => r.id != id).id);
        await nb.checkFolders();
        if (says == 'is shown.') {
          expect(
            nb.pageTitleOf(id),
            'copy',
            reason: 'chosen over the page itself',
          );
        } else {
          shownFromOwn(nb, own, [copy]);
        }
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
