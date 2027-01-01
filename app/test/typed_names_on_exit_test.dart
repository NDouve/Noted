// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A name being typed is taken when its field is left without losing the focus:
// the window closes or hides, or the page's folder goes away. The names typed
// in a box (a sheet's, a flow item's) are in the drafts tests of their boxes.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/busy_retry.dart';
import 'support/notebook_folder.dart';
import 'support/settle_saves.dart';
import 'support/trouble_world.dart';

void main() {
  const titleKey = ValueKey('page-title-field');
  final sep = Platform.pathSeparator;
  late Directory root, work;
  late FailStore store;
  late Notebook nb;

  Future<void> start(WidgetTester t, {bool binder = false}) async {
    await t.runAsync(() async {
      root = await Directory.systemTemp.createTemp('noted_typed_names');
      work = await Directory('${root.path}${sep}Work').create();
      store = FailStore(await Directory('${root.path}${sep}pages').create());
      nb = Notebook(
        store,
        buildModules(),
        // Nothing is saved by the clock, so only the way out itself saves.
        saveDelay: const Duration(minutes: 10),
        bindersFile: File('${root.path}${sep}binders.json'),
        recoveryDirectory: Directory('${root.path}${sep}recovery'),
        backoffFirst: const Duration(minutes: 10),
        folderCheckInterval: Duration.zero,
      );
      await nb.load();
      if (binder) await nb.addBinder(work.path);
    });
    await t.pumpWidget(NotedApp(notebook: nb));
    await t.pump();
  }

  // Runs [action] to its end with frames and real file work.
  Future<T> run<T>(WidgetTester t, Future<T> Function() action) async {
    T? value;
    var done = false;
    final future = action().then((v) {
      value = v;
      done = true;
    });
    for (var i = 0; i < 1000 && !done; i++) {
      await t.pump(const Duration(milliseconds: 10));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    }
    await future;
    return value as T;
  }

  Future<void> typeIn(WidgetTester t, Key field, String text) async {
    await t.enterText(find.byKey(field), text);
    await t.pump();
  }

  String shown(WidgetTester t, Key field) => t.widget<TextField>(find.byKey(field)).controller!.text;

  Future<void> end(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settleSaves(t, nb);
    await t.runAsync(() async {
      nb.dispose();
      await deleteTestFolder(root);
    });
  }

  Future<String> titleOnDisk(WidgetTester t, String id) async =>
      (await t.runAsync(() async => (await PageStore(nb.store.directory).load(id)).meta.title))!;

  // The titles saved on this device, each with the title it replaces.
  List<(Object?, Object?)> waiting() {
    final list = jsonDecode(savedText(nb.bindersFile!)) as Map<String, Object?>;
    return [for (final e in ((list['heldTitles'] ?? const []) as List).cast<Map<String, Object?>>()) (e['title'], e['was'])];
  }

  testWidgets('a page title being typed is saved when the window closes', (t) async {
    await start(t);
    final id = nb.currentId!;
    await typeIn(t, titleKey, 'Alpha');
    expect(await run(t, () => saveBeforeExit(nb)), isTrue);
    expect(await titleOnDisk(t, id), 'Alpha');
    await end(t);
  });

  testWidgets('an empty title leaves the page\'s title when the window closes, and is put back on focus loss', (t) async {
    await start(t);
    final id = nb.currentId!;
    await run(t, () => nb.rename(id, 'Old'));
    await run(t, nb.flush);
    await typeIn(t, titleKey, '  ');
    expect(await run(t, () => saveBeforeExit(nb)), isTrue);
    expect(await titleOnDisk(t, id), 'Old');
    FocusManager.instance.primaryFocus!.unfocus();
    await t.pump();
    expect(shown(t, titleKey), 'Old');
    await end(t);
  });

  testWidgets('hiding the app leaves a title that is empty for the moment as it is', (t) async {
    await start(t);
    final id = nb.currentId!;
    await run(t, () => nb.rename(id, 'Old'));
    await typeIn(t, titleKey, '');
    await run(t, nb.coverHidden);
    await t.pump();
    expect(shown(t, titleKey), '');
    expect(await titleOnDisk(t, id), 'Old');
    await typeIn(t, titleKey, 'New');
    await run(t, nb.coverHidden);
    expect(await titleOnDisk(t, id), 'New');
    await end(t);
  });

  // A page renamed on another device while its title field has the focus.
  group('renamed outside while the title has the focus,', () {
    late String id;

    Future<void> renamedOutside(WidgetTester t, {String? typed}) async {
      await start(t);
      id = nb.currentId!;
      await run(t, () => nb.rename(id, 'Old'));
      await run(t, nb.flush);
      await t.pump();
      await t.tap(find.byKey(titleKey));
      await t.pump();
      if (typed != null) await typeIn(t, titleKey, typed);
      final f = File(store.pathFor(id));
      await t.runAsync(() async => f.writeAsStringSync((await f.readAsString()).replaceFirst('Old', 'Theirs')));
      await run(t, () => nb.checkFile(f.path));
      expect(nb.current!.page.meta.title, 'Theirs');
      expect(shown(t, titleKey), typed ?? 'Old');
    }

    final ways = <String, Future<void> Function(WidgetTester)>{
      'the window closes': (t) => run(t, () => saveBeforeExit(nb)),
      'the app hides': (t) => run(t, nb.coverHidden),
      'another page is opened': (t) => run(t, nb.createPage),
      'the field loses the focus': (t) async {
        FocusManager.instance.primaryFocus!.unfocus();
        await t.pump();
        expect(shown(t, titleKey), isNot('Old'));
      },
    };
    for (final MapEntry(key: way, value: leave) in ways.entries) {
      testWidgets('an untouched title does not undo it when $way', (t) async {
        await renamedOutside(t);
        await leave(t);
        await t.pump();
        await run(t, nb.flush);
        expect(await titleOnDisk(t, id), 'Theirs');
        await end(t);
      });

      testWidgets('a title typed wins when $way', (t) async {
        await renamedOutside(t, typed: 'Mine');
        await leave(t);
        await t.pump();
        await run(t, nb.flush);
        expect(await titleOnDisk(t, id), 'Mine');
        await end(t);
      });
    }
  });

  testWidgets('a page title being typed is saved when the app hides', (t) async {
    await start(t);
    final id = nb.currentId!;
    await typeIn(t, titleKey, 'Alpha');
    await run(t, nb.coverHidden);
    expect(await titleOnDisk(t, id), 'Alpha');
    await end(t);
  });

  // Not put in the page while its folder is away: there it could go over a title
  // given elsewhere meanwhile.
  testWidgets('a page title being typed stays in its field when its folder goes away, and lands when it is back', (t) async {
    await start(t, binder: true);
    await run(t, () => nb.createPage(binderPath: nb.binders.single.path));
    await run(t, nb.flush);
    await t.pump();
    await typeIn(t, titleKey, 'Alpha');
    await t.runAsync(() => work.rename('${root.path}${sep}Elsewhere'));
    await run(t, nb.checkFolders);
    expect(nb.readOnlyReason, isNotNull);
    expect(nb.current!.page.meta.title, 'Untitled page');
    expect(shown(t, titleKey), 'Alpha');
    await t.runAsync(() => Directory('${root.path}${sep}Elsewhere').rename(work.path));
    await run(t, nb.checkFolders);
    // As closing or hiding the app takes the draft.
    await run(t, nb.coverHidden);
    // Typed while the folder was away: given by the next folder check.
    await run(t, nb.checkFolders);
    await run(t, nb.flush);
    expect(File('${work.path}$sep${nb.currentId}.canvas').readAsStringSync(), contains('Alpha'));
    await end(t);
  });

  for (final hides in [true, false]) {
    testWidgets('a page title being typed is saved on this device when ${hides ? 'the app hides while its folder is away' : 'its folder goes away'}, and comes back after a restart', (t) async {
      await start(t, binder: true);
      await run(t, () => nb.createPage(binderPath: nb.binders.single.path));
      await run(t, nb.flush);
      await t.pump();
      final id = nb.currentId!;
      await typeIn(t, titleKey, 'Alpha');
      await t.runAsync(() => work.rename('${root.path}${sep}Elsewhere'));
      await run(t, hides ? nb.coverHidden : nb.checkFolders);
      for (var i = 0; i < 100 && waiting().isEmpty; i++) {
        await run(t, nb.flush);
      }
      expect(shown(t, titleKey), 'Alpha');
      expect(waiting(), [('Alpha', 'Untitled page')]);
      if (!hides) expect(find.text('Waits until the page can be saved'), findsOneWidget);
      // Killed: a second notebook reads what is on disk.
      final again = Notebook(
        PageStore(nb.store.directory),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: nb.bindersFile,
        folderCheckInterval: Duration.zero,
      );
      await t.runAsync(() => Directory('${root.path}${sep}Elsewhere').rename(work.path));
      await run(t, again.load);
      for (var i = 0; i < 100 && waiting().isNotEmpty; i++) {
        await run(t, again.checkFolders);
        await run(t, again.flush);
      }
      expect(waiting(), isEmpty);
      expect(readPage(File('${work.path}$sep$id.canvas').readAsStringSync()).meta.title, 'Alpha');
      await settleSaves(t, again);
      await t.runAsync(() async => again.dispose());
      await end(t);
    });
  }

  testWidgets('a title saved on this device while it was typed stays so until the page it went to is saved', (t) async {
    await start(t, binder: true);
    await run(t, () => nb.createPage(binderPath: nb.binders.single.path));
    await run(t, nb.flush);
    await t.pump();
    final id = nb.currentId!;
    await typeIn(t, titleKey, 'Alpha');
    await t.runAsync(() => work.rename('${root.path}${sep}Elsewhere'));
    nb.current!.commitOpenEditors(); // as hiding the app does, before a folder check sees it
    for (var i = 0; i < 400 && waiting().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 10));
      // no-fixed-wait: polls the saved title, with the loop's condition
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    }
    expect(waiting(), [('Alpha', 'Untitled page')]);
    await t.runAsync(() => Directory('${root.path}${sep}Elsewhere').rename(work.path));
    FocusManager.instance.primaryFocus!.unfocus();
    await t.pump();
    expect(nb.current!.page.meta.title, 'Alpha');
    for (var i = 0; i < 60; i++) {
      final held = waiting();
      // The page is set aside for a moment while it is replaced, which goes on with the frames.
      String? text;
      for (var n = 0; n < 400 && (text = readNow(File('${work.path}$sep$id.canvas').readAsStringSync)) == null; n++) {
        await t.pump(const Duration(milliseconds: 10));
        // no-fixed-wait: polls the page's file, with the loop's condition
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      }
      expect(held.isNotEmpty || readPage(text!).meta.title == 'Alpha', isTrue, reason: 'the title is on disk');
      await t.pump(const Duration(milliseconds: 10));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    }
    await run(t, nb.flush);
    await run(t, nb.checkFolders);
    await run(t, nb.flush);
    for (var i = 0; i < 400 && waiting().isNotEmpty; i++) {
      await t.pump(const Duration(milliseconds: 10));
      // no-fixed-wait: polls the saved title, with the loop's condition
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    }
    expect(waiting(), isEmpty);
    expect(readPage(File('${work.path}$sep$id.canvas').readAsStringSync()).meta.title, 'Alpha');
    await end(t);
  });

  testWidgets('a title still in its field while its folder is away is no longer kept once Esc gives it up', (t) async {
    await start(t, binder: true);
    await run(t, () => nb.createPage(binderPath: nb.binders.single.path));
    await run(t, nb.flush);
    await t.pump();
    final title = shown(t, titleKey);
    await typeIn(t, titleKey, 'Alpha');
    await t.runAsync(() => work.rename('${root.path}${sep}Elsewhere'));
    await run(t, nb.checkFolders);
    await run(t, nb.coverHidden);
    expect(waiting(), hasLength(1));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    expect(shown(t, titleKey), title);
    await run(t, nb.coverHidden);
    expect(waiting(), isEmpty);
    expect(find.text('Waits until the page can be saved'), findsNothing);
    await end(t);
  });

  // A held binder's page can't be written: a title typed for it is kept as one of
  // a folder that is away is, not refused and dropped.
  group('a title typed when its binder is held', () {
    late String id, was;
    late File binderFile;

    Future<void> typed(WidgetTester t) async {
      await start(t, binder: true);
      await run(t, () => nb.createPage(binderPath: nb.binders.single.path));
      await run(t, nb.flush);
      await t.pump();
      id = nb.currentId!;
      await t.tap(find.byKey(titleKey));
      await t.pump();
      await typeIn(t, titleKey, 'Alpha');
      binderFile = File('${work.path}$sep$binderFileName');
      was = (await t.runAsync(binderFile.readAsString))!;
    }

    // With no [check], only the binder file is read, as when its watcher reports it.
    Future<void> readBinder(WidgetTester t, String text, {bool check = true}) async {
      await t.runAsync(() => binderFile.writeAsString(text));
      await run(t, () => nb.checkBinderFile(binderFile.path));
      if (check) await run(t, nb.checkFolders);
      await t.pump();
    }

    String saved() => File('${work.path}$sep$id.canvas').readAsStringSync();

    // Until the title kept for the page is in its file.
    Future<void> given(WidgetTester t) async {
      for (var i = 0; i < 400 && nb.heldTitleOf(id) != null; i++) {
        await t.pump(const Duration(milliseconds: 10));
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      }
      await run(t, nb.flush);
    }

    testWidgets('stays in the field and lands when the hold is lifted', (t) async {
      await typed(t);
      await readBinder(t, '{ damaged');
      expect(nb.readOnlyReason, isNotNull);
      expect(shown(t, titleKey), 'Alpha');
      await readBinder(t, was);
      expect(nb.readOnlyReason, isNull);
      expect(shown(t, titleKey), 'Alpha');
      await given(t);
      expect(saved(), contains('Alpha'));
      await end(t);
    });

    testWidgets('lands after its field and its page were left', (t) async {
      await typed(t);
      await readBinder(t, '{ damaged');
      await run(t, () => nb.createPage());
      await t.pump();
      await readBinder(t, was, check: false);
      await given(t);
      expect(saved(), contains('Alpha'));
      await end(t);
    });

    testWidgets('does not go over a title given in the file meanwhile', (t) async {
      await typed(t);
      await readBinder(t, '{ damaged');
      final f = File('${work.path}$sep$id.canvas');
      await t.runAsync(() async => f.writeAsString((await f.readAsString()).replaceFirst('Untitled page', 'Theirs')));
      await readBinder(t, was);
      await given(t);
      expect(saved(), contains('Theirs'));
      expect(saved(), isNot(contains('Alpha')));
      expect(nb.current!.page.meta.title, 'Theirs');
      await end(t);
    });

    testWidgets('does not go over a title given in the file of a page left', (t) async {
      await typed(t);
      await readBinder(t, '{ damaged');
      await run(t, () => nb.createPage());
      await t.pump();
      final f = File('${work.path}$sep$id.canvas');
      await t.runAsync(() async => f.writeAsString((await f.readAsString()).replaceFirst('Untitled page', 'Theirs')));
      await readBinder(t, was, check: false);
      await given(t);
      expect(saved(), contains('Theirs'));
      expect(saved(), isNot(contains('Alpha')));
      await end(t);
    });

    testWidgets('is kept for the next start when the app closes while it is held', (t) async {
      await typed(t);
      await readBinder(t, '{ damaged');
      final asked = <String>[];
      nb.questioner = (_, what) async {
        asked.add(what);
        return false;
      };
      expect(await run(t, nb.prepareToExit), isTrue);
      expect(asked, isEmpty);
      expect(waiting(), [('Alpha', 'Untitled page')]);
      await end(t);
    });
  });

  testWidgets('after a quit that was cancelled, what is typed next is taken too', (t) async {
    await start(t);
    final id = nb.currentId!;
    await typeIn(t, titleKey, 'Alpha');
    // Neither the page nor recovery can be written, and the user stays.
    store.failWith = accessDenied();
    final recovery = File('${root.path}${sep}recovery');
    await t.runAsync(() async {
      if (Directory(recovery.path).existsSync()) await Directory(recovery.path).delete(recursive: true);
      await recovery.writeAsString('in the way');
    });
    nb.questioner = (_, _) async => false;
    expect(await run(t, nb.prepareToExit), isFalse);
    store.failWith = null;
    await t.runAsync(recovery.delete);
    await typeIn(t, titleKey, 'Alpha beta');
    expect(nb.current!.hasOpenEditorCommits, isTrue);
    expect(await run(t, nb.prepareToExit), isTrue);
    expect(await titleOnDisk(t, id), 'Alpha beta');
    expect(nb.current!.hasOpenEditorCommits, isFalse);
    await end(t);
  });

  testWidgets('a title only looked at, or typed and taken back, is no draft', (t) async {
    await start(t);
    await t.tap(find.byKey(titleKey));
    await t.pump();
    expect(nb.current!.hasOpenEditorCommits, isFalse);
    final title = shown(t, titleKey);
    await typeIn(t, titleKey, 'Alpha');
    expect(nb.current!.hasOpenEditorCommits, isTrue);
    await typeIn(t, titleKey, title);
    expect(nb.current!.hasOpenEditorCommits, isFalse);
    await end(t);
  });

  for (final field in ['title', 'description', 'owner']) {
    testWidgets('a binder\'s $field being typed on its cover is saved when the window closes', (t) async {
      await start(t, binder: true);
      nb.showCover(nb.binders.single.path);
      await t.pump();
      await typeIn(t, ValueKey('cover-$field'), 'Alpha');
      expect(await run(t, () => saveBeforeExit(nb)), isTrue);
      expect(File('${work.path}$sep$binderFileName').readAsStringSync(), contains('"$field":"Alpha"'));
      await end(t);
    });
  }
}
