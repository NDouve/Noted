// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A notice about typed text stays until it is closed, so every other bar of the
// app has to go ahead of it: they all go through the app's one messenger.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/settle_saves.dart';

void main() {
  testWidgets('a bar shown in the app goes ahead of the notices, which come back', (t) async {
    late Directory dir;
    late Notebook nb;
    await t.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('noted_typed_notice');
      nb = Notebook(PageStore(Directory('${dir.path}/pages')..createSync()), buildModules(), saveDelay: Duration.zero);
      await nb.load();
    });
    await t.pumpWidget(NotedApp(notebook: nb));
    await t.pump();
    final messenger = ScaffoldMessenger.of(t.element(find.byType(Home)));
    showTypedTextNotice(messenger, message: 'Not saved.', text: 'one');
    showTypedTextNotice(messenger, message: 'Not saved.', text: 'two');
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('one'), findsOneWidget);
    messenger.showSnackBar(const SnackBar(content: Text('Error')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect((find.text('Error').evaluate().length, find.text('one').evaluate().length), (1, 0));
    await t.pump(const Duration(seconds: 5));
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 400));
    expect((find.text('Error').evaluate().length, find.text('one').evaluate().length), (0, 1));
    await t.pumpWidget(const SizedBox());
    await settleSaves(t, nb);
    await t.runAsync(() async {
      nb.dispose();
      await deleteTestFolder(dir);
    });
  });

  test('no other messenger is made', () {
    final made = RegExp(r'(?<!extends )\bScaffoldMessenger\(|scaffoldMessengerKey');
    final found = [
      for (final root in ['lib', '../packages'])
        for (final f in Directory(root).listSync(recursive: true).whereType<File>())
          if (f.path.endsWith('.dart') && (root == 'lib' || f.path.contains(RegExp(r'[/\\]lib[/\\]'))) && made.hasMatch(f.readAsStringSync())) f.path,
    ];
    expect(found, isEmpty);
  });
}
