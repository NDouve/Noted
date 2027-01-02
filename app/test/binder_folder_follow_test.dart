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
import 'package:noted/src/binder_zip/binder_share.dart';
import 'package:noted/src/binder_zip/zip_check.dart' show BinderZipException;
import 'package:noted/src/held_titles.dart' show HeldTitles;
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart' show RecoveryEntry, RecoveryLanded;
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/format/page_format.dart' show pageParseCount, resetPageParseCount;
import 'package:noted_core/src/storage/dataless.dart' show debugMarkDataless, debugUnmarkDataless;
import 'package:noted_mcp/noted_mcp.dart' show NotedLibrary;

import 'support/alias_world.dart';
import 'support/busy_retry.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/trouble_world.dart' show FailStore, accessDenied;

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
  Map<String, Object?> saved() => jsonDecode(savedText(binders())) as Map<String, Object?>;
  List<String> listedOnDisk() => [for (final p in saved()['binders'] as List) last(p as String)];
  String at(String name) => '${root.path}${sep}Shelf$sep$name';
  void renameOnDisk(String from, String to) => Directory(at(from)).renameSync(at(to));

  Notebook make({Duration saveDelay = Duration.zero, PageStore Function(Directory dir)? stores}) {
    final s = AppSettings(File('${root.path}${sep}app${sep}settings.json'));
    openedSettings.add(s);
    final nb = Notebook(
      PageStore(Directory('${root.path}${sep}pages')),
      buildModules(),
      saveDelay: saveDelay,
      bindersFile: binders(),
      settings: s,
      folderCheckInterval: Duration.zero,
      storeFactory: stores ?? (dir) => store = _Store(dir),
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

    // Everything asked, each answered with [answer].
    List<(UserQuestion, String)> questions(Notebook nb, {required bool answer}) {
      final asked = <(UserQuestion, String)>[];
      nb.questioner = (q, title) async {
        asked.add((q, title));
        return answer;
      };
      return asked;
    }

    // The titles saved on this device.
    List<Object?> heldOnDisk() => [for (final e in (saved()['heldTitles'] as List?) ?? const []) (e as Map)['title']];

    Future<String> titleIn(String folder, String page) async => readPage(await textWhenThere(File('$folder$sep$page.canvas'))).meta.title;

    // For a poll: null while there is no file, as for a moment when the page is replaced.
    String? titleInNow(String folder, String page) {
      final text = readNow(File('$folder$sep$page.canvas').readAsStringSync);
      return text == null ? null : readPage(text).meta.title;
    }

    test('it is given to it when the folder is back, and goes with the binder when that is removed, which asks first', () async {
      final t = await kept();
      Directory('${root.path}${sep}gone').renameSync(at('Old'));
      await t.nb.checkFolders();
      await realIoUntil(() => t.nb.pageTitleOf(t.page) == 'Typed' && t.nb.heldTitleOf(t.page) == null, 'the title to be given and settled');
      Directory(at('Old')).renameSync('${root.path}${sep}gone');
      await t.nb.checkFolders();
      expect(t.nb.holdTitle(t.page, 'Again', 'Typed'), isTrue);
      questions(t.nb, answer: false);
      await expectLater(t.nb.removeBinder(at('Old')), throwsA(isA<LeaveCancelled>()));
      expect((t.nb.heldTitleOf(t.page), byId(t.nb, t.id).missing), ('Again', true));
      final asked = questions(t.nb, answer: true);
      await t.nb.removeBinder(at('Old'));
      expect(asked, [(UserQuestion.removeWithHeldTitles, '"Again"')]);
      expect(heldOnDisk(), isEmpty);
      Directory('${root.path}${sep}gone').renameSync(at('Copy'));
      await t.nb.addBinder(at('Copy'));
      expect(t.nb.heldTitleOf(t.page), isNull);
      await t.nb.checkFolders();
      // no-fixed-wait: nothing may give the title in this time either
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await t.nb.flush();
      expect(await titleIn(at('Copy'), t.page), 'Typed');
    });

    test('another binder that holds a page of the same id does not get it', () async {
      final t = await kept();
      final other = Directory(at('Other'))..createSync();
      for (final f in Directory('${root.path}${sep}gone').listSync().whereType<File>()) {
        f.copySync('${other.path}$sep${last(f.path)}');
      }
      File('${other.path}$sep$binderFileName').writeAsStringSync(Binder.create(id: 'cccccccccccccccc', title: 'Other', color: 'red').write());
      final was = await titleIn(other.path, t.page);
      questions(t.nb, answer: true);
      await t.nb.removeBinder(at('Old'));
      await t.nb.addBinder(other.path);
      await t.nb.checkFolders();
      // no-fixed-wait: nothing may give the title in this time either
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await t.nb.flush();
      expect(t.nb.binderOfPage(t.page), other.path);
      expect(await titleIn(other.path, t.page), was);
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
        await t.nb.flush();
        expect(heldOnDisk(), ['Typed']);
        if (!late) return;
        final arrived = File('${at('Old')}$sep${t.page}.canvas')..writeAsStringSync(text);
        await t.nb.filesChanged({arrived.path});
        await realIoUntil(() => t.nb.binderOfPage(t.page) != null, 'the page');
        await t.nb.checkFolders();
        await realIoUntil(() => t.nb.pageTitleOf(t.page) == 'Typed', 'the title');
        await t.nb.flush();
        expect(await titleIn(at('Old'), t.page), 'Typed');
      });
    }

    test('once its page is deleted on another device it is said once, and the rename and a .zip go through', () async {
      final t = await kept();
      final said = <String>[];
      final sub = t.nb.attachmentNotices.listen(said.add);
      addTearDown(sub.cancel);
      final file = File('${root.path}${sep}gone$sep${t.page}.canvas');
      final text = file.readAsStringSync();
      file.deleteSync();
      Directory('${root.path}${sep}gone').renameSync(at('Old'));
      await t.nb.checkFolders();
      await realIoUntil(() => said.isNotEmpty, 'the notice');
      await t.nb.checkFolders();
      await t.nb.flush();
      expect(said, [allOf(contains('The title "Typed" wasn\'t used'), contains("isn't in the binder any more"))]);
      expect(t.nb.binderHasUnsavedEdits(at('Old')), isFalse);
      await t.nb.updateBinder(at('Old'), title: 'Garden plans');
      await t.nb.renameBinderFolderToTitle(byId(t.nb, t.id).path);
      expect(last(byId(t.nb, t.id).path), 'Garden plans');
      final work = Directory('${root.path}${sep}zip')..createSync();
      await BinderZipShare(t.nb, at('Garden plans'), topName: 'Garden plans', workDir: work).run();
      // Still the page's title if it comes back, also after a restart.
      expect(heldOnDisk(), ['Typed']);
      final arrived = File('${at('Garden plans')}$sep${t.page}.canvas')..writeAsStringSync(text);
      await t.nb.filesChanged({arrived.path});
      await realIoUntil(() => t.nb.binderOfPage(t.page) != null, 'the page');
      await t.nb.checkFolders();
      await realIoUntil(() => t.nb.heldTitleOf(t.page) == null, 'the title');
      await t.nb.flush();
      expect(await titleIn(at('Garden plans'), t.page), 'Typed');
      expect(said, hasLength(1));
    });

    test('while its page is there and not read it stops a .zip but no rename, which keeps it', () async {
      final t = await kept();
      final file = File('${root.path}${sep}gone$sep${t.page}.canvas');
      final text = file.readAsStringSync();
      file.writeAsStringSync('no page');
      Directory('${root.path}${sep}gone').renameSync(at('Old'));
      await t.nb.checkFolders();
      await realIoUntil(() => byId(t.nb, t.id).available, 'the folder');
      expect(t.nb.binderHasUnsavedEdits(at('Old')), isTrue);
      await t.nb.updateBinder(at('Old'), title: 'Garden plans');
      await t.nb.renameBinderFolderToTitle(byId(t.nb, t.id).path);
      expect(last(byId(t.nb, t.id).path), 'Garden plans');
      final arrived = File('${at('Garden plans')}$sep${t.page}.canvas')..writeAsStringSync(text);
      await t.nb.filesChanged({arrived.path});
      await realIoUntil(() => t.nb.binderOfPage(t.page) != null, 'the page');
      await t.nb.checkFolders();
      await realIoUntil(() => t.nb.heldTitleOf(t.page) == null, 'the title');
      await t.nb.flush();
      expect(await titleIn(at('Garden plans'), t.page), 'Typed');
    });

    for (final late in [false, true]) {
      test('once its page was gone, a file of it that is back ${late ? 'while a .zip is made' : 'before a .zip is made'} and can\'t be read stops the .zip', () async {
        final t = await kept();
        final said = <String>[];
        final sub = t.nb.attachmentNotices.listen(said.add);
        addTearDown(sub.cancel);
        File('${root.path}${sep}gone$sep${t.page}.canvas').deleteSync();
        Directory('${root.path}${sep}gone').renameSync(at('Old'));
        await t.nb.checkFolders();
        await realIoUntil(() => said.isNotEmpty, 'the notice that it is gone');
        await t.nb.flush();
        void back() => File('${at('Old')}$sep${t.page}.canvas').writeAsStringSync('half a pa');
        if (!late) back();
        final work = Directory('${root.path}${sep}zip')..createSync();
        final share = BinderZipShare(t.nb, at('Old'), topName: 'Old', workDir: work, afterCapture: (round) async => late && round == 1 ? back() : null);
        await expectLater(share.run(), throwsA(isA<BinderZipException>().having((e) => e.message, 'message', binderZipUnknownPageMessage('${t.page}.canvas'))));
        expect(work.existsSync() ? work.listSync(recursive: true).whereType<File>() : isEmpty, isEmpty);
        expect(heldOnDisk(), ['Typed']);
      });
    }

    // Noted names a page by what is in its file, whatever that is called.
    for (final (late, half) in [(false, false), (true, false), (false, true), (true, true)]) {
      test('once its page was gone, a file with another name that ${half ? 'may be' : 'is'} it and is back ${late ? 'while a .zip is made' : 'before a .zip is made'} stops the .zip', () async {
        final t = await kept();
        final said = <String>[];
        final sub = t.nb.attachmentNotices.listen(said.add);
        addTearDown(sub.cancel);
        final file = File('${root.path}${sep}gone$sep${t.page}.canvas');
        final text = file.readAsStringSync();
        file.deleteSync();
        Directory('${root.path}${sep}gone').renameSync(at('Old'));
        await t.nb.checkFolders();
        await realIoUntil(() => said.isNotEmpty, 'the notice that it is gone');
        await t.nb.flush();
        void back() => File('${at('Old')}${sep}alternate.canvas').writeAsStringSync(half ? 'half a pa' : text);
        if (!late) back();
        final work = Directory('${root.path}${sep}zip')..createSync();
        final share = BinderZipShare(t.nb, at('Old'), topName: 'Old', workDir: work, afterCapture: (round) async => late && round == 1 ? back() : null);
        final message = half ? binderZipUnknownPageMessage('alternate.canvas') : binderZipUnsavedMessage;
        await expectLater(share.run(), throwsA(isA<BinderZipException>().having((e) => e.message, 'message', message)));
        expect(heldOnDisk(), ['Typed']);
        if (half) return;
        await t.nb.filesChanged({'${at('Old')}${sep}alternate.canvas'});
        await t.nb.checkFolders();
        await realIoUntil(() => t.nb.heldTitleOf(t.page) == null, 'the title');
        await t.nb.flush();
        expect(readPage(File('${at('Old')}${sep}alternate.canvas').readAsStringSync()).meta.title, 'Typed');
      });
    }

    // A binder back without the page a title waits for, which was said.
    Future<({Notebook nb, String page, String sub, String id})> pageGone() async {
      final t = await kept();
      final said = <String>[];
      final sub = t.nb.attachmentNotices.listen(said.add);
      addTearDown(sub.cancel);
      File('${root.path}${sep}gone$sep${t.page}.canvas').deleteSync();
      Directory('${root.path}${sep}gone').renameSync(at('Old'));
      await t.nb.checkFolders();
      await realIoUntil(() => said.isNotEmpty, 'the notice that it is gone');
      await t.nb.flush();
      return t;
    }

    // Puts a page file the notebook hasn't read in the binder.
    void newFile(String name, String id, {String nodes = '[]'}) => File('${at('Old')}$sep$name').writeAsStringSync(
      '{"nodes":$nodes,"edges":[],"noted":{"format":1,"pageId":"$id","title":"$name","order":9}}',
    );

    BinderZipShare shareOld(Notebook nb, {Future<void> Function(String name)? beforePageCheck}) =>
        BinderZipShare(nb, at('Old'), topName: 'Old', workDir: Directory('${root.path}${sep}zip')..createSync(), beforePageCheck: beforePageCheck);

    test('once its page was gone, a .zip looks into each file Noted has not read by itself, and a save waits for one at most', () async {
      final t = await pageGone();
      final names = ['a.canvas', 'b.canvas', 'c.canvas'];
      for (final (i, name) in names.indexed) {
        newFile(name, 'ddddddddddddddd$i');
      }
      final looked = <String>[];
      var saving = Future<void>.value();
      var saved = false;
      bool? savedByLast;
      final share = shareOld(t.nb, beforePageCheck: (name) async {
        looked.add(name);
        if (looked.length == 1) {
          // Zone.root: a save isn't part of this read.
          saving = Zone.root.run(() => t.nb.rename(t.sub, 'Saved meanwhile').then((_) => saved = true));
          // no-fixed-wait: shows that the save doesn't land while this read has the lock
          await Future<void>.delayed(const Duration(milliseconds: 300));
          expect(saved, isFalse, reason: 'the save waits for this read');
        }
        if (looked.length == names.length) savedByLast = await titleIn(at('Old'), t.sub) == 'Saved meanwhile';
      });
      await share.run();
      await saving;
      expect(savedByLast, isTrue);
      expect(looked.toSet().difference({'${t.sub}.canvas'}), names.toSet(), reason: 'of the pages Noted has read, only the one saved meanwhile is read');
      expect(share.roundsTaken, lessThanOrEqualTo(2));
      expect(heldOnDisk(), ['Typed']);
    });

    test('once its page was gone, a file that changes while a .zip looks into it is captured again', () async {
      final t = await pageGone();
      newFile('a.canvas', 'dddddddddddddddd');
      var looks = 0;
      final share = shareOld(t.nb, beforePageCheck: (name) async {
        if (looks++ == 0) newFile('a.canvas', 'dddddddddddddddd', nodes: '[ ]');
      });
      await share.run();
      expect((looks, share.roundsTaken), (2, 2), reason: 'the pages Noted has read are not read again');
    });

    test('once its page was gone, a page whose boxes can\'t be read does not stop a .zip, which reads no box', () async {
      final t = await pageGone();
      newFile('odd.canvas', 'dddddddddddddddd', nodes: '[{"id":"a","id":"b","type":"text","noted":{"type":"noted.note"}}]');
      expect(() => readPage(File('${at('Old')}${sep}odd.canvas').readAsStringSync()), throwsA(isA<DuplicatePageFieldException>()));
      resetPageParseCount();
      await shareOld(t.nb).run();
      expect(pageParseCount, 0);
    });

    for (final waits in [true, false]) {
      test('a file that can\'t be read as a page ${waits ? 'stops a .zip, which names it, while a title waits for a page that was gone' : 'does not stop a .zip while no title waits'}', () async {
        final t = waits ? await pageGone() : await started();
        final odd = File('${at('Old')}${sep}odd.canvas')..writeAsStringSync('half a pa');
        if (!waits) {
          await shareOld(t.nb).run();
          return;
        }
        final refused = throwsA(
          isA<BinderZipException>().having((e) => e.message, 'message', allOf(contains('"odd.canvas"'), contains("move it out of the binder's folder"), contains('Nothing was saved.'))),
        );
        await expectLater(shareOld(t.nb).run(), refused);
        expect(heldOnDisk(), ['Typed']);
        odd.renameSync('${root.path}${sep}odd.canvas');
        await shareOld(t.nb).run();
      });
    }

    test('once its page was gone, a file named after it that holds another page does not stop a .zip', () async {
      final t = await kept();
      final said = <String>[];
      final sub = t.nb.attachmentNotices.listen(said.add);
      addTearDown(sub.cancel);
      final file = File('${root.path}${sep}gone$sep${t.page}.canvas');
      file.writeAsStringSync(writePage(NotedPage.create(PageMeta.create(id: 'dddddddddddddddd', title: 'Other', order: 9))));
      Directory('${root.path}${sep}gone').renameSync(at('Old'));
      await t.nb.checkFolders();
      await realIoUntil(() => said.isNotEmpty, 'the notice that it is gone');
      await t.nb.flush();
      final work = Directory('${root.path}${sep}zip')..createSync();
      await BinderZipShare(t.nb, at('Old'), topName: 'Old', workDir: work).run();
      expect(heldOnDisk(), ['Typed']);
    });

    test('until it is given, its binder has unsaved edits: a .zip of it is refused, and no other binder has them', () async {
      final t = await kept();
      final file = File('${root.path}${sep}gone$sep${t.page}.canvas');
      final text = file.readAsStringSync();
      file.writeAsStringSync('no page'); // there, and not read yet
      Directory('${root.path}${sep}gone').renameSync(at('Old'));
      await t.nb.checkFolders();
      await realIoUntil(() => byId(t.nb, t.id).available, 'the folder');
      await t.nb.checkFolders();
      await t.nb.flush();
      expect(t.nb.binderHasUnsavedEdits(at('Old')), isTrue);
      expect(t.nb.binderHasUnsavedEdits(at('First')), isFalse);
      final work = Directory('${root.path}${sep}zip')..createSync();
      Future<void> share() => BinderZipShare(t.nb, at('Old'), topName: 'Old', workDir: work).run();
      await expectLater(share(), throwsA(isA<BinderZipException>().having((e) => e.message, 'message', binderZipUnsavedMessage)));
      expect(work.listSync(), isEmpty);
      File('${at('Old')}$sep${t.page}.canvas').writeAsStringSync(text);
      await t.nb.filesChanged({'${at('Old')}$sep${t.page}.canvas'});
      await realIoUntil(() => t.nb.binderOfPage(t.page) != null, 'the page');
      await t.nb.checkFolders();
      await realIoUntil(() => t.nb.heldTitleOf(t.page) == null, 'the title');
      await t.nb.flush();
      expect(t.nb.binderHasUnsavedEdits(at('Old')), isFalse);
      await share();
    });

    test('it goes with the folder of pages that is removed, which asks first', () async {
      final t = await started();
      final path = await t.nb.addStandaloneFolder((Directory(at('Loose'))..createSync()).path);
      final page = await t.nb.createPage(folderPath: path);
      await t.nb.flush();
      await t.nb.open(page); // stays on screen while its folder is away
      Directory(path).renameSync('${root.path}${sep}loose');
      await t.nb.checkFolders();
      expect(t.nb.holdTitle(page, 'Typed', t.nb.pageTitleOf(page) ?? ''), isTrue);
      questions(t.nb, answer: false);
      await expectLater(t.nb.removeStandaloneFolder(path), throwsA(isA<LeaveCancelled>()));
      expect(t.nb.standaloneFolders.map((f) => f.path), contains(path));
      expect(t.nb.heldTitleOf(page), 'Typed');
      final asked = questions(t.nb, answer: true);
      await t.nb.removeStandaloneFolder(path);
      await t.nb.prepareToExit();
      expect(asked, [(UserQuestion.removeWithHeldTitles, '"Typed"')]);
      expect(heldOnDisk(), isEmpty);
    });

    for (final renamed in [false, true]) {
      test('closing Noted gives it first when the folder is back${renamed ? ', and keeps it when the page was renamed meanwhile' : ''}', () async {
        final t = await kept();
        if (renamed) {
          final f = File('${root.path}${sep}gone$sep${t.page}.canvas');
          final p = readPage(f.readAsStringSync());
          f.writeAsStringSync(writePage(p.withMeta(p.meta.withTitle('Theirs'))));
        }
        Directory('${root.path}${sep}gone').renameSync(at('Old'));
        final asked = questions(t.nb, answer: true);
        expect(await t.nb.prepareToExit(), isTrue);
        expect(asked, isEmpty);
        expect(await titleIn(at('Old'), t.page), renamed ? 'Theirs' : 'Typed');
        expect(heldOnDisk(), renamed ? ['Typed'] : isEmpty);
        if (!renamed) return;
        await close(t.nb);
        final again = make();
        final said = <String>[];
        final sub = again.attachmentNotices.listen(said.add);
        addTearDown(sub.cancel);
        await again.load();
        await realIoUntil(() => said.isNotEmpty, 'the notice');
        expect(said, ['The title "Typed" wasn\'t used: the page was renamed to "Theirs" meanwhile.']);
        await again.flush();
        expect(await titleIn(at('Old'), t.page), 'Theirs');
        expect(heldOnDisk(), isEmpty);
      });
    }

    // Closed with the page on screen and its folder away: the next start opens it.
    Future<({String page, String id})> keptOnScreen() async {
      final t = await started();
      await t.nb.open(t.page);
      renameOnDisk('Old', 'gone');
      Directory(at('gone')).renameSync('${root.path}${sep}gone');
      await t.nb.checkFolders();
      expect(t.nb.holdTitle(t.page, 'Typed', t.nb.current!.page.meta.title), isTrue);
      await realIoUntil(() => heldOnDisk().isNotEmpty, 'the title to be saved');
      await close(t.nb);
      Directory('${root.path}${sep}gone').renameSync(at('Old'));
      openedSettings.last.lastPage = t.page; // as the app's own start has it recorded
      return (page: t.page, id: t.id);
    }

    // Until [done], and some time after: the title is in the page's file or saved on this device.
    Future<void> neverOnlyInMemory(String page, bool Function() done) async {
      var after = 0;
      for (var i = 0; i < 1000 && after < 20; i++) {
        final held = heldOnDisk(); // read first: a page that is saved stays so
        expect(await titleIn(at('Old'), page) == 'Typed' || held.contains('Typed'), isTrue, reason: 'the title is on disk');
        if (done()) after++;
        // no-fixed-wait: polls both files, with the loop's condition
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(after, 20, reason: 'the title was given');
    }

    test('given to the page on screen it stays saved until the page is, and a kill in between loses nothing', () async {
      final t = await keptOnScreen();
      final nb = make(saveDelay: const Duration(minutes: 10));
      await nb.load();
      expect(nb.currentId, t.page);
      await neverOnlyInMemory(t.page, () => nb.current!.page.meta.title == 'Typed');
      // Killed: a second notebook reads what is on disk.
      final again = make(saveDelay: const Duration(minutes: 10));
      await again.load();
      await neverOnlyInMemory(t.page, () => again.current!.page.meta.title == 'Typed');
      await again.flush();
      await again.checkFolders();
      await realIoUntil(() => heldOnDisk().isEmpty, 'the title to be settled');
      expect(await titleIn(at('Old'), t.page), 'Typed');
    });

    for (final newer in [false, true]) {
      test('given to a page that can be saved nowhere it stays saved${newer ? ', as the newer title the page gets meanwhile' : ''}', () async {
        final t = await keptOnScreen();
        final recovery = '${root.path}${sep}app${sep}recovery';
        final stores = <FailStore>[];
        final nb = make(stores: (dir) {
          stores.add(FailStore(dir)..failWith = accessDenied());
          return stores.last;
        });
        await nb.load();
        if (Directory(recovery).existsSync()) Directory(recovery).deleteSync(recursive: true);
        File(recovery).writeAsStringSync('in the way');
        await realIoUntil(() => nb.current!.page.meta.title == 'Typed', 'the title in the page');
        if (newer) await nb.rename(t.page, 'Newer');
        final title = newer ? 'Newer' : 'Typed';
        await nb.flush();
        await nb.checkFolders();
        // no-fixed-wait: nothing may take it out in this time either
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(heldOnDisk(), [title]);
        expect(await titleIn(at('Old'), t.page), isNot(title));
        // Killed.
        File(recovery).deleteSync();
        final again = make();
        await again.load();
        await realIoUntil(() => titleInNow(at('Old'), t.page) == title && heldOnDisk().isEmpty, 'the title in the file, and settled');
        for (final s in stores) {
          s.failWith = null;
        }
      });
    }

    // What a kill leaves: the files under the root as they are now, put back by [restored].
    Map<String, Uint8List> killed() => {
      for (final f in root.listSync(recursive: true).whereType<File>()) f.path: f.readAsBytesSync(),
    };
    void restored(Map<String, Uint8List> files) {
      for (final f in root.listSync(recursive: true).whereType<File>()) {
        if (!files.containsKey(f.path)) f.deleteSync();
      }
      for (final MapEntry(:key, :value) in files.entries) {
        File(key)
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(value);
      }
    }

    // "Typed" is being written to its page, on screen or not, when the page gets [titles] one
    // after the other; killed with "Typed" in the page's file and the last of them on this device.
    // With [settled] the same one title later: "Typed" is settled, and "Second" being written.
    Future<String> killedBetween(List<String> titles, {required bool onScreen, bool settled = false}) async {
      final String page, id;
      final Notebook nb;
      if (onScreen) {
        (:page, :id) = await keptOnScreen();
        nb = make(saveDelay: const Duration(minutes: 10));
      } else {
        final t = await kept();
        (nb, page, id) = (t.nb, t.page, t.id);
      }
      await realIoUntil(() => heldOnDisk().isNotEmpty, 'the title to be saved');
      final was = settled ? 'Typed' : ((saved()['heldTitles'] as List).single as Map)['was'];
      final written = settled ? 'Second' : 'Typed';
      final go = [for (var i = settled ? 3 : 2; i > 0; i--) Completer<void>()];
      var writes = 0;
      Map<String, Uint8List>? files;
      // The moment is short: looked for as each write starts, also that of the list.
      bool caught() {
        if (files != null) return true;
        if ((saved()['heldTitles'] as List?)?.singleOrNull case final Map<dynamic, dynamic> e when e['title'] == titles.last && e['was'] == was) {
          if (titleInNow(at('Old'), page) == written) files = killed();
        }
        return files != null;
      }

      Future<void> typed(String title) async => onScreen ? await nb.rename(page, title) : expect(nb.holdTitle(page, title, 'Typed', awayIn: id), isTrue);

      registerCoordinator(
        root.path,
        _Stalled((w) {
          if (writes > 0) caught();
          return writes < go.length && w.intents.any((i) => last(i.path).startsWith(page));
        }, () => go[writes++].future),
      );
      if (onScreen) {
        await nb.load();
      } else {
        Directory('${root.path}${sep}gone').renameSync(at('Old'));
        await nb.checkFolders();
      }
      await realIoUntil(() => writes == 1, 'the write of "Typed"');
      if (settled) {
        await typed(written);
        go[0].complete();
        await realIoUntil(() => writes == 2, 'the write of "Second"');
      }
      for (final title in titles) {
        await typed(title);
      }
      go[go.length - 2].complete();
      await realIoUntil(() => writes == go.length && caught(), '"$written" in the file, and the newer title saved over what the page was called');
      go.last.complete();
      await realIoUntil(() => heldOnDisk().isEmpty, 'the titles to be settled');
      await close(nb);
      unregisterCoordinator(root.path);
      restored(files!);
      return page;
    }

    for (final onScreen in [true, false]) {
      for (final (titles, settled) in [
        (['Second'], false),
        (['Second', 'Third'], false),
        (['Third'], true),
      ]) {
        final what = '${settled ? 'a third title' : titles.length == 1 ? 'a second title' : 'a second and a third title'} ${onScreen ? 'the open page gets' : 'typed for a closed page'}';
        test('killed after the ${settled ? 'second' : 'first'} was written and before $what: the last one is given after a restart', () async {
          final page = await killedBetween(titles, onScreen: onScreen, settled: settled);
          final said = <String>[];
          final again = make();
          final sub = again.attachmentNotices.listen(said.add);
          addTearDown(sub.cancel);
          await again.load();
          await realIoUntil(() => heldOnDisk().isEmpty, 'the title to be settled');
          await again.flush();
          expect(await titleIn(at('Old'), page), titles.last);
          expect(again.pageTitleOf(page), titles.last);
          expect(said, isEmpty);
        });
      }

      test('killed there, a title the ${onScreen ? 'open' : 'closed'} page got elsewhere meanwhile stays, and that is said', () async {
        final page = await killedBetween(['Second', 'Third'], onScreen: onScreen);
        final file = File('${at('Old')}$sep$page.canvas');
        final p = readPage(file.readAsStringSync());
        file.writeAsStringSync(writePage(p.withMeta(p.meta.withTitle('Theirs'))));
        final said = <String>[];
        final again = make();
        final sub = again.attachmentNotices.listen(said.add);
        addTearDown(sub.cancel);
        await again.load();
        await realIoUntil(() => heldOnDisk().isEmpty, 'the title to be settled');
        await again.flush();
        expect(await titleIn(at('Old'), page), 'Theirs');
        expect(said, ['The title "Third" wasn\'t used: the page was renamed to "Theirs" meanwhile.']);
      });
    }

    test('one replaced while the folder is away never reached the page: a page called that elsewhere keeps it', () async {
      final t = await kept();
      expect(t.nb.holdTitle(t.page, 'Second', 'Typed'), isTrue);
      await realIoUntil(() => heldOnDisk().contains('Second'), 'the save of the second');
      expect((saved()['heldTitles'] as List).single, isNot(contains('since')));
      final file = File('${root.path}${sep}gone$sep${t.page}.canvas');
      final p = readPage(file.readAsStringSync());
      file.writeAsStringSync(writePage(p.withMeta(p.meta.withTitle('Typed'))));
      final said = <String>[];
      final sub = t.nb.attachmentNotices.listen(said.add);
      addTearDown(sub.cancel);
      Directory('${root.path}${sep}gone').renameSync(at('Old'));
      await t.nb.checkFolders();
      await realIoUntil(() => t.nb.heldTitleOf(t.page) == null, 'the title to be settled');
      await t.nb.flush();
      expect(await titleIn(at('Old'), t.page), 'Typed');
      expect(said, ['The title "Second" wasn\'t used: the page was renamed to "Typed" meanwhile.']);
    });

    test('one settled over newer ones: the page may have had those since, and the saved entry says so', () {
      final titles = HeldTitles(write: () async {}, say: (_) {});
      const place = ('aaaaaaaaaaaaaaaa', 'bbbbbbbbbbbbbbbb');
      final page = Object();
      titles.hold(place, 'First', 'Original');
      final first = titles.giving(place, titles[place]!);
      titles.given[page] = 'First';
      titles.retitle(place, 'Second', page);
      titles.retitle(place, 'Third', page);
      Object? entry() => (titles.toJson()! as List).single;
      expect(entry(), allOf(containsPair('was', 'Original'), containsPair('since', ['First', 'Second'])));
      titles.settle(place, first, page);
      expect(entry(), allOf(containsPair('title', 'Third'), containsPair('was', 'First'), containsPair('since', ['Second'])));
    });

    test('of a page in the default folder it comes back after a restart', () async {
      final t = await started();
      final page = standalone(t.nb);
      final pages = Directory('${root.path}${sep}pages')..renameSync('${root.path}${sep}away');
      await t.nb.checkFolders();
      expect(t.nb.holdTitle(page, 'Typed', t.nb.current!.page.meta.title), isTrue);
      await realIoUntil(() => heldOnDisk().isNotEmpty, 'the title to be saved');
      // As the builds before wrote it too.
      expect((saved()['heldTitles'] as List).single, containsPair('binder', ''));
      await close(t.nb);
      if (pages.existsSync()) pages.deleteSync(recursive: true);
      Directory('${root.path}${sep}away').renameSync(pages.path);
      final again = make();
      await again.load();
      // Not read while it is being replaced: then there is no file for a moment.
      await realIoUntil(() => again.pageTitleOf(page) == 'Typed', 'the title');
      await again.flush();
      expect(await titleIn(pages.path, page), 'Typed');
      await again.checkFolders();
      await realIoUntil(() => heldOnDisk().isEmpty, 'the title to be settled');
    });

    for (final exits in [false, true]) {
      test('a page another device renames while it is given keeps that title, and that is ${exits ? 'kept for the next start when Noted closes' : 'said'}', () async {
        final t = await kept();
        final said = <String>[];
        final sub = t.nb.attachmentNotices.listen(said.add);
        final asked = questions(t.nb, answer: true);
        final file = File('${at('Old')}$sep${t.page}.canvas');
        var reads = 0;
        t.nb.syncHook = (point, path) async {
          // The first read still has the old title: what it writes is refused, and it reads again.
          if (point != 'closed-update-read' || last(path) != last(file.path) || reads++ > 0) return;
          final p = readPage(file.readAsStringSync());
          file.writeAsStringSync(writePage(p.withMeta(p.meta.withTitle('Theirs'))));
        };
        Directory('${root.path}${sep}gone').renameSync(at('Old'));
        if (exits) {
          expect(await t.nb.prepareToExit(), isTrue);
        } else {
          await t.nb.checkFolders();
          await realIoUntil(() => t.nb.heldTitleOf(t.page) == null, 'the title to be settled');
          await t.nb.flush();
        }
        expect(reads, 2);
        expect(await titleIn(at('Old'), t.page), 'Theirs');
        expect(asked, isEmpty);
        expect(heldOnDisk(), exits ? ['Typed'] : isEmpty);
        expect(said, exits ? isEmpty : ['The title "Typed" wasn\'t used: the page was renamed to "Theirs" meanwhile.']);
        if (!exits) expect(t.nb.pageTitleOf(t.page), 'Theirs');
        await sub.cancel();
      });
    }

    test('while its write hangs a newer one typed meanwhile is saved on this device, and given after it, neither twice', () async {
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
      await t.nb.checkFolders();
      await realIoUntil(() => writes == 1, 'the write');
      expect(t.nb.heldTitleOf(t.page), 'Typed');
      expect(heldOnDisk(), ['Typed']);
      expect(t.nb.holdTitle(t.page, 'Newer', 'Typed', awayIn: t.id), isTrue);
      await realIoUntil(() => heldOnDisk().contains('Newer'), 'the save of the newer one');
      final said = <String>[];
      final sub = t.nb.attachmentNotices.listen(said.add);
      go.complete();
      await realIoUntil(() => t.nb.heldTitleOf(t.page) == null, 'both titles to be given');
      await t.nb.flush();
      expect(await titleIn(at('Old'), t.page), 'Newer');
      expect(said, isEmpty);
      final before = writes;
      await t.nb.checkFolders();
      await t.nb.flush();
      expect(writes, before);
      await sub.cancel();
    });

    test('closing Noted asks only when it could not be saved on this device, naming each title', () async {
      final t = await started();
      // What the list is written to first can't be a file.
      final blocked = Directory('${binders().path}.tmp')..createSync();
      final said = <String>[];
      final sub = t.nb.attachmentNotices.listen(said.add);
      addTearDown(sub.cancel);
      renameOnDisk('Old', 'gone');
      Directory(at('gone')).renameSync('${root.path}${sep}gone');
      await t.nb.checkFolders();
      expect(t.nb.holdTitle(t.page, 'Typed', t.nb.pageTitleOf(t.page)!), isTrue);
      await realIoUntil(() => said.isNotEmpty, 'the notice');
      expect(said, [allOf(contains('"Typed"'), contains('Keep Noted open until the page\'s folder is back'))]);
      expect(t.nb.holdTitle(t.sub, 'Garden, part 2', t.nb.pageTitleOf(t.sub)!), isTrue);
      var asked = questions(t.nb, answer: false);
      expect(await t.nb.prepareToExit(), isFalse);
      expect(asked, [(UserQuestion.leaveTitles, '"Typed" and "Garden, part 2"')]);
      blocked.deleteSync();
      asked = questions(t.nb, answer: false);
      expect(await t.nb.prepareToExit(), isTrue);
      expect(asked, isEmpty);
      expect(heldOnDisk(), ['Typed', 'Garden, part 2']);
    });

    // Typed, its folder away, and Noted stopped with nothing asked or closed.
    Future<({Notebook nb, String page, String sub, String id})> stopped() async {
      final t = await kept();
      await close(t.nb);
      expect(heldOnDisk(), ['Typed']);
      return t;
    }

    for (final renamed in [false, true]) {
      test('it comes back after a restart${renamed ? ' and leaves the page the newer title it got meanwhile' : ' and is given when the folder is back'}', () async {
        final t = await stopped();
        final again = make();
        final said = <String>[];
        final sub = again.attachmentNotices.listen(said.add);
        addTearDown(sub.cancel);
        await again.load();
        await again.checkFolders();
        await again.flush();
        expect(heldOnDisk(), ['Typed']);
        if (renamed) {
          final f = File('${root.path}${sep}gone$sep${t.page}.canvas');
          final p = readPage(f.readAsStringSync());
          f.writeAsStringSync(writePage(p.withMeta(p.meta.withTitle('Theirs'))));
        }
        Directory('${root.path}${sep}gone').renameSync(at('Old'));
        await again.checkFolders();
        await realIoUntil(() => again.binderOfPage(t.page) != null, 'the page');
        await again.checkFolders();
        await realIoUntil(() => again.heldTitleOf(t.page) == null, 'the title');
        await again.flush();
        expect(await titleIn(at('Old'), t.page), renamed ? 'Theirs' : 'Typed');
        expect(said, renamed ? [contains('renamed to "Theirs" meanwhile')] : isEmpty);
        expect(heldOnDisk(), isEmpty);
      });
    }

    test('after a restart removing the binder still asks', () async {
      final t = await stopped();
      final again = make();
      await again.load();
      final asked = questions(again, answer: false);
      await expectLater(again.removeBinder(byId(again, t.id).path), throwsA(isA<LeaveCancelled>()));
      expect(asked, [(UserQuestion.removeWithHeldTitles, '"Typed"')]);
      await again.flush();
      expect(heldOnDisk(), ['Typed']);
      expect(listedOnDisk(), ['First', 'Old', 'Third']);
    });

    test('entries this build does not know are kept', () async {
      final t = await stopped();
      final json = saved();
      final mine = {...(json['heldTitles'] as List).single as Map<String, Object?>, 'later': 1};
      final odd = [
        'text',
        {'binder': 'aaaaaaaaaaaaaaaa', 'page': 7, 'title': 'No page', 'was': ''},
        {'elsewhere': true, 'page': 'bbbbbbbbbbbbbbbb', 'title': 'No place', 'was': 'x'},
        {'binder': 'aaaaaaaaaaaaaaaa', 'page': 'cccccccccccccccc', 'title': 'No titles', 'was': '', 'since': ['x', 1]},
      ];
      binders().writeAsStringSync(jsonEncode({...json, 'heldTitles': [mine, ...odd]}));
      final again = make();
      await again.load();
      await again.addBinder((Directory(at('More'))..createSync()).path);
      await again.flush();
      expect(saved()['heldTitles'], [mine, ...odd]);
      questions(again, answer: true);
      await again.removeBinder(byId(again, t.id).path);
      await again.flush();
      expect(saved()['heldTitles'], odd);
      await close(again);
      binders().writeAsStringSync(jsonEncode({...saved(), 'heldTitles': {'later': 'form'}}));
      final third = make();
      await third.load();
      await third.addBinder((Directory(at('Most'))..createSync()).path);
      await third.flush();
      expect(saved()['heldTitles'], {'later': 'form'});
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
    Future<String> titleNow(String page) async => readPage(await textWhenThere(File('${at('New')}$sep$page.canvas'))).meta.title;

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
      expect((await titleNow(t.page), await titleNow(t.sub)), ('Kept', 'Kept below'));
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

    test('an edit kept while the only other folder is a known copy: not put into the copy after a restart either', () async {
      final t = await started();
      twin('Copy', t.id);
      final copy = File('${at('Old')}$sep${t.page}.canvas').copySync('${at('Copy')}$sep${t.page}.canvas');
      final was = copy.readAsStringSync();
      await t.nb.discoverBinders();
      expect(t.nb.binderAlsoIn(at('Old')), hasLength(1));
      await keep(t, t.page, 'Kept');
      Directory(at('Old')).renameSync('${root.path}${sep}gone');
      await t.nb.checkFolders();
      await close(t.nb);

      final again = make();
      await again.load();
      for (var i = 0; i < 2; i++) {
        await again.checkFolders();
        await again.discoverBinders();
      }
      expect(copy.readAsStringSync(), was);
      expect(keptFor(), ['Old']);
      stillAway(again, t.id, 'the other folder is a copy');
    });

    // Titles and cover changes that wait go where kept edits would.
    for (final (what, restarted) in [('cover change', false), ('title', false), ('title', true)]) {
      for (final copy in [true, false]) {
        final where = copy ? 'is not put into a copy that was there before' : 'goes with the folder under its new name';
        test('a $what that waits $where${restarted ? ', after a restart either' : ''}', () async {
          final t = await started();
          var nb = t.nb;
          if (copy) {
            twin('Copy', t.id);
            File('${at('Old')}$sep${t.page}.canvas').copySync('${at('Copy')}$sep${t.page}.canvas');
            await nb.discoverBinders();
            expect(nb.binderAlsoIn(at('Old')), hasLength(1));
          }
          if (what == 'cover change') {
            registerCoordinator(root.path, _Refuser((w) => w.intents.any((i) => i.path.contains('noted-binder'))));
            await nb.updateBinder(at('Old'), description: 'Typed');
            expect(nb.coverPendingCountForTest(at('Old')), 1);
            unregisterCoordinator(root.path);
          }
          final away = '${root.path}${sep}gone';
          Directory(at('Old')).renameSync(away);
          if (what == 'title') {
            expect(nb.holdTitle(t.page, 'Typed', nb.pageTitleOf(t.page)!, awayIn: t.id), isTrue);
            await nb.flush();
          }
          if (restarted) {
            await close(nb);
            nb = make();
            await nb.load();
          }
          if (!copy) Directory(away).renameSync(at('New'));
          for (var i = 0; i < 2; i++) {
            await nb.checkFolders();
            await nb.discoverBinders();
          }
          await nb.flush();
          final folder = copy ? 'Copy' : 'New';
          String now(String folder) => what == 'title'
              ? readPage(File('${at(folder)}$sep${t.page}.canvas').readAsStringSync()).meta.title
              : Binder.parse(File('${at(folder)}$sep$binderFileName').readAsStringSync()).description;
          if (!copy) {
            expect(last(byId(nb, t.id).path), 'New');
            await realIoUntil(() => nb.heldTitleOf(t.page) == null && nb.coverPendingCountForTest(at('New')) == 0, 'the $what');
            await nb.flush();
            expect(now(folder), 'Typed');
            return;
          }
          stillAway(nb, t.id, 'the other folder is a copy');
          expect(now('Copy'), isNot('Typed'));
          Directory(away).renameSync(at('Old'));
          await nb.checkFolders();
          await realIoUntil(() => nb.heldTitleOf(t.page) == null && nb.coverPendingCountForTest(at('Old')) == 0, 'the $what in its own folder');
          await nb.flush();
          expect(now('Old'), 'Typed');
          expect(now('Copy'), isNot('Typed'));
        });
      }
    }

    // What tells a copy from the renamed folder after a restart is saved in `binders.json`.
    group('after a restart', () {
      late ({Notebook nb, String page, String sub, String id}) t;
      late File copy;
      late String was;

      File pageIn(String folder) => File('${at(folder)}$sep${t.page}.canvas');
      Map<String, Object?>? record() => (saved()['keptCopies'] as Map<String, Object?>?)?[t.id] as Map<String, Object?>?;
      void put(Object? value) {
        final all = saved()..remove('keptCopies');
        if (value != null) all['keptCopies'] = value;
        binders().writeAsStringSync(jsonEncode(all));
      }

      Future<void> copied() async {
        twin('Copy', t.id);
        copy = pageIn('Old').copySync(pageIn('Copy').path);
        was = copy.readAsStringSync();
        await t.nb.discoverBinders();
        expect(t.nb.binderAlsoIn(at('Old')), hasLength(1));
      }

      void oldGoes() => Directory(at('Old')).renameSync('${root.path}${sep}gone');

      // A new start, with two looks. [plain]: folders have no identity there.
      Future<Notebook> again({bool plain = false}) async {
        if (opened.contains(t.nb)) await close(t.nb);
        final nb = make();
        if (plain) nb.knownCopiesForTest.identityOf = (_) => null;
        await nb.load();
        for (var i = 0; i < 2; i++) {
          await nb.checkFolders();
          await nb.discoverBinders();
        }
        return nb;
      }

      void waits(Notebook nb, String folder, String why) {
        stillAway(nb, t.id, why);
        expect(keptFor(), ['Old'], reason: why);
        expect(readPage(pageIn(folder).readAsStringSync()).meta.title, isNot('Kept'), reason: why);
      }

      setUp(() async => t = await started());

      test('a copy that got another name meanwhile is still a copy', () async {
        await copied();
        await keep(t, t.page, 'Kept');
        await t.nb.checkFolders();
        expect(((record()!['copies'] as List).single as Map)['path'], at('Copy'));
        oldGoes();
        await close(t.nb);
        renameOnDisk('Copy', 'Copy 2');
        waits(await again(), 'Copy 2', 'a renamed copy');
      });

      test('a copy that got another name in the session is still a copy, with or without an identity', () async {
        await copied();
        await keep(t, t.page, 'Kept');
        for (final plain in [false, true]) {
          if (plain) {
            t.nb.knownCopiesForTest.identityOf = (_) => null;
            await t.nb.discoverBinders();
          }
          oldGoes();
          renameOnDisk('Copy', 'Copy 2');
          await t.nb.checkFolders();
          waits(t.nb, 'Copy 2', 'plain: $plain');
          renameOnDisk('Copy 2', 'Copy');
          if (plain) break;
          await t.nb.recoveryStoreForTest!.transaction((tx) => tx.delete(t.nb.recoveryStoreForTest!.indexEntries.single));
          Directory('${root.path}${sep}gone').renameSync(at('Old'));
          await t.nb.checkFolders();
          await keep(t, t.page, 'Kept');
        }
      });

      test('the folder itself under another name gets the edit', () async {
        await copied();
        await keep(t, t.page, 'Kept');
        await t.nb.checkFolders();
        await close(t.nb);
        copy.parent.deleteSync(recursive: true);
        renameOnDisk('Old', 'New');
        final nb = await again();
        expect(last(byId(nb, t.id).path), 'New');
        expect(await titleNow(t.page), 'Kept');
        expect(entries(), isEmpty);
        expect(record(), isNull);
      });

      test('no record, or one that can\'t be read: the edit waits, also for a folder that was only renamed', () async {
        await keep(t, t.page, 'Kept');
        await t.nb.checkFolders();
        final good = record()!;
        expect(good['folder'], isA<String>());
        await close(t.nb);
        renameOnDisk('Old', 'New');
        final folder = good['folder'];
        for (final bad in <Object?>[
          null,
          'x',
          <Object?>[],
          <String, Object?>{},
          {t.id: null},
          {t.id: <Object?>[]},
          {t.id: {'folder': folder}},
          {t.id: {'copies': <Object?>[]}},
          {t.id: {'folder': 7, 'copies': <Object?>[]}},
          {t.id: {'folder': null, 'copies': <Object?>[]}},
          {t.id: {'folder': folder, 'copies': 'x'}},
          {t.id: {'folder': folder, 'copies': <Object?>[{'path': 7, 'folder': null}]}},
          {t.id: {'folder': folder, 'copies': <Object?>[{'path': at('Copy')}]}},
        ]) {
          put(bad);
          final nb = make();
          await nb.load();
          await nb.checkFolders();
          waits(nb, 'New', '$bad');
          await close(nb);
        }
        put({t.id: good});
        final nb = make();
        await nb.load();
        await nb.checkFolders();
        expect((last(byId(nb, t.id).path), await titleNow(t.page)), ('New', 'Kept'), reason: 'the record as it was');
      });

      for (final before in [false, true]) {
        test('the copy could not be saved${before ? ', over a record from before it was there' : ''}: the edit waits', () async {
          if (before) {
            await keep(t, t.page, 'Kept');
            await t.nb.checkFolders();
            expect(record()!['copies'], isEmpty);
          }
          registerCoordinator(root.path, _Refuser((w) => w.intents.any((i) => i.path.endsWith('binders.json.tmp'))));
          await copied();
          if (!before) await keep(t, t.page, 'Kept');
          await t.nb.checkFolders();
          oldGoes();
          await t.nb.checkFolders();
          expect(record()?['copies'], before ? isEmpty : null);
          unregisterCoordinator(root.path);
          waits(await again(), 'Copy', 'nothing on disk tells of the copy');
          expect(copy.readAsStringSync(), was);
        });
      }

      test('a folder without an identity: the edit waits, also for one that was only renamed', () async {
        t.nb.knownCopiesForTest.identityOf = (_) => null;
        await t.nb.checkFolders();
        await close(t.nb);
        final nb = make();
        nb.knownCopiesForTest.identityOf = (_) => null;
        await nb.load();
        t = (nb: nb, page: t.page, sub: t.sub, id: t.id);
        await keep(t, t.page, 'Kept');
        await nb.checkFolders();
        expect(record(), {'folder': null, 'copies': <Object?>[]});
        await close(nb);
        renameOnDisk('Old', 'New');
        waits(await again(plain: true), 'New', 'no identity');
      });

      // The way out of a folder that can't be told from a copy: the user opens it.
      for (final what in ['edit', 'title']) {
        for (final where in ['beside the old one', 'in another folder']) {
          test('the user opens the folder $where that the $what waits for: asked, then it goes in', () async {
            if (what == 'edit') await keep(t, t.page, 'Kept');
            final to = where == 'in another folder' ? '${root.path}${sep}Else${sep}New' : at('New');
            Directory(to).parent.createSync(recursive: true);
            Directory(at('Old')).renameSync(to);
            if (what == 'title') {
              expect(t.nb.holdTitle(t.page, 'Kept', t.nb.pageTitleOf(t.page)!, awayIn: t.id), isTrue);
              await t.nb.flush();
            }
            await close(t.nb);
            put(null);
            final nb = await again();
            stillAway(nb, t.id, 'nothing tells it from a copy');
            expect(nb.keptEditsHolds, isEmpty, reason: 'no row offers to open it');

            final asked = <(UserQuestion, String)>[];
            var answer = false;
            nb.questioner = (q, title) async {
              asked.add((q, title));
              return answer;
            };
            await expectLater(nb.addBinderChecked(to, create: false), throwsA(isA<LeaveCancelled>()));
            stillAway(nb, t.id, 'Cancel');
            answer = true;
            final r = await nb.addBinderChecked(to, create: false);
            expect((r.section.path, r.section.available, r.added), (to, true, false));
            expect({for (final a in asked) a.$1}, {UserQuestion.openWhereChangesWait});
            expect(asked.first.$2, what == 'edit' ? contains('1 page of "Old"') : contains('"Old"'));
            await realIoUntil(() => nb.heldTitleOf(t.page) == null, 'the title');
            await nb.flush();
            expect(readPage(File('$to$sep${t.page}.canvas').readAsStringSync()).meta.title, 'Kept');
            if (what == 'edit') expect(entries(), isEmpty);
            expect(listedOnDisk(), ['First', 'New', 'Third'], reason: 'in its place');
          });
        }
      }

      test('the user opens the copy that is all there is: asked, then the edit and a cover change go in', () async {
        await copied();
        await keep(t, t.page, 'Kept');
        registerCoordinator(root.path, _Refuser((w) => w.intents.any((i) => i.path.contains('noted-binder'))));
        await t.nb.updateBinder(at('Old'), description: 'Typed');
        unregisterCoordinator(root.path);
        oldGoes();
        await t.nb.checkFolders();
        waits(t.nb, 'Copy', 'a known copy');
        t.nb.questioner = (_, _) async => true;
        await t.nb.addBinderChecked(at('Copy'), create: false);
        await realIoUntil(() => t.nb.coverPendingCountForTest(at('Copy')) == 0, 'the cover change');
        await t.nb.flush();
        expect(readPage(copy.readAsStringSync()).meta.title, 'Kept');
        expect(Binder.parse(File('${at('Copy')}$sep$binderFileName').readAsStringSync()).description, 'Typed');
      });

      test('the folder the user opens lacks the page an edit waits for: it says what to do, and the edit stays', () async {
        await keep(t, t.page, 'Kept');
        await close(t.nb);
        renameOnDisk('Old', 'New');
        pageIn('New').deleteSync();
        final nb = await again();
        nb.questioner = (_, _) async => true;
        await expectLater(
          nb.addBinderChecked(at('New'), create: false),
          throwsA(isA<NotebookException>().having((e) => e.message, 'message', allOf(contains('Try again'), contains('remove it from the sidebar first')))),
        );
        stillAway(nb, t.id, 'the page is not there');
        expect(keptFor(), ['Old']);
      });

      test('the user opens the copy on purpose: it is listed, and the edit stays the old folder\'s', () async {
        await copied();
        await keep(t, t.page, 'Kept');
        oldGoes();
        await t.nb.checkFolders();
        final nb = await again();
        waits(nb, 'Copy', 'the copy');
        nb.questioner = (_, _) async => true;
        await nb.removeBinder(at('Old'));
        final opened = await nb.addBinderChecked(at('Copy'), create: false, expectId: t.id);
        expect((opened.added, opened.section.available), (true, true));
        await nb.checkFolders();
        expect((last(byId(nb, t.id).path), byId(nb, t.id).available), ('Copy', true));
        expect(copy.readAsStringSync(), was);
        expect(keptFor(), ['Old']);
        expect(record(), isNull, reason: 'nothing is kept for the folder it is listed in');
      });

      test('the folder comes back: it gets the edit, and the record goes', () async {
        await copied();
        await keep(t, t.page, 'Kept');
        oldGoes();
        await t.nb.checkFolders();
        final nb = await again();
        expect(record()!['copies'], hasLength(1), reason: 'kept over the restart');
        Directory('${root.path}${sep}gone').renameSync(at('Old'));
        await nb.checkFolders();
        await nb.checkFolders();
        expect(readPage(pageIn('Old').readAsStringSync()).meta.title, 'Kept');
        expect(entries(), isEmpty);
        expect(saved().containsKey('keptCopies'), isFalse);
        expect(copy.readAsStringSync(), was);
      });

      test('the record is saved on leaving, and goes with the binder', () async {
        await copied();
        expect(record(), isNull, reason: 'nothing is kept');
        await keep(t, t.page, 'Kept');
        expect(await t.nb.prepareToExit(), isTrue);
        expect(record()!['copies'], hasLength(1));
        oldGoes();
        final nb = await again();
        nb.questioner = (_, _) async => true;
        await nb.removeBinder(at('Old'));
        expect(saved().containsKey('keptCopies'), isFalse);
      });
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
      expect((await titleNow(t.page), await titleNow(t.sub)), ('Kept', 'New page'));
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
      expect(await titleNow(t.page), 'Kept');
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
      expect((await titleNow(t.page), await titleNow(t.sub)), ('Kept', 'Late'));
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
      expect(await titleNow(t.page), 'Kept');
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
      expect(await titleNow(t.page) == 'Kept' || entries().any((f) => f.readAsStringSync().contains('Kept')), isTrue);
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
      expect(await titleNow(t.page), 'Kept');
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
        expect((last(byId(t.nb, t.id).path), await titleNow(t.page)), ('New', 'Kept'));
        expect(entries(), isEmpty);
        await t.nb.rename(t.page, 'Later');
        await startAgain();
        expect(await titleNow(t.page), 'Later');
      });

      test('and the page can\'t be written: both entries stay, also over a start, and the edit lands once', () async {
        refused.add('${t.page}.canvas');
        await t.nb.checkFolders();
        await t.nb.recoverNowForTest();
        await t.nb.checkFolders();
        expect(keptFor(), ['New', 'Old']);
        await startAgain();
        expect(await titleNow(t.page), 'Kept');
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
          expect(await titleNow(t.page), isNot(anyOf('Kept', 'Newer')));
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

      test('and the copy goes away from outside: its old entry stays, and lands when the folder is opened after a start', () async {
        final copy = await waiting();
        copy.file.deleteSync();
        await t.nb.recoverNowForTest(); // lists recovery
        await t.nb.checkFolders();
        expect(keptFor(), ['Old'], reason: 'the only one with the edit');
        await close(t.nb);
        unregisterCoordinator(root.path);
        final nb = make();
        await nb.load();
        await nb.checkFolders();
        // Nothing saved says that it is the binder's own folder, so the user does.
        stillAway(nb, t.id, 'no record');
        expect(keptFor(), ['Old']);
        nb.questioner = (_, _) async => true;
        await nb.addBinderChecked(at('New'), create: false, expectId: t.id);
        await nb.checkFolders();
        expect(await titleNow(t.page), 'Kept');
        expect(entries(), isEmpty);
      });

      test('and the copy goes away from outside, while another binder has a file of its key there: both entries stay', () async {
        final copy = await waiting();
        final theirs = File(copy.file.path.replaceFirst('.entry', '_dup2.entry'));
        final text = jsonEncode({...jsonDecode(copy.file.readAsStringSync()) as Map<String, Object?>, 'binder': 'another'});
        theirs.writeAsStringSync(text);
        copy.file.deleteSync(); // another program
        await t.nb.recoverNowForTest(); // lists recovery
        for (var i = 0; i < 3; i++) {
          await t.nb.checkFolders();
          expect(keptFor(), ['New', 'Old'], reason: 'only the old one has the edit for its own binder');
        }
        expect(theirs.readAsStringSync(), text);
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
        expect((ran, await titleNow(t.page)), (true, 'Kept'));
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
        expect(await titleNow(t.page), 'Kept');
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

    test('a delete that can still be undone keeps the old folder, and the binder is found again once it is let go', () async {
      final t = await started();
      final d = await t.nb.delete(t.page);
      renameOnDisk('Old', 'New');
      await t.nb.checkFolders();
      stillAway(t.nb, t.id, 'Undo is offered');
      await expectLater(t.nb.undoDelete(d), throwsA(isA<PagesNotRestoredException>()));
      expect(t.nb.isHeldDelete(d), isTrue);
      t.nb.discardDeleted(d);
      for (var i = 0; i < 4 && last(byId(t.nb, t.id).path) != 'New'; i++) {
        await t.nb.checkFolders();
      }
      expect(last(byId(t.nb, t.id).path), 'New');
      expect(byId(t.nb, t.id).available, isTrue);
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
