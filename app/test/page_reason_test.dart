// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A page file with a field twice is refused; wherever that reason reaches the
// person it is in plain words, not the parser's own.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/open_files.dart';
import 'package:noted/src/page_tree_view.dart';
import 'package:noted/src/recovery_notice.dart';
import 'package:noted/src/recovery_store.dart' show RecoveryListing;
import 'package:noted/src/template_dialogs.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/settle_saves.dart';

const _raw = 'duplicate page field';
const _plain = 'the file has the same field twice';
const _twice =
    '{"nodes":[],"edges":[],"noted":{"format":1,"id":"0123456789abcdef","title":"A","title":"B"}}';

/// A notebook whose recovery listing names one damaged entry.
class _Damaged extends Notebook {
  _Damaged(super.store, super.modules);

  @override
  Future<RecoveryListing> pendingRecovery() async => RecoveryListing(
    const [],
    const [],
    [UnreadablePage('bad.canvas', "Recovery entry can't be read: $_raw")],
  );
}

void main() {
  late Directory root;
  late Notebook nb;

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 100));
      await t.runAsync(() => realIoPause(30));
    }
  }

  Future<Notebook> start(WidgetTester t, {bool broken = true}) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      root = await Directory.systemTemp.createTemp('noted_page_reason');
      final pages = await Directory('${root.path}/pages').create();
      if (broken) File('${pages.path}/broken.canvas').writeAsStringSync(_twice);
      nb = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/binders.json'),
      );
      await nb.load();
    });
    return nb;
  }

  Future<void> finish(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t);
    await settleSaves(t, nb);
    await t.runAsync(() async {
      nb.dispose();
      await deleteTestFolder(root);
    });
  }

  testWidgets("the sidebar's Can't open row says it plainly", (t) async {
    await start(t);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PageTreeView(notebook: nb)),
      ),
    );
    await settle(t);
    final tips = [
      for (final w in t.widgetList<Tooltip>(find.byType(Tooltip)))
        w.message ?? '',
    ];
    expect(tips, contains(_plain));
    expect(tips.where((m) => m.contains(_raw)), isEmpty);
    await finish(t);
  });

  testWidgets("search's Not searched row says it plainly", (t) async {
    await start(t);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Home(notebook: nb),
      ),
    );
    await settle(t);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump();
    await t.enterText(find.byKey(const ValueKey('search-field')), 'budget');
    for (var i = 0; i < 6; i++) {
      await settle(t);
    }
    final rows = find.byKey(const ValueKey('search-not-searched'));
    expect(
      find.descendant(
        of: rows,
        matching: find.textContaining(_plain, findRichText: true),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: rows,
        matching: find.textContaining(_raw, findRichText: true),
      ),
      findsNothing,
    );
    await finish(t);
  });

  testWidgets('the template picker says it plainly', (t) async {
    await start(t, broken: false);
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => pickTemplate(
              context,
              nb,
              TemplateListing(const [], [
                UnreadableTemplateItem(
                  '${root.path}/x.notedtemplate',
                  'a page in the template is unreadable: $_raw',
                  null,
                ),
              ]),
              title: 'New page',
            ),
            child: const Text('go'),
          ),
        ),
      ),
    );
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    expect(find.textContaining(_plain), findsOneWidget);
    expect(find.textContaining(_raw), findsNothing);
    await t.tapAt(const Offset(1, 1));
    await t.pumpAndSettle();
    await finish(t);
  });

  testWidgets('the quit notice says it plainly', (t) async {
    await start(t, broken: false);
    final damaged = _Damaged(nb.store, buildModules());
    final key = GlobalKey<NavigatorState>();
    await t.pumpWidget(MaterialApp(navigatorKey: key, home: const SizedBox()));
    late Future<void> shown;
    await t.runAsync(() async {
      shown = showRecoveryNoticeOnExit(damaged, key);
      await realIoPause(300);
    });
    await t.pump();
    await t.pump();
    expect(find.textContaining(_plain), findsOneWidget);
    expect(find.textContaining(_raw), findsNothing);
    await t.tap(find.byKey(const ValueKey('recovery-exit-ok')));
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    await t.runAsync(() => shown);
    damaged.dispose();
    await finish(t);
  });

  testWidgets('opening such a file from the system says it plainly', (t) async {
    await start(t, broken: false);
    Object? refused;
    await t.runAsync(() async {
      final file = File(
        '${(await Directory('${root.path}/Elsewhere').create()).path}/twice.canvas',
      )..writeAsStringSync(_twice);
      try {
        await openExistingFile(nb, file.path);
      } on NotebookException catch (e) {
        refused = e.message;
      }
    });
    expect(refused, "Noted can't read that page: $_plain");
    await finish(t);
  });
}
