// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/settings_panel.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart';

// Binder settings, Location: the command "Rename folder to match title".
void main() {
  late Directory root;
  late Notebook nb;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_location');
    final data = await Directory('${root.path}/app').create();
    nb = Notebook(
      PageStore(await Directory('${root.path}/pages').create()),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${data.path}/binders.json'),
    );
    await nb.load();
  });

  tearDown(() async {
    await nb.flush();
    nb.dispose();
    await deleteTestFolder(root);
  });

  Future<T> io<T>(WidgetTester t, Future<T> Function() f) async =>
      (await t.runAsync(f)) as T;

  Future<void> pump(
    WidgetTester t,
    String path, {
    Brightness b = Brightness.light,
  }) async {
    t.view.physicalSize = const Size(1000, 2400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: b),
        home: Scaffold(
          body: SettingsPanel.binder(notebook: nb, binderPath: path),
        ),
      ),
    );
    await t.pump();
  }

  for (final b in Brightness.values) {
    testWidgets(
      'a picked folder with another title offers the command, in ${b.name} mode, and renames at once',
      (t) async {
        final dir = await io(
          t,
          () => Directory('${root.path}/Elsewhere').create(),
        );
        final s = await io(t, () => nb.addBinder(dir.path));
        await io(t, () => nb.updateBinder(s.path, title: 'Plans'));
        await pump(t, s.path, b: b);
        expect(find.text('Location'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('settings-binder-location-path')),
          findsOneWidget,
        );
        expect(find.text('Rename folder to match title'), findsOneWidget);
        await t.runAsync(() async {
          await t.tap(
            find.byKey(const ValueKey('settings-binder-rename-folder')),
          );
          // The rename runs on the real clock: wait for it, not a fixed pause (a loaded machine is slower).
          for (var i = 0; i < 100 && !Directory('${root.path}/Plans').existsSync(); i++) {
            await realIoPause(50);
          }
          await realIoPause(200);
        });
        await t.pump();
        await t.pump(const Duration(milliseconds: 50));
        expect(Directory('${root.path}/Plans').existsSync(), isTrue);
        expect(Directory(dir.path).existsSync(), isFalse);
        // The panel follows the binder by id to its new folder.
        expect(
          find.byKey(const ValueKey('settings-binder-rename-folder')),
          findsOneWidget,
        );
        expect(
          t
              .widget<ButtonStyleButton>(
                find.byKey(const ValueKey('settings-binder-rename-folder')),
              )
              .onPressed,
          isNull,
        );
      },
    );
  }

  testWidgets('a due rename shows its reason and the target; the panel follows the binder by id when it runs', (t) async {
    final dir = await io(t, () => Directory('${root.path}/Elsewhere').create());
    final s = await io(t, () => nb.addBinder(dir.path));
    await io(t, () => nb.updateBinder(s.path, title: 'Plans'));
    await pump(t, s.path);
    final gate = Completer<void>();
    late Future<void> held;
    late String p;
    await io(t, () async {
      await nb.renameFolderToMatchTitle(s.path); // the command: the folder follows from now on
      await nb.settleRenamesForTest();
      p = nb.binders.single.path;
      held = nb.holdBinderForZip(p, () => gate.future);
      await nb.updateBinder(p, title: 'Notes');
    });
    await t.pump();
    final due = find.byKey(const ValueKey('settings-binder-rename-due'));
    expect(due, findsOneWidget);
    final text = t.widget<Text>(due).data ?? '';
    expect(text, contains('"Notes"'));
    expect(text.length, greaterThan('The folder will be renamed to "Notes" once it can be. '.length), reason: 'the reason follows');
    await io(t, () async {
      gate.complete();
      await held;
      await nb.settleRenamesForTest();
    });
    await t.pump();
    final shown = t.widget<SelectableText>(find.byKey(const ValueKey('settings-binder-location-path'))).data ?? '';
    expect(shown.replaceAll(r'\', '/'), endsWith('/Notes'), reason: 'the panel resolved the new path by id');
    expect(find.byKey(const ValueKey('settings-binder-rename-due')), findsNothing);
  });

  testWidgets('with a page of the binder open, a due rename and its note show as one line', (t) async {
    final dir = await io(t, () => Directory('${root.path}/Elsewhere').create());
    final s = await io(t, () => nb.addBinder(dir.path));
    await io(t, () async {
      final x = await nb.createPage(binderPath: s.path);
      await nb.updateBinder(s.path, title: 'Plans');
      await nb.open(x);
    });
    await pump(t, s.path);
    await t.runAsync(() async {
      await t.tap(find.byKey(const ValueKey('settings-binder-rename-folder')));
      await realIoPause(200);
    });
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    final due = find.byKey(const ValueKey('settings-binder-rename-due'));
    expect(due, findsOneWidget);
    expect(t.widget<Text>(due).data, 'The folder will be renamed to "Plans" when you leave this binder\'s pages.');
    expect(find.byKey(const ValueKey('settings-binder-rename-note')), findsNothing);
    expect(find.textContaining('once it can be'), findsNothing);
    expect(
      t.widget<ButtonStyleButton>(find.byKey(const ValueKey('settings-binder-rename-folder'))).onPressed,
      isNotNull,
      reason: 'the command stays enabled while a rename is due',
    );
  });

  testWidgets('a folder that already fits shows the command disabled', (
    t,
  ) async {
    final dir = await io(t, () => Directory('${root.path}/Work').create());
    final s = await io(t, () => nb.addBinder(dir.path));
    await io(t, () => nb.updateBinder(s.path, title: 'Work'));
    await pump(t, s.path);
    expect(
      t
          .widget<ButtonStyleButton>(
            find.byKey(const ValueKey('settings-binder-rename-folder')),
          )
          .onPressed,
      isNull,
    );
  });
}
