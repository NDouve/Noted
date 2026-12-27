// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A test that hangs fails after 5 minutes instead of holding the run.
@Timeout(Duration(minutes: 5))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show Uint8List;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart' show RecoveryEntry, RecoveryLanded;
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugMarkDataless, debugUnmarkDataless;
import 'package:noted_mcp/noted_mcp.dart' show NotedLibrary;

import 'support/alias_world.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';

// A binder whose folder got another name outside this notebook (another device,
// or a rename of its own that was stopped after the move) is found again by id.
void main() {
  late Directory root;
  late List<Notebook> opened;
  late List<AppSettings> openedSettings;
  late _Store? store;
  final sep = Platform.pathSeparator;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_folder_follow');
    opened = [];
    openedSettings = [];
    store = null;
  });

  tearDown(() async {
    unregisterCoordinator(root.path);
    Notebook.forceCopyMoveForTest = false;
    Notebook.placeholderMarksForTest = {};
    Notebook.syncRootOfForTest = null;
    for (final nb in [...opened]) {
      nb.binderHook = null;
      await nb.discoveryIdle;
      await nb.flush();
      nb.dispose();
    }
    for (final s in openedSettings) {
      s.dispose();
    }
    await deleteTestFolder(root);
  });

  String standalone(Notebook nb) => nb.tree.roots.firstWhere((p) => nb.binderOfPage(p.id) == null).id;
  File binders() => File('${root.path}${sep}app${sep}binders.json');
  String last(String p) => p.split(RegExp(r'[\\/]')).last;
  Map<String, Object?> saved() => jsonDecode(binders().readAsStringSync()) as Map<String, Object?>;
  List<String> listedOnDisk() => [for (final p in saved()['binders'] as List) last(p as String)];
  String at(String name) => '${root.path}${sep}Shelf$sep$name';
  void renameOnDisk(String from, String to) => Directory(at(from)).renameSync(at(to));

  Notebook make() {
    final s = AppSettings(File('${root.path}${sep}app${sep}settings.json'));
    openedSettings.add(s);
    final nb = Notebook(
      PageStore(Directory('${root.path}${sep}pages')),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: binders(),
      settings: s,
      folderCheckInterval: Duration.zero,
      storeFactory: (dir) => store = _Store(dir),
    );
    opened.add(nb);
    return nb;
  }

  Future<void> close(Notebook nb) async {
    await nb.flush();
    nb.dispose();
    opened.remove(nb);
  }

  // A binder "Old" with a page [page] and its subpage [sub], between two others.
  Future<({Notebook nb, String page, String sub, String id})> started() async {
    final nb = make();
    await nb.load();
    late String page, sub, id;
    for (final name in ['First', 'Old', 'Third']) {
      final b = await nb.addBinder((Directory(at(name))..createSync(recursive: true)).path);
      if (name != 'Old') continue;
      page = await nb.createPage(binderPath: b.path);
      sub = await nb.createPage(parentId: page);
      id = b.binder!.id;
    }
    await nb.open(standalone(nb));
    await nb.flush();
    return (nb: nb, page: page, sub: sub, id: id);
  }

  BinderSection byId(Notebook nb, String id) => nb.binders.singleWhere((b) => nb.binderIdForTest(b.path) == id);

  // Another folder on the shelf whose binder file says it is binder [id].
  Directory twin(String name, String id) {
    final d = Directory(at(name))..createSync();
    File('${d.path}$sep$binderFileName').writeAsStringSync(Binder.create(id: id, title: name, color: 'blue').write());
    return d;
  }

  test('a renamed folder looked for while a new binder is being named is looked for again after it', () async {
    final t = await started();
    final go = Completer<void>();
    final naming = t.nb.inNamingTurn(() => go.future);
    renameOnDisk('Old', 'New');
    await t.nb.checkFolders();
    expect(byId(t.nb, t.id).missing, isTrue);
    go.complete();
    await naming;
    await realIoUntil(() => last(byId(t.nb, t.id).path) == 'New' && byId(t.nb, t.id).available, 'the look after the naming');
  });

  group('a binder that stays missing', () {
    late Notebook nb;
    late String id;
    late DateTime clock;
    var looks = 0;

    // Its folder is away, and the first look for it has been.
    setUp(() async {
      final t = await started();
      (nb, id) = (t.nb, t.id);
      clock = DateTime(2030);
      nb.now = () => clock;
      Directory(at('Old')).renameSync('${root.path}${sep}gone');
      looks = 0;
      nb.folderSeams.list = (d) {
        looks++;
        return d.list(followLinks: false);
      };
      await nb.folderTickForTest();
      expect((looks, byId(nb, id).missing), (1, true));
    });

    // Ticks of 3 s for [seconds].
    Future<int> ticks(int seconds) async {
      final before = looks;
      for (var i = 0; i < seconds; i += 3) {
        clock = clock.add(const Duration(seconds: 3));
        await nb.folderTickForTest();
      }
      return looks - before;
    }

    test('is looked for ever less often, up to once a minute', () async {
      expect(await ticks(66), 3, reason: 'after 6, 12 and 24 s; the next is after 48');
      expect(await ticks(600), inInclusiveRange(9, 10));
    });

    test('is looked for at once when its shelf changed, on a check by hand and on resume', () async {
      await ticks(60);
      expect(await ticks(3), 0);
      Directory('${root.path}${sep}gone').renameSync(at('New'));
      expect(await ticks(3), 1);
      expect((last(byId(nb, id).path), byId(nb, id).missing), ('New', false));

      renameOnDisk('New', 'gone');
      Directory(at('gone')).renameSync('${root.path}${sep}gone');
      await ticks(60);
      final before = looks;
      await nb.checkFolders();
      expect(looks, before + 1);
      nb.lookForMissingBinders();
      await realIoUntil(() => looks == before + 2, 'the look on resume');
    });

    test('is looked for at the next tick when the binder file that could not be read can be', () async {
      var busy = true;
      nb.binderHook = (point, path) async {
        if (busy && point == 'candidate-read' && path.contains('New')) throw const FileSystemException('in use');
      };
      Directory('${root.path}${sep}gone').renameSync(at('New'));
      expect(await ticks(3), 1);
      expect(await ticks(9), 1, reason: 'then not for 12 s');
      expect(byId(nb, id).missing, isTrue);
      busy = false;
      expect(await ticks(3), 1);
      expect(last(byId(nb, id).path), 'New');
    });

    test('is looked for less often too while recovery can\'t be read', () async {
      final newer = File('${root.path}${sep}app${sep}recovery${sep}eeeeeeeeeeeeeeee-0.entry')
        ..createSync(recursive: true)
        ..writeAsStringSync('{"format": 3}');
      Directory('${root.path}${sep}gone').renameSync(at('New'));
      expect(await ticks(3), 1);
      expect(await ticks(9), 1, reason: 'then not for 12 s');
      expect(byId(nb, id).missing, isTrue);
      newer.deleteSync();
      await nb.checkFolders();
      expect(last(byId(nb, id).path), 'New');
    });

    test('is looked for at the next tick when the edit kept for it is gone', () async {
      final rec = nb.recoveryStoreForTest!;
      Future<void> keep(String folder) => rec.write(
        folder: folder,
        page: NotedPage.create(PageMeta.create(id: 'eeeeeeeeeeeeeeee', title: 'Kept', order: 0)),
        baseText: null,
        time: DateTime.now(),
      );
      await keep(at('New'));
      Directory('${root.path}${sep}gone').renameSync(at('New'));
      expect(await ticks(3), 1);
      expect(await ticks(9), 1, reason: 'then not for 12 s');
      expect(byId(nb, id).missing, isTrue);
      for (final e in (await rec.list()).entries) {
        await rec.transaction((tx) => tx.delete(e));
      }
      expect(await ticks(3), 1);
      expect(last(byId(nb, id).path), 'New');
    });
  });

  // A title typed while the page's folder is away belongs to that page of that binder.
  group('a title kept for a page whose folder is away', () {
    Future<({Notebook nb, String page, String sub, String id})> kept() async {
      final t = await started();
      renameOnDisk('Old', 'gone');
      Directory(at('gone')).renameSync('${root.path}${sep}gone');
      await t.nb.checkFolders();
      expect(t.nb.holdTitle(t.page, 'Typed', t.nb.pageTitleOf(t.page)!), isTrue);
      expect(t.nb.heldTitleOf(t.page), 'Typed');
      return t;
    }

    String? titleIn(String folder, String page) => readPage(File('$folder$sep$page.canvas').readAsStringSync()).meta.title;

    test('it is given to it when the folder is back, and goes with the binder when that is removed', () async {
      final t = await kept();
      Directory('${root.path}${sep}gone').renameSync(at('Old'));
      await t.nb.checkFolders();
      await realIoUntil(() => t.nb.pageTitleOf(t.page) == 'Typed', 'the title');
      Directory(at('Old')).renameSync('${root.path}${sep}gone');
      await t.nb.checkFolders();
      expect(t.nb.holdTitle(t.page, 'Again', 'Typed'), isTrue);
      await t.nb.removeBinder(at('Old'));
      Directory('${root.path}${sep}gone').renameSync(at('Copy'));
      await t.nb.addBinder(at('Copy'));
      expect(t.nb.heldTitleOf(t.page), isNull);
      await t.nb.checkFolders();
      // no-fixed-wait: nothing may give the title in this time either
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await t.nb.flush();
      expect(titleIn(at('Copy'), t.page), 'Typed');
    });

    test('another binder that holds a page of the same id does not get it', () async {
      final t = await kept();
      final other = Directory(at('Other'))..createSync();
      for (final f in Directory('${root.path}${sep}gone').listSync().whereType<File>()) {
        f.copySync('${other.path}$sep${last(f.path)}');
      }
      File('${other.path}$sep$binderFileName').writeAsStringSync(Binder.create(id: 'cccccccccccccccc', title: 'Other', color: 'red').write());
      final was = titleIn(other.path, t.page);
      await t.nb.removeBinder(at('Old'));
      await t.nb.addBinder(other.path);
      await t.nb.checkFolders();
      // no-fixed-wait: nothing may give the title in this time either
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await t.nb.flush();
      expect(t.nb.binderOfPage(t.page), other.path);
      expect(titleIn(other.path, t.page), was);
      expect(t.nb.heldTitleOf(t.page), isNull);
    });

    for (final late in [true, false]) {
      test(late ? "it waits for a page's file that arrives after its folder" : "it stays while its page's file is there and can't be read", () async {
        final t = await kept();
        final file = File('${root.path}${sep}gone$sep${t.page}.canvas');
        final text = file.readAsStringSync();
        late ? file.deleteSync() : file.writeAsStringSync('no page');
        Directory('${root.path}${sep}gone').renameSync(at('Old'));
        await t.nb.checkFolders();
        await realIoUntil(() => byId(t.nb, t.id).available, 'the folder');
        await t.nb.checkFolders();
        expect(t.nb.binderOfPage(t.page), isNull);
        final asked = <String>[];
        t.nb.questioner = (q, title) async {
          asked.add(title);
          return false;
        };
        expect(await t.nb.prepareToExit(), isFalse);
        expect(asked, ['Typed']);
        if (!late) return;
        final arrived = File('${at('Old')}$sep${t.page}.canvas')..writeAsStringSync(text);
        await t.nb.filesChanged({arrived.path});
        await realIoUntil(() => t.nb.binderOfPage(t.page) != null, 'the page');
        await t.nb.checkFolders();
        await realIoUntil(() => t.nb.pageTitleOf(t.page) == 'Typed', 'the title');
        await t.nb.flush();
        expect(titleIn(at('Old'), t.page), 'Typed');
      });
    }

    test('it goes with the folder of pages that is removed', () async {
      final t = await started();
      final path = await t.nb.addStandaloneFolder((Directory(at('Loose'))..createSync()).path);
      final page = await t.nb.createPage(folderPath: path);
      await t.nb.flush();
      await t.nb.open(page); // stays on screen while its folder is away
      Directory(path).renameSync('${root.path}${sep}loose');
      await t.nb.checkFolders();
      expect(t.nb.holdTitle(page, 'Typed', t.nb.pageTitleOf(page) ?? ''), isTrue);
      await t.nb.removeStandaloneFolder(path);
      final asked = <String>[];
      t.nb.questioner = (q, title) async {
        asked.add(title);
        return true;
      };
      await t.nb.prepareToExit();
      expect(asked, isEmpty);
    });

    for (final renamed in [false, true]) {
      test('closing Noted gives it first when the folder is back${renamed ? ', and asks when the page was renamed meanwhile' : ''}', () async {
        final t = await kept();
        if (renamed) {
          final f = File('${root.path}${sep}gone$sep${t.page}.canvas');
          final p = readPage(f.readAsStringSync());
          f.writeAsStringSync(writePage(p.withMeta(p.meta.withTitle('Theirs'))));
        }
        Directory('${root.path}${sep}gone').renameSync(at('Old'));
        final asked = <String>[];
        t.nb.questioner = (q, title) async {
          asked.add(title);
          return true;
        };
        expect(await t.nb.prepareToExit(), isTrue);
        expect(asked, renamed ? ['Typed'] : isEmpty);
        expect(titleIn(at('Old'), t.page), renamed ? 'Theirs' : 'Typed');
      });
    }

    test('while its write hangs it stays held: closing Noted asks, a newer one typed meanwhile is given after it, and neither twice', () async {
      final t = await kept();
      final go = Completer<void>();
      var writes = 0;
      registerCoordinator(
        root.path,
        _Stalled((w) => w.intents.any((i) => i.path.contains(t.page)), () {
          writes++;
          return go.future;
        }),
      );
      Directory('${root.path}${sep}gone').renameSync(at('Old'));
      final asked = <String>[];
      t.nb.questioner = (q, title) async {
        asked.add(title);
        return false;
      };
      expect(await t.nb.prepareToExit(limit: const Duration(milliseconds: 300)), isFalse);
      expect(writes, 1);
      expect(asked, ['Typed']);
      expect(t.nb.heldTitleOf(t.page), 'Typed');
      expect(t.nb.holdTitle(t.page, 'Newer', 'Typed', awayIn: t.id), isTrue);
      final said = <String>[];
      final sub = t.nb.attachmentNotices.listen(said.add);
      go.complete();
      await realIoUntil(() => t.nb.heldTitleOf(t.page) == null, 'both titles to be given');
      await t.nb.flush();
      expect(titleIn(at('Old'), t.page), 'Newer');
      expect(said, isEmpty);
      final before = writes;
      await t.nb.checkFolders();
      await t.nb.flush();
      expect(writes, before);
      await sub.cancel();
    });

    test('closing Noted asks before it is lost', () async {
      final t = await kept();
      final asked = <(UserQuestion, String)>[];
      var answer = false;
      t.nb.questioner = (q, title) async {
        asked.add((q, title));
        return answer;
      };
      expect(await t.nb.prepareToExit(), isFalse);
      expect(asked, [(UserQuestion.leaveAndLose, 'Typed')]);
      answer = true;
      expect(await t.nb.prepareToExit(), isTrue);
    });
  });

  group('another device renames the folder', () {
    test('while Noted runs: the binder keeps its place, its pages and the open page, and the list is saved', () async {
      final t = await started();
      await t.nb.open(t.page);
      final box = t.nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
      await t.nb.flush();
      renameOnDisk('Old', 'New');
      await t.nb.checkFolders();
      expect(t.nb.binders.map((b) => last(b.path)), ['First', 'New', 'Third']);
      expect(byId(t.nb, t.id).available, isTrue);
      expect(t.nb.binderOfPage(t.sub), at('New'));
      expect(t.nb.currentId, t.page);
      expect(t.nb.current!.readOnly, isFalse);
      expect(t.nb.current!.page.node(box), isNotNull);
      expect(listedOnDisk(), ['First', 'New', 'Third']);
      expect((saved()['removedBinders'] as List?) ?? const [], isEmpty);
      // What is typed from now on is saved in the new folder; the old one stays gone.
      final next = t.nb.current!.createBoxAt(const Bounds(10, 300, 0, 0)).id;
      await t.nb.flush();
      expect(File('${at('New')}$sep${t.page}.canvas').readAsStringSync(), contains(next));
      expect(Directory(at('Old')).existsSync(), isFalse);
    });

    test('while Noted is closed: it is found after the launch, without a folder check', () async {
      final t = await started();
      await close(t.nb);
      renameOnDisk('Old', 'New');
      final again = make();
      await again.load();
      await realIoUntil(() => again.binders[1].available, 'the binder to be found');
      expect(again.binders.map((b) => last(b.path)), ['First', 'New', 'Third']);
      expect(again.binderOfPage(t.sub), at('New'));
      await again.flush();
      expect(listedOnDisk(), ['First', 'New', 'Third']);
    });

    test('and back: A to B to A ends at A, where the binder is written again', () async {
      final t = await started();
      renameOnDisk('Old', 'New');
      await t.nb.checkFolders();
      renameOnDisk('New', 'Old');
      await t.nb.checkFolders();
      expect(t.nb.binders.map((b) => last(b.path)), ['First', 'Old', 'Third']);
      final page = await t.nb.createPage(binderPath: at('Old'));
      expect(File('${at('Old')}$sep$page.canvas').existsSync(), isTrue);
      expect(Directory(at('New')).existsSync(), isFalse);
    });

    test('a conflict copy that came with the rename is merged in the new folder', () async {
      final t = await started();
      final text = File('${at('Old')}$sep${t.page}.canvas').readAsStringSync();
      final page = readPage(text);
      final box = BoxRecord.create(
        id: 'fromcopy', typeId: 'test.other', dataVersion: 1, bounds: const Bounds(300, 300, 100, 40), data: RawJson.encode({'n': 1}), snapshotText: 'copy', rev: 'r-copy',
      );
      File('${at('Old')}$sep${t.page}-DESKTOP-4QK2N8L.canvas').writeAsStringSync(writePage(NotedPage.fromParts(page.top, page.meta, [...page.nodes, box])));
      renameOnDisk('Old', 'New');
      await t.nb.checkFolders();
      await t.nb.checkFolders();
      expect(File('${at('New')}$sep${t.page}-DESKTOP-4QK2N8L.canvas').existsSync(), isFalse);
      expect(readPage(File('${at('New')}$sep${t.page}.canvas').readAsStringSync()).node('fromcopy'), isNotNull);
    });
  });

  group('waits while it can\'t be sure', () {
    // The binder stays "not found" at its old folder, and nothing is written.
    void stillAway(Notebook nb, String id, String why) {
      expect(last(byId(nb, id).path), 'Old', reason: why);
      expect(byId(nb, id).missing, isTrue, reason: why);
      expect(listedOnDisk(), ['First', 'Old', 'Third'], reason: why);
      expect(Directory(at('Old')).existsSync(), isFalse, reason: why);
    }

    test('two folders with the id: none is taken until one is left', () async {
      final t = await started();
      renameOnDisk('Old', 'New');
      final other = twin('Copy', t.id);
      await t.nb.checkFolders();
      stillAway(t.nb, t.id, 'two matches');
      other.deleteSync(recursive: true);
      await t.nb.checkFolders();
      expect(last(byId(t.nb, t.id).path), 'New');
    });

    test('a neighbour whose binder file is a stub, or not downloaded', () async {
      final t = await started();
      renameOnDisk('Old', 'New');
      final other = twin('Maybe', 'ffffffffffffffff');
      final file = '${other.path}$sep$binderFileName';
      final stub = File('${other.path}$sep.$binderFileName.icloud');
      File(file).renameSync(stub.path);
      await t.nb.checkFolders();
      stillAway(t.nb, t.id, 'a stub');
      stub.renameSync(file);
      debugMarkDataless(file);
      addTearDown(() => debugUnmarkDataless(file));
      await t.nb.checkFolders();
      stillAway(t.nb, t.id, 'not downloaded');
      debugUnmarkDataless(file);
      await t.nb.checkFolders();
      expect(last(byId(t.nb, t.id).path), 'New');
    });

    test('a neighbour that can\'t be read now', () async {
      final t = await started();
      renameOnDisk('Old', 'New');
      twin('Held', 'ffffffffffffffff');
      t.nb.binderHook = (point, path) async {
        if (point == 'candidate-read' && path.contains('Held')) throw const FileSystemException('in use');
      };
      await t.nb.checkFolders();
      stillAway(t.nb, t.id, 'one can\'t be read');
      t.nb.binderHook = null;
      await t.nb.checkFolders();
      expect(last(byId(t.nb, t.id).path), 'New');
    });

    test('more folders than Noted looks at, or a parent that can\'t be listed', () async {
      final t = await started();
      renameOnDisk('Old', 'New');
      t.nb.setDiscoveryLimitsForTest(folders: 2);
      await t.nb.checkFolders();
      stillAway(t.nb, t.id, 'cut short');
      t.nb.setDiscoveryLimitsForTest(folders: 1000);
      t.nb.folderSeams.list = (_) => throw const FileSystemException('denied');
      await t.nb.checkFolders();
      stillAway(t.nb, t.id, 'not listed');
      t.nb.folderSeams.list = null;
      await t.nb.checkFolders();
      expect(last(byId(t.nb, t.id).path), 'New');
    });

    // What an edit of [page] leaves in recovery when its folder is gone.
    Future<RecoveryEntry> keep(({Notebook nb, String page, String sub, String id}) t, String page, String title) {
      final was = File('${at('Old')}$sep$page.canvas').readAsStringSync();
      final read = readPage(was);
      return t.nb.recoveryStoreForTest!.write(
        folder: at('Old'),
        page: read.withMeta(read.meta.withTitle(title)),
        baseText: was,
        time: DateTime.now(),
      );
    }

    List<File> entries() => [
      for (final f in Directory('${root.path}${sep}app${sep}recovery').listSync().whereType<File>())
        if (f.path.endsWith('.entry')) f,
    ];
    List<String> keptFor() => [for (final f in entries()) last((jsonDecode(f.readAsStringSync()) as Map)['folder'] as String)]..sort();
    String titleNow(String page) => readPage(File('${at('New')}$sep$page.canvas').readAsStringSync()).meta.title;

    for (final how in ['the folder is back as it was', 'the folder got another name', 'the page is moved in Noted']) {
      test('two kept edits of one page keep their order and times: $how', () async {
        final t = await started();
        final id = how == 'the page is moved in Noted' ? t.sub : t.page;
        final was = File('${at('Old')}$sep$id.canvas').readAsStringSync();
        final read = readPage(was);
        final box = BoxRecord.create(
          id: 'typedthendeleted',
          typeId: 'test.other',
          dataVersion: 1,
          bounds: const Bounds(300, 300, 100, 40),
          data: RawJson.encode({'n': 1}),
          snapshotText: 'x',
          rev: 'r-x',
        );
        final added = writePage(NotedPage.fromParts(read.top, read.meta, [...read.nodes, box]));
        final rec = t.nb.recoveryStoreForTest!;
        final when = DateTime.now().subtract(const Duration(minutes: 1));
        // The newer one (the box deleted again) holds the first slot, the older one (added) another.
        final newer = await rec.write(folder: at('Old'), page: read, baseText: added, time: when.add(const Duration(seconds: 1)));
        final older = await rec.write(folder: at('Old'), page: readPage(added), baseText: was, time: when, freshSlot: true);
        await rec.list(); // the order a start lists them in
        var folder = at('Old');
        var times = [older.time, newer.time];
        if (how == 'the folder got another name') {
          folder = at('New');
          times = const [];
          t.nb.binderHook = (point, _) async {
            if (point == 'find-kept-carried') times = [for (final e in rec.entriesFor(folder, id)) e.time]..sort();
          };
          renameOnDisk('Old', 'New');
          await t.nb.checkFolders();
        } else if (id == t.sub) {
          folder = '${root.path}${sep}pages';
          expect(await t.nb.moveToLocation(id, binderPath: null), isTrue);
        }
        await t.nb.recoverNowForTest();
        await t.nb.recoverNowForTest();
        final now = readPage(File('$folder$sep$id.canvas').readAsStringSync());
        expect(now.node('typedthendeleted'), isNull, reason: 'the newer edit deleted it');
        expect(times, [older.time, newer.time], reason: 'no edit gets newer by being moved');
      });
    }

    // A copy of a page's older version, kept only because a box in it may hold a file: no edit.
    Future<RecoveryEntry> keepCopy(({Notebook nb, String page, String sub, String id}) t) async {
      final file = File('${at('Old')}$sep${t.page}.canvas');
      final page = readPage(file.readAsStringSync());
      NotedPage withBox(int n) => page.insertNode(
        BoxRecord.create(
          id: 'unknown',
          typeId: 'test.other',
          dataVersion: 1,
          bounds: const Bounds(300, 300, 100, 40),
          data: RawJson.encode({'n': n}),
          snapshotText: 'x',
          rev: 'r-$n',
        ),
      );
      file.writeAsStringSync(writePage(withBox(2)));
      final text = writePage(withBox(1));
      final copy = await t.nb.recoveryStoreForTest!.write(
        folder: at('Old'),
        page: withBox(1),
        baseText: text,
        time: DateTime.now(),
        freshSlot: true,
        landed: RecoveryLanded.settle(out: text, superseded: true),
      );
      expect(t.nb.isKeptEdit(copy), isFalse, reason: 'set-up');
      await t.nb.recoverNowForTest();
      expect(entries(), hasLength(1), reason: 'set-up: it holds what nothing else does');
      return copy;
    }

    Future<void> expectCopyIn(Notebook nb, String name, RecoveryEntry copy) async {
      await nb.flush();
      expect(keptFor(), [name]);
      final e = nb.recoveryStoreForTest!.indexEntries.single;
      expect((e.pageText, e.baseText, e.landed?.out, e.landed?.superseded, e.time), (copy.pageText, copy.baseText, copy.pageText, true, copy.time));
      expect(nb.isKeptEdit(e), isFalse);
      expect(nb.heldPagesFor(at(name)), 0);
    }

    for (final stopped in [false, true]) {
      test('a copy kept only for its files goes along with a renamed folder, as it is${stopped ? ', after a try that was stopped' : ''}', () async {
        final t = await started();
        final copy = await keepCopy(t);
        if (stopped) {
          await t.nb.recoveryStoreForTest!.write(folder: at('New'), page: copy.page, baseText: copy.baseText, time: copy.time, freshSlot: true, landed: copy.landed);
        }
        renameOnDisk('Old', 'New');
        await t.nb.checkFolders();
        expect((last(byId(t.nb, t.id).path), byId(t.nb, t.id).available), ('New', true));
        await expectCopyIn(t.nb, 'New', copy);
        await t.nb.recoverNowForTest();
        await expectCopyIn(t.nb, 'New', copy);
        // The same after a start.
        await close(t.nb);
        final again = make();
        await again.load();
        await expectCopyIn(again, 'New', copy);
      });
    }

    test('a copy kept only for its files does not stop "Rename folder to match title", and goes along', () async {
      final t = await started();
      final copy = await keepCopy(t);
      await t.nb.updateBinder(at('Old'), title: 'Fresh');
      await t.nb.renameBinderFolderToTitle(at('Old'));
      expect((last(byId(t.nb, t.id).path), byId(t.nb, t.id).available), ('Fresh', true));
      await expectCopyIn(t.nb, 'Fresh', copy);
    });

    test('an edit beside such a copy still stops that rename', () async {
      final t = await started();
      await keepCopy(t);
      await t.nb.updateBinder(at('Old'), title: 'Fresh');
      final rec = t.nb.recoveryStoreForTest!;
      await rec.write(
        folder: at('Old'),
        page: NotedPage.create(PageMeta.create(id: 'eeeeeeeeeeeeeeee', title: 'Kept', order: 0)),
        baseText: null,
        time: DateTime.now(),
      );
      await expectLater(t.nb.renameBinderFolderToTitle(at('Old')), throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('has kept edits'))));
      expect(Directory(at('Old')).existsSync(), isTrue);
    });

    test('edits kept for pages that are in the folder it is in now go with it, and land there once', () async {
      final t = await started();
      await keep(t, t.page, 'Kept');
      await keep(t, t.sub, 'Kept below');
      renameOnDisk('Old', 'New');
      List<String>? both;
      t.nb.binderHook = (point, _) async {
        if (point == 'find-kept-carried') both = keptFor();
      };
      await t.nb.checkFolders();
      expect(both, ['New', 'New', 'Old', 'Old'], reason: 'the new entry is on disk before the old one goes');
      expect(last(byId(t.nb, t.id).path), 'New');
      expect((titleNow(t.page), titleNow(t.sub)), ('Kept', 'Kept below'));
      expect(entries(), isEmpty);
    });

    test('a copy that a stopped try left for the new folder goes only while the entry it is of is there', () async {
      final t = await started();
      final e = await keep(t, t.page, 'Kept');
      final rec = t.nb.recoveryStoreForTest!;
      await rec.write(folder: at('New'), page: e.page, baseText: e.baseText, time: e.time, freshSlot: true);
      renameOnDisk('Old', 'New');
      var ran = false;
      final without = <String>[];
      rec.hook = (p) async {
        if (ran && !entries().any((f) => f.readAsStringSync().contains('Kept'))) without.add(p);
        if (p != 'delete' || ran) return;
        ran = true;
        e.file.deleteSync(); // another program
      };
      await t.nb.checkFolders();
      expect(ran, isTrue);
      expect(without, isEmpty, reason: 'a stop there would lose the edit');
    });

    test('an edit kept while the only other folder is a copy that was there before: it is not put into the copy', () async {
      final t = await started();
      twin('Copy', t.id);
      final copy = File('${at('Old')}$sep${t.page}.canvas').copySync('${at('Copy')}$sep${t.page}.canvas');
      final was = copy.readAsStringSync();
      await t.nb.discoverBinders();
      expect(t.nb.binderAlsoIn(at('Old')), hasLength(1));
      await keep(t, t.page, 'Kept');
      Directory(at('Old')).renameSync('${root.path}${sep}gone');
      for (var i = 0; i < 2; i++) {
        await t.nb.checkFolders();
        await t.nb.discoverBinders(); // which no longer sees the folder it is a copy of
        stillAway(t.nb, t.id, 'the other folder is a copy');
      }
      expect(keptFor(), ['Old']);
      expect(copy.readAsStringSync(), was);
      Directory('${root.path}${sep}gone').renameSync(at('Old'));
      await t.nb.checkFolders();
      expect(readPage(File('${at('Old')}$sep${t.page}.canvas').readAsStringSync()).meta.title, 'Kept');
      expect(entries(), isEmpty);
      expect(copy.readAsStringSync(), was);
    });

    test('an edit kept for a page that is not in the folder it is in now: the binder waits', () async {
      final t = await started();
      final gone = await keep(t, t.sub, 'New page');
      await keep(t, t.page, 'Kept');
      renameOnDisk('Old', 'New');
      final file = File('${at('New')}$sep${t.sub}.canvas');
      final text = file.readAsStringSync();
      for (final other in [null, 'not a page', File('${at('New')}$sep${t.page}.canvas').readAsStringSync()]) {
        other == null ? file.deleteSync() : file.writeAsStringSync(other);
        await t.nb.checkFolders();
        stillAway(t.nb, t.id, 'the page file: $other');
        expect(keptFor(), ['Old', 'Old']);
      }
      expect(gone.file.existsSync(), isTrue);
      file.writeAsStringSync(text);
      await t.nb.checkFolders();
      expect((titleNow(t.page), titleNow(t.sub)), ('Kept', 'New page'));
    });

    test('an edit kept for a folder in the old one, or a recovery file that is no entry: the binder waits', () async {
      final t = await started();
      final page = readPage(File('${at('Old')}$sep${t.page}.canvas').readAsStringSync());
      await keep(t, t.page, 'Kept');
      final rec = t.nb.recoveryStoreForTest!;
      var copied = 0;
      t.nb.binderHook = (point, _) async {
        if (point == 'find-kept-carried') copied++;
      };
      final inside = await rec.write(folder: '${at('Old')}${sep}Inside', page: page, baseText: null, time: DateTime.now());
      renameOnDisk('Old', 'New');
      await t.nb.checkFolders();
      stillAway(t.nb, t.id, 'an edit for a folder in it');
      await rec.transaction((tx) => tx.delete(inside));
      final unknown = File('${entries().single.path}.7.tmp')..writeAsStringSync(entries().single.readAsStringSync());
      final late = File('${unknown.parent.path}$sep${last(entries().single.path).replaceFirst(t.page, t.sub)}')
        ..writeAsStringSync(entries().single.readAsStringSync().replaceAll(t.page, t.sub));
      await t.nb.checkFolders();
      stillAway(t.nb, t.id, 'an entry this session has not listed');
      late.deleteSync();
      unknown.deleteSync();
      expect(copied, 0, reason: 'it is known before anything is written');
      // An AI write whose authority can't be read is no entry either.
      final ai = (await rec.write(folder: at('Old'), page: readPage(File('${at('New')}$sep${t.sub}.canvas').readAsStringSync()), baseText: null, time: DateTime.now())).file;
      ai.writeAsStringSync(jsonEncode({...jsonDecode(ai.readAsStringSync()) as Map<String, Object?>, 'ai': '?'}));
      await t.nb.recoverNowForTest();
      expect(rec.damagedAiWrites, hasLength(1));
      await t.nb.checkFolders();
      stillAway(t.nb, t.id, 'an AI write that can\'t be read');
      ai.deleteSync();
      await t.nb.recoverNowForTest();
      await t.nb.checkFolders();
      expect(titleNow(t.page), 'Kept');
    });

    test('an edit kept while the others are copied stops it, and the next look takes them all', () async {
      final t = await started();
      final sub = readPage(File('${at('Old')}$sep${t.sub}.canvas').readAsStringSync());
      await keep(t, t.page, 'Kept');
      renameOnDisk('Old', 'New');
      t.nb.binderHook = (point, _) async {
        if (point != 'find-kept-carried') return;
        t.nb.binderHook = null;
        await t.nb.recoveryStoreForTest!.write(
          folder: at('Old'),
          page: sub.withMeta(sub.meta.withTitle('Late')),
          baseText: writePage(sub),
          time: DateTime.now(),
        );
      };
      await t.nb.checkFolders();
      stillAway(t.nb, t.id, 'an edit kept meanwhile');
      expect(keptFor(), ['Old', 'Old'], reason: 'the copies are taken back');
      await t.nb.checkFolders();
      expect((titleNow(t.page), titleNow(t.sub)), ('Kept', 'Late'));
      expect(entries(), isEmpty);
    });

    // A stop is the recovery folder, the list and the pages as they were then, with a new start.
    test('a stop after the copies were made and before the binder was listed there: made again, and landed once', () async {
      final t = await started();
      await keep(t, t.page, 'Kept');
      renameOnDisk('Old', 'New');
      t.nb.binderHook = (point, _) async {
        if (point == 'find-kept-carried') throw StateError('stop');
      };
      await t.nb.checkFolders();
      t.nb.binderHook = null;
      expect(keptFor(), ['New', 'Old']);
      expect(listedOnDisk(), contains('Old'));
      await close(t.nb);
      final nb = make();
      await nb.load();
      await nb.checkFolders();
      expect(last(byId(nb, t.id).path), 'New');
      expect(titleNow(t.page), 'Kept');
      expect(entries(), isEmpty);
    });

    // 2026-12-26: a copy goes only while the entry it was made from is read again at the unlink.
    test('a stopped try\'s copy stays when the entry it was made from goes before the unlink', () async {
      final t = await started();
      final old = await keep(t, t.page, 'Kept');
      renameOnDisk('Old', 'New');
      t.nb.binderHook = (point, _) async {
        if (point == 'find-kept-carried') throw StateError('stop');
      };
      await t.nb.checkFolders();
      t.nb.binderHook = null;
      expect(keptFor(), ['New', 'Old']);
      t.nb.binderHook = (point, _) async {
        if (point != 'find-kept-read') return;
        // The next delete is of the copy the stopped try left.
        t.nb.recoveryStoreForTest!.hook = (point) async {
          if (point == 'delete' && old.file.existsSync()) old.file.deleteSync(); // another program
          if (point == 'write' && !old.file.existsSync()) throw const FileSystemException('no room'); // and no copy is made again
        };
      };
      await t.nb.checkFolders();
      t.nb.binderHook = null;
      t.nb.recoveryStoreForTest!.hook = null;
      expect(titleNow(t.page) == 'Kept' || entries().any((f) => f.readAsStringSync().contains('Kept')), isTrue);
    });

    test('a stop after the binder was listed there and before the old entries went: the edit lands once', () async {
      final t = await started();
      await keep(t, t.page, 'Kept');
      renameOnDisk('Old', 'New');
      final was = File('${at('New')}$sep${t.page}.canvas').readAsStringSync();
      final kept = <String, String>{};
      t.nb.binderHook = (point, _) async {
        if (point == 'find-kept-carried') kept.addAll({for (final f in entries()) f.path: f.readAsStringSync()});
      };
      await t.nb.checkFolders();
      await close(t.nb);
      expect(kept, hasLength(2));
      kept.forEach((path, text) => File(path).writeAsStringSync(text));
      File('${at('New')}$sep${t.page}.canvas').writeAsStringSync(was);
      final nb = make();
      await nb.load();
      await nb.recoverNowForTest();
      expect(titleNow(t.page), 'Kept');
      expect(entries(), isEmpty, reason: 'an old entry left would be merged again, and keep the old name taken');
      await nb.open(t.page);
      expect(nb.readOnlyReason, isNull);
    });

    group('the list can\'t be saved', () {
      late Set<String> refused;
      late ({Notebook nb, String page, String sub, String id}) t;

      setUp(() async {
        t = await started();
        await keep(t, t.page, 'Kept');
        renameOnDisk('Old', 'New');
        refused = {'binders.json.tmp'};
        registerCoordinator(root.path, _Refuser((w) => w.intents.any((i) => refused.any(i.path.endsWith))));
      });

      Future<void> startAgain() async {
        await close(t.nb);
        expect(listedOnDisk(), contains('Old'));
        unregisterCoordinator(root.path);
        final nb = make();
        await nb.load();
        await nb.checkFolders();
        expect(last(byId(nb, t.id).path), 'New');
      }

      test('the edit lands, its old entry goes with it, and a start does not merge it again', () async {
        await t.nb.checkFolders();
        expect((last(byId(t.nb, t.id).path), titleNow(t.page)), ('New', 'Kept'));
        expect(entries(), isEmpty);
        await t.nb.rename(t.page, 'Later');
        await startAgain();
        expect(titleNow(t.page), 'Later');
      });

      test('and the page can\'t be written: both entries stay, also over a start, and the edit lands once', () async {
        refused.add('${t.page}.canvas');
        await t.nb.checkFolders();
        await t.nb.recoverNowForTest();
        await t.nb.checkFolders();
        expect(keptFor(), ['New', 'Old']);
        await startAgain();
        expect(titleNow(t.page), 'Kept');
        expect(entries(), isEmpty);
      });

      for (final how in ['discarded', 'replaced by a newer edit that is discarded']) {
        test('and the copy is $how: a start before the next look does not bring it back', () async {
          refused.add('${t.page}.canvas');
          await t.nb.checkFolders();
          final rec = t.nb.recoveryStoreForTest!;
          RecoveryEntry copy() => rec.indexEntries.singleWhere((e) => last(e.folder) == 'New');
          if (how != 'discarded') {
            final file = copy().file.path;
            await rec.write(folder: at('New'), page: copy().page.withMeta(copy().page.meta.withTitle('Newer')), baseText: copy().baseText, time: DateTime.now());
            expect(copy().file.path, file);
          }
          await rec.transaction((tx) => tx.delete(copy()));
          await startAgain();
          expect(titleNow(t.page), isNot(anyOf('Kept', 'Newer')));
          expect(entries(), isEmpty);
        });
      }

      // The copy of the edit, for the folder it is in now, that waits: neither the page nor
      // the list can be written.
      Future<RecoveryEntry> waiting() async {
        refused.add('${t.page}.canvas');
        await t.nb.checkFolders();
        expect(keptFor(), ['New', 'Old'], reason: 'set-up');
        return t.nb.recoveryStoreForTest!.indexEntries.singleWhere((e) => last(e.folder) == 'New');
      }

      test('and the copy goes away from outside: its old entry stays, and a start lands it', () async {
        final copy = await waiting();
        copy.file.deleteSync();
        await t.nb.recoverNowForTest(); // lists recovery
        await t.nb.checkFolders();
        expect(keptFor(), ['Old'], reason: 'the only one with the edit');
        await startAgain();
        expect(titleNow(t.page), 'Kept');
        expect(entries(), isEmpty);
      });

      for (final by in ['a newer edit', 'an unfinished write of a newer edit']) {
        test('and the copy is replaced by $by: the old entry goes, and only while that one is there', () async {
          final copy = await waiting();
          final rec = t.nb.recoveryStoreForTest!;
          final page = copy.page.withMeta(copy.page.meta.withTitle('Newer')), time = copy.time.add(const Duration(minutes: 1));
          if (by == 'a newer edit') {
            await rec.write(folder: at('New'), page: page, baseText: copy.baseText, time: time);
          } else {
            final j = jsonDecode(copy.file.readAsStringSync()) as Map<String, Object?>;
            File('${copy.file.path}.${DateTime.now().microsecondsSinceEpoch}-9.tmp')
                .writeAsStringSync(jsonEncode({...j, 'time': time.toIso8601String(), 'page': writePage(page)}));
            await rec.list();
          }
          expect(keptFor(), ['New', 'Old'], reason: 'set-up');
          expect(copy.file.readAsStringSync(), contains('Newer'), reason: 'set-up');
          final text = copy.file.readAsStringSync();
          rec.hook = (p) async {
            if (p != 'delete') return;
            rec.hook = null;
            copy.file.deleteSync(); // another program
          };
          await t.nb.checkFolders();
          expect(rec.hook, isNull);
          expect(keptFor(), ['Old'], reason: 'nothing else has the edit');
          copy.file.writeAsStringSync(text);
          await t.nb.checkFolders();
          expect(keptFor(), ['New']);
        });
      }

      test('and the copy lands and its file is gone by then: its old entry goes with it', () async {
        final copy = await waiting();
        refused.remove('${t.page}.canvas');
        var ran = false;
        t.nb.syncHook = (p, path) async {
          if (p != 'recover-published' || ran) return;
          ran = true;
          copy.file.deleteSync(); // another program
        };
        await t.nb.recoverNowForTest();
        expect((ran, titleNow(t.page)), (true, 'Kept'));
        await t.nb.checkFolders();
        expect(entries(), isEmpty, reason: 'or it would hold the old name for ever');
      });

      test('and the copy is discarded: its old entry goes with it', () async {
        refused.add('${t.page}.canvas');
        await t.nb.checkFolders();
        final rec = t.nb.recoveryStoreForTest!;
        await rec.transaction((tx) => tx.delete(rec.indexEntries.singleWhere((e) => last(e.folder) == 'New')));
        await t.nb.checkFolders();
        expect(entries(), isEmpty, reason: 'or a start would bring back what was discarded');
      });

      test('and the copy\'s file is removed by another program: the old entry stays', () async {
        refused.add('${t.page}.canvas');
        await t.nb.checkFolders();
        final rec = t.nb.recoveryStoreForTest!;
        File(rec.indexEntries.singleWhere((e) => last(e.folder) == 'New').file.path).deleteSync();
        await t.nb.recoverNowForTest();
        await t.nb.checkFolders();
        expect(entries().any((f) => f.readAsStringSync().contains('Kept')), isTrue);
      });

      test('and it landed but could not be settled: the next start copies the entry with that mark', () async {
        final e = t.nb.recoveryStoreForTest!.indexEntries.single;
        final mark = RecoveryLanded.settle(out: e.pageText);
        await t.nb.recoveryStoreForTest!.transaction(
          (tx) => tx.write(folder: at('New'), page: e.page, baseText: e.baseText, time: DateTime.now(), freshSlot: true, landed: mark),
        );
        RecoveryLanded? copied;
        t.nb.binderHook = (point, _) async {
          if (point != 'find-kept-carried') return;
          copied = t.nb.recoveryStoreForTest!.indexEntries.singleWhere((x) => last(x.folder) == 'New').landed;
        };
        await t.nb.checkFolders();
        expect(copied, mark);
      });

      test('and the page can\'t be written: the old entry goes once the list is saved', () async {
        refused.add('${t.page}.canvas');
        await t.nb.checkFolders();
        refused.remove('binders.json.tmp');
        await t.nb.removeBinder(at('Third')); // saves the list and replays nothing
        await t.nb.checkFolders();
        expect(keptFor(), ['New']);
        refused.clear();
        await t.nb.recoverNowForTest();
        expect(titleNow(t.page), 'Kept');
        expect(entries(), isEmpty);
      });
    });

    test('its binder file went first and an edit is kept: the edit stays with the old folder', () async {
      final t = await started();
      File('${at('Old')}$sep$binderFileName').renameSync('${root.path}${sep}aside');
      await t.nb.checkBinderFile('${at('Old')}$sep$binderFileName');
      await t.nb.afterHoldForTest(at('Old'));
      expect(byId(t.nb, t.id).hold, BinderHold.missing);
      final e = await keep(t, t.page, 'Kept');
      renameOnDisk('Old', 'New');
      File('${root.path}${sep}aside').renameSync('${at('New')}$sep$binderFileName');
      await t.nb.checkFolders();
      stillAway(t.nb, t.id, 'a held folder\'s edits are never keyed to another');
      expect(keptFor(), ['Old']);
      await t.nb.recoveryStoreForTest!.transaction((tx) => tx.delete(e));
      await t.nb.checkFolders();
      expect((last(byId(t.nb, t.id).path), byId(t.nb, t.id).hold), ('New', null));
      expect(byId(t.nb, t.id).available, isTrue);
    });

    test('text typed in the open page after the folder got another name: the page is open again there, with it', () async {
      final t = await started();
      await t.nb.open(t.page);
      renameOnDisk('Old', 'New');
      final box = t.nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
      await t.nb.flush();
      await t.nb.checkFolders();
      expect(last(byId(t.nb, t.id).path), 'New');
      expect((t.nb.currentId, t.nb.readOnlyReason), (t.page, null));
      expect(t.nb.current!.page.node(box), isNotNull);
      expect(File('${at('New')}$sep${t.page}.canvas').readAsStringSync(), contains(box));
      expect(entries(), isEmpty);
    });

    test('another binder\'s edit is kept for the folder it is in now, or for one inside it: nothing of it lands here', () async {
      final t = await started();
      final rec = t.nb.recoveryStoreForTest!;
      final page = readPage(File('${at('Old')}$sep${t.page}.canvas').readAsStringSync());
      final theirs = page.withMeta(page.meta.withId('eeee000000000001').withTitle('Another binder'));
      final e = await rec.write(folder: at('New'), page: theirs, baseText: null, time: DateTime.now());
      renameOnDisk('Old', 'New');
      await t.nb.checkFolders();
      stillAway(t.nb, t.id, 'an edit kept for the new folder');
      await rec.transaction((tx) => tx.delete(e));
      final inside = await rec.write(folder: '${at('New')}${sep}Inside', page: theirs, baseText: null, time: DateTime.now());
      await t.nb.checkFolders();
      stillAway(t.nb, t.id, 'an edit kept for a folder in it');
      await rec.transaction((tx) => tx.delete(inside));
      await t.nb.checkFolders();
      expect(last(byId(t.nb, t.id).path), 'New');
      expect(File('${at('New')}${sep}eeee000000000001.canvas').existsSync(), isFalse);
    });

    test('an edit that recovery gets for the new folder while the binder is looked at stops it', () async {
      final t = await started();
      final rec = t.nb.recoveryStoreForTest!;
      final page = readPage(File('${at('Old')}$sep${t.page}.canvas').readAsStringSync());
      final theirs = page.withMeta(page.meta.withId('eeee000000000001'));
      renameOnDisk('Old', 'New');
      var wrote = false;
      t.nb.binderHook = (point, path) async {
        if (point != 'find-kept-read' || wrote) return;
        wrote = true;
        await rec.write(folder: at('New'), page: theirs, baseText: null, time: DateTime.now());
      };
      await t.nb.checkFolders();
      expect(wrote, isTrue);
      stillAway(t.nb, t.id, 'an edit kept after the look at recovery');
    });

    test('the binder\'s own edit kept for a folder it is found in again holds it, until the user removes it and opens it there', () async {
      final t = await started();
      final rec = t.nb.recoveryStoreForTest!;
      final page = readPage(File('${at('Old')}$sep${t.page}.canvas').readAsStringSync());
      await rec.write(folder: at('New'), page: page.withMeta(page.meta.withTitle('Kept there')), baseText: writePage(page), time: DateTime.now());
      renameOnDisk('Old', 'New');
      await t.nb.checkFolders();
      stillAway(t.nb, t.id, 'its own edit can\'t be told from another binder\'s');
      // What the user can do, as Open binder… says: remove it from the sidebar, then open it there.
      await expectLater(
        t.nb.addBinder(at('New')),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('Remove it from the sidebar first'))),
      );
      await t.nb.removeBinder(at('Old'));
      await t.nb.addBinder(at('New'));
      await t.nb.recoverNowForTest();
      await t.nb.checkFolders();
      expect(last(byId(t.nb, t.id).path), 'New');
      expect(readPage(File('${at('New')}$sep${t.page}.canvas').readAsStringSync()).meta.title, 'Kept there');
    });

    test('text typed in an editor that has not given it to the page: the page stays, read-only, until it is left', () async {
      final t = await started();
      await t.nb.open(t.page);
      final open = t.nb.current!;
      open.addEditorCommit(() {});
      renameOnDisk('Old', 'New');
      for (var i = 0; i < 2; i++) {
        await t.nb.checkFolders();
        stillAway(t.nb, t.id, 'a draft');
        expect(t.nb.current, same(open));
        expect(t.nb.readOnlyReason, "This page's folder isn't available, so it is read-only.");
      }
      expect(open.hasOpenEditorCommits, isTrue);
      await t.nb.open(standalone(t.nb));
      await realIoUntil(() => last(byId(t.nb, t.id).path) == 'New' && byId(t.nb, t.id).available, 'the look after the page closed');
      expect(t.nb.binderOfPage(t.page), at('New'));
    });

    test('an editor opened while the binder is looked at: the page stays, and the binder is found once it is left', () async {
      final t = await started();
      await t.nb.open(t.page);
      final open = t.nb.current!;
      void commit() {}
      t.nb.binderHook = (point, _) async {
        if (point == 'find-kept-read' && !open.hasOpenEditorCommits) open.addEditorCommit(commit);
      };
      renameOnDisk('Old', 'New');
      await t.nb.checkFolders();
      stillAway(t.nb, t.id, 'a draft');
      expect(t.nb.current, same(open));
      t.nb.binderHook = null;
      await t.nb.open(standalone(t.nb));
      await realIoUntil(() => last(byId(t.nb, t.id).path) == 'New' && byId(t.nb, t.id).available, 'the look after the draft');
    });

    test('text that is in the open page but was neither saved nor kept: the page stays until it is left', () async {
      final t = await started();
      await t.nb.open(t.page);
      final open = t.nb.current!;
      renameOnDisk('Old', 'New');
      t.nb.binderHook = (point, _) async {
        if (point != 'find-kept-read') return;
        // What an editor gives the page as it turns read-only, with no save to come.
        open.applyExternal(open.page.withMeta(open.page.meta.withTitle('Only on screen')), save: false);
      };
      for (var i = 0; i < 2; i++) {
        await t.nb.checkFolders();
        stillAway(t.nb, t.id, 'text only on screen');
        expect(t.nb.current, same(open));
        expect(open.page.meta.title, 'Only on screen');
      }
      t.nb.binderHook = null;
      await t.nb.open(standalone(t.nb));
      await realIoUntil(() => last(byId(t.nb, t.id).path) == 'New' && byId(t.nb, t.id).available, 'the look after the page closed');
    });

    test('a page that only looks different holds nothing: an older format, an unknown box, numbers written another way', () async {
      final t = await started();
      final f = File('${at('Old')}$sep${t.page}.canvas');
      await t.nb.open(standalone(t.nb));
      final json = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
      (json['nodes']! as List<Object?>).add({'id': 'strange', 'type': 'hologram', 'x': 1.50, 'y': 2, 'width': 30, 'height': 40, 'extra': 7});
      (json['noted']! as Map<String, Object?>)['format'] = 0;
      f.writeAsStringSync(const JsonEncoder.withIndent('     ').convert(json).replaceAll('1.5', '1.50e0'));
      await t.nb.checkFolders();
      await t.nb.open(t.page);
      expect(t.nb.currentId, t.page);
      expect(t.nb.readOnlyReason, isNull);
      final before = f.readAsStringSync();
      expect(before, isNot(writePage(t.nb.current!.page)), reason: 'the file is not what Noted would write');
      renameOnDisk('Old', 'New');
      await t.nb.checkFolders();
      expect(last(byId(t.nb, t.id).path), 'New');
      expect(t.nb.currentId, t.page);
      expect(File('${at('New')}$sep${t.page}.canvas').readAsStringSync(), before);
    });

    test('text of the open page that could not be saved before the folder got another name goes with it', () async {
      final t = await started();
      await t.nb.open(t.page);
      final hold = _Refuser((w) => w.intents.any((i) => i.path.contains(t.page)));
      registerCoordinator(root.path, hold);
      final box = t.nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
      await t.nb.flush();
      unregisterCoordinator(root.path);
      renameOnDisk('Old', 'New');
      await t.nb.checkFolders();
      expect(last(byId(t.nb, t.id).path), 'New');
      expect(t.nb.currentId, t.page);
      expect(t.nb.current!.page.node(box), isNotNull);
      expect(File('${at('New')}$sep${t.page}.canvas').readAsStringSync(), contains(box));
    });

    test('a delete whose Undo failed holds its pages in memory for the old folder', () async {
      final t = await started();
      final st = store!;
      final d = await t.nb.delete(t.page);
      final was = st.directory.path;
      _Store.failNew = true;
      addTearDown(() => _Store.failNew = false);
      await expectLater(t.nb.undoDelete(d), throwsA(isA<PagesNotRestoredException>()), reason: was);
      expect(t.nb.isHeldDelete(d), isTrue);
      renameOnDisk('Old', 'New');
      await t.nb.checkFolders();
      stillAway(t.nb, t.id, 'a held delete');
      _Store.failNew = false;
      renameOnDisk('New', 'Old');
      await t.nb.checkFolders();
      await t.nb.undoDelete(d);
      expect(File('${at('Old')}$sep${t.page}.canvas').existsSync(), isTrue);
    });
  });

  group('what the session knows goes along', () {
    test('a file chosen for a page stays the chosen one', () async {
      final t = await started();
      final page = readPage(File('${at('Old')}$sep${t.page}.canvas').readAsStringSync());
      final box = BoxRecord.create(
        id: 'fromalt', typeId: 'test.other', dataVersion: 1, bounds: const Bounds(300, 300, 100, 40), data: RawJson.encode({'n': 1}), snapshotText: 'alt', rev: 'r-alt',
      );
      final alt = File('${at('Old')}${sep}alternate.canvas')..writeAsStringSync(writePage(NotedPage.fromParts(page.top, page.meta, [...page.nodes, box])));
      await t.nb.adoptUnlistedPageFile(alt.path, t.page);
      renameOnDisk('Old', 'New');
      await t.nb.checkFolders();
      expect(t.nb.chosenFileForTest(t.page).path, '${at('New')}${sep}alternate.canvas');
      await t.nb.open(t.page);
      expect(t.nb.current!.page.node('fromalt'), isNotNull);
    });

    test('a chosen file that holds another page by then is not chosen any more', () async {
      final t = await started();
      final alt = File('${at('Old')}${sep}alternate.canvas')..writeAsStringSync(File('${at('Old')}$sep${t.page}.canvas').readAsStringSync());
      await t.nb.adoptUnlistedPageFile(alt.path, t.page);
      renameOnDisk('Old', 'New');
      File('${at('New')}${sep}alternate.canvas').writeAsStringSync(writePage(NotedPage.create(PageMeta.create(id: 'dddddddddddddddd', title: 'Other', order: 9))));
      await t.nb.checkFolders();
      expect(t.nb.chosenFileForTest(t.page).path, isNull);
      expect(t.nb.pageTitleOf('dddddddddddddddd'), 'Other');
      expect(t.nb.binderOfPage(t.page), at('New'));
    });

    test('attachments an Undo still owes are put back in the new folder', () async {
      final t = await started();
      final bytes = Uint8List.fromList(List.generate(30, (i) => i));
      final name = attachmentFileName(contentHash(bytes), 'bin');
      File('${at('Old')}$sep${assetsFolderName(t.sub)}$sep$name')
        ..parent.createSync()
        ..writeAsBytesSync(bytes);
      Notebook.forceCopyMoveForTest = true; // set aside in the page's own folder
      final d = await t.nb.delete(t.sub);
      Notebook.forceCopyMoveForTest = false;
      registerCoordinator(root.path, _Refuser((w) => w.intents.any((i) => i.kind == CoordinationKind.move && i.path.contains('.deleted-'))));
      await expectLater(t.nb.undoDelete(d), throwsA(isA<NotebookException>()));
      t.nb.discardDeleted(d);
      expect(t.nb.assetsOwedAtExit.single.inPlace, isTrue);
      unregisterCoordinator(root.path);
      renameOnDisk('Old', 'New');
      await t.nb.checkFolders();
      await t.nb.checkFolders();
      final back = File('${at('New')}$sep${assetsFolderName(t.sub)}$sep$name');
      await realIoUntil(back.existsSync, 'the attachments to be put back');
      expect(back.readAsBytesSync(), bytes);
      expect(t.nb.assetsOwedAtExit, isEmpty);
      expect(Directory(at('New')).listSync().where((e) => e.path.contains('.deleted-')), isEmpty);
    });

    test('the place of a moved page that wasn\'t downloaded is written when it is next opened', () async {
      final t = await started();
      final moved = await t.nb.createPage();
      await t.nb.open(standalone(t.nb));
      await t.nb.flush();
      Notebook.syncRootOfForTest = (_) => const SyncRoot(1, 1);
      Notebook.placeholderMarksForTest = {fileStamp('${root.path}${sep}pages$sep$moved.canvas')!};
      expect(await t.nb.move(moved, parentId: t.page), isTrue);
      Notebook.placeholderMarksForTest = {};
      renameOnDisk('Old', 'New');
      await t.nb.checkFolders();
      await t.nb.open(moved);
      await t.nb.flush();
      expect(readPage(File('${at('New')}$sep$moved.canvas').readAsStringSync()).meta.parentId, t.page);
    });

    test('a cover change that waited for the folder lands in the new one', () async {
      final t = await started();
      registerCoordinator(root.path, _Refuser((w) => w.intents.any((i) => i.path.contains('noted-binder'))));
      await t.nb.updateBinder(at('Old'), description: 'typed before');
      expect(t.nb.coverPendingCountForTest(at('Old')), 1);
      unregisterCoordinator(root.path);
      renameOnDisk('Old', 'New');
      await t.nb.checkFolders();
      await t.nb.flush();
      expect(Binder.parse(File('${at('New')}$sep$binderFileName').readAsStringSync()).description, 'typed before');
      expect(t.nb.coverPendingCountForTest(at('New')), 0);
    });
  });

  test('codes and their aliases, a binder\'s template, and the MCP server\'s lookup work after it is found again', () async {
    final w = await AliasWorld.boot();
    addTearDown(w.close);
    final token = await w.issueWithAlias('Mine');
    final code = parseAiToken(token)!.id;
    await w.nb.savePageAsTemplate(w.p2, name: 'T', inBinder: true);
    await w.nb.flush();
    final to = '${w.root.path}${sep}Renamed';
    Directory(w.binderPath).renameSync(to);
    await w.nb.checkFolders();
    final b = w.nb.binders.single;
    expect(b.path, to);
    expect((await w.nb.aiFindCode(code))?.pageId, w.p1);
    expect(await w.service.aliasCodeState(code), AiAliasCodeState.live);
    expect(w.aliasNames(), {'Mine'});
    final templates = await w.nb.listTemplates(TemplateKind.page, binderPath: to);
    expect(templates.items.map((i) => i.template.name), contains('T'));
    await w.nb.flush();
    final library = await NotedLibrary.load(w.data);
    expect(library.binders.map((x) => x.path), [to]);
    expect(library.pages.map((p) => p.page.id), containsAll([w.p1, w.p2]));
    expect(library.unusableBinders, isEmpty);
  });

  test('a new binder on disk waits while a neighbour\'s binder file is only a stub', () async {
    final nb = make();
    await nb.load();
    final dir = Directory(nb.defaultBinderFolderPath)..createSync(recursive: true);
    void put(String name, String id) {
      final d = Directory('${dir.path}$sep$name')..createSync();
      File('${d.path}$sep$binderFileName').writeAsStringSync(Binder.create(id: id, title: name, color: 'blue').write());
    }

    put('Arrived', 'aaaaaaaaaaaaaaaa');
    put('Coming', 'bbbbbbbbbbbbbbbb');
    final file = File('${dir.path}${sep}Coming$sep$binderFileName');
    final stub = file.renameSync('${file.parent.path}$sep.$binderFileName.icloud');
    await nb.discoverBinders();
    expect(nb.binders, isEmpty, reason: 'the stub may be the same binder');
    stub.renameSync(file.path);
    await nb.discoverBinders();
    expect(nb.binders.map((b) => last(b.path)), unorderedEquals(['Arrived', 'Coming']));
  });
}

// A page store whose new files can be made to fail (an Undo's).
class _Store extends PageStore {
  _Store(super.directory);

  static bool failNew = false;

  @override
  Future<bool> saveNew(
    NotedPage page, {
    Future<void> Function()? beforePublish,
    void Function(FileStamp?)? onPublishStamp,
    String? at,
    bool Function()? stillAllowed,
    CoordinationCheck? expect,
  }) async {
    if (failNew) throw const FileSystemException('injected');
    return super.saveNew(page, beforePublish: beforePublish, onPublishStamp: onPublishStamp, at: at, stillAllowed: stillAllowed, expect: expect);
  }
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

// Holds each write that [when] picks until what [wait] gives completes.
class _Stalled implements StorageCoordinator {
  _Stalled(this.when, this.wait);

  final bool Function(CoordinatedWrite write) when;
  final Future<void> Function() wait;

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) async {
    if (when(write)) await wait();
    return body();
  }
}
