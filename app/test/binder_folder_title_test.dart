// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A test that hangs fails after 5 minutes instead of holding the run.
@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules, startAiLink;
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/icloud_folders.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_mcp/noted_mcp.dart' show AliasReader, NotedToolbox;

import 'support/alias_world.dart';
import 'support/busy_retry.dart';
import 'support/fake_cloud_folder_channel.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';

// A folder that has a default name, or that had the binder's title, follows the
// title in any parent folder (0280). Here the parent is never the default binder folder.
void main() {
  late Directory root;
  late List<Notebook> opened;
  late List<AppSettings> openedSettings;
  final sep = Platform.pathSeparator;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    root = await Directory.systemTemp.createTemp('noted_folder_title');
    opened = [];
    openedSettings = [];
  });

  tearDown(() async {
    unregisterCoordinator(root.path);
    Notebook.forceCopyMoveForTest = false;
    for (final nb in [...opened]) {
      nb.binderHook = null;
      await nb.discoveryIdle;
      await nb.flush();
      nb.dispose();
    }
    for (final s in openedSettings) {
      s.dispose();
    }
    debugDefaultTargetPlatformOverride = null;
    await deleteTestFolder(root);
  });

  File binders() => File('${root.path}${sep}app${sep}binders.json');
  String last(String p) => p.split(RegExp(r'[\\/]')).last;
  String at(String name) => '${root.path}${sep}Shelf$sep$name';
  List<String> folders() => [for (final e in Directory(at('')).listSync()) last(e.path)]..sort();
  List<String> listedOnDisk() => [
    for (final p in (jsonDecode(savedText(binders())) as Map<String, Object?>)['binders'] as List) last(p as String),
  ];
  String standalone(Notebook nb) => nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id;
  String nameOf(Notebook nb, String title) => last(nb.binders.singleWhere((b) => b.title == title).path);

  Future<void> settled(Notebook nb) async {
    await nb.flush();
    await realIoUntil(() => !nb.renamingForTest, 'the renames to end');
  }

  Future<Notebook> started() async {
    final s = AppSettings(File('${root.path}${sep}app${sep}settings.json'));
    openedSettings.add(s);
    final nb = Notebook(
      PageStore(Directory('${root.path}${sep}pages')),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: binders(),
      settings: s,
      folderCheckInterval: Duration.zero,
    );
    opened.add(nb);
    await nb.load();
    await settled(nb);
    return nb;
  }

  Future<void> close(Notebook nb) async {
    await nb.flush();
    nb.dispose();
    opened.remove(nb);
  }

  // Adds the folder [name] on the shelf. Its binder is titled like the folder, or
  // [titled] when it was one already.
  var ids = 0;
  Future<BinderSection> shelved(Notebook nb, String name, {String? titled}) async {
    final folder = Directory(at(name))..createSync(recursive: true);
    if (titled != null) {
      final id = '${++ids}'.padLeft(16, 'a');
      File('${folder.path}$sep$binderFileName').writeAsStringSync(Binder.create(id: id, title: titled, color: 'blue').write());
    }
    return nb.addBinder(folder.path);
  }

  Future<void> title(Notebook nb, String path, String text) async {
    expect(await nb.updateBinder(path, title: text), isTrue);
    await settled(nb);
  }

  // Gives the binder in [folder] another title on disk, as an earlier Noted or
  // another device did.
  void titleOnDisk(String folder, String text) {
    final f = File('$folder$sep$binderFileName');
    f.writeAsStringSync(Binder.parse(f.readAsStringSync()).withTitle(text).write());
  }

  // Refuses the move of a folder, as OneDrive does while it holds it.
  void lockFolder(String path) => registerCoordinator(
    root.path,
    _Refuser((w) => w.intents.any((i) => i.kind == CoordinationKind.move && i.path == path)),
  );

  test('at launch a folder "New binder 7" outside the default folder gets the title; its page, inbox and list entry stay', () async {
    var nb = await started();
    final b = await shelved(nb, 'New binder 7');
    final page = await nb.createPage(binderPath: b.path);
    final box = nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
    await nb.open(standalone(nb));
    const inbox = '# Inbox\n\n- 2026-12-31 a line another tool wrote\n';
    File('${b.path}${sep}Inbox.md').writeAsStringSync(inbox);
    await close(nb);
    titleOnDisk(at('New binder 7'), 'Garden plans');

    nb = await started();
    expect(folders(), ['Garden plans']);
    expect(listedOnDisk(), ['Garden plans']);
    expect(nb.binders.single.available, isTrue);
    expect(File('${at('Garden plans')}${sep}Inbox.md').readAsStringSync(), inbox);
    await nb.open(page);
    expect(nb.current!.page.node(box), isNotNull);
    final two = nb.current!.createBoxAt(const Bounds(10, 300, 0, 0)).id;
    await nb.flush();
    expect(File('${at('Garden plans')}$sep$page.canvas').readAsStringSync(), contains(two));
    expect(folders(), ['Garden plans'], reason: 'the old folder is not made again');
  });

  test('an edit kept for a page holds the rename, and is in the page after it', () async {
    var nb = await started();
    final b = await shelved(nb, 'New binder 7');
    final page = await nb.createPage(binderPath: b.path);
    registerCoordinator(root.path, _Refuser((w) => w.intents.any((i) => i.path.contains(page))));
    final box = nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
    await nb.flush();
    await nb.open(standalone(nb)); // kept in recovery
    await title(nb, b.path, 'Garden plans');
    expect(folders(), ['New binder 7']);
    expect(nb.binderFolderRenameReason(b.path)?.text, contains('kept edits'));
    await close(nb);
    unregisterCoordinator(root.path);
    nb = await started();
    await nb.checkFolders();
    await settled(nb);
    expect(folders(), ['Garden plans']);
    await nb.open(page);
    expect(nb.current!.page.node(box), isNotNull);
  });

  test('of eight binders in one folder the five with a title get it, and three keep the default name', () async {
    var nb = await started();
    for (var i = 1; i <= 8; i++) {
      await shelved(nb, i == 1 ? 'New binder' : 'New binder $i');
    }
    await nb.open(standalone(nb));
    await close(nb);
    const titles = {2: 'Garden plans', 3: 'Recipes', 5: 'Travel', 6: 'Garden plans', 8: 'Music'};
    titles.forEach((i, t) => titleOnDisk(at('New binder $i'), t));
    nb = await started();
    expect(folders(), ['Garden plans', 'Garden plans 2', 'Music', 'New binder', 'New binder 4', 'New binder 7', 'Recipes', 'Travel']);
    expect(nb.binders.every((b) => b.available), isTrue);
    expect(listedOnDisk().toSet(), folders().toSet());
  });

  group('a title changed again', () {
    test('the folder follows it, also when the first change came while a page was open', () async {
      final nb = await started();
      final b = await shelved(nb, 'New binder 7');
      await title(nb, b.path, 'Garden plans');
      expect(folders(), ['Garden plans']);
      await title(nb, at('Garden plans'), 'Kitchen garden');
      expect(folders(), ['Kitchen garden']);
      await nb.createPage(binderPath: at('Kitchen garden'));
      await title(nb, at('Kitchen garden'), 'Orchard');
      await title(nb, at('Kitchen garden'), 'Orchard and pond');
      expect(folders(), ['Kitchen garden']);
      await nb.open(standalone(nb));
      await settled(nb);
      expect(folders(), ['Orchard and pond']);
    });

    test('a folder the user made and named after the title follows it too', () async {
      final nb = await started();
      final b = await shelved(nb, 'Garden plans');
      expect(b.title, 'Garden plans');
      await title(nb, b.path, 'Kitchen garden');
      expect(folders(), ['Kitchen garden']);
    });

    test('after a restart in between the folder keeps its name, and the command renames it', () async {
      var nb = await started();
      final b = await shelved(nb, 'Garden plans');
      await nb.createPage(binderPath: b.path);
      await title(nb, b.path, 'Kitchen garden');
      await close(nb);
      nb = await started();
      await nb.open(standalone(nb));
      await settled(nb);
      expect(folders(), ['Garden plans']);
      await nb.renameBinderFolderToTitle(at('Garden plans'));
      expect(folders(), ['Kitchen garden']);
    });

    test('a folder that got another name in between is the user\'s', () async {
      final nb = await started();
      final b = await shelved(nb, 'Garden plans');
      await nb.createPage(binderPath: b.path);
      await title(nb, b.path, 'Kitchen garden');
      await nb.open(standalone(nb));
      await settled(nb);
      expect(folders(), ['Kitchen garden']);
      Directory(at('Kitchen garden')).renameSync(at('By hand'));
      await nb.checkFolders();
      await title(nb, at('By hand'), 'Orchard');
      expect(folders(), ['By hand']);
    });

    // Changed here and then fitting the folder again: the folder is the user's as before.
    for (final (how, titles) in [
      ('and changed back', ['Kitchen garden', 'Garden plans']),
      ('only in its case', ['garden Plans']),
    ]) {
      for (final open in [false, true]) {
        test('$how${open ? ' while a page was open' : ''}: another device\'s title does not name the folder', () async {
          final nb = await started();
          final b = await shelved(nb, 'Garden plans');
          final page = await nb.createPage(binderPath: b.path);
          if (!open) await nb.open(standalone(nb));
          // Refused, so that the folder has its name when the title is changed back.
          if (!open) lockFolder(b.path);
          for (final t in titles) {
            await title(nb, b.path, t);
          }
          unregisterCoordinator(root.path);
          if (open) await nb.open(standalone(nb));
          await settled(nb);
          titleOnDisk(b.path, 'Theirs');
          await nb.checkBinderFile('${b.path}$sep$binderFileName');
          await settled(nb);
          expect(nameOf(nb, 'Theirs'), 'Garden plans');
          nb.showCover(b.path);
          await settled(nb);
          expect(folders(), ['Garden plans']);
          expect(File('${b.path}$sep$page.canvas').existsSync(), isTrue);
        });
      }
    }

    test('here and changed back on another device: a later title of that device does not name the folder', () async {
      final nb = await started();
      final b = await shelved(nb, 'Garden plans');
      await nb.createPage(binderPath: b.path);
      await title(nb, b.path, 'Kitchen garden');
      for (final t in ['Garden plans', 'Theirs']) {
        titleOnDisk(b.path, t);
        await nb.checkBinderFile('${b.path}$sep$binderFileName');
        await settled(nb);
      }
      await nb.open(standalone(nb));
      await settled(nb);
      expect(folders(), ['Garden plans']);
    });

    for (final again in [false, true]) {
      test('another device\'s title that comes while the folder waits for its page does not name it${again ? ', nor does one typed over that' : ''}', () async {
        final nb = await started();
        final b = await shelved(nb, 'Garden plans');
        await nb.createPage(binderPath: b.path);
        await title(nb, b.path, 'Kitchen garden');
        titleOnDisk(b.path, 'Theirs');
        await nb.checkBinderFile('${b.path}$sep$binderFileName');
        await settled(nb);
        if (again) await title(nb, b.path, 'Orchard');
        await nb.open(standalone(nb));
        await settled(nb);
        expect(nameOf(nb, again ? 'Orchard' : 'Theirs'), 'Garden plans');
        expect(folders(), ['Garden plans']);
      });
    }

    test('several titles given here while the folder waits for its page end at the last one', () async {
      final nb = await started();
      final b = await shelved(nb, 'Garden plans');
      await nb.createPage(binderPath: b.path);
      for (final t in ['Kitchen garden', 'Orchard', 'Pond']) {
        await title(nb, b.path, t);
        await nb.checkBinderFile('${b.path}$sep$binderFileName');
        await settled(nb);
      }
      expect(folders(), ['Garden plans']);
      await nb.open(standalone(nb));
      await settled(nb);
      expect(folders(), ['Pond']);
    });

    test('a long title that was cut for the folder is followed', () async {
      final nb = await started();
      nb.folderSeams.budgetAnywhere = true;
      // Deep enough that the room for the name is less than its own limit.
      var deep = at('');
      deep = '$deep${'d' * (200 - deep.length)}';
      final folder = Directory('$deep${sep}New binder 7')..createSync(recursive: true);
      final b = await nb.addBinder(folder.path);
      List<String> here() => [for (final e in Directory(deep).listSync()) last(e.path)];
      await title(nb, b.path, 'Garden plans for the year ${'and the next ' * 6}');
      final short = here().single;
      expect(short, startsWith('Garden plans for the year'));
      expect(short.length, lessThan(60));
      expect(nb.binderFolderRenameReason(nb.binders.single.path)?.text, "The folder has the binder's title.");
      await title(nb, nb.binders.single.path, 'Orchard');
      expect(here(), ['Orchard']);
    });
  });

  test('a folder named by hand stays, whatever the title, until the command', () async {
    var nb = await started();
    final b = await shelved(nb, 'Shelf seven', titled: 'Orchard');
    await title(nb, b.path, 'Garden plans');
    nb.showCover(b.path);
    await settled(nb);
    await close(nb);
    nb = await started();
    expect(folders(), ['Shelf seven']);
    await nb.renameBinderFolderToTitle(at('Shelf seven'));
    expect(folders(), ['Garden plans']);
  });

  test('the command right after a title change renames the folder: the try in the background is not in its way', () async {
    final nb = await started();
    final b = await shelved(nb, 'Shelf seven', titled: 'Orchard');
    expect(await nb.updateBinder(b.path, title: 'Garden plans'), isTrue);
    await nb.renameBinderFolderToTitle(b.path);
    expect(folders(), ['Garden plans']);
  });

  test('a picked folder with the name of a binder template is renamed, one with any other name is not', () async {
    final nb = await started();
    final src = await shelved(nb, 'Source');
    await nb.createPage(binderPath: src.path);
    await nb.saveBinderAsTemplate(src.path, name: 'Plan');
    await nb.open(standalone(nb));
    final names = ['Plan', 'Plan 3', 'Planner'];
    for (final (i, name) in names.indexed) {
      final b = await shelved(nb, name, titled: 'Garden $i');
      nb.showCover(b.path);
      await settled(nb);
    }
    expect(folders(), ['Garden 0', 'Garden 1', 'Planner', 'Source']);
  });

  test('a binder made from a template gets the title the template holds, not the template\'s name', () async {
    final nb = await started();
    final src = await shelved(nb, 'Work');
    await nb.createPage(binderPath: src.path);
    await nb.setDefaultBinderFolder(at(''));
    final t = await nb.saveBinderAsTemplate(src.path, name: 'Team');
    for (final expected in ['Work 2', 'Work 3']) {
      await nb.createBinderFromTemplateInDefault(t);
      await settled(nb);
      expect(folders(), contains(expected));
      expect(folders(), isNot(contains('Team')), reason: 'renamed, not copied');
    }
    expect(folders(), ['Work', 'Work 2', 'Work 3']);
  });

  test('a title that is a default name itself renames nothing', () async {
    var nb = await started();
    final b = await shelved(nb, 'New binder 7');
    await title(nb, b.path, 'New binder 3');
    nb.showCover(b.path);
    await settled(nb);
    await close(nb);
    nb = await started();
    expect(folders(), ['New binder 7']);
  });

  test('a title from another device does not move a folder whose name fits by hand', () async {
    final nb = await started();
    final b = await shelved(nb, 'Garden plans');
    titleOnDisk(b.path, 'Kitchen garden');
    await nb.checkBinderFile('${b.path}$sep$binderFileName');
    await settled(nb);
    expect(nameOf(nb, 'Kitchen garden'), 'Garden plans');
    nb.showCover(b.path);
    await settled(nb);
    expect(folders(), ['Garden plans']);
  });

  group('never by itself, and the command says why', () {
    Future<void> stays(Notebook nb, String name, String why) async {
      nb.showCover(at(name));
      await settled(nb);
      expect(folders(), contains(name));
      expect(nb.binderFolderRenameReason(at(name))?.text, contains(why));
      await expectLater(
        nb.renameBinderFolderToTitle(at(name)),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', allOf(contains(why), isNot(contains('\n'))))),
      );
      expect(folders(), contains(name));
    }

    test('while a folder beside it holds the same binder; it goes on when that is gone', () async {
      final nb = await started();
      final b = await shelved(nb, 'New binder 7');
      Directory(at('Copy')).createSync();
      File('${b.path}$sep$binderFileName').copySync('${at('Copy')}$sep$binderFileName');
      await title(nb, b.path, 'Garden plans');
      await stays(nb, 'New binder 7', 'holds this binder too');
      Directory(at('Copy')).deleteSync(recursive: true);
      nb.showCover(b.path);
      await settled(nb);
      expect(folders(), ['Garden plans']);
    });

    for (final file in [false, true]) {
      test('while the folder holds .git, a ${file ? 'file' : 'folder'}', () async {
        final nb = await started();
        final b = await shelved(nb, 'New binder 7');
        final git = '${b.path}$sep.git';
        file ? File(git).writeAsStringSync('gitdir: elsewhere') : Directory(git).createSync();
        await title(nb, b.path, 'Garden plans');
        await stays(nb, 'New binder 7', 'is a Git repository');
      });
    }

    test('on Apple devices, without access to the folder it is in', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final folder = Directory(at('New binder 7'))..createSync(recursive: true);
      File('${folder.path}$sep$binderFileName').writeAsStringSync(Binder.create(id: 'aaaaaaaaaaaaaaaa', title: 'Garden plans', color: 'blue').write());
      final f = IcloudFolders(
        channel: FakeCloudFolderChannel(),
        file: File('${root.path}${sep}app${sep}folder-access.json'),
        platform: CloudPlatform.macos,
        ownFolders: ['${root.path}${sep}app', '${root.path}${sep}pages'],
      );
      addTearDown(f.dispose);
      final nb = Notebook(
        PageStore(Directory('${root.path}${sep}pages')),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: binders(),
        folderCheckInterval: Duration.zero,
        icloud: f,
      );
      opened.add(nb);
      await nb.loadChecked();
      await nb.icloud!.pick(pickDirectory: () async => folder.path);
      await nb.addBinder(folder.path);
      await settled(nb);
      await stays(nb, 'New binder 7', 'no access to the folder it is in');
      await nb.icloud!.pick(pickDirectory: () async => folder.parent.path);
      nb.showCover(folder.path);
      await settled(nb);
      expect(folders(), ['Garden plans']);
    });
  });

  group('refused by the system', () {
    for (final left in [false, true]) {
      test('a lock on the folder: Binder settings says it, and it is tried again when ${left ? 'a page of the binder was left' : 'its cover is shown'}', () async {
        final nb = await started();
        final b = await shelved(nb, 'New binder 7');
        final page = await nb.createPage(binderPath: b.path);
        await nb.open(standalone(nb));
        lockFolder(b.path);
        await title(nb, b.path, 'Garden plans');
        expect(folders(), ['New binder 7']);
        final why = nb.binderFolderRenameReason(b.path);
        expect(why?.text, contains('in use'));
        expect(why?.passes, isTrue, reason: 'the command stays on offer');
        unregisterCoordinator(root.path);
        await nb.checkFolders();
        await settled(nb);
        expect(folders(), ['New binder 7'], reason: 'no look tries it');
        if (left) {
          await nb.open(page);
          await settled(nb);
          expect(folders(), ['New binder 7'], reason: 'it waits until the page is left');
          await nb.open(standalone(nb));
        } else {
          nb.showCover(b.path);
        }
        await settled(nb);
        expect(folders(), ['Garden plans']);
        expect(nb.binderFolderRenameReason(at('Garden plans'))?.text, "The folder has the binder's title.");
      });
    }

    test('a title changed twice while the folder is locked ends at the last one', () async {
      final nb = await started();
      final b = await shelved(nb, 'Garden plans');
      lockFolder(b.path);
      await title(nb, b.path, 'Kitchen garden');
      await title(nb, b.path, 'Orchard');
      expect(folders(), ['Garden plans']);
      unregisterCoordinator(root.path);
      nb.showCover(b.path);
      await settled(nb);
      expect(folders(), ['Orchard']);
    });

    test('a drive that lets no folder be renamed is asked again when the binder is opened', () async {
      final nb = await started();
      final b = await shelved(nb, 'New binder 7');
      Notebook.forceCopyMoveForTest = true;
      await title(nb, b.path, 'Garden plans');
      expect(nb.binderFolderRenameReason(b.path)?.text, contains("doesn't let Noted rename"));
      Notebook.forceCopyMoveForTest = false;
      await title(nb, b.path, 'Orchard');
      expect(folders(), ['New binder 7']);
      nb.showCover(b.path);
      await settled(nb);
      expect(folders(), ['Orchard']);
    });
  });

  test('write_box by alias works before and after the folder follows the title, with Noted running and closed', () async {
    final w = await AliasWorld.boot(folderName: 'New binder 7');
    addTearDown(w.close);
    final token = await w.issueWithAlias('Research');
    await w.service.setWriterPermission(w.box, AiWriterPermission.append);
    await w.service.setClosedWrites(w.box, true);
    final toolbox = NotedToolbox(
      w.data,
      session: 'e2e',
      app: 'Test',
      greetingTimeout: const Duration(seconds: 2),
      responseTimeout: const Duration(seconds: 20),
    );
    Future<void> writes(String folder, String text) async {
      final page = File('${w.root.path}$sep$folder$sep${w.p1}.canvas');
      final code = await AliasReader(w.aliasDir).resolve('Research');
      expect(code, token);
      final link = (await startAiLink(w.nb, w.data))!;
      final open = await toolbox.writeBox(boxId: w.box, code: code, mode: 'append', content: '$text live');
      await link.dispose();
      expect(open.isError, isFalse, reason: open.text);
      await w.nb.flush();
      expect(page.readAsStringSync(), contains('$text live'));
      w.service.store.approveLocal(
        parseAiToken(token)!.id,
        grantedUnder: AiGrantedUnder.of(BoxSettings.read(w.nb.aiOpenBoxSettings(w.box)!.settings)!.access),
      );
      final closed = await toolbox.writeBox(boxId: w.box, code: code, mode: 'append', content: '$text closed');
      expect(closed.isError, isFalse, reason: closed.text);
      expect(page.readAsStringSync(), contains('$text closed'));
      await w.nb.filesChanged({page.path});
      await w.nb.flush();
    }

    await writes('New binder 7', 'before');
    expect(await w.nb.updateBinder(w.binderPath, title: 'Garden plans'), isTrue);
    await w.nb.open(standalone(w.nb));
    await settled(w.nb);
    // Windows refuses the move while another program has one of its files open.
    // Noted then says "Try again", and so does this test, for that reason only.
    for (var tries = 0; tries < 100 && last(w.nb.binders.single.path) != 'Garden plans'; tries++) {
      try {
        await w.nb.renameBinderFolderToTitle(w.binderPath);
      } on NotebookException catch (e) {
        if (e.message != 'The folder is in use. Try again.') rethrow;
        await realIoPause(10);
      }
    }
    expect(last(w.nb.binders.single.path), 'Garden plans');
    expect(Directory(w.binderPath).existsSync(), isFalse);
    await w.nb.open(w.p1);
    await writes('Garden plans', 'after');
  });
}

// Refuses what [refuse] says, as a busy file does.
class _Refuser implements StorageCoordinator {
  _Refuser(this.refuse);

  final bool Function(CoordinatedWrite write) refuse;

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) {
    if (refuse(write)) throw StorageBusy(StorageBusyReason.coordination, const []);
    return body();
  }
}
