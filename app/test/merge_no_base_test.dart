// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A page and a version with no common base (run 2026-12-01-02, task 2, B6):
// the merge is the conflict-copy merge (0053), a merge that fails changes
// nothing and is retried, and only this page, readable, is a partner.
// The preview path is scripted in reload_equivalence_test.dart.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/armed_module.dart';
import 'support/notebook_folder.dart';
import 'support/raw_fields.dart';
import 'support/page_save.dart';
import 'support/user_move.dart';

Map<String, Object?> doc(String text) => {
  'document': {
    'type': 'page',
    'children': [
      {
        'type': 'paragraph',
        'data': {
          'delta': [
            {'insert': text},
          ],
        },
      },
    ],
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized(); // the canvas asks the scheduler
  late ModuleRegistry modules;
  BoxCodec<Object?> note() => modules.codecs.codecFor('noted.note')!;

  setUp(() => modules = buildModules());

  BoxRecord noteBox(
    String id,
    String text, {
    Bounds at = const Bounds(10, 10, 200, 40),
  }) {
    final codec = note();
    return commitBox(
      createBox(codec, at).withId(id),
      codec,
      codec.decode(doc(text), 1),
    );
  }

  BoxRecord withText(BoxRecord b, String text) =>
      commitBox(b, note(), note().decode(doc(text), 1));

  NotedPage pageOf(List<CanvasNode> nodes, {String title = 'T', String? ai}) {
    var p = NotedPage.create(PageMeta.create(id: 'p', title: title, order: 0));
    if (ai != null) {
      p = p.withMeta(
        PageMeta.tryRead(p.meta.fields.set(aiAccessKey, RawJson.encode(ai)))!,
      );
    }
    for (final n in nodes) {
      p = p.insertNode(n);
    }
    return p;
  }

  // The merge the notebook makes for an editable page with no base: R (the file)
  // is the original, the screen is the copy, as replay does.
  PageMerge noBase(NotedPage r, NotedPage mine, {bool top = false}) =>
      mergeConflictCopy(
        r,
        mine,
        modules.codecs,
        copyTime: 77,
        topOfChain: top,
        forRecovery: true,
      );

  String text(CanvasNode? n) => (n as BoxRecord).snapshotText;

  group('the merge with no base is the conflict-copy merge (0053)', () {
    test(
      'a box only the screen has and a box only the file has are both kept',
      () {
        final r = pageOf([noteBox('a', 'a'), noteBox('r', 'from the file')]);
        final l = pageOf([noteBox('a', 'a'), noteBox('l', 'from the screen')]);
        final merged = noBase(r, l).page;
        expect({for (final n in merged.nodes) n.id}, {'a', 'r', 'l'});
      },
    );

    test('the header is the file\'s', () {
      final merged = noBase(
        pageOf([], title: 'File'),
        pageOf([], title: 'Screen'),
      ).page;
      expect(merged.meta.title, 'File');
    });

    for (final (fileAi, screenAi, want) in [
      ('open', 'guarded', 'guarded'),
      ('guarded', 'open', 'guarded'),
      ('privileged', 'open', 'privileged'),
      ('open', 'privileged', 'privileged'),
    ]) {
      test('the AI access is the stricter: file $fileAi, screen $screenAi', () {
        final merged = noBase(
          pageOf([], ai: fileAi),
          pageOf([], ai: screenAi),
        ).page;
        expect(merged.meta.rawAiAccess, RawJson.encode(want));
      });
    }

    test(
      'a box whose baseRev is the other side\'s rev takes the newer side',
      () {
        final a = noteBox('a', 'one');
        final newer = withText(a, 'two');
        expect(newer.baseRev, a.rev);
        expect(
          text(noBase(pageOf([a]), pageOf([newer])).page.node('a')),
          'two',
        ); // the screen is newer
        expect(
          text(noBase(pageOf([newer]), pageOf([a])).page.node('a')),
          'two',
        ); // the file is newer
      },
    );
  });

  group('both sides add a box with the same id (0053, 0199)', () {
    BoxRecord added(String text, String rev) => BoxRecord.create(
      id: 'x',
      typeId: 'noted.note',
      dataVersion: 1,
      bounds: const Bounds(10, 10, 200, 40),
      data: RawJson.encode(note().encode(note().decode(doc(text), 1))),
      snapshotText: text,
      rev: rev,
    );

    test(
      'different revisions: the file\'s is kept and the screen\'s is recorded',
      () {
        final merged = noBase(
          pageOf([added('file', 'r1')]),
          pageOf([added('screen', 'r2')]),
        ).page;
        final x = merged.node('x')! as BoxRecord;
        expect(x.snapshotText, 'file');
        expect(x.conflicts, hasLength(1));
        expect(x.conflicts.single.node, added('screen', 'r2').toRaw());
      },
    );

    test('the same revision and content is kept once', () {
      final merged = noBase(
        pageOf([added('same', 'r1')]),
        pageOf([added('same', 'r1')]),
      ).page;
      expect(merged.nodes, hasLength(1));
      expect((merged.node('x')! as BoxRecord).conflicts, isEmpty);
    });

    test(
      'the same revision with different content records the screen\'s version',
      () {
        final merged = noBase(
          pageOf([added('file', 'r1')]),
          pageOf([added('screen', 'r1')]),
        ).page;
        final x = merged.node('x')! as BoxRecord;
        expect(x.snapshotText, 'file');
        expect(x.conflicts.single.node, added('screen', 'r1').toRaw());
      },
    );

    test('recorded versions do not nest on a repeat merge', () {
      final once = noBase(
        pageOf([added('file', 'r1')]),
        pageOf([added('screen', 'r2')]),
      ).page;
      final again = noBase(once, pageOf([added('screen', 'r2')])).page;
      expect((again.node('x')! as BoxRecord).conflicts, hasLength(1));
      final x = once.node('x')! as BoxRecord;
      expect(x.conflicts.single.node, isNot(contains('conflicts')));
    });

    test(
      'a node that is not a JSON object, if it differs, is kept twice as it is',
      () {
        ForeignNode raw(String t) =>
            ForeignNode.read(RawJson.trusted(t), fallbackId: '#node0');
        final merged = noBase(pageOf([raw('1')]), pageOf([raw('2')])).page;
        expect(merged.nodes.map((n) => n.toRaw().text), ['1', '2']);
      },
    );
  });

  group('on an open page', () {
    late Directory dir;
    late Directory recDir;
    late Notebook nb;
    late PageStore other;

    Future<void> start({bool armed = false}) async {
      dir = await Directory.systemTemp.createTemp('noted_merge_no_base');
      recDir = await Directory('${dir.path}${Platform.pathSeparator}rec')
          .create();
      final pages = await Directory('${dir.path}${Platform.pathSeparator}pages')
          .create();
      modules = buildModules();
      if (armed) {
        modules.register(ArmedModule(modules.moduleFor('noted.note')!));
      }
      nb = Notebook(
        PageStore(pages),
        modules,
        saveDelay: const Duration(hours: 1),
        bindersFile: File('${dir.path}${Platform.pathSeparator}binders.json'),
        recoveryDirectory: recDir,
        folderCheckInterval: Duration.zero,
      );
      other = PageStore(pages);
      await nb.load();
      await other.scan();
    }

    tearDown(() async {
      ArmedCodec.armed = false;
      nb.dispose();
      await deleteTestFolder(dir);
    });

    String pathOf(String id) => other.pathFor(id);

    test('repeated notifications of the same file: one merge, no second change, at most one save', () async {
      await start();
      final id = nb.currentId!;
      final c = nb.current!;
      final mine = c.createBoxAt(const Bounds(10, 10, 0, 0));
      c.commit(mine.id, note().decode(doc('mine'), 1));
      await nb.flush();
      final disk = await other.load(id);
      final theirs = noteBox(
        'theirs0000000001',
        'theirs',
        at: const Bounds(400, 10, 200, 40),
      );
      await other.save(disk.insertNode(theirs));
      var notified = 0;
      c.addListener(() => notified++);
      await nb.checkFile(pathOf(id));
      final after = c.page;
      final baseAfter = nb.baseTextForTest;
      final changes = notified;
      expect(after.node(theirs.id), isNotNull);
      await nb.checkFile(pathOf(id));
      await nb.checkFile(pathOf(id));
      expect(
        identical(c.page, after),
        isTrue,
        reason: 'the screen did not change again',
      );
      expect(notified, changes);
      expect(nb.baseTextForTest, baseAfter);
      expect(
        nb.knownTextForTest(pathOf(id)),
        File(pathOf(id)).readAsStringSync(),
      );
      await nb.flush();
      final saved = await other.load(id);
      expect({for (final n in saved.nodes) n.id}, {mine.id, theirs.id});
      // A third delivery, through the folder going away and coming back: the
      // page and its base stay as they are.
      final settledPage = writePage(c.page);
      final settledBase = nb.baseTextForTest;
      final pagesDir = Directory('${dir.path}${Platform.pathSeparator}pages');
      await userMove(pagesDir, '${pagesDir.path}-away');
      await nb.checkFolders();
      await userMove(Directory('${pagesDir.path}-away'), pagesDir.path);
      await nb.checkFolders();
      await nb.flush();
      expect(writePage(nb.current!.page), settledPage);
      expect(nb.baseTextForTest, settledBase);
    });

    for (final (what, body) in [
      ('unreadable', '{ not json'),
      ('from a newer format', null),
      ('another page', 'other'),
    ]) {
      test(
        'a file that is $what is not a partner: base, known text and screen are unchanged',
        () async {
          await start();
          final id = nb.currentId!;
          final c = nb.current!;
          final box = c.createBoxAt(const Bounds(10, 10, 0, 0));
          c.commit(box.id, note().decode(doc('mine'), 1));
          await nb.flush();
          final path = pathOf(id);
          final knownBefore = nb.knownTextForTest(path);
          final baseBefore = nb.baseTextForTest;
          final pageBefore = c.page;
          expect(knownBefore, isNotNull);
          final String content;
          if (body == null) {
            final good = readPage(File(path).readAsStringSync());
            content = writePage(good)
                .replaceFirst(RegExp(r'"format"\s*:\s*\d+'), '"format":9999');
            expect(
              content,
              isNot(writePage(good)),
              reason: 'the version field was found',
            );
          } else if (body == 'other') {
            content = writePage(
              NotedPage.create(
                PageMeta.create(id: 'someone-else', title: 'X', order: 0),
              ),
            );
          } else {
            content = body;
          }
          File(path).writeAsStringSync(content);
          await nb.checkFile(path);
          expect(nb.baseTextForTest, baseBefore);
          expect(
            nb.knownTextForTest(path),
            knownBefore,
            reason: 'the text was not taken as known',
          );
          expect(identical(nb.current!.page, pageBefore), isTrue);
          expect(
            nb.current!.readOnly,
            isTrue,
            reason: 'the page is blocked as before',
          );
        },
      );
    }

    test('a merge that throws changes nothing, is retried, and never overwrites the file', () async {
      await start(armed: true);
      final id = nb.currentId!;
      final c = nb.current!;
      final armedCodec = modules.codecs.codecFor('test.armed')!;
      final box = commitBox(
        createBox(armedCodec, const Bounds(10, 10, 200, 40)),
        armedCodec,
        armedCodec.decode(doc('base'), 1),
      );
      c.insertBox(box);
      await nb.flush();
      final path = pathOf(id);
      // Both sides change the one box.
      final disk = await other.load(id);
      final theirsBox = commitBox(
        disk.node(box.id)! as BoxRecord,
        armedCodec,
        armedCodec.decode(doc('theirs'), 1),
      );
      await other.save(disk.replaceNode(theirsBox));
      final theirsText = File(path).readAsStringSync();
      c.commit(box.id, armedCodec.decode(doc('mine'), 1));
      final pageBefore = c.page;
      final baseBefore = nb.baseTextForTest;
      final knownBefore = nb.knownTextForTest(path);
      final merges = nb.noBaseMergesForTest;

      ArmedCodec.armed = true;
      await nb.checkFile(path); // does not throw
      expect(
        identical(c.page, pageBefore),
        isTrue,
        reason: 'the screen is unchanged',
      );
      expect(nb.baseTextForTest, baseBefore);
      expect(
        nb.knownTextForTest(path),
        knownBefore,
        reason: 'the text is not known, so the next check retries',
      );
      expect(File(path).readAsStringSync(), theirsText);
      expect(nb.noBaseMergesForTest, merges, reason: 'the merge had a base');

      // Still failing: the same text is looked at again, not skipped.
      await nb.checkFile(path);
      expect(nb.knownTextForTest(path), knownBefore);

      // A save is refused into recovery and does not write the screen over the file.
      await nb.flush();
      expect(
        File(path).readAsStringSync(),
        theirsText,
        reason: 'the file was not overwritten',
      );
      expect(
        (await nb.pendingRecovery()).entries.map((e) => e.pageId),
        contains(id),
        reason: 'the edit is kept',
      );

      // The fault goes away: the next check merges.
      ArmedCodec.armed = false;
      await nb.checkFile(path);
      expect(nb.baseTextForTest, theirsText);
      final merged = nb.current!.page.node(box.id)! as BoxRecord;
      expect(merged.snapshotText, 'mine');
      expect(
        merged.conflicts,
        isNotEmpty,
        reason: 'both sides changed the box',
      );
    });

    // Discovery 2026-12-22, R-2 and RV-1.
    Future<({String id, BoxRecord box, NotedPage disk})> savedBox() async {
      await start();
      final id = nb.currentId!;
      final codec = modules.codecs.codecFor('noted.note')!;
      final box = commitBox(createBox(codec, const Bounds(10, 10, 200, 40)), codec, codec.decode(doc('base'), 1));
      nb.current!.insertBox(box);
      await nb.flush();
      return (id: id, box: box, disk: await other.load(id));
    }

    test('a file whose only change is a recorded version this build can not read: taken, and the next save keeps it', () async {
      final w = await savedBox();
      final path = pathOf(w.id);
      await other.save(w.disk.replaceNode(withRawRecords(w.disk.node(w.box.id)! as BoxRecord, '[$newerRecord]')));
      await nb.checkFile(path);
      expect(rawRecordsOf(nb.current!.page, w.box.id), '[$newerRecord]');
      final added = nb.current!.createBoxAt(const Bounds(400, 10, 0, 0));
      await nb.flush();
      expect(rawRecords(File(path), w.box.id), '[$newerRecord]');
      expect(readPage(File(path).readAsStringSync()).node(added.id), isNotNull);
    });

    test('a merge that would drop a recorded version: the screen keeps the edit, no save goes over the file, the edit is kept', () async {
      final w = await savedBox();
      final path = pathOf(w.id);
      final codec = modules.codecs.codecFor('noted.note')!;
      await other.save(w.disk.replaceNode(withRawRecords(w.disk.node(w.box.id)! as BoxRecord, '[$newerRecord]')));
      final theirsText = File(path).readAsStringSync();
      nb.current!.commit(w.box.id, codec.decode(doc('mine'), 1));
      final screen = nb.current!.page;

      await nb.checkFile(path);
      expect(identical(nb.current!.page, screen), isTrue);
      for (var i = 0; i < 2; i++) {
        await nb.flush();
        expect(File(path).readAsStringSync(), theirsText, reason: 'save $i');
      }
      final kept = (await nb.pendingRecovery()).entries.where((e) => e.pageId == w.id);
      expect((kept.last.page.node(w.box.id)! as BoxRecord).snapshotText, 'mine');
    });

    // The saved box holds recorded versions that are no list, on both sides.
    Future<({String id, BoxRecord box, NotedPage disk})> savedOddBox() async {
      final w = await savedBox();
      await other.save(w.disk.replaceNode(withRawRecords(w.disk.node(w.box.id)! as BoxRecord, '{"v":2}')));
      await nb.checkFile(pathOf(w.id));
      expect(rawRecordsOf(nb.current!.page, w.box.id), '{"v":2}');
      await nb.flush();
      final disk = await other.load(w.id);
      return (id: w.id, box: disk.node(w.box.id)! as BoxRecord, disk: disk);
    }

    for (final isDraft in [true, false]) {
      test('a box with recorded versions that are no list, deleted in the file, with ${isDraft ? 'an open draft' : 'an unsaved edit'}: '
          'the merge is refused, the edit is kept', () async {
        final w = await savedOddBox();
        final path = pathOf(w.id), c = nb.current!;
        void edit() => c.commit(w.box.id, note().decode(doc('mine'), 1));
        if (isDraft) {
          var open = true;
          c.addEditorCommit(() {
            if (open) edit();
            open = false;
          }, boxId: w.box.id);
        } else {
          edit();
        }
        await other.save(w.disk.removeNode(w.box.id));
        final theirsText = File(path).readAsStringSync();

        await nb.checkFile(path);
        for (var i = 0; i < 2; i++) {
          await nb.flush();
          expect(File(path).readAsStringSync(), theirsText, reason: 'the deletion stays in the file, save $i');
        }
        final onScreen = nb.current!.page;
        final kept = (await nb.pendingRecovery()).entries.where((e) => e.pageId == w.id).last.page;
        for (final page in [onScreen, kept]) {
          expect((page.node(w.box.id)! as BoxRecord).snapshotText, 'mine');
          expect(rawRecordsOf(page, w.box.id), '{"v":2}', reason: 'as stored');
        }
      });
    }

    test('a box with recorded versions that are no list, typed in right after its deletion was taken in: the file shows both', () async {
      final w = await savedOddBox();
      final path = pathOf(w.id), c = nb.current!;
      c.addListener(() {}); // a canvas shows the page
      await other.save(w.disk.removeNode(w.box.id));
      await nb.checkFile(path);
      expect(c.page.node(w.box.id), isNull);
      c.commit(w.box.id, note().decode(doc('mine'), 1));
      await nb.flush();
      final saved = (await other.load(w.id)).node(w.box.id)! as BoxRecord;
      expect(saved.snapshotText, 'mine');
      expect(saved.conflicts.where((k) => k.deleted), hasLength(1), reason: 'the deletion is not lost');
      expect(saved.conflicts.singleWhere((k) => !k.deleted).node, w.box.toRaw(), reason: 'its field is as stored');
      expect(nb.hasConflict(w.id), isTrue);
      await nb.checkFile(path);
      await nb.flush();
      expect((await other.load(w.id)).node(w.box.id)!.toRaw(), saved.toRaw());
    });

    // The armed page both sides changed: the notebook's file is the other side's.
    Future<({String id, String path, String theirsText, BoxRecord box})>
    armedConflict() async {
      await start(armed: true);
      final id = nb.currentId!;
      final c = nb.current!;
      final armedCodec = modules.codecs.codecFor('test.armed')!;
      final box = commitBox(
        createBox(armedCodec, const Bounds(10, 10, 200, 40)),
        armedCodec,
        armedCodec.decode(doc('base'), 1),
      );
      c.insertBox(box);
      await nb.flush();
      final disk = await other.load(id);
      await other.save(
        disk.replaceNode(
          commitBox(
            disk.node(box.id)! as BoxRecord,
            armedCodec,
            armedCodec.decode(doc('theirs'), 1),
          ),
        ),
      );
      final path = pathOf(id);
      c.commit(box.id, armedCodec.decode(doc('mine'), 1));
      return (
        id: id,
        path: path,
        theirsText: File(path).readAsStringSync(),
        box: box,
      );
    }

    test('a save refuses to go on over a known text its merge could not take in', () async {
      final w = await armedConflict();
      final baseBefore = nb.baseTextForTest;
      // The file's text is known, so the save's look at the file finds nothing
      // new; only _absorbKnown sees that the screen has not merged it.
      nb.setKnownTextForTest(w.path, w.theirsText);
      ArmedCodec.armed = true;
      await nb.flush();
      expect(
        File(w.path).readAsStringSync(),
        w.theirsText,
        reason: 'the file was not overwritten',
      );
      expect(nb.baseTextForTest, baseBefore);
      final kept = (await nb.pendingRecovery()).entries
          .where((e) => e.pageId == w.id)
          .toList();
      expect(kept, isNotEmpty, reason: 'the edit is kept in recovery');
      expect(kept.last.baseText, baseBefore, reason: 'with the last-read base');
      expect(
        ((kept.last.page.node(w.box.id)!) as BoxRecord).snapshotText,
        'mine',
        reason: 'the kept page is the screen',
      );
    });

    test('a failed merge on the folder\'s return puts the known text back', () async {
      final w = await armedConflict();
      final pages = Directory('${dir.path}${Platform.pathSeparator}pages');
      final away = '${pages.path}-away';
      await userMove(pages, away);
      ArmedCodec.armed = true;
      await nb.checkFolders(); // notices the folder is gone (its flush meets the armed merge too)
      // The file changes while the folder is away.
      await userMove(Directory(away), pages.path);
      final before = nb.knownTextForTest(w.path);
      final baseBefore = nb.baseTextForTest;
      ArmedCodec.armed = true;
      await nb
          .checkFolders(); // the folder is back: the page is resumed and merged
      expect(
        nb.knownTextForTest(w.path),
        isNot(w.theirsText),
        reason: 'the text was not taken in',
      );
      expect(nb.knownTextForTest(w.path), before);
      expect(nb.baseTextForTest, baseBefore);
      ArmedCodec.armed = false;
      await nb.checkFile(w.path);
      expect(nb.baseTextForTest, w.theirsText, reason: 'the retry merges it');
    });
  });
}
