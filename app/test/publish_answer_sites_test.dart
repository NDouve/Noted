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

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/export/export_write.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_core/noted_core.dart';
// ignore: implementation_imports
import 'package:noted_core/src/storage/exclusive_move.dart' show debugMoveAnswer;

import 'support/lost_publish.dart';
import 'support/notebook_folder.dart';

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
    debugMoveAnswer = null;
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

  Future<Notebook> started({Future<String?> Function()? pick, bool recovery = false}) async {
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
    await nb.load();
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
          final sent = loseNextPublish((to) => to == path, lost, saysTaken: taken, newer: theirPage);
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
          file.renameSync(copy.path);
          await nb.checkBinderFile(file.path);
          final row = nb.binderCopyRows(nb.binders.firstWhere((b) => b.path == section.path)).single;
          final sent = loseNextPublish((to) => to == file.path, lost, saysTaken: taken, newer: (m) => Binder.parse(m).withTitle('Theirs').write());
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
          if (gone) File(path).deleteSync();
          final sent = loseNextPublish((to) => to == path, Lost.replaced, saysTaken: taken, newer: theirPage);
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
            final sent = loseNextPublish((to) => to == target, lost, saysTaken: taken);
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
          final sent = loseNextPublish((p) => p == target, lost, saysTaken: taken);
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
      loseNextPublish((to) => to == target, Lost.notLanded);
      final w = ExportWriter(askReplace: (_) async => true, askPutBack: (_, _) async => true);
      final r = await w.write(target, () async => Uint8List.fromList(utf8.encode('mine')));
      expect(r.kind, ExportWriteKind.failed);
      expect(r.message, isNot(contains('may have been')));
      expect(File(target).existsSync(), isFalse);
    });
  });

  group('a move that lost its answer', () {
    // The next move onto a path that [at] accepts lands, is replaced by [newer]
    // when given, and fails with a network error.
    List<String> loseNextMove(bool Function(String to) at, {void Function(String to)? newer}) {
      final moves = <String>[];
      debugMoveAnswer = (code, from, to) {
        if (code != 0 || !at(to)) return code;
        moves.add(to);
        if (moves.length > 1) return code;
        newer?.call(to);
        return Platform.isWindows ? 64 : 110;
      };
      return moves;
    }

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
        final moves = loseNextMove((p) => p == to, newer: replaced ? (p) => putTheirs(p, theirPage(File(p).readAsStringSync())) : null);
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
        newer: (p) {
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
      final moves = loseNextMove((p) => p.contains(damagedMarker));
      final r = AttachmentCopy();
      await copyAttachmentFile(src, target.path, '$hash.bin', r);
      expect(moves, hasLength(1));
      expect(target.readAsBytesSync(), bytes);
      expect(r.damagedKept.single.replaced, isTrue);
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
