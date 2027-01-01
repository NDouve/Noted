// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Remove from sidebar records the binder's id as removed before its first
// await (so a discovery pass can't list it again meanwhile). When the user
// declines to leave the open page (its save and its recovery both fail) the
// binder stays listed, and what the call recorded must be undone.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';

import 'support/busy_retry.dart';
import 'support/trouble_world.dart';

void main() {
  late TroubleWorld w;

  setUp(() async {
    w = TroubleWorld();
    await w.init();
  });

  tearDown(() => w.dispose());

  Map<String, Object?> saved() => jsonDecode(savedText(w.settings)) as Map<String, Object?>;

  // A notebook with a binder (id [id]) whose open page can neither be saved
  // nor kept in recovery.
  Future<(Notebook, String)> stuckBinder(String id) async {
    final dir = await Directory('${w.root.path}/Bind').create();
    await BinderStore(dir).create(Binder.create(title: 'Bind', id: id, color: binderPalette.first));
    final nb = w.make();
    await nb.load();
    final section = await nb.addBinder(dir.path);
    final page = await nb.createPage(binderPath: section.path);
    await nb.flush();
    await nb.open(page);
    await w.rec.parent.create(recursive: true);
    File(w.rec.path).writeAsStringSync('in the way');
    nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    w.storeFor(Directory(section.path)).failWith = accessDenied();
    await nb.flush();
    return (nb, section.path);
  }

  const id = 'a000000000000001';

  // A cover change of [path] that can't be written until the page's
  // question; its loss is confirmed, and leaving the page is declined after
  // [meanwhile].
  Future<void> refusedCover(Notebook nb, String path, {Future<void> Function()? meanwhile}) async {
    final file = BinderStore(Directory(path)).file;
    Future<void> readOnly(bool on) async => Platform.isWindows
        ? await Process.run('attrib', [on ? '+R' : '-R', file.path])
        : await Process.run('chmod', [on ? '444' : '644', file.path]);
    await readOnly(true);
    addTearDown(() => readOnly(false));
    expect(await nb.updateBinder(path, title: 'Draft'), isFalse);
    nb.questioner = (q, t) async {
      if (q == UserQuestion.discardCoverChanges) return true;
      await readOnly(false);
      await meanwhile?.call();
      return false;
    };
  }

  String titleOf(String path) => Binder.parse(BinderStore(Directory(path)).file.readAsStringSync()).title;

  test('declining to leave the page after the loss of a cover change was confirmed: the change is kept and lands', () async {
    final (nb, path) = await stuckBinder(id);
    await refusedCover(nb, path);
    await expectLater(nb.removeBinder(path), throwsA(isA<LeaveCancelled>()));
    expect(nb.coverPendingFor(path), hasLength(1));
    expect(nb.binders.single.title, 'Draft');
    await until(() => nb.coverPendingFor(path).isEmpty);
    expect(titleOf(path), 'Draft');
  });

  test('the same, the binder reopened during the question: the change is kept and lands', () async {
    final (nb, path) = await stuckBinder(id);
    final section = nb.binders.single;
    await refusedCover(nb, path, meanwhile: () => nb.reopenForTest(path));
    await expectLater(nb.removeBinder(path), throwsA(isA<LeaveCancelled>()));
    expect(nb.binders.single, isNot(same(section)));
    expect(nb.coverPendingFor(path), hasLength(1));
    expect(nb.binders.single.title, 'Draft');
    await until(() => nb.coverPendingFor(path).isEmpty);
    expect(titleOf(path), 'Draft');
  });

  test('the same, a newer change of the same field made during the question: the newer one stays', () async {
    final (nb, path) = await stuckBinder(id);
    late Future<bool> newer;
    await refusedCover(nb, path, meanwhile: () async {
      newer = nb.updateBinder(path, title: 'Newer');
      await newer;
    });
    await expectLater(nb.removeBinder(path), throwsA(isA<LeaveCancelled>()));
    expect(nb.binders.single.title, 'Newer');
    await until(() => nb.coverPendingFor(path).isEmpty);
    await nb.runOnChainForTest(() async {});
    expect(titleOf(path), 'Newer');
  });

  test('declining to leave the page keeps the binder listed, its id recorded and not removed', () async {
    final (nb, path) = await stuckBinder(id);
    nb.questioner = (q, t) async => false; // keep the page
    await expectLater(nb.removeBinder(path), throwsA(isA<LeaveCancelled>()));
    expect(nb.binders.map((b) => b.path), [path]);
    // A settings write afterwards, and a restart, see it as it was.
    final extra = await Directory('${w.root.path}/extra').create();
    await nb.addStandaloneFolder(extra.path);
    expect((saved()['binderIds'] as Map)[path], id);
    expect(saved()['removedBinders'] ?? const [], isEmpty);
    // A copy of the binder elsewhere is still refused as a copy of a listed one.
    final copy = await Directory('${w.root.path}/Copy').create();
    File('$path/$binderFileName').copySync('${copy.path}/$binderFileName');
    await expectLater(nb.addBinder(copy.path), throwsA(isA<NotebookException>()));
    expect(nb.binders, hasLength(1));
    w.storeFor(Directory(path)).failWith = null;
    File(w.rec.path).deleteSync();
    await nb.flush();
    final again = w.make();
    await again.load();
    await again.discoveryIdle;
    expect(again.binders.map((b) => b.path), [path]);
    expect((saved()['binderIds'] as Map)[path], id);
    expect(saved()['removedBinders'] ?? const [], isEmpty);
  });

  test('control: when the removal goes through, the id is remembered as removed', () async {
    final (nb, path) = await stuckBinder(id);
    w.storeFor(Directory(path)).failWith = null;
    File(w.rec.path).deleteSync();
    await nb.removeBinder(path);
    expect(nb.binders, isEmpty);
    expect(saved()['removedBinders'], [id]);
    expect(saved()['binderIds'], isEmpty);
  });

  // What is about to write into it asks the list right before it does.
  test('a binder, or a folder of pages, that nothing waits for is off the list as soon as it is removed', () async {
    final nb = w.make();
    await nb.load();
    final binder = (await nb.addBinder((await Directory('${w.root.path}/Bind').create()).path)).path;
    final folder = await nb.addStandaloneFolder((await Directory('${w.root.path}/Loose').create()).path);
    final removing = nb.removeBinder(binder);
    expect(nb.binders, isEmpty);
    final removingFolder = nb.removeStandaloneFolder(folder);
    expect(nb.standaloneFolders, isEmpty);
    await removing;
    await removingFolder;
  });

  test('two overlapping removes, the first declined and the second confirmed: the id ends up removed', () async {
    final (nb, path) = await stuckBinder(id);
    var asked = 0;
    nb.questioner = (q, t) async {
      asked++;
      if (asked == 1) return false; // the first remove is declined at once...
      await Future<void>.delayed(const Duration(milliseconds: 200));
      return true; // ...the second, still waiting, is confirmed
    };
    final first = nb.removeBinder(path);
    final second = nb.removeBinder(path);
    Object? firstError;
    try {
      await first;
    } on Object catch (e) {
      firstError = e;
    }
    await second;
    expect(asked, greaterThan(0));
    expect(firstError == null || firstError is LeaveCancelled, isTrue);
    expect(nb.binders, isEmpty, reason: 'the confirmed remove went through');
    expect(saved()['removedBinders'], [id]);
    expect(saved()['binderIds'], isEmpty);
  });
}
