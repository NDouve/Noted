// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Temporary: finds out why two actions sometimes don't land on Windows.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart';

final _times = int.tryParse(Platform.environment['PROBE_TIMES'] ?? '') ?? (Platform.isWindows ? 40 : 1);

void main() {
  Set<String?> bars() => {
    for (final e in find.descendant(of: find.byType(SnackBar), matching: find.byType(Text)).evaluate())
      (e.widget as Text).data,
  };

  for (var n = 0; n < _times; n++) {
    testWidgets('probe Ctrl+N $n', (t) async {
      final log = <String>[];
      final old = debugPrint;
      debugPrint = (String? m, {int? wrapWidth}) => log.add('$m');
      final w = await ShellWorld.open(t);
      final title = find.byKey(const ValueKey('page-title-field'));
      final watch = Stopwatch()..start();
      w.nb.syncHook = (p, _) async => log.add('$p@${watch.elapsedMilliseconds}');
      await t.tap(title);
      await t.enterText(title, 'Named');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle(t);
      log.add('KEY@${watch.elapsedMilliseconds}');
      final focus = FocusManager.instance.primaryFocus?.debugLabel;
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      final taken = await t.sendKeyEvent(LogicalKeyboardKey.keyN);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      final said = <String?>{};
      var i = 0;
      for (; i < 60 && (w.nb.currentId == w.first || w.nb.currentId == null); i++) {
        await w.settle(t);
        said.addAll(bars());
      }
      final files = Directory('${w.dir.path}/pages').listSync().map((f) => f.path.split(RegExp(r'[\\/]')).last).toList();
      final ok = w.nb.currentId != w.first && w.nb.currentId != null;
      debugPrint = old;
      // ignore: avoid_print
      print('PROBE ctrlN $n ok=$ok turns=$i ms=${watch.elapsedMilliseconds}${ok ? '' : ' taken=$taken focus=$focus current=${w.nb.currentId} first=${w.first} name=${w.nb.pageTitleOf(w.first)} said=$said files=$files log=$log'}');
      await w.close(t);
    });

    testWidgets('probe Keep both $n', (t) async {
      const id = '3228df0a9d05254f';
      final log = <String>[];
      final old = debugPrint;
      debugPrint = (String? m, {int? wrapWidth}) => log.add('$m');
      late Directory root;
      late Notebook nb;
      final watch = Stopwatch()..start();
      late File temp;
      await t.runAsync(() async {
        root = await Directory.systemTemp.createTemp('noted_probe');
        final pages = await Directory('${root.path}/pages').create();
        String page(String title) => writePage(NotedPage.create(PageMeta.create(id: id, parentId: null, title: title, order: 0)));
        File('${pages.path}/$id.canvas').writeAsStringSync(page('Plan'));
        temp = File('${pages.path}/$id.canvas.1700000000000000-0.tmp')..writeAsStringSync(page('Plan B'));
        nb = Notebook(
          PageStore(pages),
          buildModules(),
          saveDelay: Duration.zero,
          bindersFile: File('${root.path}/binders.json'),
          recoveryDirectory: Directory('${root.path}/recovery'),
          folderCheckInterval: Duration.zero,
        );
        await nb.load();
        await nb.unfinishedIdleForTest;
      });
      nb.syncHook = (p, _) async => log.add('$p@${watch.elapsedMilliseconds}');
      await t.pumpWidget(NotedApp(notebook: nb));
      Future<void> settle() async {
        for (var i = 0; i < 10; i++) {
          await t.pump(const Duration(milliseconds: 50));
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        }
      }

      await settle();
      final before = nb.unfinishedSaves.length;
      Object? error;
      log.add('KEEP@${watch.elapsedMilliseconds}');
      final keep = find.byKey(ValueKey('unfinished-save-keep-${nb.unfinishedSaves.first.path}'));
      await t.tap(keep);
      final said = <String?>{};
      var i = 0;
      for (; i < 40 && nb.unfinishedSaves.isNotEmpty; i++) {
        await settle();
        said.addAll(bars());
      }
      final ok = nb.unfinishedSaves.isEmpty;
      final there = temp.existsSync();
      error = t.takeException();
      debugPrint = old;
      // ignore: avoid_print
      print('PROBE keep $n ok=$ok turns=$i ms=${watch.elapsedMilliseconds}${ok ? '' : ' before=$before there=$there error=$error said=$said log=$log'}');
      await t.pumpWidget(const SizedBox());
      await t.runAsync(() async {
        nb.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 300));
        try {
          await root.delete(recursive: true);
        } on FileSystemException {
          // Left behind.
        }
      });
    });
  }
}
