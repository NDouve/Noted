// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What an update asks the real notebook before and at the exit.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/update/update_document.dart';
import 'package:noted_core/noted_core.dart';

import '../support/binder_seams.dart';
import '../support/trouble_world.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TroubleWorld w;

  setUp(() async {
    w = TroubleWorld();
    await w.init();
  });
  tearDown(() => w.dispose());

  test('drafts are committed and written, and then nothing is unsaved', () async {
    final nb = w.make();
    final document = NotebookDocument(nb);
    final id = await w.editedPage(nb);
    var committed = false;
    void commit() {
      committed = true;
      nb.current!.createBoxAt(const Bounds(200, 200, 0, 0));
    }

    nb.current!.addEditorCommit(commit);
    await document.commitAndFlush();
    expect(committed, isTrue);
    expect(w.pageFile(id).readAsStringSync(), contains('200'));
    expect(await document.allSaved(), isTrue);
    nb.current!.removeEditorCommit(commit);
  });

  test('a save that fails is not saved, also once the edits are kept in recovery', () async {
    final nb = w.make();
    final document = NotebookDocument(nb);
    await w.editedPage(nb);
    w.storeFor(w.pages).failWith = accessDenied();
    await document.commitAndFlush();
    expect(await document.allSaved(), isFalse);
    // Kept edits of a page that was left count too.
    await nb.createPage();
    expect((await nb.pendingRecovery()).entries, isNotEmpty);
    expect(nb.trouble.isTrouble, isFalse);
    expect(await document.allSaved(), isFalse);
  });

  test('a cover change still being written is unsaved, though not stuck', () async {
    final seams = Seams();
    final folder = await Directory('${w.root.path}/Work').create();
    final nb = Notebook(
      PageStore(w.pages),
      buildModules(),
      bindersFile: w.settings,
      recoveryDirectory: w.rec,
      folderCheckInterval: Duration.zero,
      binderStoreFactory: (d) => SeamStore(d, seams),
    );
    w.opened.add(nb);
    await nb.load();
    final binder = await nb.addBinder(folder.path);
    final document = NotebookDocument(nb);
    expect(await document.allSaved(), isTrue);
    final hung = seams.holdNext();
    final write = nb.updateBinder(binder.path, title: 'Renamed');
    expect(nb.coverNotSaved(binder.path), isFalse, reason: 'not stuck');
    expect(await document.allSaved(), isFalse);
    hung.complete();
    await write;
    expect(await document.allSaved(), isTrue);
  });

  test('the page is opened again, and one that is gone is skipped', () async {
    final nb = w.make();
    final document = NotebookDocument(nb);
    await nb.load();
    final first = nb.currentId!;
    final second = await nb.createPage();
    await document.show(page: first);
    expect(nb.currentId, first);
    await document.show(page: 'no-such-page');
    expect(nb.currentId, first);
    await document.show(cover: '/no/such/binder');
    expect(nb.coverPath, isNull);
    await document.show(page: second);
    expect(document.pageId, second);
  });

  test('the switch and the build that did not start are kept with unknown settings', () async {
    final file = File('${w.root.path}/settings.json')..writeAsStringSync('{"format":1,"other":[1]}');
    final settings = AppSettings(file);
    expect(settings.checkForUpdates, isTrue);
    settings.checkForUpdates = false;
    settings.notStartedUpdateBuild = 7;
    final read = AppSettings(file);
    expect((read.checkForUpdates, read.notStartedUpdateBuild), (false, 7));
    expect(file.readAsStringSync(), contains('"other":[1]'));
  });

  test('a setting of the update that cannot be written is said, and the switch keeps its state', () {
    final file = File('${w.root.path}/settings.json')..writeAsStringSync('{"format":1}');
    final settings = AppSettings(file);
    final blocker = Directory('${file.path}.tmp')..createSync();
    var told = 0;
    settings.addListener(() => told++);
    final notSaved = throwsA(isA<SettingsSaveException>());
    expect(() => settings.checkForUpdates = false, notSaved);
    expect(() => settings.oldCopiesAsked = true, notSaved);
    expect((settings.checkForUpdates, settings.oldCopiesAsked, told), (true, false, 0));
    expect(() => settings.notStartedUpdateBuild = 7, notSaved);
    expect(file.readAsStringSync(), '{"format":1}');
    blocker.deleteSync();
    settings.checkForUpdates = false;
    settings.oldCopiesAsked = true;
    final read = AppSettings(file);
    expect((read.checkForUpdates, read.oldCopiesAsked, read.notStartedUpdateBuild), (false, true, 7));
  });

  test('nothing the update remembers by itself replaces settings that cannot be read', () {
    final file = File('${w.root.path}/settings.json')..writeAsStringSync('{damaged');
    final settings = AppSettings(file);
    final notSaved = throwsA(isA<SettingsSaveException>());
    expect(() => settings.oldCopiesAsked = true, notSaved);
    expect(() => settings.notStartedUpdateBuild = 7, notSaved);
    expect(file.readAsStringSync(), '{damaged');
  });
}
