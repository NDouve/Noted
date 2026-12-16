// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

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
