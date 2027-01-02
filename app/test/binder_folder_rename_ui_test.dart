// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted/src/settings_panel.dart';
import 'package:noted_core/noted_core.dart';

import 'support/busy_retry.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/settle_saves.dart';

// What is on screen while a binder's folder takes its title (0280): the cover, the
// sidebar and Binder settings stay the binder's.
void main() {
  late Directory root;
  late Notebook nb;
  late AppSettings settings;
  final sep = Platform.pathSeparator;

  Future<void> start(WidgetTester t) async {
    t.view.physicalSize = const Size(1200, 1600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      root = await Directory.systemTemp.createTemp('noted_folder_rename_ui');
      settings = AppSettings(File('${root.path}/app/settings.json'));
      nb = Notebook(
        PageStore(Directory('${root.path}/pages')),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/app/binders.json'),
        settings: settings,
        folderCheckInterval: Duration.zero,
      );
      await nb.load();
    });
  }

  // Lets what the frame started run, on both clocks, until [done].
  Future<void> pumpUntil(WidgetTester t, bool Function() done, String what) async {
    for (var i = 0; i < 200; i++) {
      await t.pump(const Duration(milliseconds: 50));
      if (done()) return;
      await t.runAsync(() => realIoPause(10));
    }
    fail('timed out waiting for $what');
  }

  // Runs [job] while frames go on: what it waits for may be of either clock.
  Future<void> during(WidgetTester t, Future<void> Function() job, String what) async {
    var done = false;
    await t.runAsync(() async => unawaited(job().whenComplete(() => done = true)));
    await pumpUntil(t, () => done, what);
  }

  Future<void> end(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settleSaves(t, nb);
    await t.runAsync(() async {
      nb.binderHook = null;
      nb.dispose();
      settings.dispose();
      await deleteTestFolder(root);
    });
    debugDefaultTargetPlatformOverride = null;
  }

  String at(String name) => '${nb.defaultBinderFolderPath}$sep$name';
  TextField field(WidgetTester t, String key) => t.widget<TextField>(find.byKey(ValueKey(key)));

  testWidgets('the cover keeps its fields and the caret, and what is typed during the rename lands in the binder', (t) async {
    await start(t);
    late String path;
    final gate = Completer<void>(), moved = Completer<void>();
    await t.runAsync(() async {
      path = (await nb.createBinder()).path;
      nb.showCover(path);
      nb.binderHook = (point, p) async {
        if (point != 'rename-moved' || moved.isCompleted) return;
        moved.complete();
        await gate.future;
      };
    });
    await t.pumpWidget(MaterialApp(home: Home(notebook: nb)));
    await t.pump();
    final description = find.byKey(const ValueKey('cover-description'));
    await t.enterText(find.byKey(const ValueKey('cover-title')), 'Work');
    await t.showKeyboard(description); // leaves the title: it is sent
    await pumpUntil(t, () => moved.isCompleted, 'the move');
    final before = t.state(find.byType(EditableText).at(1));
    await t.enterText(description, 'typed during the rename');
    await t.pump();
    gate.complete();
    await pumpUntil(t, () => !nb.renamingForTest, 'the rename');
    await t.pump();
    expect(nb.coverPath, at('Work'));
    expect(t.state(find.byType(EditableText).at(1)), same(before), reason: 'the same field, not a new cover');
    expect(field(t, 'cover-description').controller!.text, 'typed during the rename');
    expect(FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<TextField>()?.controller?.text, 'typed during the rename');
    expect(find.text(at('Work')), findsOneWidget, reason: 'the folder line');
    // Leaving the field sends it, to the folder the binder is in now.
    await t.showKeyboard(find.byKey(const ValueKey('cover-owner')));
    await pumpUntil(t, () => nb.binders.single.binder?.description == 'typed during the rename', 'the description');
    await settleSaves(t, nb);
    expect(Binder.parse(File('${at('Work')}$sep$binderFileName').readAsStringSync()).description, 'typed during the rename');
    expect(Directory(path).existsSync(), isFalse);
    await end(t);
  });

  testWidgets('text typed while the cover closes during the rename lands too', (t) async {
    await start(t);
    late String path;
    final gate = Completer<void>(), moved = Completer<void>();
    await t.runAsync(() async {
      path = (await nb.createBinder()).path;
      nb.showCover(path);
      nb.binderHook = (point, p) async {
        if (point != 'rename-moved' || moved.isCompleted) return;
        moved.complete();
        await gate.future;
      };
    });
    await t.pumpWidget(MaterialApp(home: Home(notebook: nb)));
    await t.pump();
    await t.enterText(find.byKey(const ValueKey('cover-title')), 'Work');
    await t.showKeyboard(find.byKey(const ValueKey('cover-description')));
    await pumpUntil(t, () => moved.isCompleted, 'the move');
    await t.enterText(find.byKey(const ValueKey('cover-description')), 'last words');
    await t.pumpWidget(const SizedBox()); // the cover closes, still with the old path
    await t.pump();
    gate.complete();
    await pumpUntil(t, () => !nb.renamingForTest && nb.binders.single.binder?.description == 'last words', 'the description');
    await settleSaves(t, nb);
    expect(Binder.parse(File('${at('Work')}$sep$binderFileName').readAsStringSync()).description, 'last words');
    await end(t);
  });

  testWidgets('a collapsed binder stays collapsed when its folder is renamed', (t) async {
    await start(t);
    late String path, page;
    await t.runAsync(() async {
      path = (await nb.createBinder()).path;
      page = await nb.createPage(binderPath: path);
      await nb.rename(page, 'Inside');
      await nb.open(nb.tree.roots.first.id);
    });
    await t.pumpWidget(MaterialApp(home: Home(notebook: nb)));
    await t.pump();
    expect(find.text('Inside'), findsWidgets);
    await t.tap(find.descendant(of: find.byKey(ValueKey('binder-header-$path')), matching: find.byTooltip('Collapse')));
    await t.pumpAndSettle();
    final collapsed = find.text('Inside').evaluate().isEmpty;
    await t.runAsync(() => nb.updateBinder(path, title: 'Work'));
    await pumpUntil(t, () => nb.binders.single.path == at('Work') && !nb.renamingForTest, 'the rename');
    await t.pumpAndSettle();
    expect(collapsed, isTrue);
    expect(find.text('Inside'), findsNothing);
    await end(t);
  });

  testWidgets('Binder settings: the folder, why its name stays, and the command; the panel follows the binder', (t) async {
    await start(t);
    late String path;
    await t.runAsync(() async {
      path = (await nb.addBinder((Directory('${root.path}${sep}Shelf${sep}Mine')..createSync(recursive: true)).path)).path;
      await nb.updateBinder(path, title: 'Mine');
      await nb.flush();
    });
    final to = '${root.path}${sep}Shelf${sep}Work';
    await t.pumpWidget(MaterialApp(home: Scaffold(body: SettingsPanel.binder(notebook: nb, binderPath: path))));
    await t.pump();
    final command = find.byKey(const ValueKey('settings-rename-folder'));
    Text reason() => t.widget<Text>(find.byKey(const ValueKey('settings-rename-folder-reason')));
    expect(t.widget<SelectableText>(find.byKey(const ValueKey('settings-binder-folder'))).data, path);
    expect(t.widget<ButtonStyleButton>(command).onPressed, isNull);
    expect(reason().data, "The folder has the binder's title.");
    // A title from another device: the folder doesn't follow it by itself.
    await t.runAsync(() async {
      final file = File('$path$sep$binderFileName');
      file.writeAsStringSync(Binder.parse(file.readAsStringSync()).withTitle('Work').write());
      await nb.checkBinderFile(file.path);
      await nb.flush();
    });
    await pumpUntil(t, () => nb.binders.single.title == 'Work' && !nb.renamingForTest, 'the title');
    await t.pump();
    expect(find.byKey(const ValueKey('settings-rename-folder-reason')), findsNothing);
    // Something came up between the last look and the tap: the reason is said.
    final gate = Completer<void>();
    late Future<void> work;
    await t.runAsync(() async {
      work = nb.holdingFolderNames(() => gate.future);
    });
    await t.tap(command);
    await pumpUntil(t, () => find.byKey(const ValueKey('settings-error')).evaluate().isNotEmpty, 'the reason');
    expect(find.text('The folder is in use. Try again.'), findsWidgets);
    expect(nb.binders.single.path, path);
    await t.runAsync(() async {
      gate.complete();
      await work;
    });
    await t.pump();
    await t.tap(command);
    await pumpUntil(t, () => nb.binders.single.path == to && nb.binders.single.available && !nb.renamingForTest, 'the rename');
    await t.pump();
    await t.pump();
    expect(find.byKey(const ValueKey('settings-error')), findsNothing);
    expect(t.widget<SelectableText>(find.byKey(const ValueKey('settings-binder-folder'))).data, to);
    expect(find.text('This is no longer available.'), findsNothing);
    expect(reason().data, "The folder has the binder's title.");
    await end(t);
  });

  testWidgets('Binder settings says what stopped the rename that Noted tried by itself, and the command stays', (t) async {
    await start(t);
    late String path;
    await t.runAsync(() async {
      path = (await nb.addBinder((Directory('${root.path}${sep}Shelf${sep}New binder 7')..createSync(recursive: true)).path)).path;
      await nb.flush();
    });
    await t.pumpWidget(MaterialApp(home: Scaffold(body: SettingsPanel.binder(notebook: nb, binderPath: path))));
    await t.pump();
    registerCoordinator(root.path, _Locked(path));
    addTearDown(() => unregisterCoordinator(root.path));
    await t.runAsync(() async {
      await nb.updateBinder(path, title: 'Garden plans');
      await nb.flush();
    });
    await pumpUntil(t, () => !nb.renamingForTest, 'the try');
    await t.pump();
    expect(t.widget<Text>(find.byKey(const ValueKey('settings-rename-folder-reason'))).data, contains('in use'));
    expect(t.widget<ButtonStyleButton>(find.byKey(const ValueKey('settings-rename-folder'))).onPressed, isNotNull);
    unregisterCoordinator(root.path);
    await end(t);
  });

  // How the page's title is given to it after its folder was renamed elsewhere.
  for (final (how, name) in [('left', 'Typed title'), ('page left', 'Typed title'), ('renamed there', 'Theirs'), ('escape', 'First name')]) {
    testWidgets('a title being typed while another device renames the folder stays in its field and is given to the page once the binder is found: $how', (t) async {
      await start(t);
      late String path, page;
      await t.runAsync(() async {
        path = (await nb.addBinder((Directory('${root.path}${sep}Shelf${sep}Mine')..createSync(recursive: true)).path)).path;
        page = await nb.createPage(binderPath: path);
        await nb.rename(page, 'First name');
        await nb.flush();
      });
      await t.pumpWidget(MaterialApp(home: Home(notebook: nb)));
      await t.pumpAndSettle();
      final to = '${root.path}${sep}Shelf${sep}Theirs';
      final title = find.byKey(const ValueKey('page-title-field'));
      await t.showKeyboard(title);
      await t.enterText(title, 'Typed title');
      final shown = nb.current;
      Directory(path).renameSync(to);
      await during(t, nb.checkFolders, 'the folder check');
      await t.pump(const Duration(milliseconds: 50));
      expect(nb.current, same(shown));
      expect(t.widget<TextField>(title).controller!.text, 'Typed title');
      expect(nb.binders.single.missing, isTrue);
      final file = File('$to$sep$page.canvas');
      if (how == 'renamed there') {
        final p = readPage(file.readAsStringSync());
        file.writeAsStringSync(writePage(p.withMeta(p.meta.withTitle('Theirs'))));
      }
      switch (how) {
        case 'escape':
          await t.sendKeyEvent(LogicalKeyboardKey.escape);
        case 'page left':
          await during(t, () => nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id), 'the other page');
        default:
          FocusManager.instance.primaryFocus!.unfocus();
      }
      await pumpUntil(t, () => nb.binders.single.path == to && nb.binders.single.available && (how == 'page left' || nb.currentId == page), 'the binder and its page');
      await pumpUntil(t, () => nb.pageTitleOf(page) == name && nb.heldTitleOf(page) == null, 'the title');
      await during(t, nb.flush, 'the save');
      expect(readPage(file.readAsStringSync()).meta.title, name);
      if (how != 'page left') expect(t.widget<TextField>(title).controller!.text, name);
      await end(t);
    });
  }

  // The folder is back before the field is left: the same rule as for a title kept meanwhile.
  for (final (how, renamed, typed, left) in [
    ('the newer title stays, and a notice has the typed one', true, true, false),
    ('the same when another page is opened from the field', true, true, true),
    ('the page takes it when nobody renamed it', false, true, false),
    ('with nothing typed the newer title stays, unsaid', true, false, false),
  ]) {
    testWidgets('a title field in use while the folder was away: $how', (t) async {
      await start(t);
      late String path, page;
      await t.runAsync(() async {
        path = (await nb.addBinder((Directory('${root.path}${sep}Shelf${sep}Mine')..createSync(recursive: true)).path)).path;
        page = await nb.createPage(binderPath: path);
        await nb.rename(page, 'First name');
        await nb.flush();
      });
      final said = <String>[];
      final sub = nb.attachmentNotices.listen(said.add);
      await t.pumpWidget(MaterialApp(home: Home(notebook: nb)));
      await t.pumpAndSettle();
      final title = find.byKey(const ValueKey('page-title-field'));
      await t.showKeyboard(title);
      if (typed) await t.enterText(title, 'Typed title');
      final gone = '${root.path}${sep}gone';
      Directory(path).renameSync(gone);
      await during(t, nb.checkFolders, 'the folder check');
      expect(nb.binders.single.missing, isTrue);
      if (renamed) {
        final f = File('$gone$sep$page.canvas');
        final p = readPage(f.readAsStringSync());
        f.writeAsStringSync(writePage(p.withMeta(p.meta.withTitle('Theirs'))));
      }
      Directory(gone).renameSync(path);
      await during(t, nb.checkFolders, 'the second folder check');
      await pumpUntil(t, () => nb.binders.single.available && nb.pageTitleOf(page) == (renamed ? 'Theirs' : 'First name'), 'the page');
      expect(t.widget<TextField>(title).focusNode!.hasFocus, isTrue);
      expect(t.widget<TextField>(title).controller!.text, typed ? 'Typed title' : 'First name');
      if (left) {
        await during(t, () => nb.open(nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id), 'the other page');
      } else {
        FocusManager.instance.primaryFocus!.unfocus();
      }
      final want = renamed ? 'Theirs' : 'Typed title';
      await pumpUntil(t, () => nb.heldTitleOf(page) == null && nb.pageTitleOf(page) == want && (said.isNotEmpty || !renamed || !typed), 'the title');
      await during(t, nb.flush, 'the save');
      expect(readPage(File('$path$sep$page.canvas').readAsStringSync()).meta.title, want);
      if (!left) expect(t.widget<TextField>(title).controller!.text, want);
      expect(said, renamed && typed ? [allOf(contains('"Typed title" wasn\'t used'), contains('"Theirs"'))] : isEmpty);
      unawaited(sub.cancel());
      await end(t);
    });
  }

  testWidgets('a title typed while the folder was away is kept when its field goes while the found binder has no pages yet', (t) async {
    await start(t);
    late String path, page, other;
    await t.runAsync(() async {
      path = (await nb.addBinder((Directory('${root.path}${sep}Shelf${sep}Mine')..createSync(recursive: true)).path)).path;
      page = await nb.createPage(binderPath: path);
      await nb.rename(page, 'First name');
      await nb.flush();
      other = nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id;
    });
    await t.pumpWidget(MaterialApp(home: Home(notebook: nb)));
    await t.pumpAndSettle();
    final title = find.byKey(const ValueKey('page-title-field'));
    await t.showKeyboard(title);
    await t.enterText(title, 'Typed title');
    final to = '${root.path}${sep}Shelf${sep}Theirs';
    Directory(path).renameSync(to);
    await during(t, nb.checkFolders, 'the folder check');
    expect(nb.binders.single.missing, isTrue);
    // The other page is open, and no frame was drawn since: the field is still there.
    final here = Completer<void>(), go = Completer<void>();
    nb.binderHook = (point, _) async {
      if (point != 'parsed' || nb.binders.single.path != to || here.isCompleted) return;
      here.complete();
      await go.future;
    };
    await t.runAsync(() async {
      await nb.open(other);
    });
    unawaited(nb.checkFolders());
    for (var i = 0; i < 200 && !here.isCompleted; i++) {
      await t.idle();
      // no-fixed-wait: one step of a wait on the condition above, with no frame drawn
      await t.runAsync(() => realIoPause(10));
    }
    expect((here.isCompleted, nb.binderOfPage(page)), (true, null));
    await t.pump();
    await t.runAsync(() => realIoPause(20));
    go.complete();
    await pumpUntil(t, () => nb.pageTitleOf(page) == 'Typed title' && nb.heldTitleOf(page) == null, 'the title');
    await during(t, nb.flush, 'the save');
    expect(readPage(File('$to$sep$page.canvas').readAsStringSync()).meta.title, 'Typed title');
    await end(t);
  });

  for (final removed in [false, true]) {
    testWidgets('a title still in its field while the folder is away: ${removed ? 'removing the binder asks before it is lost' : 'closing Noted keeps it for the next start'}', (t) async {
      await start(t);
      late String path;
      await t.runAsync(() async {
        path = (await nb.addBinder((Directory('${root.path}${sep}Shelf${sep}Mine')..createSync(recursive: true)).path)).path;
        await nb.rename(await nb.createPage(binderPath: path), 'First name');
        await nb.flush();
      });
      await t.pumpWidget(MaterialApp(home: Home(notebook: nb)));
      await t.pumpAndSettle();
      final asked = <(UserQuestion, String)>[];
      nb.questioner = (q, title) async {
        asked.add((q, title));
        return false;
      };
      final title = find.byKey(const ValueKey('page-title-field'));
      await t.showKeyboard(title);
      await t.enterText(title, 'Typed title');
      Directory(path).renameSync('${root.path}${sep}gone');
      await during(t, nb.checkFolders, 'the folder check');
      expect(nb.binders.single.missing, isTrue);
      expect(t.widget<TextField>(title).focusNode!.hasFocus, isTrue);
      if (removed) {
        Object? error;
        await during(t, () => nb.removeBinder(path).catchError((Object e) => error = e), 'the removal');
        await t.pump();
        expect(error, isA<LeaveCancelled>());
        expect(nb.binders.single.path, path);
        expect(t.widget<TextField>(title).controller!.text, 'Typed title');
      }
      late bool left;
      await during(t, () async => left = await nb.prepareToExit(), 'the exit');
      expect(left, isTrue);
      expect(asked, removed ? [(UserQuestion.removeWithHeldTitles, '"Typed title"')] : isEmpty);
      final list = jsonDecode(savedText(File(nb.bindersFile!.path))) as Map<String, Object?>;
      expect((list['heldTitles']! as List).map((e) => (e as Map)['title']), ['Typed title']);
      await end(t);
    });
  }

  testWidgets('a Remove question that was open while the folder got its name removes that binder, not one that took the old name', (t) async {
    await start(t);
    late String old;
    await t.runAsync(() async {
      old = (await nb.createBinder()).path;
      await nb.open(nb.tree.roots.first.id);
    });
    await t.pumpWidget(MaterialApp(home: Home(notebook: nb)));
    await t.pumpAndSettle();
    await t.tap(find.byKey(ValueKey('binder-menu-$old')));
    await t.pumpAndSettle();
    await t.tap(find.text('Remove from sidebar'));
    await t.pumpAndSettle();
    await t.runAsync(() => nb.updateBinder(old, title: 'Work'));
    await pumpUntil(t, () => nb.binders.single.path == at('Work') && !nb.renamingForTest, 'the rename');
    await t.runAsync(() async {
      final d = Directory(old)..createSync();
      File('${d.path}$sep$binderFileName').writeAsStringSync(Binder.create(id: 'aaaaaaaaaaaaaaaa', title: 'Other', color: 'blue').write());
      await nb.addBinder(old);
    });
    await t.pump();
    await t.tap(find.text('Remove'));
    await pumpUntil(t, () => nb.binders.length == 1, 'the removal');
    expect(nb.binders.single.path, old);
    await end(t);
  });

  testWidgets('Esc in the title of a page whose folder is there changes nothing: what is typed is kept', (t) async {
    await start(t);
    await t.pumpWidget(MaterialApp(home: Home(notebook: nb)));
    await t.pumpAndSettle();
    final title = find.byKey(const ValueKey('page-title-field'));
    await t.showKeyboard(title);
    await t.enterText(title, 'Typed title');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    expect(t.widget<TextField>(title).controller!.text, 'Typed title');
    expect(t.widget<TextField>(title).focusNode!.hasFocus, isTrue);
    FocusManager.instance.primaryFocus!.unfocus();
    await t.pump();
    expect(nb.current!.page.meta.title, 'Typed title');
    await end(t);
  });
}

// The folder [path] can't be moved, as while a sync client holds it.
class _Locked implements StorageCoordinator {
  _Locked(this.path);

  final String path;

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) {
    if (write.intents.any((i) => i.kind == CoordinationKind.move && i.path == path)) throw StorageBusy(StorageBusyReason.coordination, const []);
    return body();
  }
}
