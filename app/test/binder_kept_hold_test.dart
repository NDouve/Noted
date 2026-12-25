// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A test that hangs fails after 5 minutes instead of holding the run.
@Timeout(Duration(minutes: 5))
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted/src/save_trouble_bar.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

// A synced binder that arrives in a folder recovery still keeps edits for: discovery
// doesn't list it, says why, and leaves the two ways out to the user.
void main() {
  late Directory root;
  late List<Notebook> opened;
  late List<AppSettings> openedSettings;
  late List<(UserQuestion, String)> asked;
  late bool answer;
  final sep = Platform.pathSeparator;
  const binderId = 'aaaaaaaaaaaaaaaa', pageId = 'eeeeeeeeeeeeeeee', otherPage = 'dddddddddddddddd';

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_kept_hold');
    opened = [];
    openedSettings = [];
    asked = [];
    answer = true;
  });

  tearDown(() async {
    for (final nb in [...opened]) {
      nb.binderHook = null;
      await nb.discoveryIdle;
      await nb.flush();
      nb.dispose();
    }
    for (final s in openedSettings) {
      s.dispose();
    }
    await deleteTestFolder(root);
  });

  String at(String name) => '${root.path}${sep}app${sep}binders$sep$name';
  File bindersFile() => File('${root.path}${sep}app${sep}binders.json');

  Future<Notebook> started() async {
    final s = AppSettings(File('${root.path}${sep}app${sep}settings.json'));
    openedSettings.add(s);
    final nb = Notebook(
      PageStore(Directory('${root.path}${sep}pages')),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: bindersFile(),
      settings: s,
      folderCheckInterval: Duration.zero,
    );
    nb.questioner = (q, title) async {
      asked.add((q, title));
      return answer;
    };
    opened.add(nb);
    await nb.load();
    await nb.discoverBinders();
    return nb;
  }

  Future<void> close(Notebook nb) async {
    await nb.discoveryIdle;
    await nb.flush();
    nb.dispose();
    opened.remove(nb);
  }

  NotedPage page(String id, String title) => NotedPage.create(PageMeta.create(id: id, title: title, order: 0));

  // An edit of page [id] kept for [folder].
  Future<RecoveryEntry> keep(Notebook nb, String folder, {String id = pageId}) =>
      nb.recoveryStoreForTest!.write(folder: folder, page: page(id, 'Kept title'), baseText: null, time: DateTime.now());

  // A binder of another device, with the page [pageId] in it.
  void arrive(String name) {
    final d = Directory(at(name))..createSync(recursive: true);
    File('${d.path}$sep$binderFileName').writeAsStringSync(Binder.create(id: binderId, title: 'Theirs', color: 'blue').write());
    File('${d.path}$sep$pageId.canvas').writeAsStringSync(writePage(page(pageId, 'Their title')));
  }

  Map<String, String> bytesIn(String dir) => {
    for (final e in Directory(dir).listSync(recursive: true))
      if (e is File) e.path: contentHash(e.readAsBytesSync()),
  };
  String titleAt(String name) => readPage(File('${at(name)}$sep$pageId.canvas').readAsStringSync()).meta.title;

  void held(Notebook nb, String name, {int pages = 1}) {
    expect(nb.binders, isEmpty);
    expect(nb.keptEditsHolds.map((h) => (h.path, h.title, h.pages)), [(at(name), 'Theirs', pages)]);
  }

  test('an arriving binder in a folder edits are kept for is not listed, in this session and after a restart', () async {
    var nb = await started();
    final e = await keep(nb, at('Work'));
    arrive('Work');
    final before = bytesIn(at('Work')), entry = e.file.readAsStringSync();
    for (final restart in [false, true]) {
      if (restart) {
        await close(nb);
        nb = await started();
      }
      await nb.discoverBinders();
      await nb.recoverNowForTest();
      held(nb, 'Work');
      expect(nb.keptEditsHolds.single.reason, allOf(contains('unsaved edits for 1 page'), contains(at('Work')), contains("can't tell whether")));
      expect(bytesIn(at('Work')), before);
      expect(e.file.readAsStringSync(), entry);
    }
    expect(asked, isEmpty);
  });

  test('an edit kept for a folder inside the binder counts; one for a folder with a longer name does not', () async {
    final nb = await started();
    await keep(nb, '${at('Work')}${sep}Inside');
    arrive('Work');
    await nb.discoverBinders();
    held(nb, 'Work');
    Directory(at('Work')).deleteSync(recursive: true);
    await nb.discoverBinders();
    expect(nb.keptEditsHolds, isEmpty, reason: 'nothing is there any more');
    await keep(nb, at('Else where'));
    arrive('Else');
    await nb.discoverBinders();
    expect(nb.binders.single.path, at('Else'));
    expect(nb.keptEditsHolds, isEmpty);
  });

  test('an edit kept between the look and the listing stops it', () async {
    final nb = await started();
    arrive('Work');
    RecoveryEntry? e;
    nb.binderHook = (point, path) async {
      if (point == 'opened' && e == null) e = await keep(nb, at('Work'));
    };
    await nb.discoverBinders();
    expect(e, isNotNull);
    held(nb, 'Work');
    expect(titleAt('Work'), 'Their title');
    expect(e!.file.existsSync(), isTrue);
    expect(nb.pageTitleOf(pageId), isNull);
  });

  test('a recovery file that changed for another folder meanwhile: asked again, and listed', () async {
    final nb = await started();
    arrive('Work');
    var done = false;
    nb.binderHook = (point, path) async {
      if (point != 'opened' || done) return;
      done = true;
      await keep(nb, at('Else'));
    };
    await nb.discoverBinders();
    expect(done, isTrue);
    expect(nb.binders.single.path, at('Work'));
  });

  test('a recovery file that can\'t be read holds it and says so; it is listed once it can', () async {
    final nb = await started();
    final e = await keep(nb, at('Else'));
    final good = e.file.readAsStringSync();
    // What it is for can't be told: a folder where the file was.
    e.file.deleteSync();
    Directory(e.file.path).createSync();
    arrive('Work');
    await nb.discoverBinders();
    held(nb, 'Work', pages: 0);
    expect(nb.keptEditsHolds.single.reason, contains("wasn't added by itself. "));
    expect(nb.keptEditsHolds.single.reason, contains('kept edits'));
    await expectLater(nb.discardFolderEdits(at('Work')), throwsA(isA<NotebookException>()));
    Directory(e.file.path).deleteSync();
    e.file.writeAsStringSync(good);
    await nb.discoverBinders();
    expect(nb.binders.single.path, at('Work'));
    expect(nb.keptEditsHolds, isEmpty);
  });

  test('nothing kept: listed as before', () async {
    final nb = await started();
    arrive('Work');
    await nb.discoverBinders();
    expect(nb.binders.single.path, at('Work'));
    expect(nb.keptEditsHolds, isEmpty);
  });

  test('Open it: asks and says the edits go back into it, and does as Open binder', () async {
    final nb = await started();
    final e = await keep(nb, at('Work'));
    arrive('Work');
    await nb.discoverBinders();
    answer = false;
    await nb.openHeldBinder(at('Work'));
    expect(asked, [(UserQuestion.openWithKeptEdits, 'Noted keeps unsaved edits for 1 page of this folder.')]);
    held(nb, 'Work');
    answer = true;
    await nb.openHeldBinder(at('Work'));
    expect(nb.binders.single.path, at('Work'));
    expect(nb.keptEditsHolds, isEmpty);
    await nb.recoverNowForTest();
    expect(e.file.existsSync(), isFalse, reason: 'its edit went into the page');
    expect(readPage(File('${at('Work')}$sep$pageId.canvas').readAsStringSync()).id, pageId);
  });

  test('Open it, when another binder is in the folder by then: refused', () async {
    final nb = await started();
    await keep(nb, at('Work'));
    arrive('Work');
    await nb.discoverBinders();
    nb.questioner = (q, title) async {
      File('${at('Work')}$sep$binderFileName').writeAsStringSync(Binder.create(id: 'bbbbbbbbbbbbbbbb', title: 'A third one', color: 'red').write());
      return true;
    };
    await expectLater(nb.openHeldBinder(at('Work')), throwsA(isA<NotebookException>()));
    expect(nb.binders, isEmpty);
    expect(titleAt('Work'), 'Their title');
  });

  test('Discard: asks, deletes what was there when it asked and nothing else, and the binder is listed', () async {
    final nb = await started();
    final a = await keep(nb, at('Work')), b = await keep(nb, at('Work'), id: otherPage), other = await keep(nb, at('Else'));
    arrive('Work');
    await nb.discoverBinders();
    held(nb, 'Work', pages: 2);
    answer = false;
    await nb.discardFolderEdits(at('Work'));
    expect(asked, [(UserQuestion.discardFolderEdits, 'The unsaved edits Noted keeps for 2 pages of this folder')]);
    expect([a, b, other].every((e) => e.file.existsSync()), isTrue);
    held(nb, 'Work', pages: 2);
    answer = true;
    await nb.discardFolderEdits(at('Work'));
    expect([a, b].any((e) => e.file.existsSync()), isFalse);
    expect(other.file.existsSync(), isTrue);
    expect(nb.binders.single.path, at('Work'));
    expect(nb.keptEditsHolds, isEmpty);
    expect(titleAt('Work'), 'Their title');
  });

  test('Discard: an edit kept while the question was open stays, and so does the hold', () async {
    final nb = await started();
    final a = await keep(nb, at('Work'));
    arrive('Work');
    await nb.discoverBinders();
    late RecoveryEntry late_;
    nb.questioner = (q, title) async {
      late_ = await keep(nb, at('Work'), id: otherPage);
      return true;
    };
    await nb.discardFolderEdits(at('Work'));
    expect(a.file.existsSync(), isFalse);
    expect(late_.file.existsSync(), isTrue);
    held(nb, 'Work');
  });

  test('Discard: a binder opened by hand while the question was open keeps its edits', () async {
    final nb = await started();
    await keep(nb, at('Work'));
    arrive('Work');
    await nb.discoverBinders();
    var landed = false;
    nb.questioner = (q, title) async {
      await nb.addBinder(at('Work'));
      await keep(nb, at('Work'), id: otherPage);
      landed = true;
      return true;
    };
    await expectLater(
      nb.discardFolderEdits(at('Work')),
      throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('were kept'))),
    );
    await nb.recoverNowForTest();
    expect(nb.binders.single.path, at('Work'));
    expect(landed, isTrue);
    expect(nb.pageTitleOf(otherPage), 'Kept title', reason: 'its edit is the listed binder\'s and landed in it');
  });

  test('a lost binder list: a binder of this device with kept edits is held, and Open it gives it back with them', () async {
    var nb = await started();
    final mine = (await nb.addBinder((Directory(at('Mine'))..createSync(recursive: true)).path)).path;
    final id = await nb.createPage(binderPath: mine);
    await nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id);
    await nb.flush();
    final e = await nb.recoveryStoreForTest!.write(
      folder: mine,
      page: readPage(File('$mine$sep$id.canvas').readAsStringSync()).withMeta(page(id, 'My unsaved title').meta),
      baseText: File('$mine$sep$id.canvas').readAsStringSync(),
      time: DateTime.now(),
    );
    nb.dispose();
    opened.remove(nb);
    bindersFile().writeAsStringSync('{"version":1,"binders":[],"binderIds":{}}');
    nb = await started();
    expect(nb.binders, isEmpty);
    expect(nb.keptEditsHolds.single.path, mine);
    await nb.openHeldBinder(mine);
    await nb.recoverNowForTest();
    expect(nb.binders.single.path, mine);
    expect(readPage(File('$mine$sep$id.canvas').readAsStringSync()).meta.title, 'My unsaved title');
    expect(e.file.existsSync(), isFalse);
  });

  test('a listed binder whose folder comes back takes its kept edits in, unasked', () async {
    final nb = await started();
    final mine = (await nb.addBinder((Directory(at('Mine'))..createSync(recursive: true)).path)).path;
    Directory(mine).renameSync('${root.path}${sep}away');
    await nb.checkFolders();
    final e = await keep(nb, mine);
    Directory('${root.path}${sep}away').renameSync(mine);
    await nb.checkFolders();
    await nb.recoverNowForTest();
    expect(nb.keptEditsHolds, isEmpty);
    expect(e.file.existsSync(), isFalse);
    expect(asked, isEmpty);
  });

  testWidgets('the row says it, and its two actions ask first', (t) async {
    t.view.physicalSize = const Size(1200, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    late Notebook nb;
    await t.runAsync(() async {
      nb = await started();
      await keep(nb, at('Work'));
      arrive('Work');
      await nb.discoverBinders();
    });
    await t.pumpWidget(MaterialApp(home: Home(notebook: nb)));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.text('Binder not added: "Theirs"'), findsOneWidget);
    expect(find.text(nb.keptEditsHolds.single.reason), findsOneWidget);
    answer = false;
    await t.tap(find.text('Open it…'));
    await t.pump();
    await t.tap(find.text('Discard kept edits…'));
    await t.pump();
    expect(asked.map((a) => a.$1), [UserQuestion.openWithKeptEdits, UserQuestion.discardFolderEdits]);
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() => close(nb));
  });

  testWidgets('the questions say what happens', (t) async {
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(MaterialApp(navigatorKey: nav, home: const SizedBox()));
    for (final (q, says) in [
      (UserQuestion.openWithKeptEdits, 'they are put back into it'),
      (UserQuestion.discardFolderEdits, "can't be undone"),
    ]) {
      showTroubleQuestion(nav, q, 'Title');
      await t.pumpAndSettle();
      expect(find.textContaining(says), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('trouble-question-cancel')));
      await t.pumpAndSettle();
    }
  });
}
