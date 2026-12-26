// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// After a save in doubt the notice is the only place where the title that was
// typed still is: it is shown short, and no other notice takes its place.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/attachment_copy.dart' show damagedMarker;
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/lost_publish.dart';
import 'support/notebook_folder.dart';
import 'support/settle_saves.dart';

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
    loseNextPublish((to) => to == pathOf(id), Lost.replaced, newer: (m) => writePage(theirs(readPage(m))));
    await nb.recoverNowForTest();
    keepAnswers();
  }

  NotedPage titled(NotedPage p, String title) => p.withMeta(p.meta.withTitle(title));
  NotedPage at(NotedPage p, double x) {
    final b = p.nodes.whereType<BoxRecord>().first;
    return p.replaceNode(b.withBounds(Bounds(x, 40, b.bounds.width, b.bounds.height)));
  }

  Finder yours(String title) => find.textContaining('yours was "$title"');

  test('a long title with line breaks: one line, cut at 200 characters, no pair split', () async {
    final [id] = await start(1);
    final told = <String>[];
    nb.titleNotices.listen(told.add);
    final long = 'a\nb\r\n\u0007\u2028c${'x' * 193}\u{1F600}\u{1F600}${'y' * 5000}';
    await doubt(id, (p) => titled(p, long), (p) => titled(p, 'T\n${'z' * 5000}'));
    await nb.recoverNowForTest();
    await Future<void>.delayed(Duration.zero);
    expect(told.single, contains('now "T ${'z' * 198}…"; yours was "a b c${'x' * 193}\u{1F600}\u{1F600}…".'));
    await end();
  });

  test('a title of 200 characters is whole', () async {
    final [id] = await start(1);
    final told = <String>[];
    nb.titleNotices.listen(told.add);
    await doubt(id, (p) => titled(p, 'x' * 200), (p) => titled(p, 'Theirs'));
    await nb.recoverNowForTest();
    await Future<void>.delayed(Duration.zero);
    expect(told.single, contains('yours was "${'x' * 200}".'));
    await end();
  });

  Future<void> shown(WidgetTester tester, Future<void> Function() work) async {
    await tester.runAsync(() async {
      await work();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> closeBar(WidgetTester tester) async {
    await tester.tap(find.descendant(of: find.byType(SnackBar), matching: find.byIcon(Icons.close)));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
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
    expect(find.textContaining(RegExp('yours was "Mine".*Boxes that you moved')), findsOneWidget);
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
}
