// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A test that hangs fails after 5 minutes instead of holding the run.
@Timeout(Duration(minutes: 5))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show TargetPlatform, ValueNotifier, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart' show MaterialApp, Scaffold, Size, SizedBox, ValueKey;
import 'package:flutter/services.dart' show Uint8List;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/icloud_folders.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/notebook_link_host.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted/src/settings_panel.dart';
import 'package:noted_canvas/noted_canvas.dart' show NotedLinkResult;
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugMarkDataless, debugUnmarkDataless;
import 'package:noted_core/src/storage/exclusive_move.dart' show debugMoveAnswer, debugNoReplaceErrno;
import 'package:noted_core/src/storage/folder_walk.dart' show debugAppleMode;
import 'package:noted_mcp/noted_mcp.dart' show NotedLibrary;

import 'support/alias_world.dart';
import 'support/busy_retry.dart';
import 'support/fake_cloud_folder_channel.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';

// A binder's folder takes the binder's title (0280): by itself while it has a
// default name, and by the command in Binder settings.
void main() {
  late Directory root;
  late List<Notebook> opened;
  late List<AppSettings> openedSettings;
  final sep = Platform.pathSeparator;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    root = await Directory.systemTemp.createTemp('noted_folder_rename');
    opened = [];
    openedSettings = [];
  });

  tearDown(() async {
    unregisterCoordinator(root.path);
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
  Map<String, Object?> saved() => jsonDecode(savedText(binders())) as Map<String, Object?>;
  List<String> listedOnDisk() => [for (final p in saved()['binders'] as List) last(p as String)];
  String at(String name) => '${root.path}${sep}app${sep}binders$sep$name';
  List<String> folders() => [for (final e in Directory(at('')).listSync()) last(e.path)]..sort();
  String standalone(Notebook nb) => nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id;

  Notebook make({bool watch = false}) {
    final s = AppSettings(File('${root.path}${sep}app${sep}settings.json'));
    openedSettings.add(s);
    final nb = Notebook(
      PageStore(Directory('${root.path}${sep}pages')),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: binders(),
      settings: s,
      watchFiles: watch,
      folderCheckInterval: Duration.zero,
    );
    opened.add(nb);
    return nb;
  }

  Future<Notebook> started({bool watch = false}) async {
    final nb = make(watch: watch);
    await nb.load();
    return nb;
  }

  Future<void> close(Notebook nb) async {
    await nb.flush();
    nb.dispose();
    opened.remove(nb);
  }

  // Until the renames that were asked for have ended, whatever they did.
  Future<void> settled(Notebook nb) async {
    await nb.flush();
    await realIoUntil(() => !nb.renamingForTest, 'the renames to end');
  }

  Future<String> title(Notebook nb, String path, String text) async {
    expect(await nb.updateBinder(path, title: text), isTrue);
    await settled(nb);
    return last(nb.binders.singleWhere((b) => b.title == text).path);
  }

  String pathOf(Notebook nb, String title) => nb.binders.singleWhere((b) => b.title == title).path;

  group('by itself', () {
    test('a title typed on a new binder names its folder; the cover, the place in the list and the pages stay', () async {
      final nb = await started();
      await nb.addBinder((Directory('${root.path}${sep}First')..createSync()).path);
      final b = await nb.createBinder();
      await nb.addBinder((Directory('${root.path}${sep}Third')..createSync()).path);
      final page = await nb.createPage(binderPath: b.path);
      await nb.open(standalone(nb));
      nb.showCover(b.path);
      final bytes = Uint8List.fromList(List.generate(40, (i) => i));
      final file = attachmentFileName(contentHash(bytes), 'bin');
      File('${b.path}$sep${assetsFolderName(page)}$sep$file')
        ..parent.createSync()
        ..writeAsBytesSync(bytes);
      expect(await title(nb, b.path, 'Work'), 'Work');
      expect(folders(), ['Work']);
      expect(nb.binders.map((b) => last(b.path)), ['First', 'Work', 'Third']);
      expect(listedOnDisk(), ['First', 'Work', 'Third']);
      expect(nb.coverPath, at('Work'));
      expect(nb.cover!.available, isTrue);
      expect(File('${at('Work')}$sep${assetsFolderName(page)}$sep$file').readAsBytesSync(), bytes);
      await nb.open(page);
      final box = nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
      await nb.flush();
      expect(File('${at('Work')}$sep$page.canvas').readAsStringSync(), contains(box));
      expect(folders(), ['Work'], reason: 'the old folder is not made again');
    });

    test('a taken name gets the next number, whatever its case, and the folder follows a later title', () async {
      final nb = await started();
      final a = await nb.createBinder();
      expect(await title(nb, a.path, 'Work'), 'Work');
      Directory(at('WORK 2')).createSync();
      final b = await nb.createBinder();
      await nb.updateBinder(b.path, title: 'work');
      await settled(nb);
      expect(folders(), ['WORK 2', 'Work', 'work 3']);
      expect(await title(nb, at('Work'), 'Travel'), 'Travel');
    });

    test('a folder the user named is never renamed; one with a default name is, wherever it is, and one named by a template', () async {
      final nb = await started();
      Directory(at('Mine')).createSync(recursive: true);
      File('${at('Mine')}$sep$binderFileName').writeAsStringSync(Binder.create(id: 'aaaaaaaaaaaaaaaa', title: 'Nought', color: 'blue').write());
      final mine = await nb.addBinder(at('Mine'));
      final away = await nb.addBinder((Directory('${root.path}${sep}Shelf${sep}New binder')..createSync(recursive: true)).path);
      expect(await title(nb, mine.path, 'One'), 'Mine');
      expect(await title(nb, away.path, 'Two'), 'Two');
      final src = await nb.addBinder((Directory('${root.path}${sep}Src')..createSync()).path);
      await nb.createPage(binderPath: src.path);
      final t = await nb.saveBinderAsTemplate(src.path, name: 'Plan');
      final made = await nb.createBinderFromTemplateInDefault(t);
      await nb.open(standalone(nb));
      expect(last(made.path), 'Plan');
      expect(await title(nb, made.path, 'Trip'), 'Trip');
      await close(nb);
      final again = await started();
      await settled(again);
      expect(folders(), ['Mine', 'Trip']);
    });

    test('a title that came while a page was open names the folder when the page is left; both edits are there after a restart', () async {
      final nb = await started();
      final b = await nb.createBinder();
      final page = await nb.createPage(binderPath: b.path);
      final one = nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
      expect(await title(nb, b.path, 'Work'), 'New binder');
      final two = nb.current!.createBoxAt(const Bounds(10, 300, 0, 0)).id;
      await nb.open(standalone(nb));
      await settled(nb);
      expect(folders(), ['Work']);
      await close(nb);
      final again = await started();
      await again.open(page);
      expect(again.current!.page.node(one), isNotNull);
      expect(again.current!.page.node(two), isNotNull);
    });

    test('a title that waited at quit names the folder at the next launch', () async {
      final nb = await started();
      final b = await nb.createBinder();
      final page = await nb.createPage(binderPath: b.path);
      expect(await title(nb, b.path, 'Work'), 'New binder');
      await close(nb);
      final again = await started();
      await settled(again);
      expect(folders(), ['Work']);
      expect(listedOnDisk(), ['Work']);
      expect(again.binderOfPage(page), at('Work'));
    });

    test('a conflict copy that arrived before the move is merged after it', () async {
      final nb = await started();
      final b = await nb.createBinder();
      final page = await nb.createPage(binderPath: b.path);
      await nb.open(standalone(nb));
      await nb.flush();
      nb.binderHook = (point, path) async {
        if (point != 'rename-claimed') return;
        final p = readPage(File('${b.path}$sep$page.canvas').readAsStringSync());
        final box = BoxRecord.create(
          id: 'fromcopy', typeId: 'test.other', dataVersion: 1, bounds: const Bounds(300, 300, 100, 40), data: RawJson.encode({'n': 1}), snapshotText: 'copy', rev: 'r-copy',
        );
        File('${b.path}$sep$page-DESKTOP-4QK2N8L.canvas').writeAsStringSync(writePage(NotedPage.fromParts(p.top, p.meta, [...p.nodes, box])));
      };
      expect(await title(nb, b.path, 'Work'), 'Work');
      expect(readPage(File('${at('Work')}$sep$page.canvas').readAsStringSync()).node('fromcopy'), isNotNull);
      expect(File('${at('Work')}$sep$page-DESKTOP-4QK2N8L.canvas').existsSync(), isFalse);
    });

    for (final refused in [false, true]) {
      test('a page moved while it was not downloaded keeps its place${refused ? ' when the system refuses the move' : ''}', () async {
        final nb = await started();
        final b = await nb.createBinder();
        final parent = await nb.createPage(binderPath: b.path);
        final moved = await nb.createPage();
        await nb.open(standalone(nb));
        await nb.flush();
        Notebook.syncRootOfForTest = (_) => const SyncRoot(1, 1);
        addTearDown(() {
          debugNoReplaceErrno = null;
          Notebook.syncRootOfForTest = null;
          Notebook.placeholderMarksForTest = {};
        });
        Notebook.placeholderMarksForTest = {fileStamp('${root.path}${sep}pages$sep$moved.canvas')!};
        expect(await nb.move(moved, parentId: parent), isTrue);
        Notebook.placeholderMarksForTest = {};
        if (refused) debugNoReplaceErrno = 16; // the system's own refusal, after everything was asked
        expect(await title(nb, b.path, 'Work'), refused ? 'New binder' : 'Work');
        debugNoReplaceErrno = null;
        await nb.open(moved);
        await nb.flush();
        expect(readPage(File('${nb.binders.single.path}$sep$moved.canvas').readAsStringSync()).meta.parentId, parent);
      });
    }

    test('the title is the one in the file when the folder is named', () async {
      final nb = await started();
      final b = await nb.createBinder();
      final file = File('${b.path}$sep$binderFileName');
      var once = true;
      nb.binderHook = (point, path) async {
        if (point != 'rename-claimed' || !once) return;
        once = false;
        // Another device's title arrives just before the move.
        file.writeAsStringSync(Binder.parse(file.readAsStringSync()).withTitle('Theirs').write());
      };
      await nb.updateBinder(b.path, title: 'Mine');
      await settled(nb);
      expect(folders(), ['New binder'], reason: 'not a name neither has');
      await nb.checkFolders();
      await settled(nb);
      expect(folders(), ['Theirs']);
    });

    for (final (what, swap) in <(String, void Function(File file, Directory folder))>[
      ('another title', (file, _) => file.writeAsStringSync(Binder.parse(file.readAsStringSync()).withTitle('Theirs').write())),
      (
        'another binder',
        (file, folder) {
          folder.renameSync('${folder.path} away');
          folder.createSync();
          file.writeAsStringSync(Binder.create(id: 'bbbbbbbbbbbbbbbb', title: 'Mine', color: 'red').write());
        },
      ),
    ]) {
      test('$what that arrives while the move waits for its turn stops it', () async {
        final nb = await started();
        final b = await nb.createBinder();
        final file = File('${b.path}$sep$binderFileName');
        String? put;
        registerCoordinator(
          root.path,
          _Refuser((w) {
            // The turn is given: nothing but the move itself is left.
            if (put == null && w.intents.any((i) => i.kind == CoordinationKind.move && i.path == b.path)) {
              swap(file, Directory(b.path));
              put = file.readAsStringSync();
            }
            return false;
          }),
        );
        await nb.updateBinder(b.path, title: 'Mine');
        await settled(nb);
        expect(put, isNotNull);
        expect(folders(), isNot(contains('Mine')));
        expect(file.readAsStringSync(), put, reason: 'the folder that was put there stays where it is');
      });
    }
  });

  group('waits for', () {
    // A binder whose folder is due to be named Work, held up by [hold]; it is
    // renamed at the next look once [release] is done.
    Future<void> waits(
      Future<void> Function(Notebook nb, String path, String page) hold,
      Future<void> Function(Notebook nb, String path) release, {
      String? reason,
    }) async {
      final nb = await started();
      final b = await nb.createBinder();
      final page = await nb.createPage(binderPath: b.path);
      await nb.createPage(binderPath: b.path);
      await nb.open(standalone(nb));
      await nb.flush();
      await hold(nb, b.path, page);
      await nb.updateBinder(b.path, title: 'Work');
      await nb.checkFolders();
      await realIoUntil(() => !nb.renamingForTest, 'the renames to end');
      expect(folders(), ['New binder']);
      if (reason != null) expect(nb.binderFolderRenameReason(b.path)?.text, contains(reason));
      await release(nb, b.path);
      await nb.flush();
      await nb.checkFolders();
      await settled(nb);
      expect(folders(), contains('Work'));
      expect(File('${at('Work')}$sep$page.canvas').existsSync(), isTrue);
    }

    test('an edit kept for the binder', () async {
      late RecoveryEntryHandle e;
      await waits(
        (nb, path, page) async {
          final rec = nb.recoveryStoreForTest!;
          final p = readPage(File('$path$sep$page.canvas').readAsStringSync());
          final w = await rec.write(folder: path, page: p, baseText: null, time: DateTime.now());
          e = () => rec.transaction((tx) => tx.delete(w));
        },
        (nb, _) async => e(),
        reason: 'kept edits',
      );
    });

    test('a delete that can be undone', () async {
      late DeletedPages d;
      final nb = await started();
      final b = await nb.createBinder();
      final page = await nb.createPage(binderPath: b.path);
      final other = await nb.createPage(binderPath: b.path);
      await nb.open(standalone(nb));
      d = await nb.delete(other);
      await title(nb, b.path, 'Work');
      expect(folders(), ['New binder']);
      expect(nb.binderFolderRenameReason(b.path)?.text, contains('in use'));
      await nb.undoDelete(d);
      await nb.checkFolders();
      await settled(nb);
      expect(folders(), ['Work']);
      expect(File('${at('Work')}$sep$other.canvas').existsSync(), isTrue);
      expect(File('${at('Work')}$sep$page.canvas').existsSync(), isTrue);
    });

    test('text typed on the cover that is not taken yet', () async {
      var typed = 'half a sen';
      await waits(
        (nb, path, _) async => nb.registerCoverTyping(
          path,
          () => (
            text: (title: 'Work', description: typed, owner: ''),
            applied: (title: 'Work', description: '', owner: ''),
            shownId: null,
          ),
        ),
        (nb, path) async => typed = '',
      );
    });

    test('a cover change the folder refuses', () async {
      await waits(
        (nb, path, _) async => registerCoordinator(root.path, _Refuser((w) => w.intents.any((i) => i.path.contains(binderFileName)))),
        (nb, path) async {
          unregisterCoordinator(root.path);
          nb.retryCovers();
        },
        reason: 'unsaved changes',
      );
    });

    test('work in several steps in the folder: a template, an AI write, a .zip save', () async {
      final gate = Completer<void>();
      late Future<void> work;
      await waits(
        (nb, path, _) async {
          work = nb.holdingFolderNames(() => gate.future);
        },
        (nb, _) async {
          gate.complete();
          await work;
        },
        reason: 'in use',
      );
    });

    test('a template being saved in the binder', () async {
      final gate = Completer<void>();
      late Future<void> work;
      await waits(
        (nb, path, page) async {
          nb.templateStepHook = (step) async {
            if (step == 'saveTemplate') await gate.future;
          };
          work = nb.savePageAsTemplate(page, name: 'T', inBinder: true);
        },
        (nb, _) async {
          gate.complete();
          await work;
        },
      );
    });

    test('a file chosen for a page, until the next start', () async {
      final nb = await started();
      final b = await nb.createBinder();
      final page = await nb.createPage(binderPath: b.path);
      await nb.open(standalone(nb));
      final alt = File('${b.path}${sep}alternate.canvas')..writeAsStringSync(File('${b.path}$sep$page.canvas').readAsStringSync());
      await nb.adoptUnlistedPageFile(alt.path, page);
      expect(await title(nb, b.path, 'Work'), 'New binder');
      expect(nb.binderFolderRenameReason(b.path)?.text, contains('a file you chose'));
      expect(nb.chosenFileForTest(page).path, alt.path);
      alt.deleteSync();
      await close(nb);
      final again = await started();
      await settled(again);
      expect(folders(), ['Work']);
    });

    test('attachments an Undo still owes', () async {
      final bytes = Uint8List.fromList(List.generate(30, (i) => i));
      final name = attachmentFileName(contentHash(bytes), 'bin');
      late String page;
      await waits(
        (nb, path, id) async {
          page = id;
          File('$path$sep${assetsFolderName(id)}$sep$name')
            ..parent.createSync()
            ..writeAsBytesSync(bytes);
          final d = await nb.delete(id);
          registerCoordinator(
            root.path,
            _Refuser((w) => w.intents.any((i) => i.kind == CoordinationKind.move && (i.path.contains('deleted-attachments') || i.path.contains('.deleted-')))),
          );
          await expectLater(nb.undoDelete(d), throwsA(isA<NotebookException>()));
          nb.discardDeleted(d);
          expect(nb.assetsOwedAtExit, hasLength(1));
        },
        (nb, path) async {
          unregisterCoordinator(root.path);
          await nb.checkFolders();
          await realIoUntil(() => nb.assetsOwedAtExit.isEmpty, 'the put-back');
        },
      );
      expect(File('${at('Work')}$sep${assetsFolderName(page)}$sep$name').readAsBytesSync(), bytes);
    });

    test('a folder Noted uses inside it', () async {
      final nb = await started();
      final b = await nb.createBinder();
      final inside = (Directory('${b.path}${sep}Loose')..createSync()).path;
      await nb.addStandaloneFolder(inside);
      expect(await title(nb, b.path, 'Work'), 'New binder');
      expect(nb.binderFolderRenameReason(b.path)?.text, contains('another folder Noted uses'));
      expect(Directory(inside).existsSync(), isTrue);
    });

    // A folder-access entry holds the real path of its folder. The binder's may go through a link.
    for (final linked in [false, if (!Platform.isWindows) true]) {
    test('on a Mac, access to the folder it is in; one inside it that Noted has access to keeps the name${linked ? ' (through a link)' : ''}', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      Notebook withCloud(FakeCloudFolderChannel channel, List<String> own) {
        final f = IcloudFolders(channel: channel, file: File('${root.path}${sep}app${sep}folder-access.json'), platform: CloudPlatform.macos, ownFolders: own);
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
        return nb;
      }

      final top = '${root.path}${sep}Shelf';
      if (linked) Link(top).createSync((Directory('${root.path}${sep}Real')..createSync()).path);
      final shelf = Directory('$top${sep}Mine')..createSync(recursive: true);
      File('${shelf.path}$sep$binderFileName').writeAsStringSync(Binder.create(id: 'aaaaaaaaaaaaaaaa', title: 'Work', color: 'blue').write());
      final channel = FakeCloudFolderChannel();
      final nb = withCloud(channel, ['${root.path}${sep}app', '${root.path}${sep}pages']);
      await nb.loadChecked();
      await nb.icloud!.pick(pickDirectory: () async => shelf.parent.path);
      final b = await nb.addBinder(shelf.path);
      expect(nb.binderFolderRenameReason(b.path), isNull);
      final inside = Directory('${shelf.path}${sep}Picked')..createSync();
      await nb.icloud!.pick(pickDirectory: () async => inside.path);
      expect(nb.icloud!.entries.map((e) => last(e.path)), contains('Picked'));
      expect(nb.binderFolderRenameReason(b.path)?.text, contains('another folder Noted uses'));
      await expectLater(nb.renameBinderFolderToTitle(b.path), throwsA(isA<NotebookException>()));
      expect(shelf.existsSync(), isTrue);
      await close(nb);

      // Access to the binder's folder alone: a folder in its parent can't be made.
      File('${root.path}${sep}app${sep}folder-access.json').deleteSync();
      final other = FakeCloudFolderChannel();
      final again = withCloud(other, ['${root.path}${sep}app', '${root.path}${sep}pages']);
      await again.loadChecked();
      await again.icloud!.pick(pickDirectory: () async => shelf.path);
      if (again.binders.single.missing || !again.binders.single.available) await again.checkFolders();
      final c = again.binders.single;
      expect(c.available, isTrue);
      expect(again.binderFolderRenameReason(c.path)?.text, contains('no access to the folder it is in'));
      await expectLater(again.renameBinderFolderToTitle(c.path), throwsA(isA<NotebookException>()));
      expect(shelf.existsSync(), isTrue);
    });
    }

    test('files that aren\'t downloaded on a Mac: they are asked for, and the folder keeps its name', () async {
      final nb = await started();
      final b = await nb.addBinder((Directory('${root.path}${sep}Shelf${sep}Mine')..createSync(recursive: true)).path);
      final page = await nb.createPage(binderPath: b.path);
      await nb.open(standalone(nb));
      await nb.updateBinder(b.path, title: 'Work');
      final file = '${b.path}$sep$page.canvas';
      final asked = <String>[];
      nb.askDownload = (p) async {
        asked.add(p);
        return null;
      };
      debugAppleMode = true;
      addTearDown(() => debugAppleMode = null);
      debugMarkDataless(file);
      addTearDown(() => debugUnmarkDataless(file));
      await expectLater(
        nb.renameBinderFolderToTitle(b.path),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains("aren't downloaded yet"))),
      );
      expect(File(file).existsSync(), isTrue);
      debugUnmarkDataless(file);
      await nb.renameBinderFolderToTitle(b.path);
      expect(last(nb.binders.single.path), 'Work');
      expect(File('${nb.binders.single.path}$sep$page.canvas').existsSync(), isTrue);
    });

    test('a binder held for another binder file in its folder, one in a pull-only root, and a notebook that is closing', () async {
      final shelf = Directory('${root.path}${sep}Shelf${sep}Mine')..createSync(recursive: true);
      final nb = await started();
      final b = await nb.addBinder(shelf.path);
      await nb.updateBinder(b.path, title: 'Work');
      await nb.flush();
      expect(nb.binderFolderRenameReason(b.path), isNull);

      final file = File('${shelf.path}$sep$binderFileName');
      final own = file.readAsStringSync();
      file.writeAsStringSync(Binder.create(id: 'bbbbbbbbbbbbbbbb', title: 'Other', color: 'blue').write());
      // A write there meets the other file, and the binder is held.
      await expectLater(nb.lockRunForTest(b.path, () async {}), throwsA(anything));
      expect(nb.binders.single.hold, BinderHold.otherBinder);
      await expectLater(
        nb.renameBinderFolderToTitle(b.path),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', 'That binder is not available.')),
      );
      expect(shelf.existsSync(), isTrue);
      file.writeAsStringSync(own);
      await nb.checkBinderFile(file.path); // as the watcher does
      await realIoUntil(() => nb.binderFolderRenameReason(b.path) == null, 'the binder to be its own again');
      await close(nb);
      expect(nb.binderFolderRenameReason(b.path)?.text, 'Noted is closing.');

      final pulled = Notebook(
        PageStore(Directory('${root.path}${sep}pages')),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: binders(),
        folderCheckInterval: Duration.zero,
        readOnlyRoots: [shelf.parent.path],
      );
      opened.add(pulled);
      await pulled.load();
      expect(pulled.binderFolderRenameReason(shelf.path)?.text, pulled.pullOnlyMessageFor(shelf.path));
      await expectLater(pulled.renameBinderFolderToTitle(shelf.path), throwsA(isA<NotebookException>()));
      expect(shelf.existsSync(), isTrue);
    });

    test('its id in the list on disk: a stop right after the move can be followed only by it', () async {
      final nb = await started();
      final b = await nb.createBinder();
      final page = await nb.createPage(binderPath: b.path);
      await nb.open(standalone(nb));
      await nb.flush();
      // The list can't be saved: its temp name is a folder.
      final list = savedText(binders());
      final id = nb.binderIdForTest(b.path)!;
      expect(nb.savedBinderIdForTest(b.path), id);
      final other = Directory('${root.path}${sep}Other')..createSync();
      final block = Directory('${binders().path}.tmp')..createSync();
      final late = await nb.addBinder(other.path);
      expect(nb.savedBinderIdForTest(late.path), isNull);
      final c = await nb.createBinder();
      await title(nb, c.path, 'Later');
      expect(last(pathOf(nb, 'Later')), 'New binder 2', reason: 'its id is not on disk');
      expect(savedText(binders()), list);
      block.deleteSync();
      await nb.saveSettingsForTest();
      await nb.checkFolders();
      await settled(nb);
      expect(last(pathOf(nb, 'Later')), 'Later');
      expect(nb.binderOfPage(page), b.path);
    });
  });

  group('stopped', () {
    for (final step in ['rename-claimed', 'rename-moved', 'rename-bookmarked', 'rename-saved']) {
      test('at $step: one whole folder, and the next launch has every page and attachment', () async {
        final nb = await started();
        final b = await nb.createBinder();
        final id = nb.binderIdForTest(b.path);
        final page = await nb.createPage(binderPath: b.path);
        final box = nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
        final sub = await nb.createPage(parentId: page);
        final bytes = Uint8List.fromList(List.generate(40, (i) => i));
        final file = attachmentFileName(contentHash(bytes), 'bin');
        File('${b.path}$sep${assetsFolderName(sub)}$sep$file')
          ..parent.createSync()
          ..writeAsBytesSync(bytes);
        // An edit of another binder's page that waits in recovery.
        final other = await nb.addBinder((Directory('${root.path}${sep}Other')..createSync()).path);
        final kept = await nb.createPage(binderPath: other.path);
        await nb.open(standalone(nb));
        await nb.flush();
        final keptPage = readPage(File('${other.path}$sep$kept.canvas').readAsStringSync());
        final extra = BoxRecord.create(
          id: 'keptbox', typeId: 'test.other', dataVersion: 1, bounds: const Bounds(300, 300, 100, 40), data: RawJson.encode({'n': 1}), snapshotText: 'kept', rev: 'r-kept',
        );
        await nb.recoveryStoreForTest!.write(
          folder: other.path,
          page: NotedPage.fromParts(keptPage.top, keptPage.meta, [...keptPage.nodes, extra]),
          baseText: writePage(keptPage),
          time: DateTime.now(),
        );
        final stopped = Completer<void>(), over = Completer<void>();
        nb.binderHook = (point, path) async {
          if (point != step) return;
          stopped.complete();
          await over.future; // the app is gone here
        };
        await nb.updateBinder(b.path, title: 'Work');
        await stopped.future;
        opened.remove(nb); // never closed: what it holds in memory is lost
        addTearDown(() {
          nb.binderHook = null;
          nb.dispose();
          over.complete();
        });

        final there = folders();
        expect(there, [step == 'rename-claimed' ? 'New binder' : 'Work']);
        final again = await started();
        await realIoUntil(() => again.binders.first.available, 'the binder to be there');
        await settled(again);
        expect(folders(), ['Work']);
        expect(again.binders.map((b) => last(b.path)), ['Work', 'Other']);
        expect(again.binderIdForTest(at('Work')), id);
        expect(listedOnDisk(), ['Work', 'Other']);
        expect(again.binderOfPage(sub), at('Work'));
        await again.open(page);
        expect(again.current!.page.node(box), isNotNull);
        expect(File('${at('Work')}$sep${assetsFolderName(sub)}$sep$file').readAsBytesSync(), bytes);
        await again.open(kept);
        expect(again.current!.page.node('keptbox'), isNotNull);
      });
    }

    test('an edit kept for a page of the binder is there after a restart, whatever its folder is called by then', () async {
      final nb = await started();
      final b = await nb.createBinder();
      final page = await nb.createPage(binderPath: b.path);
      registerCoordinator(root.path, _Refuser((w) => w.intents.any((i) => i.path.contains(page))));
      final box = nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
      await nb.flush();
      await nb.open(standalone(nb)); // kept in recovery
      await title(nb, b.path, 'Work');
      expect(folders(), ['New binder']);
      nb.dispose();
      opened.remove(nb);
      unregisterCoordinator(root.path);
      final again = await started();
      await again.checkFolders();
      await settled(again);
      expect(folders(), ['Work']);
      await again.open(page);
      expect(again.current!.page.node(box), isNotNull);
    });
  });

  group('while it runs', () {
    // The rename of a binder with [page], held at [step] until the result is let go.
    Future<({Notebook nb, String path, String page, Completer<void> go})> held(String step) async {
      final nb = await started();
      final b = await nb.createBinder();
      final page = await nb.createPage(binderPath: b.path);
      await nb.open(standalone(nb));
      final go = Completer<void>(), here = Completer<void>();
      nb.binderHook = (point, path) async {
        if (point != step || here.isCompleted) return;
        here.complete();
        await go.future;
      };
      await nb.updateBinder(b.path, title: 'Work');
      await here.future;
      return (nb: nb, path: b.path, page: page, go: go);
    }

    for (final step in ['rename-claimed', 'rename-moved']) {
      test('New page waits and lands in the renamed folder, one page for two clicks ($step)', () async {
        final h = await held(step);
        final one = h.nb.createPage(binderPath: h.path);
        final two = h.nb.createPage(binderPath: h.path);
        final sub = h.nb.createPage(parentId: h.page);
        await pumpEventQueue();
        h.go.complete();
        expect(await one, await two);
        expect(File('${at('Work')}$sep${await one}.canvas').existsSync(), isTrue);
        expect(File('${at('Work')}$sep${await sub}.canvas').existsSync(), isTrue);
        expect(folders(), ['Work']);
      });

      test('opening a page of it waits; the last page asked for is the one shown ($step)', () async {
        final h = await held(step);
        final other = standalone(h.nb);
        final slow = h.nb.open(h.page);
        await h.nb.open(other);
        h.go.complete();
        await slow;
        expect(h.nb.currentId, other);
        await settled(h.nb);
        await h.nb.open(h.page);
        expect(h.nb.currentId, h.page);
      });

      test('Remove binder waits, and the binder is gone, its folder whole ($step)', () async {
        final h = await held(step);
        final gone = h.nb.removeBinder(h.path);
        await pumpEventQueue();
        h.go.complete();
        await gone;
        await settled(h.nb);
        expect(h.nb.binders, isEmpty);
        expect(File('${at('Work')}$sep${h.page}.canvas').existsSync(), isTrue);
        await close(h.nb);
        final again = await started();
        await again.discoverBinders();
        expect(again.binders, isEmpty);
      });
    }

    // The page left for one that fails to open is in the binder whose folder that
    // leaving lets be renamed: it is shown again once the folder has moved. The page
    // asked for is gone, so it is waited for first, as a replace's gap is.
    Future<({Notebook nb, String page, String other, Completer<void> go, Future<void> failing})> leftForABadPage(String step) async {
      final nb = await started();
      final b = await nb.createBinder();
      final page = await nb.createPage(binderPath: b.path);
      final bad = await nb.createPage();
      final other = await nb.createPage();
      await nb.open(page);
      await nb.updateBinder(b.path, title: 'Work');
      await nb.flush();
      expect(folders(), ['New binder']);
      File('${root.path}${sep}pages$sep$bad.canvas').deleteSync();
      final read = Completer<void>(), go = Completer<void>(), held = Completer<void>();
      nb.syncHook = (point, path) async {
        if (point == 'open-absent-retry' && path.endsWith('$bad.canvas')) await read.future;
      };
      nb.binderHook = (point, path) async {
        if (point != step || held.isCompleted) return;
        held.complete();
        await go.future;
      };
      final failing = nb.open(bad);
      failing.ignore();
      await held.future;
      File('${root.path}${sep}pages$sep$bad.canvas').writeAsStringSync('not a page');
      read.complete();
      await realIoPause(500); // the open has failed; the rename has not ended
      return (nb: nb, page: page, other: other, go: go, failing: failing);
    }

    for (final step in ['rename-claimed', 'rename-moved']) {
      test('a page that fails to open while the folder of the page left moves: that page is shown after the move ($step)', () async {
        final h = await leftForABadPage(step);
        h.go.complete();
        await expectLater(h.failing, throwsA(isA<NotebookException>()));
        await settled(h.nb);
        expect(h.nb.currentId, h.page);
        expect(folders(), ['Work']);
      });
    }

    test('a page asked for while that waits for the move stays', () async {
      final h = await leftForABadPage('rename-moved');
      await h.nb.open(h.other);
      h.go.complete();
      await expectLater(h.failing, throwsA(isA<NotebookException>()));
      await settled(h.nb);
      expect(h.nb.currentId, h.other);
    });

    // An open of a page of a binder whose rename began once the page left was
    // closed: it waits after that. [from] is the page left.
    Future<({Notebook nb, String from, String page, String other, Completer<void> go, Future<void> opening})>
        waitingAfterTheClose() async {
      final nb = await started();
      final b = await nb.createBinder();
      final page = await nb.createPage(binderPath: b.path);
      final other = await nb.createPage();
      final from = await nb.createPage();
      await nb.flush();
      final go = Completer<void>(), held = Completer<void>();
      nb.binderHook = (point, path) async {
        if (point != 'rename-claimed' || held.isCompleted) return;
        held.complete();
        await go.future;
      };
      nb.syncHook = (point, path) async {
        if (point != 'open-closed' || path != page) return;
        nb.syncHook = null;
        await nb.updateBinder(b.path, title: 'Work');
        await held.future;
      };
      final opening = nb.open(page);
      opening.ignore();
      await held.future;
      await pumpEventQueue();
      expect(nb.current, isNull);
      return (nb: nb, from: from, page: page, other: other, go: go, opening: opening);
    }

    test('an open that waits after the page left was closed gives way to a newer one', () async {
      final h = await waitingAfterTheClose();
      await h.nb.open(h.other);
      h.go.complete();
      await h.opening;
      await settled(h.nb);
      expect(h.nb.currentId, h.other);
    });

    test('an open that fails after it waited goes back to the page left', () async {
      final h = await waitingAfterTheClose();
      File('${at('New binder')}$sep${h.page}.canvas').writeAsStringSync('not a page');
      h.go.complete();
      await expectLater(h.opening, throwsA(isA<NotebookException>()));
      expect(h.nb.currentId, h.from);
    });

    test('a page shown in place of one that failed does not end the wait of an open that was asked for', () async {
      final h = await held('rename-claimed');
      final first = h.nb.currentId!;
      final bad = await h.nb.createPage();
      await h.nb.createPage();
      await h.nb.open(first);
      File('${root.path}${sep}pages$sep$bad.canvas').writeAsStringSync('not a page');
      // Not there to go back to: another page is shown in its place.
      File('${root.path}${sep}pages$sep$first.canvas').deleteSync();
      final failing = h.nb.open(bad);
      failing.ignore();
      final asked = h.nb.open(h.page);
      await expectLater(failing, throwsA(isA<NotebookException>()));
      expect(h.nb.currentId, isNotNull);
      h.go.complete();
      await asked;
      expect(h.nb.currentId, h.page);
    });

    // A link, a map or plan pin and a collection's page cell all open through the host.
    for (final kind in ['page', 'box']) {
      test('a link to a $kind of it, followed while it moves, waits and does not call it gone', () async {
        final nb = await started();
        final b = await nb.createBinder();
        final page = await nb.createPage(binderPath: b.path);
        final box = nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
        await nb.open(standalone(nb));
        final go = Completer<void>(), held = Completer<void>();
        nb.binderHook = (point, path) async {
          if (point != 'rename-moved' || held.isCompleted) return;
          held.complete();
          await go.future;
        };
        await nb.updateBinder(b.path, title: 'Work');
        await held.future;
        final host = NotebookLinkHost(nb, reveals: ValueNotifier(null));
        final followed = host.open(kind == 'page' ? NotedLink(NotedLinkKind.page, page) : NotedLink(NotedLinkKind.box, box));
        await pumpEventQueue();
        go.complete();
        expect(await followed, NotedLinkResult.opened);
        expect(nb.currentId, page);
      });
    }

    test('typed on the cover: a change sent for the old path, before and after the move, lands in the binder', () async {
      final h = await held('rename-moved');
      final id = h.nb.binderIdForTest(at('Work'));
      final during = h.nb.updateBinder(h.path, description: 'during', shownId: id);
      await pumpEventQueue();
      h.go.complete();
      await during;
      await settled(h.nb);
      await h.nb.updateBinder(h.path, owner: 'after', shownId: id);
      await h.nb.flush();
      final b = Binder.parse(File('${at('Work')}$sep$binderFileName').readAsStringSync());
      expect((b.title, b.description, b.owner), ('Work', 'during', 'after'));
      expect(folders(), ['Work']);
      // Another binder at the old path is not given it.
      final other = await h.nb.createBinder();
      expect(last(other.path), 'New binder 2', reason: 'the name is not used again in this session');
    });

    test('a save queued behind the move does not make the old folder again', () async {
      final nb = await started();
      final b = await nb.createBinder();
      final page = await nb.createPage(binderPath: b.path);
      await nb.open(standalone(nb));
      final free = Completer<void>(), inside = Completer<void>();
      nb.binderHook = (point, path) async {
        if (point != 'rename-claimed') return;
        // The folder's turn is taken, the move waits behind it, and a rename of the
        // page waits behind the move.
        unawaited(nb.lockRunForTest(b.path, () async {
          inside.complete();
          await free.future;
        }));
        await inside.future;
      };
      await nb.updateBinder(b.path, title: 'Work');
      await inside.future;
      nb.binderHook = null;
      await pumpEventQueue();
      final late = nb.lockRunForTest(b.path, () async => File('${b.path}$sep$page.canvas').createSync(recursive: true));
      final refused = expectLater(late, throwsA(isA<Object>()));
      free.complete();
      await refused;
      await settled(nb);
      expect(folders(), ['Work']);
    });

    test('a look for binders that began before the move adds nothing and is done again', () async {
      final nb = await started();
      final b = await nb.createBinder();
      final inPass = Completer<void>(), go = Completer<void>();
      nb.binderHook = (point, path) async {
        if (point != 'candidate-read' || inPass.isCompleted) return;
        inPass.complete();
        await go.future;
      };
      // A neighbour that isn't listed gives the pass something to read.
      final d = Directory(at('Neighbour'))..createSync();
      File('${d.path}$sep$binderFileName').writeAsStringSync(Binder.create(id: 'aaaaaaaaaaaaaaaa', title: 'Neighbour', color: 'blue').write());
      final pass = nb.discoverBinders();
      await inPass.future;
      await title(nb, b.path, 'Work');
      expect(folders(), ['Neighbour', 'Work']);
      go.complete();
      await pass;
      await nb.discoveryIdle;
      expect(nb.binders.map((b) => last(b.path)), unorderedEquals(['Work', 'Neighbour']));
      expect(nb.binderAlsoIn(at('Work')), isEmpty);
      expect(nb.binderMovedTo(at('Work')), isEmpty);
    });

    test('renamed twice during one look for binders: the name in between is never shown as a second place', () async {
      final nb = await started();
      final b = await nb.createBinder();
      // Read after it, by its name.
      final zoo = Directory(at('Zoo'))..createSync();
      File('${zoo.path}$sep$binderFileName').writeAsStringSync(Binder.create(id: 'aaaaaaaaaaaaaaaa', title: 'Zoo', color: 'blue').write());
      final listing = Completer<void>(), list = Completer<void>(), reading = Completer<void>(), read = Completer<void>();
      nb.binderHook = (point, path) async {
        if (point == 'root-list' && !listing.isCompleted) {
          listing.complete();
          await list.future;
        }
        // The pass's read: a rename looks at the folders beside it too.
        if (point == 'candidate-read' && path.contains('Zoo') && list.isCompleted && !reading.isCompleted) {
          reading.complete();
          await read.future;
        }
      };
      final noted = <String>{};
      void look() {
        for (final b in nb.binders) {
          noted.addAll([...nb.binderAlsoIn(b.path), ...nb.binderMovedTo(b.path)]);
        }
      }

      nb.addListener(look);
      final pass = nb.discoverBinders();
      await listing.future; // the pass took the binders listed now
      expect(await nb.updateBinder(b.path, title: 'Work'), isTrue);
      await nb.renameBinderFolderToTitle(b.path);
      File('${zoo.path}$sep$binderFileName').setLastModifiedSync(DateTime(2020)); // read again
      list.complete();
      await reading.future; // it has read the folder under its second name
      expect(await nb.updateBinder(at('Work'), title: 'Plans'), isTrue);
      await nb.renameBinderFolderToTitle(at('Work'));
      read.complete();
      await pass;
      look();
      await nb.discoveryIdle;
      look();
      expect(folders(), ['Plans', 'Zoo']);
      expect(noted, isEmpty);
    });

    test('a menu that was open while the folder got its name: New page, Save as template and Remove find the binder', () async {
      final nb = await started();
      final b = await nb.createBinder();
      final page = await nb.createPage(binderPath: b.path);
      await nb.open(standalone(nb));
      final old = b.path;
      expect(await title(nb, old, 'Work'), 'Work');
      final made = await nb.createPage(binderPath: old);
      expect(nb.binderOfPage(made), at('Work'));
      await nb.open(standalone(nb));
      expect((await nb.saveBinderAsTemplate(old, name: 'T')).pages.map((p) => p.id), hasLength(2));
      expect(nb.binderKeyOf(old), nb.binderIdForTest(at('Work')), reason: 'Binder settings');
      expect(await nb.prepareStewardSettings(old), isNotNull);
      // Another binder takes the old name: what the menu was opened for is still the first.
      final other = await nb.createBinder();
      final taken = Directory(old);
      if (!taken.existsSync()) Directory(other.path).renameSync(old);
      await nb.checkFolders();
      expect(nb.binders.map((x) => x.path), unorderedEquals([at('Work'), old]));
      expect(nb.binderNow(b).path, at('Work'));
      await nb.removeBinder(nb.binderNow(b).path);
      expect(nb.binders.map((x) => x.path), [old]);
      expect(() => nb.binderNow(b), throwsA(isA<NotebookException>()));
      expect(File('${at('Work')}$sep$page.canvas').existsSync(), isTrue);
    });

    test('with the folders watched: renamed once, and a change from outside is seen in the new folder', () async {
      final nb = await started(watch: true);
      final b = await nb.createBinder();
      final page = await nb.createPage(binderPath: b.path);
      await nb.open(standalone(nb));
      expect(await title(nb, b.path, 'Work'), 'Work');
      final f = File('${at('Work')}$sep$page.canvas');
      final p = readPage(f.readAsStringSync());
      f.writeAsStringSync(writePage(p.withMeta(p.meta.withTitle('From outside'))));
      await realIoUntil(() => nb.pageTitleOf(page) == 'From outside', 'the watcher');
      expect(folders(), ['Work']);
      expect(nb.binders.single.available, isTrue);
    });
  });

  group('refused by the system', () {
    test('the name stays, no look tries again by itself; opening the binder and the next start do', () async {
      final nb = await started();
      final b = await nb.createBinder();
      final page = await nb.createPage(binderPath: b.path);
      await nb.open(standalone(nb));
      var asked = 0;
      registerCoordinator(
        root.path,
        _Refuser((w) {
          final move = w.intents.any((i) => i.kind == CoordinationKind.move && i.path == b.path);
          if (move) asked++;
          return move;
        }),
      );
      expect(await title(nb, b.path, 'Work'), 'New binder');
      expect(asked, 1);
      expect(nb.binders.single.available, isTrue);
      expect(nb.claimsForTest, 0);
      for (var i = 0; i < 3; i++) {
        await nb.checkFolders();
        await settled(nb);
      }
      expect(asked, 1);
      await nb.open(page);
      final box = nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
      await nb.flush();
      expect(File('${b.path}$sep$page.canvas').readAsStringSync(), contains(box));
      expect(asked, 1);
      await nb.open(standalone(nb));
      await settled(nb);
      expect(asked, 2, reason: 'a page of it was left');
      unregisterCoordinator(root.path);
      await close(nb);
      final again = await started();
      await settled(again);
      expect(folders(), ['Work']);
    });

    test('a folder that takes the name just before the move: the next number', () async {
      final nb = await started();
      final b = await nb.createBinder();
      nb.binderHook = (point, path) async {
        if (point == 'rename-claimed' && last(path) == 'Work') Directory(path).createSync();
      };
      expect(await title(nb, b.path, 'Work'), 'Work 2');
      expect(Directory(at('Work')).listSync(), isEmpty);
    });

    test('no answer for the move, and another folder at the name since: it says so, and the binder is found by its id', () async {
      final nb = await started();
      Directory(at('Mine')).createSync(recursive: true);
      File('${at('Mine')}$sep$binderFileName').writeAsStringSync(Binder.create(id: 'aaaaaaaaaaaaaaaa', title: 'Nought', color: 'blue').write());
      await nb.addBinder(at('Mine'));
      final page = await nb.createPage(binderPath: at('Mine'));
      await nb.open(standalone(nb));
      expect(await title(nb, at('Mine'), 'Work'), 'Mine');
      addTearDown(() => debugMoveAnswer = null);
      debugMoveAnswer = (code, from, to) {
        if (last(to) != 'Work') return code;
        Directory(to).renameSync(at('Elsewhere'));
        Directory(to).createSync();
        return 5;
      };
      await expectLater(
        nb.renameBinderFolderToTitle(at('Mine')),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('may have been renamed'))),
      );
      debugMoveAnswer = null;
      await nb.checkFolders();
      await settled(nb);
      expect(last(pathOf(nb, 'Work')), 'Elsewhere');
      expect(nb.binderOfPage(page), at('Elsewhere'));
      expect(folders(), ['Elsewhere', 'Work']);
      expect(Directory(at('Work')).listSync(), isEmpty);
    });

    test('every name for the title is taken: the reason says what to do', () async {
      final nb = await started();
      final b = await nb.createBinder();
      nb.folderSeams.list = (d) => Stream.fromIterable([
        for (var n = 1; n <= 999; n++) Directory('${d.path}$sep${n == 1 ? 'Work' : 'Work $n'}'),
      ]);
      expect(await title(nb, b.path, 'Work'), 'New binder');
      await expectLater(
        nb.renameBinderFolderToTitle(b.path),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', 'Every name for it is taken. Change the title, then try again.')),
      );
    });

    test('an edit that recovery keeps for the new name while it is taken: not moved there', () async {
      final nb = await started();
      final b = await nb.createBinder();
      final stray = NotedPage.create(PageMeta.create(id: 'eeeeeeeeeeeeeeee', title: 'Waits', order: 0));
      var once = true;
      nb.binderHook = (point, path) async {
        if (point != 'rename-claimed' || !once) return;
        once = false;
        await nb.recoveryStoreForTest!.write(folder: at('Work'), page: stray, baseText: null, time: DateTime.now());
      };
      await title(nb, b.path, 'Work');
      expect(folders(), ['New binder']);
      await nb.checkFolders();
      await settled(nb);
      expect(folders(), ['Work 2']);
      await nb.recoverNowForTest();
      expect(File('${at('Work 2')}${sep}eeeeeeeeeeeeeeee.canvas').existsSync(), isFalse);
    });
  });

  group('the command', () {
    test('it renames a folder with any name; A to B to A ends at A', () async {
      final nb = await started();
      final b = await nb.createBinder();
      final page = await nb.createPage(binderPath: b.path);
      await nb.open(standalone(nb));
      expect(await title(nb, b.path, 'Work'), 'Work');
      // Titles from another device, which the folder doesn't follow by itself.
      Future<void> titledElsewhere(String folder, String title) async {
        final file = File('$folder$sep$binderFileName');
        file.writeAsStringSync(Binder.parse(file.readAsStringSync()).withTitle(title).write());
        await nb.checkBinderFile(file.path);
        await nb.flush();
        expect(nb.binders.single.title, title);
        expect(nb.binders.single.path, folder);
      }

      await titledElsewhere(at('Work'), 'Travel');
      expect(nb.binderFolderRenameReason(at('Work')), isNull);
      await nb.renameBinderFolderToTitle(at('Work'));
      expect(folders(), ['Travel']);
      await titledElsewhere(at('Travel'), 'Work');
      await nb.renameBinderFolderToTitle(at('Travel'));
      expect(folders(), ['Work'], reason: 'its own old name is free for it');
      await nb.open(page);
      final box = nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
      await nb.flush();
      expect(File('${at('Work')}$sep$page.canvas').readAsStringSync(), contains(box));
      expect(nb.binderFolderRenameReason(at('Work'))?.text, contains("has the binder's title"));
    });

    test('with a page of the binder open: its edits are saved, the cover is shown', () async {
      final nb = await started();
      final b = await nb.addBinder((Directory('${root.path}${sep}Shelf${sep}Mine')..createSync(recursive: true)).path);
      final page = await nb.createPage(binderPath: b.path);
      await nb.updateBinder(b.path, title: 'Work');
      final box = nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
      await nb.renameBinderFolderToTitle(b.path);
      final to = '${root.path}${sep}Shelf${sep}Work';
      expect(nb.binders.single.path, to);
      expect(nb.coverPath, to);
      expect(nb.currentId, isNull);
      expect(File('$to$sep$page.canvas').readAsStringSync(), contains(box));
      expect(Directory(b.path).existsSync(), isFalse);
    });

    test('with edits that can\'t be saved or kept: the page stays open and the folder keeps its name', () async {
      final nb = await started();
      final b = await nb.addBinder((Directory('${root.path}${sep}Shelf${sep}Mine')..createSync(recursive: true)).path);
      final page = await nb.createPage(binderPath: b.path);
      await nb.updateBinder(b.path, title: 'Work');
      registerCoordinator(root.path, _Refuser((w) => w.intents.any((i) => i.path.contains(page))));
      final box = nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
      await expectLater(
        nb.renameBinderFolderToTitle(b.path),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', anyOf(contains('unsaved changes'), contains('kept edits')))),
      );
      expect(nb.binders.single.path, b.path);
      unregisterCoordinator(root.path);
      await nb.recoverNowForTest();
      await nb.open(page);
      expect(nb.current!.page.node(box), isNotNull);
    });
  });

  group('a setting chosen while the folder moves', () {
    // Holds the app's own rename, or the finding of a folder renamed elsewhere,
    // once the list has moved and before the binder is read again.
    Future<({Completer<void> go, Future<void>? look})> unlisted(Notebook nb, String path, String how) async {
      final go = Completer<void>(), held = Completer<void>();
      nb.binderHook = (point, _) async {
        if (held.isCompleted || point != (how == 'own' ? 'rename-moved' : 'parsed')) return;
        held.complete();
        await go.future;
      };
      Future<void>? look;
      if (how == 'own') {
        await nb.updateBinder(path, title: 'Work');
      } else {
        Directory(path).renameSync(at('Elsewhere'));
        look = nb.checkFolders();
      }
      await held.future;
      return (go: go, look: look);
    }

    Future<({Notebook nb, String path, String page, String type})> closed() async {
      final nb = await started();
      final b = await nb.createBinder();
      final page = await nb.createPage(binderPath: b.path);
      await nb.setAiAccess(page, AiAccess.open);
      await nb.open(standalone(nb));
      await nb.flush();
      return (nb: nb, path: b.path, page: page, type: nb.switchableBoxTypes.first);
    }

    // Each setter and whether the value it set is in the files afterwards.
    final settings = <String, ({Future<void> Function(Notebook, String page, String binder, String type) set, bool Function(NotedPage, Binder, String type) saved})>{
      'page AI access': (set: (nb, p, b, t) => nb.setAiAccess(p, AiAccess.guarded), saved: (p, b, t) => p.meta.aiAccess == AiAccess.guarded),
      'page box type': (set: (nb, p, b, t) => nb.setBoxType(p, t, false), saved: (p, b, t) => p.meta.boxTypeChoice(t) == false),
      'page attachment storage': (
        set: (nb, p, b, t) => nb.setAttachmentStorage(p, AttachmentStorage.embedded),
        saved: (p, b, t) => p.meta.attachmentStorage == AttachmentStorage.embedded,
      ),
      'page background': (
        set: (nb, p, b, t) => nb.setBackground(p, PageBackground.graph),
        saved: (p, b, t) => p.meta.background == PageBackground.graph,
      ),
      'page layout': (set: (nb, p, b, t) => nb.setManagedLayout(p, true), saved: (p, b, t) => p.meta.isManaged),
      'page title': (set: (nb, p, b, t) => nb.rename(p, 'Kept'), saved: (p, b, t) => p.meta.title == 'Kept'),
      'binder AI access': (set: (nb, p, b, t) => nb.setBinderAiAccess(b, AiAccess.guarded), saved: (p, b, t) => b.aiAccess == AiAccess.guarded),
      'binder box type': (set: (nb, p, b, t) => nb.setBinderBoxType(b, t, false), saved: (p, b, t) => b.boxTypeChoice(t) == false),
      'binder attachment storage': (
        set: (nb, p, b, t) => nb.setBinderAttachmentStorage(b, AttachmentStorage.embedded),
        saved: (p, b, t) => b.attachmentStorage == AttachmentStorage.embedded,
      ),
    };

    Future<void> check(Notebook nb, String page, String type, String what) async {
      await settled(nb);
      final now = nb.binders.single;
      final saved = readPage(File('${now.path}$sep$page.canvas').readAsStringSync());
      final binder = Binder.parse(File('${now.path}$sep$binderFileName').readAsStringSync());
      expect(settings[what]!.saved(saved, binder, type), isTrue, reason: '$what vanished');
    }

    for (final how in ['own', 'found']) {
      for (final what in settings.keys) {
        test('$what is saved where the binder is then ($how)', () async {
          final w = await closed();
          final h = await unlisted(w.nb, w.path, how);
          // What an open dialog passes: the page id, the binder's folder as listed now.
          final done = settings[what]!.set(w.nb, w.page, w.nb.binders.single.path, w.type);
          done.ignore();
          await pumpEventQueue();
          h.go.complete();
          await h.look;
          await done;
          await check(w.nb, w.page, w.type, what);
        });
      }
    }

    for (final what in ['page AI access', 'binder AI access']) {
      test('$what is refused with a message when the binder is gone after the move', () async {
        final w = await closed();
        final h = await unlisted(w.nb, w.path, 'own');
        final done = settings[what]!.set(w.nb, w.page, w.nb.binders.single.path, w.type);
        done.ignore();
        File('${at('Work')}$sep$binderFileName').deleteSync();
        h.go.complete();
        await expectLater(done, throwsA(isA<NotebookException>()));
      });
    }

    for (final what in ['binder AI access', 'binder box type', 'binder attachment storage']) {
      test('$what chosen right after the folder moved, before the list did, is saved', () async {
        final w = await closed();
        final coordinator = _AfterMove(w.path);
        registerCoordinator(root.resolveSymbolicLinksSync(), coordinator);
        addTearDown(() => unregisterCoordinator(root.resolveSymbolicLinksSync()));
        await w.nb.updateBinder(w.path, title: 'Work');
        await coordinator.moved.future;
        final done = settings[what]!.set(w.nb, w.page, w.path, w.type);
        done.ignore();
        coordinator.go.complete();
        await done;
        await check(w.nb, w.page, w.type, what);
      });
    }

    String titleOn(String file) => readPage(File(file).readAsStringSync()).meta.title;

    test('a title on a page outside the moving binder is applied at once, and is on disk when exit is allowed', () async {
      final w = await closed();
      final other = standalone(w.nb);
      final h = await unlisted(w.nb, w.path, 'own');
      final done = w.nb.rename(other, 'Typed title')..ignore();
      expect(w.nb.current!.page.meta.title, 'Typed title', reason: 'before anything is awaited');
      await pumpEventQueue();
      expect(await w.nb.prepareToExit(limit: const Duration(seconds: 2)), isTrue);
      final onDisk = titleOn('${root.path}${sep}pages$sep$other.canvas');
      h.go.complete();
      await done;
      expect(onDisk, 'Typed title');
    });

    test('exit and flush wait for a setting that waits for its own binder to move', () async {
      final w = await closed();
      final h = await unlisted(w.nb, w.path, 'own');
      final done = w.nb.setAiAccess(w.page, AiAccess.guarded)..ignore();
      expect(w.nb.inFlightForTest, contains('waiting for a folder move'));
      var flushed = false, exited = false;
      final flush = w.nb.flush().whenComplete(() => flushed = true);
      final exit = w.nb.prepareToExit(limit: const Duration(seconds: 20)).whenComplete(() => exited = true);
      await pumpEventQueue(times: 200); // neither is done while the folder has not moved
      expect((flushed, exited), (false, false));
      h.go.complete();
      expect(await exit, isTrue);
      expect(readPage(File('${at('Work')}$sep${w.page}.canvas').readAsStringSync()).meta.aiAccess, AiAccess.guarded);
      await done;
      await flush;
    });

    test('a move that outlasts exit\'s limit: the user is asked about the setting, and Cancel keeps it', () async {
      final w = await closed();
      final asked = <(UserQuestion, String)>[];
      w.nb.questioner = (q, title) async {
        asked.add((q, title));
        return false;
      };
      final h = await unlisted(w.nb, w.path, 'own');
      final done = w.nb.rename(w.page, 'Late title')..ignore();
      expect(await w.nb.prepareToExit(limit: const Duration(milliseconds: 200)), isFalse);
      expect(asked.map((a) => a.$1), [UserQuestion.leaveAndLoseSettings]);
      h.go.complete();
      await done;
      await settled(w.nb);
      expect(titleOn('${at('Work')}$sep${w.page}.canvas'), 'Late title');
    });

    test('Cancel at a question after the open page was saved leaves that page editable', () async {
      final w = await closed();
      w.nb.questioner = (_, _) async => false;
      final h = await unlisted(w.nb, w.path, 'own');
      final done = w.nb.rename(w.page, 'Late title')..ignore();
      w.nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      expect(await w.nb.prepareToExit(limit: const Duration(milliseconds: 200)), isFalse);
      expect(w.nb.current!.readOnly, isFalse);
      h.go.complete();
      await done;
      await settled(w.nb);
    });

    for (final how in ['own', 'found']) {
      test('two quick writes to a closed page while its folder moves: the last is saved ($how)', () async {
        final w = await closed();
        final h = await unlisted(w.nb, w.path, how);
        // Two is asked for as the move ends, before One, which waited, is written.
        late Future<void> two;
        final asked = w.nb.folderMoveEnd!.then((_) {
          two = w.nb.rename(w.page, 'Two');
        });
        final one = w.nb.rename(w.page, 'One')..ignore();
        h.go.complete();
        await h.look;
        await asked;
        await one;
        await two;
        await settled(w.nb);
        expect(titleOn('${w.nb.binders.single.path}$sep${w.page}.canvas'), 'Two');
      });
    }

    for (final newer in [false, true]) {
      test('a page clicked while its folder is listed again is opened${newer ? ', unless another is asked for meanwhile' : ''}', () async {
        final w = await closed();
        final other = standalone(w.nb);
        final h = await unlisted(w.nb, w.path, 'found');
        final click = w.nb.open(w.page)..ignore();
        if (newer) await w.nb.open(other);
        await pumpEventQueue();
        h.go.complete();
        await h.look;
        await click;
        expect(w.nb.currentId, newer ? other : w.page);
      });
    }

    testWidgets('the Guarded chip tapped while the folder moves is saved', (t) async {
      late ({Notebook nb, String path, String page, String type}) w;
      late Completer<void> go;
      t.view.physicalSize = const Size(1600, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.runAsync(() async {
        w = await closed();
      });
      await t.pumpWidget(MaterialApp(home: Scaffold(body: SettingsPanel.page(notebook: w.nb, pageId: w.page))));
      await t.runAsync(() async {
        go = (await unlisted(w.nb, w.path, 'own')).go;
      });
      await t.tap(find.byKey(const ValueKey('settings-ai-guarded')));
      await t.runAsync(() async {
        go.complete();
        await realIoUntil(() => !w.nb.renamingForTest, 'the rename to end');
      }); // the setting goes on in the fake zone, which settling pumps
      bool guarded() => readPage(File('${at('Work')}$sep${w.page}.canvas').readAsStringSync()).meta.aiAccess == AiAccess.guarded;
      await settleNotebooks(tester: t, notebooks: [w.nb]);
      expect(t.takeException(), isNull);
      expect(guarded(), isTrue, reason: 'the choice vanished');
      await t.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null; // checked before tearDown
    });

    test('a link followed while a folder renamed elsewhere is listed again opens the page', () async {
      final w = await closed();
      final h = await unlisted(w.nb, w.path, 'found');
      final host = NotebookLinkHost(w.nb, reveals: ValueNotifier(null));
      final followed = host.open(NotedLink(NotedLinkKind.page, w.page));
      await pumpEventQueue();
      h.go.complete();
      await h.look;
      expect(await followed, NotedLinkResult.opened);
      expect(w.nb.currentId, w.page);
    });
  });

  test('a folder another device renames is found on the watcher event, with no check', () async {
    // Away since before the start, so no watcher of its own folder can end and ask for a check.
    final before = await started();
    final path = (await before.createBinder(name: 'Work')).path;
    await close(before);
    final away = '${root.path}${sep}away';
    Directory(path).renameSync(away);
    final nb = await started(watch: true);
    await settleNotebooks(notebooks: [nb]);
    expect(nb.binders.single.missing, isTrue);
    Directory(away).renameSync(at('Theirs'));
    await realIoUntil(() => last(nb.binders.single.path) == 'Theirs' && nb.binders.single.available, 'the look');
  });

  test('a binder file that arrives after its renamed folder is found by the pass that sees it', () async {
    final nb = await started();
    final path = (await nb.createBinder(name: 'Work')).path;
    await nb.flush();
    final file = File('${at('Theirs')}$sep$binderFileName');
    final text = File('$path$sep$binderFileName').readAsStringSync();
    Directory(path).deleteSync(recursive: true);
    file.parent.createSync();
    await nb.checkFolders();
    expect(nb.binders.single.missing, isTrue);
    file.writeAsStringSync(text);
    await nb.discoverBinders();
    await settleNotebooks(notebooks: [nb]);
    expect(last(nb.binders.single.path), 'Theirs');
    expect(nb.binders.single.available, isTrue);
  });

  test('a folder the OS can not rename says so, and is not tried again by itself', () async {
    addTearDown(() => Notebook.forceCopyMoveForTest = false);
    final nb = await started();
    final b = await nb.createBinder();
    Notebook.forceCopyMoveForTest = true;
    expect(await title(nb, b.path, 'Work'), 'New binder');
    await expectLater(
      nb.renameBinderFolderToTitle(b.path),
      throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains("doesn't let Noted rename this folder"))),
    );
    Notebook.forceCopyMoveForTest = false;
    expect(await title(nb, b.path, 'Work again'), 'New binder', reason: 'not by itself');
    await nb.renameBinderFolderToTitle(b.path);
    expect(last(nb.binders.single.path), 'Work again');
  });

  test('work inside a rename that asks about a page of another place does not trip the guard', () async {
    final w = await AliasWorld.boot();
    addTearDown(w.close);
    final other = w.nb.tree.roots.firstWhere((p) => w.nb.binderOfPage(p.id) == null).id;
    await w.nb.updateBinder(w.binderPath, title: 'Renamed');
    Future<void>? opening;
    w.nb.binderHook = (point, path) async {
      if (point == 'rename-moved') opening ??= w.nb.open(other);
    };
    await w.nb.renameBinderFolderToTitle(w.binderPath);
    expect(opening, isNotNull);
    await opening;
    expect(w.nb.currentId, other);
    expect(guardTripsForTest, isEmpty);
  });

  test('a steward\'s request during the rename waits for it, and is carried out in the renamed folder', () async {
    final w = await AliasWorld.boot();
    addTearDown(w.close);
    final token = await w.nb.connectBinderSteward(w.binderPath, 'Mine');
    final to = '${w.root.path}${sep}Renamed';
    Future<AiLinkResponse> ask(String op, [Map<String, Object?> args = const {}]) =>
        w.nb.handleAiLink(AiLinkSteward(code: token, session: 's', app: 'Test', stewardOp: op, args: args));
    expect((await ask('steward_info')).ok, isTrue);
    await w.nb.updateBinder(w.binderPath, title: 'Renamed');
    final go = Completer<void>(), moved = Completer<void>();
    w.nb.binderHook = (point, path) async {
      if (point != 'rename-moved' || moved.isCompleted) return;
      moved.complete();
      await go.future;
    };
    final rename = w.nb.renameBinderFolderToTitle(w.binderPath);
    await moved.future;
    var answered = false;
    final asked = ask('create_page', {'title': 'New'})..then((_) => answered = true).ignore();
    await pumpEventQueue();
    expect(answered, isFalse);
    go.complete();
    await rename;
    final r = await asked;
    expect(r.ok, isTrue, reason: '$r');
    final made = w.nb.binders.single.tree.roots.firstWhere((p) => p.title == 'New').id;
    expect(File('$to$sep$made.canvas').existsSync(), isTrue);
    expect(Directory(w.binderPath).existsSync(), isFalse);
  });

  test('a steward\'s request that is asked about while the folder is renamed is carried out where the binder is', () async {
    final w = await AliasWorld.boot();
    addTearDown(w.close);
    final token = await w.nb.connectBinderSteward(w.binderPath, 'Mine');
    final hit = (await w.nb.aiFindStewardCode(parseAiToken(token)!.id))!;
    await w.nb.updateBinder(w.binderPath, title: 'Renamed');
    await w.nb.renameBinderFolderToTitle(w.binderPath);
    expect(await w.nb.aiStewardValidity(hit), isNull);
    final r = await w.nb.aiStewardWrite('create_page', {'title': 'New'}, hit, recheck: () => null);
    expect(r.ok, isTrue, reason: '$r');
  });

  test('codes and their aliases, a binder\'s template, recovery and the MCP server\'s lookup work after the rename', () async {
    final w = await AliasWorld.boot();
    addTearDown(w.close);
    final token = await w.issueWithAlias('Mine');
    final code = parseAiToken(token)!.id;
    await w.nb.savePageAsTemplate(w.p2, name: 'T', inBinder: true);
    await w.nb.updateBinder(w.binderPath, title: 'Renamed');
    await w.nb.renameBinderFolderToTitle(w.binderPath);
    final to = '${w.root.path}${sep}Renamed';
    expect(w.nb.binders.single.path, to);
    expect((await w.nb.aiFindCode(code))?.pageId, w.p1);
    expect(await w.service.aliasCodeState(code), AiAliasCodeState.live);
    expect(w.aliasNames(), {'Mine'});
    final templates = await w.nb.listTemplates(TemplateKind.page, binderPath: to);
    expect(templates.items.map((i) => i.template.name), contains('T'));
    // An edit kept from now on is kept for the new folder, and lands there.
    await w.nb.open(w.p2);
    registerCoordinator(w.root.path, _Refuser((x) => x.intents.any((i) => i.path == '$to$sep${w.p2}.canvas')));
    final box = w.nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
    await w.nb.flush();
    await w.nb.open(w.p1);
    expect(w.nb.recoveryStoreForTest!.indexEntries.map((e) => e.folder), contains(to));
    unregisterCoordinator(w.root.path);
    await w.nb.recoverNowForTest();
    expect(File('$to$sep${w.p2}.canvas').readAsStringSync(), contains(box));
    await w.nb.flush();
    final library = await NotedLibrary.load(w.data);
    expect(library.binders.map((x) => x.path), [to]);
    expect(library.pages.map((p) => p.page.id), containsAll([w.p1, w.p2]));
    expect(library.unusableBinders, isEmpty);
    expect(Directory(w.binderPath).existsSync(), isFalse);
  });
}

typedef RecoveryEntryHandle = Future<void> Function();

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

// Holds the first move of a folder after the system has made it, before the
// caller hears of it.
class _AfterMove implements StorageCoordinator {
  _AfterMove(this.from);

  final String from;
  final Completer<void> moved = Completer<void>(), go = Completer<void>();

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) async {
    final r = await body();
    if (!moved.isCompleted && write.intents.any((i) => i.kind == CoordinationKind.move && i.path == from)) {
      moved.complete();
      await go.future;
    }
    return r;
  }
}
