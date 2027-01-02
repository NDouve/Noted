// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// After a save in doubt the notice is the only place where the title that was
// typed still is: it is shown short, and no other notice takes its place.

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_theme.dart';
import 'package:noted/src/attachment_copy.dart' show damagedMarker;
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart' show KeptNotice;
import 'package:noted_canvas/noted_canvas.dart' show DesignType;
import 'package:noted_core/noted_core.dart';

import 'support/real_io.dart';
import 'support/lost_publish.dart';
import 'support/notebook_folder.dart';
import 'support/same_path.dart';
import 'support/settle_saves.dart';
import 'support/user_move.dart';

// The drive of the file at [path] does not answer until [answer].
base class _NoAnswer extends IOOverrides {
  _NoAnswer(this.path, this.answer);
  final String path;
  final Completer<void> answer;

  @override
  Future<FileSystemEntityType> fseGetType(String path, bool followLinks) async {
    if (samePath(path, this.path)) await answer.future;
    return super.fseGetType(path, followLinks);
  }
}

void main() {
  final sep = Platform.pathSeparator;
  late Directory root;
  late Notebook nb;

  String pathOf(String id) => '${root.path}${sep}pages$sep$id.canvas';

  // A notebook with [count] closed pages, each with a box at 40.
  Future<List<String>> start(int count) async {
    root = Directory(Directory.systemTemp.createTempSync('noted_title').resolveSymbolicLinksSync());
    nb = Notebook(
      PageStore(Directory('${root.path}${sep}pages')..createSync()),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}${sep}app${sep}binders.json'),
      recoveryDirectory: Directory('${root.path}${sep}rec'),
      folderCheckInterval: Duration.zero,
    );
    await nb.load();
    final ids = <String>[];
    for (var i = 0; i < count; i++) {
      ids.add(await nb.createPage());
      nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      await nb.flush();
    }
    await nb.createPage();
    await nb.flush();
    return ids;
  }

  Future<void> end() async {
    keepAnswers();
    await nb.flush();
    nb.dispose();
    await deleteTestFolder(root);
  }

  // Page [id], changed by [mine], is kept for recovery, and its replay gets no
  // answer: [theirs] is there now. The next replay settles it.
  Future<void> doubt(String id, NotedPage Function(NotedPage) mine, NotedPage Function(NotedPage) theirs) async {
    final text = File(pathOf(id)).readAsStringSync();
    await nb.recoveryStoreForTest!.write(
      folder: '${root.path}${sep}pages',
      page: mine(readPage(text)),
      baseText: text,
      time: DateTime.now().toUtc(),
    );
    loseNextPublish(isAt(pathOf(id)), Lost.replaced, newer: (m) => writePage(theirs(readPage(m))));
    await nb.recoverNowForTest();
    keepAnswers();
  }

  NotedPage titled(NotedPage p, String title) => p.withMeta(p.meta.withTitle(title));
  NotedPage at(NotedPage p, double x) {
    final b = p.nodes.whereType<BoxRecord>().first;
    return p.replaceNode(b.withBounds(Bounds(x, 40, b.bounds.width, b.bounds.height)));
  }

  Finder yours(String title) => find.textContaining('Yours was "$title"');

  test('a long title with line breaks: one line, cut at 40 and 80 characters, no pair split', () async {
    final [id] = await start(1);
    final told = <String>[];
    nb.titleNotices.listen((n) => told.add(n.message));
    final long = '\u200fa\u200e\nb\r\n\u0007\u2028\u061cc${'x' * 73}\u{1F600}\u{1F600}${'y' * 5000}';
    await doubt(id, (p) => titled(p, long), (p) => titled(p, 'T\n${'z' * 5000}'));
    await nb.recoverNowForTest();
    await Future<void>.delayed(Duration.zero);
    expect(told.single, contains('The title of "T ${'z' * 38}…" was changed elsewhere. Yours was "a b c${'x' * 73}\u{1F600}\u{1F600}…".'));
    await end();
  });

  test('a title of 80 characters is whole', () async {
    final [id] = await start(1);
    final told = <String>[];
    nb.titleNotices.listen((n) => told.add(n.message));
    await doubt(id, (p) => titled(p, 'x' * 80), (p) => titled(p, 'Theirs'));
    await nb.recoverNowForTest();
    await Future<void>.delayed(Duration.zero);
    expect(told.single, contains('Yours was "${'x' * 80}".'));
    await end();
  });

  Future<void> shown(WidgetTester tester, Future<void> Function() work) async {
    await tester.runAsync(() async {
      await work();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await letWorkEnd(tester, nb);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> pass(WidgetTester tester, int tenths) async {
    for (var i = 0; i < tenths; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> closeBar(WidgetTester tester) async {
    await tester.tap(find.descendant(of: find.byType(SnackBar), matching: find.byIcon(Icons.close)), warnIfMissed: false);
    await pass(tester, 15);
  }

  Future<List<String>> home(WidgetTester tester, int count) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ids = (await tester.runAsync(() => start(count)))!;
    await tester.pumpWidget(MaterialApp(home: Home(notebook: nb)));
    await tester.pump();
    return ids;
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await settleSaves(tester, nb);
    await tester.runAsync(end);
  }

  testWidgets('two pages: the first title stays until it is closed, then the second', (tester) async {
    final [a, b] = await home(tester, 2);
    await shown(tester, () async {
      await doubt(a, (p) => titled(p, 'First'), (p) => titled(p, 'Theirs'));
      await doubt(b, (p) => titled(p, 'Second'), (p) => titled(p, 'Theirs'));
      await nb.recoverNowForTest();
    });
    expect(yours('First'), findsOneWidget);
    await closeBar(tester);
    expect(yours('First'), findsNothing);
    expect(yours('Second'), findsOneWidget);
    await closeBar(tester);
    expect(find.byType(SnackBar), findsNothing);
    await close(tester);
  });

  testWidgets('title and position of one page, then the position of another: both are read', (tester) async {
    final [a, b] = await home(tester, 2);
    await shown(tester, () async {
      await doubt(a, (p) => titled(at(p, 400), 'Mine'), (p) => titled(at(p, 700), 'Theirs'));
      await doubt(b, (p) => at(p, 400), (p) => at(p, 700));
      await nb.recoverNowForTest();
    });
    expect(find.textContaining(RegExp('Yours was "Mine".*Boxes that you moved')), findsOneWidget);
    await closeBar(tester);
    expect(yours('Mine'), findsNothing);
    expect(find.textContaining('Boxes that you moved'), findsOneWidget);
    await close(tester);
  });

  testWidgets('a file set aside in the same check, before or after: both are read', (tester) async {
    final [a, b] = await home(tester, 2);
    final bytes = List.generate(40, (i) => i);
    final name = '${contentHash(bytes)}.bin';
    Future<void> setAside(String id) async {
      File('${root.path}${sep}rec$sep$id.assets$sep$name')
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);
      File('${root.path}${sep}pages$sep$id.assets$sep$name')
        ..createSync(recursive: true)
        ..writeAsBytesSync([9, 9]);
      loseNextMove((p) => p.contains(damagedMarker), Lost.replaced);
    }

    final aside = find.textContaining('may have been kept as');
    await shown(tester, () async {
      await doubt(a, (p) => titled(p, 'First'), (p) => titled(p, 'Theirs'));
      await setAside(a);
      await nb.recoverNowForTest(); // the title, then the file
    });
    expect(yours('First'), findsOneWidget);
    await closeBar(tester);
    expect(aside, findsOneWidget);
    // The file's notice is up when the next title comes.
    await shown(tester, () async {
      await doubt(b, (p) => titled(p, 'Second'), (p) => titled(p, 'Theirs'));
      await nb.recoverNowForTest();
    });
    expect(aside, findsOneWidget);
    await closeBar(tester);
    expect(yours('Second'), findsOneWidget);
    await close(tester);
  });

  testWidgets('a message of something else over it: the title is back after that one', (tester) async {
    final [a] = await home(tester, 1);
    await shown(tester, () async {
      await doubt(a, (p) => titled(p, 'Mine'), (p) => titled(p, 'Theirs'));
      await nb.recoverNowForTest();
    });
    expect(yours('Mine'), findsOneWidget);
    ScaffoldMessenger.of(tester.element(find.byType(Home)))
      ..clearSnackBars()
      ..showSnackBar(const SnackBar(content: Text('Deleted'), duration: Duration(seconds: 2)));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Deleted'), findsOneWidget);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.text('Deleted'), findsNothing);
    expect(yours('Mine'), findsOneWidget);
    await closeBar(tester);
    expect(find.byType(SnackBar), findsNothing);
    await close(tester);
  });

  ScaffoldMessengerState messenger(WidgetTester tester) => ScaffoldMessenger.of(tester.element(find.byType(Home)));

  // What a delete of a page does (page_tree_view.dart, _delete).
  void deleted(WidgetTester tester, String what) => messenger(tester)
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(
        content: Text('Deleted "$what"'),
        duration: const Duration(seconds: 10),
        persist: false,
        showCloseIcon: true,
        action: SnackBarAction(label: 'Undo', onPressed: () {}),
      ),
    );

  testWidgets('two pages deleted while the title waits: it comes after them, and so does the next notice', (tester) async {
    final [a, _] = await home(tester, 2);
    await shown(tester, () async {
      await doubt(a, (p) => titled(p, 'Mine'), (p) => titled(p, 'Theirs'));
      await nb.recoverNowForTest();
    });
    expect(yours('Mine'), findsOneWidget);
    deleted(tester, 'one');
    await pass(tester, 20);
    expect(find.text('Deleted "one"'), findsOneWidget);
    deleted(tester, 'two');
    nb.giveNoticeForTest('A later notice');
    await pass(tester, 20);
    expect(find.text('Deleted "two"'), findsOneWidget, reason: 'its Undo is not taken away');
    await pass(tester, 100);
    expect(yours('Mine'), findsOneWidget);
    await pass(tester, 600);
    expect(yours('Mine'), findsOneWidget, reason: 'until it is closed');
    await closeBar(tester);
    expect(find.text('A later notice'), findsOneWidget);
    await pass(tester, 60);
    expect(find.byType(SnackBar), findsNothing);
    await close(tester);
  });

  Future<void> give(WidgetTester tester, TitleNotice n) async {
    nb.giveTitleNoticeForTest(n);
    await pass(tester, 10);
  }

  // What the tap started reads and writes files, between frames.
  Future<void> frames(WidgetTester tester, int count, {Finder? until, Duration step = const Duration(milliseconds: 50)}) async {
    for (var i = 0; i < count && (until == null || until.evaluate().isEmpty); i++) {
      await tester.pump(step);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
  }

  Future<void> filesDone(WidgetTester tester) async {
    await frames(tester, 30);
    await settleSaves(tester, nb);
    await pass(tester, 10);
  }

  // [says]: the message that comes. It is looked for as the files are waited for, since
  // it goes again after some seconds.
  Future<void> useMine(WidgetTester tester, {String? says}) async {
    await tester.tap(find.text('Use mine'));
    if (says != null) {
      final inTime = inRealTime();
      while (find.textContaining(says).evaluate().isEmpty && inTime()) {
        // No faster than the real clock: the app gives a slow file a limit of time.
        await frames(tester, 1, step: const Duration(milliseconds: 10));
      }
      expect(find.textContaining(says), findsOneWidget);
    }
    await filesDone(tester);
  }

  String titleOf(String id) => readPage(File(pathOf(id)).readAsStringSync()).meta.title;

  for (final open in [false, true]) {
    testWidgets('Use mine: the ${open ? 'open' : 'closed'} page has the whole title, saved, and nothing is said', (tester) async {
      final [a, _] = await home(tester, 2);
      final long = '${'My own title ' * 20}end';
      await shown(tester, () async {
        if (open) await nb.open(a);
        await nb.rename(a, 'Theirs');
        await nb.flush();
      });
      await give(tester, TitleNotice(pageId: a, theirs: 'Theirs', ours: long));
      await useMine(tester);
      expect(titleOf(a), long);
      expect(nb.tree[a]!.title, long);
      expect(find.byType(SnackBar), findsNothing);
      await close(tester);
    });

    testWidgets('Use mine after another change of the ${open ? 'open' : 'closed'} page: left as it is, and said', (tester) async {
      final [a, _] = await home(tester, 2);
      await shown(tester, () async {
        if (open) await nb.open(a);
        await nb.rename(a, 'Third');
        await nb.flush();
      });
      for (final cause in [TitleCause.elsewhere, TitleCause.keptEdits]) {
        final n = TitleNotice(pageId: a, theirs: 'Theirs', ours: 'Mine', cause: cause);
        await give(tester, n);
        await tester.tap(find.text(n.action));
        await filesDone(tester);
        expect(titleOf(a), 'Third');
        // The user's newest: the older one is not offered again.
        expect(find.text('You have since given the page the title "Third", so it was left as it is.'), findsOneWidget);
        await pass(tester, 60);
        expect(find.byType(SnackBar), findsNothing);
      }
      await close(tester);
    });
  }

  for (final open in [false, true]) {
    testWidgets('Use mine: the ${open ? 'open' : 'closed'} page changed in the file only: left, said, and told with the new title', (tester) async {
      final [a] = await home(tester, 1);
      if (open) await shown(tester, () => nb.open(a));
      await give(tester, TitleNotice(pageId: a, theirs: titleOf(a), ours: 'Mine'));
      await tester.runAsync(() => putTheirsWhenFree(pathOf(a), writePage(titled(readPage(File(pathOf(a)).readAsStringSync()), 'Third'))));
      await useMine(tester, says: 'The title was changed again since');
      expect(titleOf(a), 'Third');
      await pass(tester, 60);
      expect(find.text('The title of "Third" was changed elsewhere. Yours was "Mine".'), findsOneWidget);
      await useMine(tester);
      expect(titleOf(a), 'Mine');
      expect(find.byType(SnackBar), findsNothing);
      await close(tester);
    });
  }

  testWidgets('Use mine: the open page has that title in the file already: nothing is said', (tester) async {
    final [a] = await home(tester, 1);
    await shown(tester, () => nb.open(a));
    await give(tester, TitleNotice(pageId: a, theirs: titleOf(a), ours: 'Mine'));
    await tester.runAsync(() => putTheirsWhenFree(pathOf(a), writePage(titled(readPage(File(pathOf(a)).readAsStringSync()), 'Mine'))));
    await useMine(tester);
    expect(titleOf(a), 'Mine');
    expect(nb.current!.page.meta.title, 'Mine');
    expect(find.byType(SnackBar), findsNothing);
    await close(tester);
  });

  for (final hangs in [false, true]) {
    testWidgets("Use mine: the open page's file ${hangs ? 'gives no answer' : "can't be read"}: left, said, and it comes back", (tester) async {
      final [a] = await home(tester, 1);
      await shown(tester, () => nb.open(a));
      final title = titleOf(a);
      await give(tester, TitleNotice(pageId: a, theirs: title, ours: 'Mine'));
      final answer = Completer<void>();
      nb.syncHook = (point, path) async {
        if (point != 'check-read' || !samePath(path, pathOf(a))) return;
        if (!hangs) throw FileSystemException('no', path);
        await answer.future;
      };
      await tester.tap(find.text('Use mine'));
      final said = find.textContaining("The page's file can't be read now");
      await frames(tester, 200, until: said);
      expect(said, findsOneWidget);
      expect(nb.current!.page.meta.title, title);
      nb.syncHook = null;
      answer.complete();
      await filesDone(tester);
      expect(titleOf(a), title, reason: 'a late answer renames nothing');
      await pass(tester, 60);
      expect(yours('Mine'), findsOneWidget);
      if (hangs) {
        await useMine(tester);
        expect(titleOf(a), 'Mine');
      }
      await close(tester);
    });
  }

  for (final (step, what) in [('closed-update-read', 'its read'), ('drive', 'the drive')]) {
    testWidgets('Use mine: a closed page, and $what gives no answer: left, said, and it comes back', (tester) async {
      final [a] = await home(tester, 1);
      final title = titleOf(a);
      await give(tester, TitleNotice(pageId: a, theirs: title, ours: 'Mine'));
      final answer = Completer<void>();
      if (step == 'drive') {
        IOOverrides.global = _NoAnswer(pathOf(a), answer);
        addTearDown(() => IOOverrides.global = null);
      } else {
        nb.syncHook = (point, path) async {
          if (point == step && samePath(path, pathOf(a))) await answer.future;
        };
      }
      await tester.tap(find.text('Use mine'));
      final said = find.textContaining("The page's file can't be read now");
      await frames(tester, 200, until: said);
      expect(said, findsOneWidget);
      nb.syncHook = null;
      answer.complete();
      await filesDone(tester);
      IOOverrides.global = null;
      expect(titleOf(a), title, reason: 'a late answer renames nothing');
      await pass(tester, 60);
      expect(yours('Mine'), findsOneWidget);
      await useMine(tester);
      expect(titleOf(a), 'Mine');
      await close(tester);
    });
  }

  testWidgets('a page that could not be saved is told at once over a title, which comes back after it', (tester) async {
    final [a, b] = await home(tester, 2);
    await give(tester, TitleNotice(pageId: a, theirs: titleOf(a), ours: 'Mine'));
    expect(yours('Mine'), findsOneWidget, reason: 'set-up');
    nb.giveKeptNoticeForTest(KeptNotice(pageId: b, title: 'Field notes', reason: "the drive isn't responding"));
    final bar = find.byKey(const ValueKey('kept-notice'));
    await tester.pump();
    await pass(tester, 10);
    expect(bar, findsOneWidget);
    expect(yours('Mine'), findsNothing);
    // One that comes while the first is up, and a title that comes meanwhile.
    nb.giveTitleNoticeForTest(TitleNotice(pageId: b, theirs: 'x', ours: 'Other'));
    nb.giveKeptNoticeForTest(KeptNotice(pageId: a, title: 'Second notes', reason: "the drive isn't responding"));
    await tester.pump();
    await pass(tester, 10);
    expect(find.textContaining('Second notes'), findsOneWidget);
    await closeBar(tester);
    await pass(tester, 20);
    expect(bar, findsNothing);
    for (final title in ['Mine', 'Other']) {
      expect(yours(title), findsOneWidget);
      await closeBar(tester);
      await pass(tester, 10);
    }
    expect(find.byType(SnackBar), findsNothing);
    await close(tester);
  });

  testWidgets('kept edits put their title over another one: the button gives that one back', (tester) async {
    final [a, _] = await home(tester, 2);
    await give(tester, TitleNotice(pageId: a, theirs: titleOf(a), ours: 'Theirs', cause: TitleCause.keptEdits));
    expect(find.textContaining('Before kept edits were saved, it was "Theirs".'), findsOneWidget);
    expect(find.text('Use mine'), findsNothing);
    await tester.tap(find.text('Change back'));
    await filesDone(tester);
    expect(titleOf(a), 'Theirs');
    expect(find.byType(SnackBar), findsNothing);
    await close(tester);
  });

  testWidgets('Use mine: the page is gone: said, and nothing is made', (tester) async {
    for (final seen in [true, false]) {
      final [a] = await home(tester, 1);
      final title = titleOf(a);
      if (seen) await shown(tester, () => nb.delete(a));
      if (!seen) File(pathOf(a)).deleteSync();
      await give(tester, TitleNotice(pageId: a, theirs: title, ours: 'Mine'));
      await useMine(tester);
      expect(File(pathOf(a)).existsSync(), isFalse);
      expect(find.textContaining('The page is not there any more'), findsOneWidget, reason: 'seen: $seen');
      await close(tester);
    }
  });

  // [seen]: Noted has noticed that the folder is away. [binder]: a binder's folder,
  // whose pages stay listed meanwhile.
  for (final (open, seen, binder) in [(false, false, false), (false, true, false), (true, true, false), (false, true, true), (false, false, true)]) {
    testWidgets('the folder of the ${open ? 'open' : 'closed'} page is away${seen ? ', noticed' : ''}${binder ? ', a binder' : ''}: said, and the title is still offered', (tester) async {
      var [a, _] = await home(tester, 2);
      var dir = Directory('${root.path}${sep}pages');
      if (binder) {
        dir = Directory('${root.path}${sep}binder')..createSync();
        await shown(tester, () async {
          await nb.addBinder(dir.path);
          a = await nb.createPage(binderPath: dir.path);
          await nb.flush();
          await nb.createPage(binderPath: null);
          await nb.flush();
        });
      }
      String title() => readPage(File('${dir.path}$sep$a.canvas').readAsStringSync()).meta.title;
      final theirs = title();
      // Not beside it, where Noted finds a renamed binder again by itself.
      final away = '${(Directory('${root.path}${sep}drive')..createSync()).path}${sep}away';
      await shown(tester, () async {
        if (open) await nb.open(a);
        await userMove(dir, away);
        if (seen) await nb.checkFolders();
      });
      await give(tester, TitleNotice(pageId: a, theirs: theirs, ours: 'Mine'));
      for (var tries = 0; tries < 2; tries++) {
        await tester.tap(find.text('Use mine'));
        await filesDone(tester);
        expect(find.text("The page's folder can't be reached now, so its title was left as it is."), findsOneWidget);
        expect(find.textContaining('not there any more'), findsNothing);
        await pass(tester, 60);
        expect(yours('Mine'), findsOneWidget);
      }
      expect(dir.existsSync(), isFalse);
      await shown(tester, () async {
        await userMove(Directory(away), dir.path);
        await nb.checkFolders();
      });
      await useMine(tester);
      expect(title(), 'Mine');
      await pass(tester, 20);
      expect(find.byType(SnackBar), findsNothing);
      await close(tester);
    });
  }

  testWidgets('Use mine: a rename that fails says so, and can be tried again', (tester) async {
    final [a] = await home(tester, 1);
    final title = titleOf(a);
    await give(tester, TitleNotice(pageId: a, theirs: title, ours: 'Mine'));
    nb.syncHook = (point, _) async {
      if (point == 'closed-update-read') throw FileSystemException('in use', pathOf(a));
    };
    await useMine(tester);
    expect(titleOf(a), title);
    expect(find.descendant(of: find.byType(SnackBar), matching: find.textContaining('could not be renamed')), findsOneWidget);
    // The title is not lost with it: it can be tried again.
    nb.syncHook = null;
    await pass(tester, 60);
    expect(yours('Mine'), findsOneWidget);
    await useMine(tester);
    expect(titleOf(a), 'Mine');
    await pass(tester, 20);
    expect(find.byType(SnackBar), findsNothing, reason: 'once');
    await close(tester);
  });

  test('a position that gave way: "This page" only for the open one', () async {
    for (final open in [false, true]) {
      final [a] = await start(1);
      await nb.rename(a, 'Plans');
      await nb.flush();
      final told = <String>[];
      nb.attachmentNotices.listen(told.add);
      final to = pathOf(a);
      if (open) {
        await nb.open(a);
        loseNextPublish((p) => p == to, Lost.replaced, newer: (m) => writePage(at(readPage(m), 700)));
        nb.current!.applyExternal(at(nb.current!.page, 400), save: true);
        await nb.flush();
        keepAnswers();
        await nb.checkFile(to);
      } else {
        await doubt(a, (p) => at(p, 400), (p) => at(p, 700));
        await nb.recoverNowForTest();
      }
      await Future<void>.delayed(Duration.zero);
      expect(told.single, startsWith('${open ? 'This page' : '"Plans"'} was changed elsewhere while'));
      await end();
    }
  });

  for (final scale in [2.0, 3.0]) {
    testWidgets('a phone with text at $scale times its size: the longest titles, the action and the X fit', (tester) async {
      // The app's own font: the test font is twice as wide.
      await tester.runAsync(() async {
        final loader = FontLoader(DesignType.fontFamily);
        for (final f in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
          final font = File('assets/fonts/Inter/Inter-$f.ttf').readAsBytesSync();
          loader.addFont(Future.value(ByteData.sublistView(font)));
        }
        await loader.load();
        await start(1);
      });
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        MaterialApp(theme: buildNotedTheme(Brightness.light, touch: true), home: Home(notebook: nb)),
      );
      await tester.pump();
      tester.takeException(); // at 3 times the page itself overflows, notice or not
      final n = TitleNotice(
        pageId: 'p',
        theirs: 'Meeting with a woman from Wien ' * 200,
        ours: 'My notes on the way home, Wednesday ' * 200,
        more: 'Boxes that you moved or resized are where the newer version has them.',
      );
      await give(tester, n);
      final screen = Offset.zero & const Size(390, 844);
      final bar = find.byType(SnackBar);
      for (final part in [
        if (scale == 2) find.text(n.message), // all of it, without scrolling
        find.descendant(of: bar, matching: find.byType(SingleChildScrollView)),
        find.text('Use mine'),
        find.descendant(of: bar, matching: find.byIcon(Icons.close)),
      ]) {
        final r = tester.getRect(part);
        expect(screen.contains(r.topLeft) && screen.contains(r.bottomRight - const Offset(1, 1)), isTrue, reason: '$part at $r');
      }
      if (scale == 2) {
        final text = tester.getRect(find.text(n.message));
        final view = tester.getRect(find.descendant(of: bar, matching: find.byType(SingleChildScrollView)));
        expect(text.height, lessThanOrEqualTo(view.height));
      }
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  }

  testWidgets('the keyboard and a screen reader reach Use mine', (tester) async {
    final semantics = tester.ensureSemantics();
    final [a] = await home(tester, 1);
    final title = titleOf(a);
    await give(tester, TitleNotice(pageId: a, theirs: title, ours: 'Mine'));
    expect(
      tester.getSemantics(find.text('Use mine')),
      isSemantics(label: 'Use mine', isButton: true, isFocusable: true, hasTapAction: true),
    );
    final action = tester.element(find.text('Use mine'));
    var reached = false;
    for (var i = 0; i < 80 && !reached; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final on = FocusManager.instance.primaryFocus?.context;
      reached = on != null && identical(on.findAncestorWidgetOfExactType<SnackBarAction>(), action.findAncestorWidgetOfExactType<SnackBarAction>());
    }
    expect(reached, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await filesDone(tester);
    expect(titleOf(a), 'Mine');
    semantics.dispose();
    await close(tester);
  });

  // The one rule: whatever comes between, every title is shown in full.
  const extra = int.fromEnvironment('TITLE_NOTICE_SEEDS');
  for (var seed = 0; seed < 6 + extra; seed++) {
    testWidgets('random notices, clears, deletes and page switches, seed $seed: every title is shown', (tester) async {
      final ids = await home(tester, 2);
      final r = Random(seed);
      final waiting = <String, int>{}; // a title notice, and how long it has been on screen
      var n = 0;
      final trace = <String>[];
      Future<void> time(int tenths) async {
        for (var i = 0; i < tenths; i++) {
          await pass(tester, 1);
          for (final m in waiting.keys.toList()) {
            final up = find.text(m).evaluate().isNotEmpty;
            // Slid in, and there for a second.
            waiting[m] = up || waiting[m]! >= 13 ? waiting[m]! + 1 : 0;
          }
        }
      }

      for (var step = 0; step < 25; step++) {
        final what = r.nextInt(10);
        trace.add('$what');
        switch (what) {
          case 0 || 1 || 2:
            final t = TitleNotice(pageId: ids[0], theirs: 'T', ours: 'title ${n++}');
            waiting[t.message] = 0;
            nb.giveTitleNoticeForTest(t);
          case 3:
            nb.giveNoticeForTest('notice ${n++}${r.nextBool() ? ' long' * 20 : ''}');
          case 4:
            messenger(tester).clearSnackBars();
          case 5:
            deleted(tester, 'page ${n++}');
          case 6:
            // Not awaited in runAsync: the open can wait for work of the test's clock,
            // which stands still there.
            unawaited(nb.open(ids[r.nextInt(2)]));
            await settleSaves(tester, nb);
          case 7:
            // Another feature's message.
            final m = messenger(tester);
            r.nextBool() ? m.hideCurrentSnackBar() : m.removeCurrentSnackBar();
            m.showSnackBar(SnackBar(content: Text('other ${n++}')));
          case 8:
            // Two in one frame: the second drops what waits behind the first.
            deleted(tester, 'page ${n++}');
            deleted(tester, 'page ${n++}');
          case 9:
            await time(r.nextInt(70));
        }
        await time(r.nextInt(6));
      }
      // On, until no bar has come for a second.
      for (var i = 0, none = 0; i < 6000 && none < 10; i++) {
        await time(1);
        none = find.byType(SnackBar).evaluate().isEmpty ? none + 1 : 0;
        // A title stays until it is closed, and so does the kept notice of a
        // page switched while its save waited.
        final kept = find.byKey(const ValueKey('kept-notice')).evaluate().isNotEmpty && i % 20 == 19;
        if (kept || waiting.entries.any((e) => e.value >= 13 && find.text(e.key).evaluate().isNotEmpty)) await closeBar(tester);
      }
      await time(10);
      expect(waiting.entries.where((e) => e.value < 13).map((e) => e.key), isEmpty, reason: 'steps: $trace');
      expect(find.byType(SnackBar), findsNothing, reason: 'nothing is left over');
      nb.giveNoticeForTest('the last one');
      await time(5);
      expect(find.text('the last one'), findsOneWidget, reason: 'the queue goes on; steps: $trace');
      await close(tester);
    });
  }
}
