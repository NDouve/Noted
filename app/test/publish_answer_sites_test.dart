// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Every place of the app that publishes or moves a user's file, when the answer
// is lost: (a) it landed; (b) it landed and a newer version replaced it before
// anything looked; (c) it did not land. Each ends applied once, or told as
// unknown and not written again. The core's own sites are in noted_core's
// publish_answer_test, the MCP server's in its closed_test, the AI's and the
// steward's in ai_write_test and steward_app_test.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/export/export_write.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/page_attachments.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart' show AttachmentRef, verifyAttachment;
import 'package:noted_canvas/noted_canvas.dart' show AttachmentState, CopySource;
import 'package:noted_core/noted_core.dart';

// ignore: implementation_imports
import 'package:noted_core/src/storage/exclusive_publish.dart' show nonLinkPublisher;

import 'support/settle_saves.dart';
import 'support/lost_publish.dart';
import 'support/notebook_folder.dart';
import 'support/same_path.dart';
import 'support/user_move.dart';
import 'support/working_copies.dart';

void main() {
  late Directory root;
  late Directory pages;
  final opened = <Notebook>[];
  final sep = Platform.pathSeparator;

  setUp(() {
    root = Directory(Directory.systemTemp.createTempSync('noted_lost').resolveSymbolicLinksSync());
    pages = Directory('${root.path}${sep}pages')..createSync();
  });
  tearDown(() async {
    keepAnswers();
    for (final nb in opened) {
      await nb.flush();
      nb.dispose();
    }
    opened.clear();
    await deleteTestFolder(root);
  });

  Directory sub(String name) => Directory('${root.path}$sep$name')..createSync(recursive: true);
  List<String> names(Directory d) => [for (final e in d.listSync()) e.path.split(RegExp(r'[\\/]')).last]..sort();
  List<String> pagesIn(Directory d) => [for (final n in names(d)) if (n.endsWith('.canvas')) n];
  String titleIn(String path) => readPage(File(path).readAsStringSync()).meta.title;
  // Their version of a page: made from the one that landed.
  String theirPage(String mine) {
    final p = readPage(mine);
    return writePage(p.withMeta(p.meta.withTitle('${p.meta.title} theirs')));
  }

  Future<Notebook> started({Future<String?> Function()? pick, bool recovery = false, void Function(Notebook nb)? beforeLoad}) async {
    final nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}${sep}app${sep}binders.json'),
      templatesDirectory: Directory('${root.path}${sep}app${sep}templates'),
      recoveryDirectory: recovery ? Directory('${root.path}${sep}rec') : null,
      pickFolder: pick,
    );
    opened.add(nb);
    beforeLoad?.call(nb);
    await loadAndReplay(nb);
    await nb.flush();
    return nb;
  }

  // The message of what [call] threw; '' when it ended.
  Future<String> told(Future<Object?> Function() call) async {
    try {
      await call();
      return '';
    } on NotebookException catch (e) {
      return e.message;
    }
  }

  for (final taken in [false, true]) {
    final how = taken ? 'says taken' : 'throws';

    group('a publish that $how', () {
      test('new page: made once; replaced: "may have been saved", and no second page', () async {
        final nb = await started();
        final before = pagesIn(pages);
        var sent = loseNextPublish((to) => to.endsWith('.canvas'), Lost.landed, saysTaken: taken);
        expect(await told(nb.createPage), '');
        expect(sent, hasLength(1));
        expect(pagesIn(pages), hasLength(before.length + 1));
        sent = loseNextPublish((to) => to.endsWith('.canvas'), Lost.replaced, saysTaken: taken, newer: theirPage);
        expect(await told(nb.createPage), contains('may have been saved'));
        await nb.checkFile(sent.first);
        expect(sent, hasLength(1));
        expect(titleIn(sent.single), endsWith('theirs'));
        expect(pagesIn(pages), hasLength(before.length + 2));
      });

      test('a closed page: the change is applied once, also under a newer version', () async {
        for (final lost in [Lost.landed, Lost.replaced]) {
          final nb = await started();
          final id = await nb.createPage();
          await nb.createPage();
          await nb.flush();
          final path = '${pages.path}$sep$id.canvas';
          final sent = loseNextPublish(isAt(path), lost, saysTaken: taken, newer: theirPage);
          final said = await told(() => nb.rename(id, 'Mine'));
          keepAnswers();
          await nb.flush();
          expect(sent, hasLength(1), reason: lost.name);
          expect(titleIn(path), lost == Lost.landed ? 'Mine' : 'Mine theirs');
          expect(said, lost == Lost.landed ? '' : contains('may have been saved'));
        }
      });

      test('Undo of a delete: back once; replaced: told, no copy beside, and the page stays held', () async {
        final nb = await started();
        final id = await nb.createPage();
        await nb.createPage();
        await nb.rename(id, 'Mine');
        await nb.flush();
        for (final lost in [Lost.landed, Lost.replaced]) {
          final deleted = await nb.delete(id);
          final sent = loseNextPublish((to) => to.endsWith('.canvas'), lost, saysTaken: taken, newer: theirPage);
          final said = await told(() => nb.undoDelete(deleted));
          expect(sent, hasLength(1), reason: lost.name);
          expect(pagesIn(pages).where((n) => n.startsWith(id)), ['$id.canvas']);
          expect(said, lost == Lost.landed ? '' : contains('"Mine" may have been written back'));
          keepAnswers();
        }
      });

      test('Undo beside another file: one copy, also when it was replaced', () async {
        final nb = await started();
        final id = await nb.createPage();
        await nb.createPage();
        await nb.flush();
        final deleted = await nb.delete(id);
        File('${pages.path}$sep$id.canvas').writeAsStringSync('not a page');
        final sent = loseNextPublish((to) => to.contains('-undo-'), Lost.replaced, saysTaken: taken, newer: theirPage);
        await told(() => nb.undoDelete(deleted));
        expect(sent, hasLength(1));
      });

      test('Save a copy elsewhere: one copy; replaced: "may have been saved"', () async {
        final dest = sub('dest');
        final nb = await started(pick: () async => dest.path);
        loseNextPublish((to) => to.endsWith('.canvas'), Lost.landed, saysTaken: taken);
        expect(await told(nb.saveCopyElsewhere), '');
        expect(pagesIn(dest), hasLength(1));
        final sent = loseNextPublish((to) => to.endsWith('.canvas'), Lost.replaced, saysTaken: taken, newer: theirPage);
        expect(await told(nb.saveCopyElsewhere), contains('The copy may have been saved'));
        expect(sent, hasLength(1));
        expect(pagesIn(dest), hasLength(2));
      });

      test('a new binder: read as it is there', () async {
        final nb = await started();
        for (final lost in [Lost.landed, Lost.replaced]) {
          final folder = sub('Work ${lost.name}');
          final sent = loseNextPublish(
            (to) => to.endsWith(binderFileName),
            lost,
            saysTaken: taken,
            newer: (mine) => Binder.parse(mine).withTitle('Theirs').write(),
          );
          final section = await nb.addBinder(folder.path);
          expect(sent, hasLength(1));
          expect(section.binder!.title, lost == Lost.landed ? 'Work landed' : 'Theirs');
        }
      });

      test('a binder from a template: its binder file and its pages are told as unknown', () async {
        final nb = await started();
        final src = await nb.addBinder(sub('src').path);
        await nb.createPage(binderPath: src.path);
        await nb.flush();
        final t = await nb.saveBinderAsTemplate(src.path, name: 'Tpl');
        for (final (i, name) in [binderFileName, '.canvas'].indexed) {
          final target = sub('made$i');
          final sent = loseNextPublish((to) => to.startsWith(target.path) && to.endsWith(name), Lost.replaced, saysTaken: taken, newer: (m) => '$m ');
          final said = await told(() => nb.createBinderFromTemplate(t, target.path, openCover: false));
          expect(said, contains(i == 0 ? 'may have been created' : 'may have been saved'));
          expect(sent, hasLength(1));
          expect(File(sent.single).existsSync(), isTrue, reason: 'theirs stays');
          keepAnswers();
        }
        final ok = sub('ok');
        loseNextPublish((to) => to.startsWith(ok.path) && to.endsWith('.canvas'), Lost.landed, saysTaken: taken);
        expect(await told(() => nb.createBinderFromTemplate(t, ok.path, openCover: false)), '');
        expect(pagesIn(ok), hasLength(1));
      });

      test('a template: saved once; replaced: "may have been saved"', () async {
        final nb = await started();
        final dir = Directory('${root.path}${sep}app${sep}templates');
        loseNextPublish((to) => to.endsWith('.notedtemplate'), Lost.landed, saysTaken: taken);
        expect(await told(() => nb.savePageAsTemplate(nb.currentId!, name: 'One')), '');
        expect(names(dir), hasLength(1));
        final sent = loseNextPublish((to) => to.endsWith('.notedtemplate'), Lost.replaced, saysTaken: taken);
        expect(await told(() => nb.savePageAsTemplate(nb.currentId!, name: 'Two')), contains('The template may have been saved'));
        expect(sent, hasLength(1));
        expect(File(sent.single).readAsStringSync(), 'theirs');
      });

      test('Put back a binder file: once; replaced: told, and the copy is kept', () async {
        final nb = await started();
        for (final lost in [Lost.landed, Lost.replaced]) {
          final folder = sub('Back ${lost.name}');
          final section = await nb.addBinder(folder.path);
          await nb.flush();
          final file = File('${folder.path}$sep$binderFileName');
          // An interrupted write: its temporary file is there, the binder file isn't.
          final copy = BinderStore(folder).newTempFile();
          await userMove(file, copy.path);
          await nb.checkBinderFile(file.path);
          final row = nb.binderCopyRows(nb.binders.firstWhere((b) => b.path == section.path)).single;
          final sent = loseNextPublish(isAt(file.path), lost, saysTaken: taken, newer: (m) => Binder.parse(m).withTitle('Theirs').write());
          final said = await told(() => nb.putBackBinderCopy(section.path, row.path));
          expect(sent, hasLength(1));
          expect(said, lost == Lost.landed ? '' : contains('may have been put back'));
          expect(copy.existsSync(), lost == Lost.replaced);
          keepAnswers();
        }
      });

      test('an old recovery entry: converted once; replaced: reported, and not converted again', () async {
        for (final lost in [Lost.landed, Lost.replaced]) {
          final rec = sub('rec ${lost.name}');
          _legacy(rec, NotedPage.create(PageMeta.create(id: 'p1', title: 'old', order: 0)), DateTime.utc(2026, 10, 25));
          final sent = loseNextPublish((to) => to.endsWith('.entry'), lost, saysTaken: taken);
          final store = RecoveryStore(rec, windows: false);
          final first = await store.list();
          final again = await store.list();
          expect(sent, hasLength(1), reason: lost.name);
          expect(names(rec).where((n) => n.endsWith('.entry')), hasLength(1));
          if (lost == Lost.landed) {
            expect(first.problems, isEmpty);
            expect(again.entries.single.page.meta.title, 'old');
          } else {
            expect(first.problems.join(), contains('may have been converted'));
            expect(names(rec).where((n) => n.endsWith('.json')), hasLength(1), reason: 'the old entry is kept');
          }
          keepAnswers();
        }
      });

      test('a kept edit replayed into its page: written once, and never over a newer version', () async {
        for (final gone in [false, true]) {
          final nb = await started(recovery: true);
          final id = await nb.createPage();
          await nb.createPage();
          await nb.rename(id, 'Old');
          await nb.flush();
          final path = '${pages.path}$sep$id.canvas';
          final text = File(path).readAsStringSync();
          final old = readPage(text);
          await nb.recoveryStoreForTest!.write(
            folder: pages.path,
            page: old.withMeta(old.meta.withTitle('Mine')),
            baseText: text,
            time: DateTime.now().toUtc(),
          );
          if (gone) await userDelete(File(path));
          final sent = loseNextPublish(isAt(path), Lost.replaced, saysTaken: taken, newer: theirPage);
          await nb.recoverNowForTest();
          expect(sent, hasLength(1), reason: 'gone: $gone');
          expect(titleIn(path), 'Mine theirs');
          keepAnswers();
        }
      });

      test('an export under a new or a taken name: exported, or "may have been exported"', () async {
        for (final old in [false, true]) {
          for (final lost in [Lost.landed, Lost.replaced]) {
            final dir = sub('out $old ${lost.name}');
            final target = '${dir.path}${sep}out.txt';
            if (old) File(target).writeAsStringSync('old');
            final sent = loseNextPublish(isAt(target), lost, saysTaken: taken);
            final w = ExportWriter(askReplace: (_) async => true, askPutBack: (_, _) async => true);
            final r = await w.write(target, () async => Uint8List.fromList(utf8.encode('mine')));
            expect(r.message, startsWith(lost == Lost.landed ? 'Exported out.txt.' : 'out.txt may have been exported'));
            expect(sent, hasLength(1));
            expect(File(target).readAsStringSync(), lost == Lost.landed ? 'mine' : 'theirs');
          }
        }
      });

      test('an attachment: judged by its content, never written over', () async {
        final bytes = Uint8List.fromList(List.generate(40, (i) => i));
        final hash = contentHash(bytes);
        for (final lost in [Lost.landed, Lost.replaced]) {
          final from = sub('from ${lost.name}'), to = sub('to ${lost.name}');
          final src = File('${from.path}$sep$hash.bin')..writeAsBytesSync(bytes);
          final target = '${to.path}$sep$hash.bin';
          final sent = loseNextPublish(isAt(target), lost, saysTaken: taken);
          final r = AttachmentCopy();
          Object? error;
          try {
            await copyAttachmentFile(src, target, '$hash.bin', r);
          } on FileSystemException catch (e) {
            error = e;
          }
          if (lost == Lost.landed) {
            expect(error, isNull);
            expect(r.verified, hasLength(1));
            expect(sent, hasLength(1));
          } else {
            // Theirs doesn't hold the hash in its name: kept under a name of its own.
            expect(names(to).any((n) => File('${to.path}$sep$n').readAsStringSync() == 'theirs'), isTrue);
          }
          expect(src.readAsBytesSync(), bytes);
        }
      });
    });
  }

  group('a publish that did not land', () {
    test('new page, rename, copy, template: a failure, and the next try works', () async {
      final dest = sub('dest');
      final nb = await started(pick: () async => dest.path);
      final id = await nb.createPage();
      await nb.createPage();
      await nb.flush();
      final before = pagesIn(pages);
      for (final (at, call) in <(bool Function(String), Future<Object?> Function())>[
        ((to) => to.endsWith('.canvas'), nb.createPage),
        ((to) => to.endsWith('.canvas'), nb.saveCopyElsewhere),
        ((to) => to.endsWith('.notedtemplate'), () => nb.savePageAsTemplate(id, name: 'T')),
      ]) {
        loseNextPublish(at, Lost.notLanded);
        await expectLater(call(), throwsA(isA<Exception>().having((e) => '$e', 'message', isNot(contains('may have been')))));
        expect(pagesIn(pages), before);
        expect(pagesIn(dest), isEmpty);
      }
      // A replace tries again by itself.
      loseNextPublish((to) => to.endsWith('$id.canvas'), Lost.notLanded);
      await nb.rename(id, 'Mine');
      expect(titleIn('${pages.path}$sep$id.canvas'), 'Mine');
      keepAnswers();
      await nb.createPage();
      expect(pagesIn(pages), hasLength(before.length + 1));
    });

    test('an export says that nothing was exported', () async {
      final target = '${sub('out').path}${sep}out.txt';
      loseNextPublish(isAt(target), Lost.notLanded);
      final w = ExportWriter(askReplace: (_) async => true, askPutBack: (_, _) async => true);
      final r = await w.write(target, () async => Uint8List.fromList(utf8.encode('mine')));
      expect(r.kind, ExportWriteKind.failed);
      expect(r.message, isNot(contains('may have been')));
      expect(File(target).existsSync(), isFalse);
    });
  });

  group('a move that lost its answer', () {
    test('a page: at its new place once, with what is there', () async {
      for (final replaced in [false, true]) {
        final nb = await started();
        final extra = sub('extra $replaced');
        final id = await nb.createPage();
        await nb.createPage();
        final x = await nb.createPage(folderPath: extra.path);
        await nb.rename(id, 'Mine');
        await nb.flush();
        File('${(Directory('${pages.path}$sep$id.assets')..createSync()).path}${sep}one.bin').writeAsBytesSync([1]);
        final to = '${extra.path}$sep$id.canvas';
        final moves = loseNextMove(isAt(to), replaced ? Lost.replaced : Lost.landed, replace: (p) => putTheirs(p, theirPage(File(p).readAsStringSync())));
        expect(await nb.move(id, parentId: x), isTrue);
        await nb.checkFile(to);
        await nb.flush();
        expect(moves, hasLength(1));
        expect(File('${pages.path}$sep$id.canvas').existsSync(), isFalse);
        expect(titleIn(to), replaced ? 'Mine theirs' : 'Mine');
        expect(nb.tree[id]?.title, replaced ? 'Mine theirs' : 'Mine');
        expect(File('${extra.path}$sep$id.assets${sep}one.bin').existsSync(), isTrue);
      }
    });

    test("a page's files folder: told when another folder is there, and nothing is moved again", () async {
      final nb = await started();
      final extra = sub('extra');
      final id = await nb.createPage();
      await nb.createPage();
      final x = await nb.createPage(folderPath: extra.path);
      await nb.flush();
      File('${(Directory('${pages.path}$sep$id.assets')..createSync()).path}${sep}one.bin').writeAsBytesSync([1]);
      final notices = <String>[];
      final sub_ = nb.attachmentNotices.listen(notices.add);
      addTearDown(sub_.cancel);
      final moves = loseNextMove(
        (p) => p.endsWith('$id.assets'),
        Lost.replaced,
        replace: (p) {
          Directory(p).renameSync('$p.gone');
          File('${(Directory(p)..createSync()).path}${sep}theirs.bin').writeAsBytesSync([2]);
        },
      );
      await nb.move(id, parentId: x);
      await Future<void>.delayed(Duration.zero);
      expect(moves, hasLength(1));
      expect(notices.join(), contains('may have been moved'));
      expect(names(Directory('${extra.path}$sep$id.assets')), ['theirs.bin']);
    });

    test('a damaged attachment set aside: its aside is checked, and the good copy takes the name', () async {
      final bytes = Uint8List.fromList(List.generate(40, (i) => i));
      final hash = contentHash(bytes);
      final from = sub('from'), to = sub('to');
      final src = File('${from.path}$sep$hash.bin')..writeAsBytesSync(bytes);
      final target = File('${to.path}$sep$hash.bin')..writeAsBytesSync([9, 9]);
      final moves = loseNextMove((p) => p.contains(damagedMarker), Lost.landed);
      final r = AttachmentCopy();
      await copyAttachmentFile(src, target.path, '$hash.bin', r);
      expect(moves, hasLength(1));
      expect(target.readAsBytesSync(), bytes);
      expect(r.damagedKept.single.replaced, isTrue);
    });
  });

  // The rest of the rows, each in every case: (a) landed, (b) replaced, (c) not
  // landed; the first two with a throw and with "taken".
  final bytes = Uint8List.fromList(List.generate(40, (i) => i));
  final hash = contentHash(bytes);
  final hashName = '$hash.bin';
  // Whether a file anywhere under [d] holds [want].
  bool holds(Directory d, List<int> want) =>
      d.existsSync() && d.listSync(recursive: true).whereType<File>().any((f) => listEquals(f.readAsBytesSync(), want));
  final theirBytes = utf8.encode('theirs');

  for (final (lost, taken) in const [
    (Lost.landed, false),
    (Lost.landed, true),
    (Lost.replaced, false),
    (Lost.replaced, true),
    (Lost.notLanded, false),
  ]) {
    final not = lost == Lost.notLanded;
    final replaced = lost == Lost.replaced;

    group('${lost.name}, ${taken ? 'says taken' : 'throws'}:', () {
      test('a new settings list: there once; theirs is read; made at the next try', () async {
        final settings = File('${root.path}${sep}app${sep}binders.json');
        settings.parent.createSync(recursive: true);
        settings.writeAsStringSync('{oops');
        final nb = await started();
        var t = DateTime(2030);
        nb.now = () => t;
        await userDelete(settings);
        expect(await nb.retrySettings(), isFalse);
        t = t.add(const Duration(seconds: 31));
        const newer = '{"format":1,"binders":[],"binderIds":{},"x":"theirs"}';
        final sent = loseNextPublish(isAt(settings.path), lost, saysTaken: taken, newer: (_) => newer);
        expect(await nb.retrySettings(), lost == Lost.landed);
        expect(settings.existsSync(), !not);
        if (replaced) {
          expect(settings.readAsStringSync(), newer);
          expect(await nb.retrySettings(), isTrue);
          expect(settings.readAsStringSync(), contains('theirs'));
        }
        expect(sent, hasLength(1));
        if (not) {
          expect(await nb.retrySettings(), isFalse);
          t = t.add(const Duration(seconds: 31));
          expect(await nb.retrySettings(), isTrue);
          expect(settings.existsSync(), isTrue);
        }
        expect(names(settings.parent).where((n) => n.endsWith('.tmp')), isEmpty);
      });

      test('a new kept copy in recovery: written once, or "may have been written already"', () async {
        final rec = sub('rec');
        final store = RecoveryStore(rec, windows: false);
        final page = NotedPage.create(PageMeta.create(id: 'p1', title: 'Mine', order: 0));
        Future<Object> write() => store
            .transaction<Object>((tx) => tx.write(folder: '/Notes', page: page, baseText: null, time: DateTime.utc(2026), stillWanted: () => true))
            .then<Object>((e) => e, onError: (Object e) => e);
        final sent = loseNextPublish((to) => to.endsWith('.entry'), lost, saysTaken: taken);
        final r = await write();
        expect(sent, hasLength(1));
        if (replaced) {
          expect((r as RecoveryRefused).why, contains('may have been written already'));
          expect(File(sent.single).readAsStringSync(), 'theirs');
          expect(names(rec).where((n) => n.endsWith('.entry')), hasLength(1), reason: 'no second slot');
        } else {
          // Not landed: moved to the free name instead.
          expect(r, isA<RecoveryEntry>());
          expect((await store.list()).entries.single.page.meta.title, 'Mine');
        }
      });

      for (final keepsSource in not ? [false] : [false, true]) {
        test('the attachment sweep${keepsSource ? ', the leftover still there' : ''}: nothing is deleted on a guess', () async {
          final dir = sub('att');
          final left = File('${dir.path}$sep$hashName.77-3.tmp')..writeAsBytesSync(bytes);
          final target = '${dir.path}$sep$hashName';
          final sent = loseNextPublish(isAt(target), lost, saysTaken: taken, keepsSource: keepsSource);
          final r = AttachmentCopy();
          await sweepAttachmentLeftovers(dir, r);
          expect(sent, hasLength(1));
          if (replaced) {
            expect(File(target).readAsBytesSync(), theirBytes);
            // Gone only where the other writer wrote over it.
            expect(left.existsSync(), keepsSource);
            expect(holds(dir, bytes), keepsSource);
            expect(r.keptAside, [keepsSource ? left.path : target], reason: 'told');
          } else {
            expect(holds(dir, bytes), isTrue);
            expect(File(target).existsSync(), !not);
            expect(r.keptAside, not ? [left.path] : isEmpty);
          }
          await sweepAttachmentLeftovers(dir, AttachmentCopy());
          if (!replaced) expect(File(target).readAsBytesSync(), bytes);
          if (replaced) expect(File(target).readAsBytesSync(), theirBytes);
        });
      }

      test('a binder title: written once, and never over a newer one', () async {
        final nb = await started();
        final section = await nb.addBinder(sub('Work').path);
        await nb.flush();
        final file = File('${section.path}$sep$binderFileName');
        final sent = loseNextPublish(isAt(file.path), lost, saysTaken: taken, newer: (m) => Binder.parse(m).withTitle('Theirs').write());
        await told(() => nb.updateBinder(section.path, title: 'Mine'));
        expect(sent, hasLength(not ? 2 : 1));
        keepAnswers();
        await nb.checkBinderFile(file.path);
        await nb.flush();
        expect(Binder.parse(file.readAsStringSync()).title, replaced ? 'Theirs' : 'Mine');
      });

      test('a new attachment: in the folder once, or beside theirs', () async {
        final notices = <String>[];
        final store = PageAttachments(
          pageFolder: pages,
          pageId: 'p',
          storage: () => AttachmentStorage.folder,
          cacheDirectory: Directory('${root.path}${sep}cache'),
          onNotice: notices.add,
          opener: (_) async => true,
          workingCopies: testCopies(root),
          watch: false,
        );
        addTearDown(store.dispose);
        final dir = Directory('${pages.path}${sep}p.assets');
        loseNextPublish(isAt('${dir.path}$sep$hashName'), lost, saysTaken: taken);
        Object? error;
        try {
          await store.put(bytes, extension: 'bin');
        } on Exception catch (e) {
          error = e;
        }
        // Not landed: made exclusively and filled instead, for a volume without hard
        // links. A move on Windows needs none: there the caller is told, nothing is
        // left behind, and a second try works.
        if (not && Platform.isWindows) {
          expect(error, isA<FileSystemException>());
          expect(names(dir), isEmpty);
          await store.put(bytes, extension: 'bin');
        } else {
          expect(error, isNull);
        }
        expect(holds(dir, bytes), isTrue);
        if (replaced) {
          expect(holds(dir, theirBytes), isTrue);
          expect(notices, isNotEmpty);
        } else {
          expect(names(dir), [hashName]);
        }
      });

      if (not) {
        test('a new attachment, with a recovery folder: the bytes are kept in one of the two folders, and can be read', () async {
          final store = PageAttachments(
            pageFolder: pages,
            pageId: 'p',
            storage: () => AttachmentStorage.folder,
            cacheDirectory: Directory('${root.path}${sep}cache'),
            recoveryDirectory: sub('rec'),
            onNotice: (_) {},
            opener: (_) async => true,
            workingCopies: testCopies(root),
            watch: false,
          );
          addTearDown(store.dispose);
          loseNextPublish(isAt('${pages.path}${sep}p.assets$sep$hashName'), lost);
          final stored = await store.put(bytes, extension: 'bin');
          expect(holds(Platform.isWindows ? Directory('${root.path}${sep}rec') : pages, bytes), isTrue);
          expect((await store.readVerified(stored.fileName, size: bytes.length)).bytes, bytes);
        });
      }

      test('a kept copy put back by a read of the attachment: no bytes gone', () async {
        final dir = sub('pages${sep}p.assets');
        final kept = File('${dir.path}$sep$hashName${keptMarker}1-1')..writeAsBytesSync(bytes);
        final spare = File('${dir.path}$sep$hashName${keptMarker}1-2')..writeAsBytesSync(bytes);
        final store = PageAttachments(
          pageFolder: pages,
          pageId: 'p',
          storage: () => AttachmentStorage.folder,
          cacheDirectory: Directory('${root.path}${sep}cache'),
          onNotice: (_) {},
          opener: (_) async => true,
          workingCopies: testCopies(root),
          watch: false,
        );
        addTearDown(store.dispose);
        final target = File('${dir.path}$sep$hashName');
        final sent = loseNextPublish(isAt(target.path), lost, saysTaken: taken);
        final r = await store.readVerified(hashName, size: bytes.length);
        expect(sent, isNotEmpty);
        if (r.state == AttachmentState.ok) expect(r.bytes, bytes, reason: 'never theirs as ours');
        expect(holds(dir, bytes), isTrue);
        if (replaced) expect(holds(dir, theirBytes), isTrue);
        expect(kept.existsSync() || spare.existsSync(), isTrue, reason: 'one copy was moved at most');
        keepAnswers();
        final again = await store.readVerified(hashName, size: bytes.length);
        if (!replaced) expect(again.state, AttachmentState.ok);
        expect(holds(dir, bytes), isTrue);
      });

      for (final (what, name, target) in [
        ('named by its hash', hashName, hashName),
        ('with a name of its own', 'note.txt', 'note.txt'),
        ('left by a stopped write', '$hashName.77-3.tmp', hashName),
      ]) {
        test('landing a kept file $what: the kept one goes only when it is there', () async {
          final first = await started(recovery: true);
          final id = await first.createPage();
          await first.flush();
          first.dispose();
          opened.remove(first);
          final kept = sub('rec$sep$id.assets');
          File('${kept.path}$sep$name').writeAsBytesSync(bytes);
          final assets = Directory('${pages.path}$sep$id.assets');
          final at = '${assets.path}$sep$target';
          final sent = loseNextPublish(isAt(at), lost, saysTaken: taken);
          final nb = await started(recovery: true);
          expect(sent, isNotEmpty);
          expect(holds(kept, bytes) || holds(assets, bytes), isTrue);
          if (replaced) expect(holds(assets, theirBytes), isTrue);
          if (replaced && target == 'note.txt') {
            expect(sent, hasLength(1), reason: 'never tried again over theirs');
            expect(holds(kept, bytes), isTrue);
            expect(nb.recoveryProblems.join(), contains('note.txt'));
          }
          keepAnswers();
          await nb.checkFolders();
          await replayEnded(nb);
          expect(holds(kept, bytes) || holds(assets, bytes), isTrue);
          if (replaced) {
            expect(holds(assets, theirBytes), isTrue);
          } else {
            expect(File(at).readAsBytesSync(), bytes);
            expect(kept.existsSync(), isFalse);
          }
        });
      }

      test('Undo beside another file: one copy, or told that there is none', () async {
        final nb = await started();
        final id = await nb.createPage();
        await nb.createPage();
        await nb.flush();
        final deleted = await nb.delete(id);
        File('${pages.path}$sep$id.canvas').writeAsStringSync('not a page');
        final sent = loseNextPublish((to) => to.contains('-undo-'), lost, saysTaken: taken, newer: theirPage);
        final said = await told(() => nb.undoDelete(deleted));
        final copies = names(pages).where((n) => n.contains('-undo-') && n.endsWith('.canvas'));
        expect(copies, hasLength(1));
        // Not landed: tried again, under another name.
        expect(sent.toSet(), hasLength(not ? 2 : 1));
        expect(said, isNot(contains('may have been')));
      });

      test('the open page: saved once, and a newer version of it is not written over', () async {
        final nb = await started();
        final id = await nb.createPage();
        await nb.flush();
        final path = '${pages.path}$sep$id.canvas';
        final sent = loseNextPublish(isAt(path), lost, saysTaken: taken, newer: theirPage);
        await nb.rename(id, 'Mine').onError<Exception>((_, _) {});
        await nb.flush();
        expect(sent, isNotEmpty);
        keepAnswers();
        await nb.checkFile(path);
        await nb.flush();
        expect(titleIn(path), replaced ? 'Mine theirs' : 'Mine');
        expect(pagesIn(pages).where((n) => n.startsWith(id)), ['$id.canvas']);
      });

      // What was sent never was on screen: the older title there is no edit.
      test('a page opened while its header changes: the open page does not undo it', () async {
        final nb = await started();
        final id = await nb.createPage();
        final other = await nb.createPage();
        await nb.rename(id, 'Old');
        await nb.open(other);
        await nb.flush();
        final path = '${pages.path}$sep$id.canvas';
        nb.syncHook = (point, at) async {
          if (point != 'closed-update-read' || !samePath(at, path)) return;
          nb.syncHook = null;
          await nb.open(id);
        };
        final sent = loseNextPublish(isAt(path), lost, saysTaken: taken, newer: theirPage);
        await nb.rename(id, 'Mine').onError<Exception>((_, _) {});
        expect(nb.currentId, id, reason: 'set-up');
        expect(sent, isNotEmpty);
        keepAnswers();
        await nb.checkFile(path);
        await nb.flush();
        expect(titleIn(path), replaced ? 'Mine theirs' : 'Mine');
        expect(nb.current!.page.meta.title, replaced ? 'Mine theirs' : 'Mine');
      });

      test('a kept edit replayed: written once, or at a later try', () async {
        for (final gone in [false, true]) {
          final nb = await started(recovery: true);
          final id = await nb.createPage();
          await nb.createPage();
          await nb.rename(id, 'Old');
          await nb.flush();
          final path = '${pages.path}$sep$id.canvas';
          final text = File(path).readAsStringSync();
          final old = readPage(text);
          await nb.recoveryStoreForTest!.write(
            folder: pages.path,
            page: old.withMeta(old.meta.withTitle('Mine')),
            baseText: text,
            time: DateTime.now().toUtc(),
          );
          if (gone) await userDelete(File(path));
          final sent = loseNextPublish(isAt(path), lost, saysTaken: taken, newer: theirPage);
          await nb.recoverNowForTest();
          if (!not) expect(sent, hasLength(1), reason: 'gone: $gone');
          keepAnswers();
          await nb.recoverNowForTest();
          expect(titleIn(path), replaced ? 'Mine theirs' : 'Mine');
          expect(pagesIn(pages).where((n) => n.startsWith(id)), ['$id.canvas']);
        }
      });
    });
  }

  group('not landed:', () {
    test('Undo of a delete: told, and Undo again writes it', () async {
      final nb = await started();
      final id = await nb.createPage();
      await nb.createPage();
      await nb.flush();
      final deleted = await nb.delete(id);
      loseNextPublish((to) => to.endsWith('$id.canvas'), Lost.notLanded);
      final said = await told(() => nb.undoDelete(deleted));
      expect(said, isNot(contains('may have been')));
      keepAnswers();
      if (said.isNotEmpty) await nb.undoDelete(deleted);
      expect(pagesIn(pages).where((n) => n.startsWith(id)), hasLength(1));
    });

    test('a new binder and a binder from a template: a failure, never "may have been"', () async {
      final nb = await started();
      final src = await nb.addBinder(sub('src').path);
      await nb.createPage(binderPath: src.path);
      await nb.flush();
      final t = await nb.saveBinderAsTemplate(src.path, name: 'Tpl');
      for (final (i, name) in [binderFileName, '.canvas'].indexed) {
        final target = sub('made$i');
        loseNextPublish((to) => to.startsWith(target.path) && to.endsWith(name), Lost.notLanded);
        final said = await told(() => nb.createBinderFromTemplate(t, target.path, openCover: false));
        expect(said, allOf(isNotEmpty, isNot(contains('may have been'))));
        expect(names(target).where((n) => n.endsWith(name)), isEmpty);
        keepAnswers();
      }
      final folder = sub('new');
      loseNextPublish(isAt('${folder.path}$sep$binderFileName'), Lost.notLanded);
      final section = await nb.addBinder(folder.path);
      expect(section.status, isNot(BinderStatus.available), reason: 'listed, and told why it has no binder file');
      expect(section.reason, allOf(isNotEmpty, isNot(contains('may have been'))));
      expect(names(folder), isEmpty);
      keepAnswers();
      // Listed without a file: opened anew, it is made.
      await nb.removeBinder(folder.path);
      await nb.addBinder(folder.path);
      expect(File('${folder.path}$sep$binderFileName').existsSync(), isTrue);
    });

    test('a binder file from a template that landed: once', () async {
      for (final taken in [false, true]) {
        final nb = await started();
        final src = await nb.addBinder(sub('src $taken').path);
        await nb.flush();
        final t = await nb.saveBinderAsTemplate(src.path, name: 'Tpl');
        final target = sub('ok $taken');
        final sent = loseNextPublish(isAt('${target.path}$sep$binderFileName'), Lost.landed, saysTaken: taken);
        expect(await told(() => nb.createBinderFromTemplate(t, target.path, openCover: false)), '');
        expect(sent, hasLength(1));
        keepAnswers();
      }
    });

    test('Put back a binder file: a failure, the copy stays, and the next try works', () async {
      final nb = await started();
      final folder = sub('Back');
      final section = await nb.addBinder(folder.path);
      await nb.flush();
      final file = File('${folder.path}$sep$binderFileName');
      final text = file.readAsStringSync();
      final copy = BinderStore(folder).newTempFile();
      await userMove(file, copy.path);
      await nb.checkBinderFile(file.path);
      final row = nb.binderCopyRows(nb.binders.firstWhere((b) => b.path == section.path)).single;
      loseNextPublish(isAt(file.path), Lost.notLanded);
      Object? error;
      try {
        await nb.putBackBinderCopy(section.path, row.path);
      } on Exception catch (e) {
        error = e;
      }
      expect('$error', allOf(isNot('null'), isNot(contains('may have been'))));
      expect((copy.existsSync(), file.existsSync()), (true, false));
      keepAnswers();
      await nb.putBackBinderCopy(section.path, row.path);
      expect(file.readAsStringSync(), text);
    });

    test('an old recovery entry: kept, and converted at the next list', () async {
      final rec = sub('rec');
      _legacy(rec, NotedPage.create(PageMeta.create(id: 'p1', title: 'old', order: 0)), DateTime.utc(2026, 10, 25));
      loseNextPublish((to) => to.endsWith('.entry'), Lost.notLanded);
      final store = RecoveryStore(rec, windows: false);
      expect((await store.list()).problems.join(), isNot(contains('may have been')));
      final again = await store.list();
      expect(again.entries.single.page.meta.title, 'old');
      expect(names(rec).where((n) => n.endsWith('.entry')), hasLength(1));
    });

    test('an export over a file: the old one is back, also when its put-back lost the answer', () async {
      for (final back in [null, Lost.landed, Lost.replaced]) {
        final dir = sub('out ${back?.name}');
        final target = '${dir.path}${sep}out.txt';
        File(target).writeAsStringSync('old');
        final sent = loseNextPublish(isAt(target), Lost.notLanded);
        final first = nonLinkPublisher!;
        // Every publish of the export fails; the first one of the old file loses its answer.
        var lostBack = false;
        nonLinkPublisher = (from, to, hook, {retainLink = false}) {
          if (!samePath(to, target)) return first(from, to, hook, retainLink: retainLink);
          final old = File(from).readAsStringSync() == 'old';
          hook?.call();
          if (File(to).existsSync()) return false;
          if (old) File(from).renameSync(to);
          if (old && (back == null || lostBack)) return true;
          if (old) lostBack = true;
          if (old && back == Lost.replaced) putTheirs(to, 'theirs');
          throw FileSystemException('lost', to, const OSError('lost', 64));
        };
        final w = ExportWriter(askReplace: (_) async => true, askPutBack: (_, _) async => true);
        final r = await w.write(target, () async => Uint8List.fromList(utf8.encode('mine')));
        expect(sent, isEmpty);
        expect(r.kind, isNot(ExportWriteKind.exported));
        expect(File(target).readAsStringSync(), back == Lost.replaced ? 'theirs' : 'old');
        expect(holds(dir, utf8.encode('old')), back != Lost.replaced);
        keepAnswers();
      }
    });

    test('an attachment: not verified, and the source stays', () async {
      final from = sub('from'), to = sub('to');
      final src = File('${from.path}$sep$hashName')..writeAsBytesSync(bytes);
      final target = File('${to.path}$sep$hashName');
      loseNextPublish(isAt(target.path), Lost.notLanded);
      final r = AttachmentCopy();
      try {
        await copyAttachmentFile(src, target.path, hashName, r);
      } on FileSystemException {
        expect(r.verified, isEmpty);
      }
      expect(src.readAsBytesSync(), bytes);
      if (target.existsSync()) expect(target.readAsBytesSync(), bytes);
      keepAnswers();
      final again = AttachmentCopy();
      await copyAttachmentFile(src, target.path, hashName, again);
      expect(again.verified, hasLength(1));
    });
  });

  for (final (lost, taken) in const [(Lost.landed, false), (Lost.landed, true), (Lost.replaced, false), (Lost.replaced, true), (Lost.notLanded, false)]) {
    group('a move, ${lost.name}, ${taken ? 'says taken' : 'fails'}:', () {
      final replaced = lost == Lost.replaced;

      Future<(Notebook, String, String, Directory, List<String>)> two() async {
        final nb = await started();
        final extra = sub('extra');
        final id = await nb.createPage();
        await nb.createPage();
        final x = await nb.createPage(folderPath: extra.path);
        await nb.rename(id, 'Mine');
        await nb.flush();
        final notices = <String>[];
        final feed = nb.attachmentNotices.listen(notices.add);
        addTearDown(feed.cancel);
        return (nb, id, x, extra, notices);
      }

      test('a page and its files folder: at the new place once', () async {
        for (final what in ['.canvas', '.assets']) {
          if (replaced) continue; // above
          final (nb, id, x, extra, _) = await two();
          final src = Directory('${pages.path}$sep$id.assets')..createSync();
          File('${src.path}${sep}one.bin').writeAsBytesSync([1]);
          loseNextMove(isAt('${extra.path}$sep$id$what'), lost, saysTaken: taken);
          expect(await nb.move(id, parentId: x), isTrue);
          await nb.flush();
          expect(titleIn('${extra.path}$sep$id.canvas'), 'Mine');
          expect(File('${extra.path}$sep$id.assets${sep}one.bin').existsSync(), isTrue);
          expect(src.existsSync() || File('${pages.path}$sep$id.canvas').existsSync(), isFalse);
          keepAnswers();
        }
      });

      test('files moved one by one: each once; theirs stays and is told', () async {
        final (nb, id, x, extra, notices) = await two();
        final src = Directory('${pages.path}$sep$id.assets')..createSync();
        File('${src.path}${sep}one.bin').writeAsBytesSync([1]);
        File('${src.path}${sep}two.bin').writeAsBytesSync([2]);
        // The folder is taken at the target, so its files move one by one.
        final dst = Directory('${extra.path}$sep$id.assets')..createSync();
        File('${dst.path}${sep}other.bin').writeAsBytesSync([3]);
        final moves = loseNextMove((p) => p.endsWith('one.bin'), lost, saysTaken: taken);
        await nb.move(id, parentId: x);
        await Future<void>.delayed(Duration.zero);
        expect(moves, hasLength(lost == Lost.notLanded ? 2 : 1));
        expect(names(dst), ['one.bin', 'other.bin', 'two.bin']);
        expect(File('${dst.path}${sep}one.bin').readAsBytesSync(), replaced ? theirBytes : [1]);
        expect(src.existsSync(), isFalse);
        expect(notices.join(), replaced ? contains('one.bin may have been moved to') : isNot(contains('may have been')));
      });

      test('a damaged file in the way, set aside by a move: no bytes of ours or theirs go', () async {
        final (nb, id, x, extra, notices) = await two();
        final src = Directory('${pages.path}$sep$id.assets')..createSync();
        File('${src.path}$sep$hashName').writeAsBytesSync(bytes);
        final dst = Directory('${extra.path}$sep$id.assets')..createSync();
        File('${dst.path}$sep$hashName').writeAsBytesSync([9, 9]);
        final moves = loseNextMove((p) => p.contains(damagedMarker), lost, saysTaken: taken);
        final said = await told(() => nb.move(id, parentId: x));
        await nb.flush();
        expect(moves, isNotEmpty);
        if (lost == Lost.notLanded) {
          // Nothing moved: both files are where they were, and it is said.
          expect(File('${src.path}$sep$hashName').readAsBytesSync(), bytes);
          expect(said, contains('stayed in'));
        } else {
          // The good file is at its place, not left behind.
          expect(File('${dst.path}$sep$hashName').readAsBytesSync(), bytes);
          expect(src.existsSync(), isFalse);
          expect(said, isNot(contains('stayed in')));
          expect(said, replaced ? isNot(contains('was kept as')) : contains('was kept as'));
        }
        expect(notices.join(), replaced ? contains('may have been kept as') : isNot(contains('may have been')));
        expect(holds(dst, replaced ? theirBytes : [9, 9]), isTrue);
        if (replaced) expect(File(moves.single).readAsBytesSync(), theirBytes, reason: 'theirs is not moved');
      });

      test('a damaged attachment set aside by a copy: theirs stays where it is, the source too', () async {
        final from = sub('from'), to = sub('to');
        final src = File('${from.path}$sep$hashName')..writeAsBytesSync(bytes);
        File('${to.path}$sep$hashName').writeAsBytesSync([9, 9]);
        final moves = loseNextMove((p) => p.contains(damagedMarker), lost, saysTaken: taken);
        final r = AttachmentCopy();
        await copyAttachmentFile(src, '${to.path}$sep$hashName', hashName, r);
        expect(moves, hasLength(1));
        expect(src.readAsBytesSync(), bytes);
        if (replaced) {
          expect(File(moves.single).readAsBytesSync(), theirBytes);
          expect(File('${to.path}$sep$hashName').readAsBytesSync(), bytes, reason: 'not theirs');
        } else {
          expect(holds(to, [9, 9]), isTrue);
        }
      });

      test('a page file that takes its own name at the new place: read there, or keeps its name', () async {
        final page = NotedPage.create(PageMeta.create(id: 'feedbeef00000001', title: 'Mine', order: 9));
        File('${pages.path}${sep}Chosen.canvas').writeAsStringSync(writePage(page));
        final (nb, _, x, extra, _) = await two();
        final id = page.meta.id;
        expect(nb.tree[id], isNotNull);
        final own = '${extra.path}$sep$id.canvas';
        final moves = loseNextMove(isAt(own), lost, saysTaken: taken, replace: (p) => putTheirs(p, theirPage(File(p).readAsStringSync())));
        expect(await nb.move(id, parentId: x), isTrue);
        await nb.checkFile(own);
        await nb.flush();
        expect(moves, hasLength(1));
        final there = pagesIn(extra).where((n) => n == '$id.canvas' || n == 'Chosen.canvas').toList();
        expect(there, [lost == Lost.notLanded ? 'Chosen.canvas' : '$id.canvas'], reason: 'one file');
        expect(titleIn('${extra.path}$sep${there.single}'), replaced ? 'Mine theirs' : 'Mine');
        expect(nb.tree[id]?.title, replaced ? 'Mine theirs' : 'Mine');
      });
    });
  }

  // After a save in doubt the newer version's title and places stay (the group
  // above): the user hears of each value of theirs that gave way, once.
  group('a value that gives way after a save in doubt:', () {
    BoxRecord box(String id, {double x = 40, String type = 'noted.note', String text = 'text'}) => BoxRecord.create(
      id: id,
      typeId: type,
      dataVersion: 1,
      bounds: Bounds(x, 40, 300, 100),
      data: RawJson.encode({'secret': 'inside $id'}),
      snapshotText: text,
      rev: 'r-$id',
    );
    NotedPage at(NotedPage p, String id, double x) => p.replaceNode((p.node(id)! as BoxRecord).withBounds(Bounds(x, 40, 300, 100)));
    NotedPage titled(NotedPage p, String title) => p.withMeta(p.meta.withTitle(title));
    String Function(String) version(NotedPage Function(NotedPage p) change) => (mine) => writePage(change(readPage(mine)));

    // A page of a folder that can go away, titled 'Old', with an ordinary and an
    // encrypted box at 40, open.
    Future<({Notebook nb, String id, String path, Directory extra, List<String> notices})> open({List<BoxRecord>? boxes}) async {
      final extra = sub('extra${opened.length}');
      final nb = await started(recovery: true);
      await nb.addStandaloneFolder(extra.path);
      final id = await nb.createPage(folderPath: extra.path);
      await nb.rename(id, 'Old');
      nb.current!.insertBoxes(boxes ?? [box('a'), box('enc', type: 'noted.encrypted', text: 'Bank')]);
      await nb.flush();
      final notices = <String>[];
      final feeds = [nb.attachmentNotices.listen(notices.add), nb.titleNotices.listen((n) => notices.add(n.message))];
      addTearDown(() => [for (final f in feeds) f.cancel()].wait);
      final path = '${extra.path}$sep$id.canvas';
      expect(titleIn(path), 'Old');
      return (nb: nb, id: id, path: path, extra: extra, notices: notices);
    }

    Future<void> settle(Notebook nb, String path) async {
      keepAnswers();
      await nb.checkFile(path);
      await nb.flush();
      await nb.checkFile(path);
      await Future<void>.delayed(Duration.zero);
    }

    test('the title: the notice names the one that was typed, once', () async {
      final o = await open();
      loseNextPublish(isAt(o.path), Lost.replaced, newer: version((p) => titled(p, 'Theirs')));
      await o.nb.rename(o.id, 'Typed by hand');
      await o.nb.flush();
      await settle(o.nb, o.path);
      expect(titleIn(o.path), 'Theirs');
      expect(o.notices, ['The title of "Theirs" was changed elsewhere. Yours was "Typed by hand".']);
    });

    test('a place: one short line, also for an encrypted box, with nothing of it', () async {
      final o = await open();
      loseNextPublish(isAt(o.path), Lost.replaced, newer: version((p) => at(at(p, 'a', 700), 'enc', 700)));
      final c = o.nb.current!;
      c.applyExternal(at(at(c.page, 'a', 400), 'enc', 400), save: true);
      await o.nb.flush();
      await settle(o.nb, o.path);
      expect((readPage(File(o.path).readAsStringSync()).node('enc')! as BoxRecord).bounds.x, 700);
      expect(o.notices, ['This page was changed elsewhere while it was being saved. Boxes that you moved or resized are where the newer version has them.']);
    });

    test('the title and a place: one notice', () async {
      final o = await open();
      loseNextPublish(isAt(o.path), Lost.replaced, newer: version((p) => titled(at(p, 'a', 700), 'Theirs')));
      final c = o.nb.current!;
      c.applyExternal(titled(at(c.page, 'a', 400), 'Mine'), save: true);
      await o.nb.flush();
      await settle(o.nb, o.path);
      expect(o.notices, hasLength(1));
      expect(o.notices.single, allOf(contains('Yours was "Mine"'), contains('Boxes that you moved')));
    });

    test('nothing gives way: no notice', () async {
      for (final (what, lost, newer) in <(String, Lost, NotedPage Function(NotedPage)?)>[
        ('it landed', Lost.landed, null),
        ('it did not land', Lost.notLanded, null),
        ('theirs has the same title and places', Lost.replaced, (p) => p.replaceNode(box('b'))),
        ('theirs changed what the user did not', Lost.replaced, (p) => at(p, 'enc', 700)),
        ('theirs has the old title back', Lost.replaced, (p) => titled(p, 'Old')),
      ]) {
        final o = await open();
        loseNextPublish(isAt(o.path), lost, newer: newer == null ? null : version(newer));
        final c = o.nb.current!;
        c.applyExternal(titled(at(c.page, 'a', 400), 'Mine'), save: true);
        await o.nb.flush();
        await settle(o.nb, o.path);
        expect(titleIn(o.path), 'Mine', reason: what);
        expect(o.notices, isEmpty, reason: what);
      }
    });

    test('a kept edit replayed: the same notice, once', () async {
      final o = await open();
      final nb = o.nb;
      await nb.createPage();
      await nb.flush();
      final text = File(o.path).readAsStringSync();
      await nb.recoveryStoreForTest!.write(
        folder: o.extra.path,
        page: titled(at(readPage(text), 'a', 400), 'Mine'),
        baseText: text,
        time: DateTime.now().toUtc(),
      );
      loseNextPublish(isAt(o.path), Lost.replaced, newer: version((p) => titled(at(p, 'a', 700), 'Theirs')));
      await nb.recoverNowForTest();
      expect(o.notices, isEmpty, reason: 'not settled yet');
      keepAnswers();
      await nb.recoverNowForTest();
      await nb.recoverNowForTest();
      await settle(nb, o.path);
      expect(titleIn(o.path), 'Theirs');
      expect(o.notices, hasLength(1));
      expect(o.notices.single, allOf(contains('Yours was "Mine"'), contains('Boxes that you moved')));
      expect((await nb.pendingRecovery()).entries, isEmpty);
    });

    test('the page goes to another folder before the kept edit is replayed again: the same, once', () async {
      for (final byApp in [false, true]) {
        final o = await open();
        final nb = o.nb;
        final other = sub('other$byApp');
        final x = await nb.createPage(folderPath: other.path);
        await nb.flush();
        final text = File(o.path).readAsStringSync();
        await nb.recoveryStoreForTest!.write(
          folder: o.extra.path,
          page: titled(readPage(text), 'Mine'),
          baseText: text,
          time: DateTime.now().toUtc(),
        );
        loseNextPublish(isAt(o.path), Lost.replaced, newer: version((p) => titled(p, 'Theirs')));
        await nb.recoverNowForTest();
        keepAnswers();
        final now = '${other.path}$sep${o.id}.canvas';
        if (byApp) {
          expect(await told(() => nb.move(o.id, parentId: x)), '');
        } else {
          await userMove(File(o.path), now);
          await nb.checkFile(o.path);
          await nb.checkFile(now);
          await nb.checkFolders();
        }
        await nb.recoverNowForTest();
        await nb.recoverNowForTest();
        await Future<void>.delayed(Duration.zero);
        expect(titleIn(now), 'Theirs', reason: 'by the app: $byApp');
        expect(o.notices.where((n) => n.contains('Yours was "Mine"')), hasLength(1), reason: 'by the app: $byApp');
        expect((await nb.pendingRecovery()).entries, isEmpty);
      }
    });

    // Another run of the app: what it knew of saves without an answer is gone.
    Future<({Notebook nb, List<String> notices, List<TitleNotice> titles})> restarted(Notebook nb) async {
      await nb.flush();
      nb.dispose();
      opened.remove(nb);
      final notices = <String>[], titles = <TitleNotice>[];
      // Kept edits are replayed as it loads.
      final next = await started(recovery: true, beforeLoad: (nb) {
        final feeds = [nb.attachmentNotices.listen(notices.add), nb.titleNotices.listen(titles.add)];
        addTearDown(() => [for (final f in feeds) f.cancel()].wait);
      });
      return (nb: next, notices: notices, titles: titles);
    }

    // The page of [open], closed, with a kept edit over it as it is now.
    Future<void> keep(Notebook nb, String path, NotedPage Function(NotedPage) mine) async {
      await nb.createPage();
      await nb.flush();
      final text = File(path).readAsStringSync();
      await nb.recoveryStoreForTest!.write(folder: File(path).parent.path, page: mine(readPage(text)), baseText: text, time: DateTime.now().toUtc());
    }

    for (final (what, after, told) in <(String, Future<void> Function(Notebook nb, String id, String path), String?)>[
      ('the newer title stays, and nothing is told', (nb, id, path) => nb.rename(id, 'Newer'), null),
      (
        'renamed twice, and the older one is there: not told as changed elsewhere',
        (nb, id, path) async {
          await nb.rename(id, 'Newer');
          final text = File(path).readAsStringSync();
          await nb.rename(id, 'Newest');
          await putTheirsWhenFree(path, text);
        },
        'The page has the title "Newer" now. You had also typed "Newest".',
      ),
      (
        'then another device does: the newer one of the two is offered',
        (nb, id, path) async {
          await nb.rename(id, 'Newer');
          await putTheirsWhenFree(path, writePage(titled(readPage(File(path).readAsStringSync()), 'Third')));
        },
        'The title of "Third" was changed elsewhere. Yours was "Newer".',
      ),
    ]) {
      test('the user renames the page while a kept edit is in doubt: $what', () async {
        final o = await open();
        final nb = o.nb;
        await keep(nb, o.path, (p) => titled(p, 'Mine').insertNode(box('ours')));
        final lost = loseNextPublish(isAt(o.path), Lost.replaced, newer: version((p) => titled(p, 'Theirs')));
        await recoverUntil(nb, () => lost.isNotEmpty, 'the kept edit to be in doubt');
        keepAnswers();
        await after(nb, o.id, o.path);
        final there = titleIn(o.path);
        await recoverUntil(nb, () => !nb.recoveryStoreForTest!.indexEntries.any(nb.isKeptEdit), 'the kept edits to land');
        await settle(nb, o.path);
        expect(titleIn(o.path), there);
        expect((await nb.pendingRecovery()).entries, isEmpty);
        expect(o.notices, [?told]);
      });
    }

    for (final again in [null, ...Lost.values]) {
      final how = again == null ? '' : ', the first write then without an answer (${again.name})';
      test('a kept edit after a restart, over another title and place$how: told once, with both titles', () async {
        final o = await open();
        await keep(o.nb, o.path, (p) => titled(at(at(p, 'a', 400), 'enc', 400), 'Mine'));
        final text = File(o.path).readAsStringSync();
        await putTheirsWhenFree(o.path, writePage(titled(at(at(readPage(text), 'a', 700), 'enc', 700), 'Theirs')));
        final their = File(o.path).readAsStringSync();
        if (again != null) loseNextPublish(isAt(o.path), again, newer: (_) => their.replaceFirst('"text"', '"text 2"'));
        final r = await restarted(o.nb);
        await r.nb.recoverNowForTest();
        keepAnswers();
        await r.nb.recoverNowForTest();
        await r.nb.recoverNowForTest();
        await settle(r.nb, o.path);
        expect((await r.nb.pendingRecovery()).entries, isEmpty);
        final stays = again == Lost.replaced; // in doubt within this run: theirs, as ever
        final now = readPage(File(o.path).readAsStringSync());
        expect(now.meta.title, stays ? 'Theirs' : 'Mine');
        expect((now.node('a')! as BoxRecord).bounds.x, stays ? 700 : 400);
        expect(r.notices, isEmpty);
        expect(r.titles, hasLength(1));
        expect((r.titles.single.theirs, r.titles.single.ours), stays ? ('Theirs', 'Mine') : ('Mine', 'Theirs'));
        expect(r.titles.single.message, allOf(contains('Boxes that'), isNot(contains('Bank'))));
        if (!stays) {
          expect(r.titles.single.message, startsWith('The title is "Mine" now. Before kept edits were saved, it was "Theirs".'));
          expect(await r.nb.useTitle(r.titles.single), isNull);
          expect(titleIn(o.path), 'Theirs');
        }
      });
    }

    test('a kept edit after a restart, over another place: told in one line, and nothing when only one side changed', () async {
      for (final both in [true, false]) {
        final o = await open();
        await keep(o.nb, o.path, (p) => at(p, 'a', 400).insertNode(box('ours')));
        final text = File(o.path).readAsStringSync();
        await putTheirsWhenFree(o.path, writePage(both ? at(readPage(text), 'a', 700) : titled(at(readPage(text), 'enc', 700), 'Theirs')));
        final r = await restarted(o.nb);
        await r.nb.recoverNowForTest();
        await settle(r.nb, o.path);
        expect(r.titles, isEmpty);
        expect(r.notices, [if (both) 'Kept edits were saved in "Old". Boxes that had been moved or resized in the page as well are where the kept edits have them.']);
        expect((readPage(File(o.path).readAsStringSync()).node('a')! as BoxRecord).bounds.x, 400);
      }
    });

    // The folder goes before the save has an answer, or right after it.
    for (final (closed, answered) in [(false, false), (true, false), (false, true), (true, true)]) {
      test('the folder goes ${answered ? 'after' : 'during'} the save and comes back${closed ? ', the page closed meanwhile' : ''}: theirs stays, told once', () async {
        final o = await open();
        final nb = o.nb;
        final away = '${root.path}${sep}away';
        final newer = version((p) => titled(at(p, 'a', 700), 'Theirs'));
        if (answered) {
          nb.asideFinalReadHookForTest = (_) async {
            nb.asideFinalReadHookForTest = null;
            await putTheirsWhenFree(o.path, newer(File(o.path).readAsStringSync()));
            await userMove(o.extra, away);
          };
        } else {
          loseNextPublish(isAt(o.path), Lost.replaced, newer: newer, then: () => o.extra.renameSync(away));
        }
        final c = nb.current!;
        c.applyExternal(titled(at(c.page, 'a', 400), 'Mine'), save: true);
        await nb.flush();
        keepAnswers();
        await nb.checkFolders();
        expect((await nb.pendingRecovery()).entries.single.page.meta.title, 'Mine');
        if (closed) await nb.createPage();
        await userMove(Directory(away), o.extra.path);
        await nb.checkFolders();
        await nb.recoverNowForTest();
        await settle(nb, o.path);
        final now = readPage(File(o.path).readAsStringSync());
        expect(now.meta.title, 'Theirs');
        expect((now.node('a')! as BoxRecord).bounds.x, 700);
        expect((await nb.pendingRecovery()).entries, isEmpty);
        expect(o.notices.where((n) => n.contains('changed elsewhere')), hasLength(1));
        expect(o.notices.join(), allOf(contains('Yours was "Mine"'), isNot(contains('Bank'))));
      });
    }

    test('a later save landed: the doubt is over, and an edit kept from the same page as before is merged as any', () async {
      final o = await open();
      final nb = o.nb;
      final first = nb.current!.page;
      loseNextPublish(isAt(o.path), Lost.replaced, newer: version((p) => p.replaceNode(box('b'))));
      nb.current!.applyExternal(titled(first, 'Mine'), save: true);
      await nb.flush();
      await settle(nb, o.path);
      nb.current!.applyExternal(first, save: true); // all as it was before
      await nb.flush();
      expect(titleIn(o.path), 'Old');
      final away = '${root.path}${sep}away';
      await userMove(o.extra, away);
      nb.current!.applyExternal(at(first, 'a', 400), save: true);
      await nb.flush();
      await nb.checkFolders();
      expect((await nb.pendingRecovery()).entries, hasLength(1));
      await nb.createPage();
      final there = File('$away$sep${o.id}.canvas');
      there.writeAsStringSync(writePage(titled(readPage(there.readAsStringSync()), 'Theirs')));
      await userMove(Directory(away), o.extra.path);
      await nb.checkFolders();
      await nb.recoverNowForTest();
      await settle(nb, o.path);
      expect(titleIn(o.path), 'Theirs', reason: 'the user did not change it since');
      expect((await nb.pendingRecovery()).entries, isEmpty);
      expect(o.notices.where((n) => n.contains('changed elsewhere')), isEmpty);
    });

    // One "unknown" after the other. The other device never saw ours: its version is
    // made from the page as it was, so there is something to write each time.
    for (final kept in [false, true]) {
      final where = kept ? 'a kept edit' : 'the open page';
      for (final more in [
        [Lost.landed],
        [Lost.notLanded],
        [Lost.replaced],
        [Lost.notLanded, Lost.landed],
        [Lost.replaced, Lost.notLanded],
        [Lost.replaced, Lost.replaced, Lost.replaced],
        [Lost.notLanded, Lost.replaced, Lost.landed, Lost.notLanded],
      ]) {
        // Runs [mine] into saves that end as [answers], the first over [theirs] when
        // [before], and lets the last one answer.
        Future<({NotedPage page, List<String> notices, String text})> run(
          NotedPage Function(NotedPage) mine,
          NotedPage Function(NotedPage) theirs,
          List<Lost> answers, {
          bool before = false,
        }) async {
          final o = await open(boxes: [box('a'), box('enc', type: 'noted.encrypted', text: 'Bank'), box('d')]);
          final nb = o.nb;
          final text = File(o.path).readAsStringSync();
          final their = writePage(theirs(readPage(text)).insertNode(box('theirs')));
          final ours = mine(readPage(text)).insertNode(box('ours'));
          if (kept) {
            await nb.createPage();
            await nb.flush();
            await nb.recoveryStoreForTest!.write(folder: o.extra.path, page: ours, baseText: text, time: DateTime.now().toUtc());
          }
          if (before) await putTheirsWhenFree(o.path, their);
          for (final (i, how) in answers.indexed) {
            var n = 0;
            loseNextPublish(isAt(o.path), how, newer: (_) => i == 0 ? their : their.replaceFirst('"text"', '"text $i ${n++}"'));
            if (kept) {
              await nb.recoverNowForTest();
            } else if (i == 0) {
              nb.current!.applyExternal(ours, save: true);
              await nb.flush();
            } else {
              await nb.checkFile(o.path);
              await nb.flush();
            }
          }
          keepAnswers();
          if (kept) {
            await nb.recoverNowForTest();
            await recoverUntil(nb, () => !nb.recoveryStoreForTest!.indexEntries.any(nb.isKeptEdit), 'the kept edits to land');
          }
          await settle(nb, o.path);
          expect((await nb.pendingRecovery()).entries, isEmpty);
          final now = File(o.path).readAsStringSync();
          return (page: readPage(now), notices: o.notices, text: now);
        }

        final name = '$where, then ${[for (final m in more) m.name].join(', ')}';
        NotedPage sized(NotedPage p, String id, double w) => p.replaceNode((p.node(id)! as BoxRecord).withBounds(Bounds(40, 40, w, 100)));
        double x(NotedPage p, String id) => (p.node(id)! as BoxRecord).bounds.x;
        List<String> order(NotedPage p) => [for (final n in p.nodes) if (const ['a', 'enc', 'd'].contains(n.id)) n.id];
        NotedPage first(NotedPage p, String id) {
          final n = p.node(id)!;
          return NotedPage.fromParts(p.top, p.meta, [n, for (final o in p.nodes) if (o.id != id) o]);
        }

        test('unknown again, $name: title, places and order are theirs, told once with both titles', () async {
          final r = await run(
            (p) => titled(sized(at(at(p, 'a', 400), 'enc', 400), 'd', 350), 'Mine'),
            (p) => first(titled(sized(at(at(p, 'a', 700), 'enc', 700), 'd', 500), 'Theirs'), 'enc'),
            [Lost.replaced, ...more],
          );
          expect(r.page.meta.title, 'Theirs');
          expect((x(r.page, 'a'), x(r.page, 'enc')), (700, 700));
          expect((r.page.node('d')! as BoxRecord).bounds.width, 500);
          expect(order(r.page), ['enc', 'a', 'd']);
          expect([r.page.node('ours'), r.page.node('theirs')], everyElement(isNotNull));
          expect(r.notices, hasLength(1));
          expect(r.notices.single, allOf(contains('"Theirs"'), contains('Yours was "Mine"'), contains('Boxes that you moved'), isNot(contains('Bank'))));
        });

        test('unknown again, $name: both reordered: theirs stays', () async {
          final r = await run((p) => first(p, 'd'), (p) => first(p, 'enc'), [Lost.replaced, ...more]);
          expect(order(r.page), ['enc', 'a', 'd']);
        });

        test('unknown again, $name: what only they changed stays theirs, and nothing is told', () async {
          for (final before in [false, true]) {
            final r = await run(
              (p) => p,
              (p) => first(titled(at(p, 'a', 700), 'Theirs'), 'enc'),
              [before ? Lost.landed : Lost.replaced, ...more],
              before: before,
            );
            expect(r.page.meta.title, 'Theirs', reason: 'before: $before');
            expect(x(r.page, 'a'), 700, reason: 'before: $before');
            expect(order(r.page), ['enc', 'a', 'd'], reason: 'before: $before');
            expect([r.page.node('ours'), r.page.node('theirs')], everyElement(isNotNull), reason: 'before: $before');
            expect(r.notices, isEmpty, reason: 'before: $before');
          }
        });
      }
    }

    for (final closed in [false, true]) {
      test('unknown again, the open page first and its kept edit then${closed ? ', the page closed meanwhile' : ''}: theirs stays, told once', () async {
        final o = await open();
        final nb = o.nb;
        final away = '${root.path}${sep}away';
        final their = writePage(titled(at(readPage(File(o.path).readAsStringSync()), 'a', 700), 'Theirs').insertNode(box('theirs')));
        loseNextPublish(isAt(o.path), Lost.replaced, newer: (_) => their, then: () => o.extra.renameSync(away));
        final c = nb.current!;
        c.applyExternal(titled(at(c.page, 'a', 400), 'Mine').insertNode(box('ours')), save: true);
        await nb.flush();
        await nb.checkFolders();
        if (closed) await nb.createPage();
        await userMove(Directory(away), o.extra.path);
        for (var i = 0; i < 3; i++) {
          loseNextPublish(isAt(o.path), Lost.replaced, newer: (_) => their.replaceFirst('"text"', '"text $i"'));
          await nb.checkFolders();
          await nb.recoverNowForTest();
        }
        keepAnswers();
        await nb.recoverNowForTest();
        await settle(nb, o.path);
        final now = readPage(File(o.path).readAsStringSync());
        expect(now.meta.title, 'Theirs');
        expect((now.node('a')! as BoxRecord).bounds.x, 700);
        expect([now.node('ours'), now.node('theirs')], everyElement(isNotNull));
        expect((await nb.pendingRecovery()).entries, isEmpty);
        expect(o.notices.where((n) => n.contains('Yours was "Mine"')), hasLength(1));
      });
    }

    test('typed again after the save in doubt: ours is written, and nothing is said', () async {
      final o = await open();
      final nb = o.nb;
      final away = '${root.path}${sep}away';
      loseNextPublish(isAt(o.path), Lost.replaced, newer: version((p) => titled(p, 'Theirs')), then: () => o.extra.renameSync(away));
      final c = nb.current!;
      c.applyExternal(titled(c.page, 'Mine'), save: true);
      final saving = nb.flush();
      await saving;
      if (!c.readOnly) c.applyExternal(titled(c.page, 'Later'), save: true);
      await nb.flush();
      keepAnswers();
      await nb.checkFolders();
      final kept = [for (final e in (await nb.pendingRecovery()).entries) e.page.meta.title];
      await userMove(Directory(away), o.extra.path);
      await nb.checkFolders();
      await settle(nb, o.path);
      expect(kept, contains('Later'));
      expect(titleIn(o.path), 'Later');
      expect(o.notices.where((n) => n.contains('changed elsewhere')), isEmpty);
    });
  });

  // The damaged file has left its name, and another writer's file is where it
  // was to be kept: only that is said.
  group('a damaged file whose place was taken after a lost answer:', () {
    PageAttachments attachments(List<String> notices) {
      final store = PageAttachments(
        pageFolder: pages,
        pageId: 'p',
        storage: () => AttachmentStorage.folder,
        cacheDirectory: Directory('${root.path}${sep}cache'),
        onNotice: notices.add,
        opener: (_) async => true,
        workingCopies: testCopies(root),
        watch: false,
      );
      addTearDown(store.dispose);
      return store;
    }

    final claims = anyOf(contains('was kept as'), contains('were kept as'), contains('It was kept'), contains('it is at'));

    test('a kept file landed in its page folder', () async {
      final nb = await started(recovery: true);
      final id = await nb.createPage();
      await nb.createPage();
      await nb.flush();
      final notices = <String>[];
      final feed = nb.attachmentNotices.listen(notices.add);
      addTearDown(feed.cancel);
      File('${sub('rec$sep$id.assets').path}$sep$hashName').writeAsBytesSync(bytes);
      final to = sub('pages$sep$id.assets');
      File('${to.path}$sep$hashName').writeAsBytesSync([9, 9]);
      final moves = loseNextMove((p) => p.contains(damagedMarker), Lost.replaced);
      await nb.recoverNowForTest();
      await Future<void>.delayed(Duration.zero);
      expect(moves, hasLength(1));
      expect(File('${to.path}$sep$hashName').readAsBytesSync(), bytes);
      expect(notices.single, allOf(contains('may have been kept as'), contains('The good copy was used'), isNot(claims)));
    });

    test('a new attachment', () async {
      final notices = <String>[];
      final store = attachments(notices);
      final dir = sub('pages${sep}p.assets');
      File('${dir.path}$sep$hashName').writeAsBytesSync(List.filled(bytes.length, 9));
      loseNextMove((p) => p.contains(damagedMarker), Lost.replaced);
      await store.put(bytes, extension: 'bin');
      expect(holds(dir, bytes), isTrue);
      expect(notices.single, allOf(contains('may have been kept as'), isNot(contains('it is at'))));
    });

    test('a read, and Open after it: no place is claimed', () async {
      final notices = <String>[];
      final store = attachments(notices);
      final dir = sub('pages${sep}p.assets');
      final bad = List.filled(bytes.length, 9);
      final file = File('${dir.path}$sep$hashName')..writeAsBytesSync(bad);
      loseNextMove((p) => p.contains(damagedMarker), Lost.replaced);
      final ref = AttachmentRef(name: 'photo.bin', size: bytes.length, hash: hash, file: hashName);
      expect(await verifyAttachment(ref, store), AttachmentState.damaged);
      expect(notices.single, allOf(contains('photo.bin'), contains('may have been kept as'), isNot(claims)));
      keepAnswers();
      notices.clear();
      for (final back in [false, true]) {
        // The damaged bytes come back under the file's own name, and the page is
        // opened again: the name of theirs is the one these would be kept under.
        if (back) file.writeAsBytesSync(bad);
        await (back ? attachments(notices) : store).openCopy(CopySource(boxId: 'b', name: 'photo.bin', hash: hash, size: bytes.length, fileName: hashName));
        expect(notices.single, allOf(contains('damaged'), isNot(claims)), reason: 'back: $back');
        notices.clear();
      }
    });
  });
}

// An entry in the layout used before the single file (a `.canvas` and a `.json`
// with a hashed name), which the store converts when it lists.
void _legacy(Directory rec, NotedPage page, DateTime time) {
  var h = 0xcbf29ce484222325;
  for (final u in utf8.encode('/notes|${page.id}')) {
    h = ((h ^ u) * 0x100000001b3) & 0x7fffffffffffffff;
  }
  final stem = '${page.id}-${h.toRadixString(16)}';
  File('${rec.path}/$stem.canvas').writeAsStringSync(writePage(page));
  File('${rec.path}/$stem.json').writeAsStringSync(
    jsonEncode({'format': 1, 'folder': '/Notes', 'pageId': page.id, 'time': time.toIso8601String(), 'base': null}),
  );
}
