// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessAbi, debugResetDataless;
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugLinkErrno, debugPublishAsAndroid, nonLinkPublisher, publishExclusiveUncoordinated;
import 'package:noted_core/src/storage/exclusive_move.dart' show publishByRename;
import 'support/coordination_support.dart';
import 'support/page_save.dart';

void suite() {
  deleteTests();
  saveNewTextTests();
  sharingTests();
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('noted_cas'));
  tearDown(() async => dir.delete(recursive: true));

  String p(String n) => '${dir.path}${Platform.pathSeparator}$n';
  List<String> names() =>
      dir.listSync().map((f) => f.path.split(RegExp(r'[\\/]')).last).toList()..sort();

  group('stillRedundant and only', () {
    test('a false stillRedundant puts the file back and reports changed', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final r = await deleteFileIfMatches(
        p('a.bin'),
        bytes: [1, 2, 3],
        stillRedundant: () => false,
      );
      expect(r.outcome, DeleteOutcome.changed);
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
      expect(names(), ['a.bin']);
    });

    test('a true stillRedundant deletes', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      var asked = 0;
      final r = await deleteFileIfMatches(
        p('a.bin'),
        bytes: [1, 2, 3],
        stillRedundant: () => ++asked > 0,
      );
      expect(r.deleted, isTrue);
      expect(asked, 2, reason: 'the early exit and the late check');
      expect(names(), isEmpty);
    });

    test('sweepAsideFiles(only:) touches only the names it accepts', () async {
      File(p('keep.bin.1-a-b$asideSuffix')).writeAsBytesSync([1]);
      File(p('noted-x.bin.1-a-b$asideSuffix')).writeAsBytesSync([2]);
      final out = await sweepAsideFiles(
        dir,
        extension: '',
        only: (n) => n.startsWith('noted-'),
      );
      expect(out, [p('noted-x.bin')]);
      expect(names(), ['keep.bin.1-a-b$asideSuffix', 'noted-x.bin']);
    });
  });

  group('replaceIfUnchanged', () {
    test('a throwing debugAfterMoveAside puts the target back', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      debugAfterMoveAside = (_) async => throw StateError('hook');
      addTearDown(() => debugAfterMoveAside = null);
      await expectLater(replaceIfUnchanged(tmp, p('a.bin'), [1, 2, 3]), throwsStateError);
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
      expect(names().where((n) => n.contains('.cas-')), isEmpty);
    });

    test('equal bytes: replaced, new bytes at the target, no leftovers', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      final r = await replaceIfUnchanged(tmp, p('a.bin'), [1, 2, 3]);
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(r.keptPath, isNull);
      expect(File(p('a.bin')).readAsBytesSync(), [7, 8]);
      expect(names(), ['a.bin']);
    });

    test('target replaced before the move-aside: changed, newer file intact', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        [1, 2, 3],
        beforeMoveAside: () => File(p('a.bin')).writeAsBytesSync([9, 9, 9]),
      );
      expect(r.outcome, ReplaceOutcome.changed);
      expect(File(p('a.bin')).readAsBytesSync(), [9, 9, 9]);
      expect(tmp.readAsBytesSync(), [7, 8]);
      expect(names(), ['a.bin', 'a.tmp']);
    });

    test('a file appears after the move-aside (changed bytes): kept, newer intact', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        [1, 2, 3],
        beforeMoveAside: () => File(p('a.bin')).writeAsBytesSync([5]),
        afterRead:() => File(p('a.bin')).writeAsBytesSync([9, 9]),
      );
      expect(r.outcome, ReplaceOutcome.changedKept);
      expect(File(p('a.bin')).readAsBytesSync(), [9, 9]);
      expect(File(r.keptPath!).readAsBytesSync(), [5]);
      expect(tmp.existsSync(), isTrue);
    });

    test('a file appears after the move-aside (equal bytes): kept, newer intact', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        [1, 2, 3],
        beforePublish: () => File(p('a.bin')).writeAsBytesSync([9, 9]),
      );
      expect(r.outcome, ReplaceOutcome.supersededKept);
      expect(File(p('a.bin')).readAsBytesSync(), [9, 9]);
      expect(File(r.keptPath!).readAsBytesSync(), [1, 2, 3]);
      expect(conflictCopyOriginalNames(File(r.keptPath!).uri.pathSegments.last, extension: '.bin'), contains('a.bin'));
      expect(tmp.readAsBytesSync(), [7]);
    });

    test('different bytes: changed, original put back byte for byte', () async {
      File(p('a.bin')).writeAsBytesSync([4, 5, 6]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      final r = await replaceIfUnchanged(tmp, p('a.bin'), [1, 2, 3]);
      expect(r.outcome, ReplaceOutcome.changed);
      expect(File(p('a.bin')).readAsBytesSync(), [4, 5, 6]);
      expect(names(), ['a.bin', 'a.tmp']);
    });

    test('absent target and absence expected: published', () async {
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      final r = await replaceIfUnchanged(tmp, p('a.bin'), null);
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(File(p('a.bin')).readAsBytesSync(), [7]);
      expect(names(), ['a.bin']);
    });

    test('absent target but bytes expected: changed, nothing published', () async {
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      final r = await replaceIfUnchanged(tmp, p('a.bin'), [1]);
      expect(r.outcome, ReplaceOutcome.changed);
      expect(names(), ['a.tmp']);
    });

    test('file present but absence expected: changed, file intact', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      final r = await replaceIfUnchanged(tmp, p('a.bin'), null);
      expect(r.outcome, ReplaceOutcome.changed);
      expect(File(p('a.bin')).readAsBytesSync(), [1]);
    });

    test('a throw after the move-aside puts the original back', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      await expectLater(
        replaceIfUnchanged(tmp, p('a.bin'), [1, 2, 3], beforePublish: () => throw StateError('x')),
        throwsA(isA<FileSystemException>()),
      );
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
      expect(names(), ['a.bin', 'a.tmp']);
    });
  });

  group('replaceIfUnchanged failures', () {
    test('a plain difference moves nothing aside', () async {
      File(p('a.bin')).writeAsBytesSync([4]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      var moved = false;
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        [1],
        beforeMoveAside: () => moved = true,
      );
      expect(r.outcome, ReplaceOutcome.changed);
      expect(moved, isFalse);
    });

    test('the target vanishing after the pre-read is changed', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        [1],
        beforeMoveAside: () => File(p('a.bin')).deleteSync(),
      );
      expect(r.outcome, ReplaceOutcome.changed);
      expect(names(), ['a.tmp']);
    });

    test('a file appearing before the restore is kept, not replaced', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        [1],
        beforeMoveAside: () => File(p('a.bin')).writeAsBytesSync([2]),
        beforeRestore: () => File(p('a.bin')).writeAsBytesSync([3]),
      );
      expect(r.outcome, ReplaceOutcome.changedKept);
      expect(File(p('a.bin')).readAsBytesSync(), [3]);
      expect(File(r.keptPath!).readAsBytesSync(), [2]);
    });

    test('a failed restore names the kept file, and scan puts it back', () async {
      final store = PageStore(dir);
      const page = 'p1';
      final text = writePage(
        NotedPage.create(PageMeta.create(id: page, title: 'Old', order: 0)),
      );
      File(store.pathFor(page)).writeAsStringSync(text);
      final other = writePage(
        NotedPage.create(PageMeta.create(id: page, title: 'Other', order: 0)),
      );
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      Object? error;
      try {
        await replaceIfUnchanged(
          tmp,
          store.pathFor(page),
          utf8.encode(text),
          beforeMoveAside: () => File(store.pathFor(page)).writeAsStringSync(other),
          beforeRestore: () => throw StateError('locked'),
        );
      } on FileSystemException catch (e) {
        error = e;
      }
      expect(error.toString(), contains('kept as'));
      expect(File(store.pathFor(page)).existsSync(), isFalse);
      expect(names().where((n) => n.endsWith(asideSuffix)), hasLength(1));

      final entries = await store.scan();
      expect(entries.single, isA<ReadablePage>());
      expect(File(store.pathFor(page)).readAsStringSync(), other);
      expect(names().where((n) => n.endsWith(asideSuffix)), isEmpty);
    });

    test('an open handle on the target throws and leaves it intact', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      final open = File(p('a.bin')).openSync();
      try {
        await expectLater(
          replaceIfUnchanged(tmp, p('a.bin'), [1]),
          throwsA(isA<FileSystemException>()),
        );
      } finally {
        open.closeSync();
      }
      expect(File(p('a.bin')).readAsBytesSync(), [1]);
      expect(names(), ['a.bin', 'a.tmp']);
    }, skip: !Platform.isWindows);
  });

  group('sweep', () {
    NotedPage page(String title) =>
        NotedPage.create(PageMeta.create(id: 'p1', title: title, order: 0));

    test('a leftover with the target absent is restored by scan', () async {
      final store = PageStore(dir);
      final text = writePage(page('Mine'));
      File(p('p1.canvas.1234-ab-cd$asideSuffix')).writeAsStringSync(text);
      final entries = await store.scan();
      expect(entries.single, isA<ReadablePage>());
      expect(File(p('p1.canvas')).readAsStringSync(), text);
      expect(names(), ['p1.canvas']);
    });

    test('a stale verified file is published when the target is absent', () async {
      final store = PageStore(dir);
      final text = writePage(page('Mine'));
      File(p('p1.canvas.1-a-b$verifiedSuffix')).writeAsStringSync(text);
      expect((await store.scan()).single, isA<ReadablePage>());
      expect(File(p('p1.canvas')).readAsStringSync(), text);
      expect(names(), ['p1.canvas']);
    });

    test('a stale verified file is kept as a conflict copy when the target is occupied', () async {
      final store = PageStore(dir);
      final theirs = writePage(page('Theirs'));
      final old = writePage(page('Old'));
      File(p('p1.canvas')).writeAsStringSync(theirs);
      File(p('p1.canvas.1-a-b$verifiedSuffix')).writeAsStringSync(old);
      final entries = await store.scan();
      expect(entries.whereType<ReadablePage>(), hasLength(1));
      final copy = entries.whereType<ConflictCopyPage>().single;
      expect(copy.originalPath, p('p1.canvas'));
      expect(File(copy.path).readAsStringSync(), old);
      expect(File(p('p1.canvas')).readAsStringSync(), theirs);
      expect(names(), hasLength(2));
    });

    // The MCP server's aside, left over after a kept drop: `<stem>-NOTED-MCP-<hex>.canvas.<pid>-a-b.cas-verified`.
    test('a kept MCP aside (verified drop name) is published by scan as a conflict copy of the page', () async {
      final store = PageStore(dir);
      final theirs = writePage(page('Theirs'));
      final old = writePage(page('Old'));
      File(p('p1.canvas')).writeAsStringSync(theirs);
      const mcp = 'p1-NOTED-MCP-0123456789abcdef.canvas';
      File(p('$mcp.1-a-b$verifiedSuffix')).writeAsStringSync(old);
      final entries = await store.scan();
      final copy = entries.whereType<ConflictCopyPage>().single;
      expect(copy.path, p(mcp));
      expect(copy.originalPath, p('p1.canvas'));
      expect(File(copy.path).readAsStringSync(), old);
      expect(File(p('p1.canvas')).readAsStringSync(), theirs);
      expect(names(), hasLength(2));
    });

    test('a kept MCP aside whose own name is taken becomes a -conflict- copy that maps to the page', () async {
      final store = PageStore(dir);
      final theirs = writePage(page('Theirs'));
      final old = writePage(page('Old'));
      final other = writePage(page('Other'));
      File(p('p1.canvas')).writeAsStringSync(theirs);
      const mcp = 'p1-NOTED-MCP-0123456789abcdef.canvas';
      File(p(mcp)).writeAsStringSync(other);
      File(p('$mcp.1-a-b$verifiedSuffix')).writeAsStringSync(old);
      await sweepAsideFiles(dir);
      final copies = names().where((n) => n.contains('-conflict-')).toList();
      expect(copies, hasLength(1));
      expect(File(p(copies.single)).readAsStringSync(), old);
      expect(conflictCopyOriginalNames(copies.single), contains('p1.canvas'));
      expect(names().where((n) => n.endsWith(verifiedSuffix)), isEmpty);
      expect(await store.scan(), isNotEmpty);
    });

    test('with extension empty, a non-page leftover is put back or kept as a copy', () async {
      File(p('x.bin.1-a-b$asideSuffix')).writeAsBytesSync([1]);
      File(p('y.bin')).writeAsBytesSync([9]);
      File(p('y.bin.1-a-b$verifiedSuffix')).writeAsBytesSync([2]);
      final out = await sweepAsideFiles(dir, extension: '');
      expect(out, hasLength(2));
      expect(File(p('x.bin')).readAsBytesSync(), [1]);
      expect(File(p('y.bin')).readAsBytesSync(), [9]);
      final copy = names().singleWhere((n) => n.startsWith('y.bin-') || n.startsWith('y-'));
      expect(File(p(copy)).readAsBytesSync(), [2]);
      expect(names(), hasLength(3));
    });

    test('a non-page leftover is left alone and listed', () async {
      final store = PageStore(dir);
      File(p('x.bin.1-a-b$asideSuffix')).writeAsBytesSync([1]);
      final entries = await store.scan();
      expect(entries.single, isA<UnreadablePage>());
      expect(names(), ['x.bin.1-a-b$asideSuffix']);
    });

    test('a leftover that cannot be moved is listed as unreadable', () async {
      final store = PageStore(dir);
      final name = 'p1.canvas.1-a-b$asideSuffix';
      File(p(name)).writeAsStringSync(writePage(page('Mine')));
      final open = File(p(name)).openSync();
      try {
        final entries = await store.scan();
        expect(entries.single, isA<UnreadablePage>());
        expect(entries.single.path, p(name));
      } finally {
        open.closeSync();
      }
      expect(File(p(name)).existsSync(), isTrue);
    }, skip: !Platform.isWindows);

    test('a leftover with the target present is surfaced, not deleted', () async {
      final store = PageStore(dir);
      final mine = writePage(page('Mine'));
      final theirs = writePage(page('Theirs'));
      File(p('p1.canvas')).writeAsStringSync(theirs);
      File(p('p1.canvas.1234-ab-cd$asideSuffix')).writeAsStringSync(mine);
      final entries = await store.scan();
      expect(entries.whereType<ReadablePage>(), hasLength(1));
      final copy = entries.whereType<ConflictCopyPage>().single;
      expect(copy.originalPath, p('p1.canvas'));
      expect(File(copy.path).readAsStringSync(), mine);
      expect(File(p('p1.canvas')).readAsStringSync(), theirs);
      expect(names().where((n) => n.endsWith(asideSuffix)), isEmpty);
    });
  });

  group('stillAllowed (asked right before the publish)', () {
    NotedPage page(String title) =>
        NotedPage.create(PageMeta.create(id: 'p1', title: title, order: 0));

    test('false: nothing replaced, the original is back byte for byte, refused, no leftovers but the caller\'s temp', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      final order = <String>[];
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        [1, 2, 3],
        beforePublish: () => order.add('beforePublish'),
        stillAllowed: () {
          order.add('stillAllowed');
          return false;
        },
      );
      expect(r.refused, isTrue);
      expect(r.replaced, isFalse);
      expect(r.keptPath, isNull);
      expect(order, ['beforePublish', 'stillAllowed']);
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
      expect(tmp.readAsBytesSync(), [7, 8], reason: 'the temp stays for the caller');
      expect(names(), ['a.bin', 'a.tmp']);
    });

    test('true: replaced as without it', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      var asked = 0;
      final r = await replaceIfUnchanged(tmp, p('a.bin'), [1, 2, 3], stillAllowed: () => ++asked > 0);
      expect(r.replaced, isTrue);
      expect(r.refused, isFalse);
      expect(asked, 1);
      expect(File(p('a.bin')).readAsBytesSync(), [7, 8]);
      expect(names(), ['a.bin']);
    });

    test('false is not asked when the target already changed: changed, not refused', () async {
      File(p('a.bin')).writeAsBytesSync([9]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      var asked = 0;
      final r = await replaceIfUnchanged(tmp, p('a.bin'), [1, 2, 3], stillAllowed: () => ++asked > 0 && false);
      expect(r.outcome, ReplaceOutcome.changed);
      expect(r.refused, isFalse);
      expect(asked, 0);
    });

    test('no file expected, no stillAllowed: one publish attempt, no retry', () async {
      final tmp = File(p('n.tmp'))..writeAsBytesSync([7, 8]);
      var calls = 0;
      await expectLater(
        replaceIfUnchanged(tmp, p('n.bin'), null, beforePublish: () {
          calls++;
          throw const FileSystemException('busy');
        }),
        throwsA(isA<FileSystemException>()),
      );
      expect(calls, 1);
    });

    test('no file expected (a new file), false: nothing is created', () async {
      final tmp = File(p('n.tmp'))..writeAsBytesSync([7, 8]);
      final r = await replaceIfUnchanged(tmp, p('n.bin'), null, stillAllowed: () => false);
      expect(r.refused, isTrue);
      expect(names(), ['n.tmp']);
    });

    test('PageStore.saveIfUnchanged, false: the file is intact, refused, its temp removed', () async {
      final store = PageStore(dir);
      await store.save(page('Old'));
      final text = await store.readText('p1');
      final r = await store.saveIfUnchanged(page('Mine'), text, stillAllowed: () => false);
      expect(r.refused, isTrue);
      expect(await store.readText('p1'), text);
      expect(names(), ['p1.canvas']);
    });

    test('PageStore.publishAtIfUnchanged, false: the file at that path is intact, refused, no leftovers', () async {
      final store = PageStore(dir);
      await store.save(page('Old'));
      final other = p('p1-HOST.canvas');
      final otherText = writePage(page('Other'));
      File(other).writeAsStringSync(otherText);
      final r = await store.publishAtIfUnchanged(other, page('Mine'), otherText, stillAllowed: () => false);
      expect(r.refused, isTrue);
      expect(File(other).readAsStringSync(), otherText);
      expect(names(), ['p1-HOST.canvas', 'p1.canvas']);
    });

    test('PageStore.saveIfUnchanged, true: published', () async {
      final store = PageStore(dir);
      await store.save(page('Old'));
      final text = await store.readText('p1');
      final r = await store.saveIfUnchanged(page('Mine'), text, stillAllowed: () => true);
      expect(r.replaced, isTrue);
      expect(await store.readText('p1'), writePage(page('Mine')));
    });
  });

  group('PageStore.saveIfUnchanged', () {
    NotedPage page(String title) =>
        NotedPage.create(PageMeta.create(id: 'p1', title: title, order: 0));

    test('supersededKept keeps the original as a conflict copy that the scan finds', () async {
      final store = PageStore(dir);
      await store.save(page('Old'));
      final text = await store.readText('p1');
      final theirs = writePage(page('Theirs'));
      final r = await store.saveIfUnchanged(
        page('Mine'),
        text,
        beforePublish: () => File(store.pathFor('p1')).writeAsStringSync(theirs),
      );
      expect(r.outcome, ReplaceOutcome.supersededKept);
      expect(await store.readText('p1'), theirs);
      // The original-only content survives, under a recognised conflict-copy name.
      expect(File(r.keptPath!).readAsStringSync(), text);
      expect(names(), hasLength(2));
      final entries = await store.scan();
      final copy = entries.whereType<ConflictCopyPage>().single;
      expect(copy.path, r.keptPath);
      expect(copy.originalPath, store.pathFor('p1'));
    });

    test('supersededKept keeps the original even when it equals the written text', () async {
      final store = PageStore(dir);
      await store.save(page('Same'));
      final text = await store.readText('p1');
      final r = await store.saveIfUnchanged(
        page('Same'),
        text,
        beforePublish: () => File(store.pathFor('p1')).writeAsStringSync(writePage(page('T'))),
      );
      expect(r.outcome, ReplaceOutcome.supersededKept);
      expect(File(r.keptPath!).readAsStringSync(), text);
    });

    test('a crash after the verify leaves a leftover the scan keeps as a conflict copy', () async {
      final store = PageStore(dir);
      await store.save(page('Old'));
      final text = await store.readText('p1');
      final theirs = writePage(page('Theirs'));
      // Simulate the crash: the hook throws after the original was set aside and
      // verified, and a sync writer has taken the target; the restore also fails.
      await expectLater(
        store.saveIfUnchanged(
          page('Mine'),
          text,
          beforePublish: () {
            File(store.pathFor('p1')).writeAsStringSync(theirs);
            throw StateError('crash');
          },
          beforeRestore: () => throw StateError('crash'),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(names().where((n) => n.endsWith(verifiedSuffix)), hasLength(1));
      final entries = await store.scan();
      final copy = entries.whereType<ConflictCopyPage>().single;
      expect(File(copy.path).readAsStringSync(), text);
      expect(await store.readText('p1'), theirs);
    });

    test('changedKept keeps a leftover that is not verified equal', () async {
      final store = PageStore(dir);
      await store.save(page('Old'));
      final text = await store.readText('p1');
      final other = writePage(page('Other'));
      final r = await store.saveIfUnchanged(
        page('Mine'),
        text,
        beforeMoveAside: () => File(store.pathFor('p1')).writeAsStringSync(other),
        beforeRestore: () => File(store.pathFor('p1')).writeAsStringSync('x'),
      );
      expect(r.outcome, ReplaceOutcome.changedKept);
      expect(File(r.keptPath!).readAsStringSync(), other);
      expect(await store.readText('p1'), 'x');
    });

    test('replaces when unchanged and removes its temp', () async {
      final store = PageStore(dir);
      await store.save(page('Old'));
      final text = await store.readText('p1');
      final r = await store.saveIfUnchanged(page('New'), text);
      expect(r.replaced, isTrue);
      expect((await store.load('p1')).meta.title, 'New');
      expect(names(), ['p1.canvas']);
    });

    test('a sync write between read and replace is not lost', () async {
      final store = PageStore(dir);
      await store.save(page('Old'));
      final text = await store.readText('p1');
      final theirs = writePage(page('Theirs'));
      final r = await store.saveIfUnchanged(
        page('Mine'),
        text,
        beforeMoveAside: () => File(store.pathFor('p1')).writeAsStringSync(theirs),
      );
      expect(r.outcome, ReplaceOutcome.changed);
      expect(await store.readText('p1'), theirs);
      expect(names(), ['p1.canvas']);
    });

    test('removes its temp when a hook throws', () async {
      final store = PageStore(dir);
      await store.save(page('Old'));
      final text = await store.readText('p1');
      await expectLater(
        store.saveIfUnchanged(page('New'), text, beforePublish: () => throw StateError('x')),
        throwsA(isA<FileSystemException>()),
      );
      expect(await store.readText('p1'), text);
      expect(names(), ['p1.canvas']);
    });

    test('absent expected behaves like saveNew', () async {
      final store = PageStore(dir);
      expect((await store.saveIfUnchanged(page('New'), null)).replaced, isTrue);
      expect((await store.saveIfUnchanged(page('Other'), null)).replaced, isFalse);
      expect((await store.load('p1')).meta.title, 'New');
      expect(names(), ['p1.canvas']);
    });
  });

  group('files that are not downloaded', () {
    tearDown(() {
      debugDatalessAbi = null;
      debugResetDataless();
    });

    // Every existing file counts as dataless (no lstat in this process).
    void failClosed() {
      debugDatalessAbi = Abi.macosX64; // no lstat$INODE64 off Apple: every existing file fails closed
      debugResetDataless();
    }

    void stubOnly(String name) => File(p('.$name.icloud')).writeAsStringSync('');

    Future<void> busy(Future<Object?> Function() call) => expectLater(
      call,
      throwsA(isA<StorageBusy>().having((e) => e.reason, 'reason', StorageBusyReason.dataless)),
    );

    test('a stub-only target is busy, never absent or changed, in all three primitives', () async {
      stubOnly('a.bin');
      final tmp = File(p('t.tmp'))..writeAsBytesSync([9]);
      await busy(() => replaceIfUnchanged(tmp, p('a.bin'), [1]));
      await busy(() => replaceIfUnchanged(tmp, p('a.bin'), null, identity: ContentIdentity.ofBytes([1])));
      await busy(() => deleteFileIfUnchanged(p('a.bin'), [1]));
      await busy(() => deleteFileIfMatches(p('a.bin'), identity: ContentIdentity.ofBytes([1])));
      expect(names(), ['.a.bin.icloud', 't.tmp']);
    });

    test('a dataless target is not read: busy, and nothing moved', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      final tmp = File(p('t.tmp'))..writeAsBytesSync([9]);
      failClosed();
      await busy(() => replaceIfUnchanged(tmp, p('a.bin'), [1]));
      await busy(() => deleteFileIfUnchanged(p('a.bin'), [1]));
      debugDatalessAbi = null;
      expect(File(p('a.bin')).readAsBytesSync(), [1]);
      expect(names(), ['a.bin', 't.tmp']);
    }, skip: (Platform.isMacOS || Platform.isIOS) ? 'a real lstat exists: nothing fails closed' : null);

    test('a target that turns dataless as it is set aside is put back, then busy', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      final tmp = File(p('t.tmp'))..writeAsBytesSync([9]);
      void turn() {
        debugDatalessAbi = Abi.macosX64; // no lstat$INODE64 off Apple: every existing file fails closed
        debugResetDataless();
      }

      await busy(() => replaceIfUnchanged(tmp, p('a.bin'), [1], beforeMoveAside: turn));
      debugDatalessAbi = null;
      expect(names(), ['a.bin', 't.tmp']);
      await busy(() => deleteFileIfUnchanged(p('a.bin'), [1], beforeMoveAside: turn));
      debugDatalessAbi = null;
      expect(names(), ['a.bin', 't.tmp']);
      expect(File(p('a.bin')).readAsBytesSync(), [1]);
    }, skip: (Platform.isMacOS || Platform.isIOS) ? 'a real lstat exists: nothing fails closed' : null);

    test('a target that vanishes for a stub as it is set aside is busy, never absent or changed', () async {
      final tmp = File(p('t.tmp'))..writeAsBytesSync([9]);
      void swap() {
        File(p('a.bin')).deleteSync();
        stubOnly('a.bin');
      }

      File(p('a.bin')).writeAsBytesSync([1]);
      await busy(() => replaceIfUnchanged(tmp, p('a.bin'), [1], beforeMoveAside: swap));
      File(p('.a.bin.icloud')).deleteSync();
      File(p('a.bin')).writeAsBytesSync([1]);
      await busy(() => deleteFileIfUnchanged(p('a.bin'), [1], beforeMoveAside: swap));
      File(p('.a.bin.icloud')).deleteSync();
      File(p('a.bin')).writeAsBytesSync([1]);
      await busy(() => deleteFileIfMatches(p('a.bin'), bytes: [1], beforeMoveAside: swap));
      expect(names(), ['.a.bin.icloud', 't.tmp']);
    });

    test('a drop whose aside vanished, with a stub at the target, is changed, never absent', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      final r = await deleteFileIfUnchanged(
        p('a.bin'),
        [1],
        beforeAsideDelete: (aside) async {
          File(aside).deleteSync();
          stubOnly('a.bin');
        },
      );
      expect(r.outcome, DeleteOutcome.changed);
      expect(names(), ['.a.bin.icloud']);
    });

    test('an aside that turns dataless and can not go back is reported as kept, not as busy', () async {
      void turn() {
        debugDatalessAbi = Abi.macosX64; // no lstat$INODE64 off Apple: every existing file fails closed
        debugResetDataless();
      }

      // Something new arrives at the target while the aside is being put back.
      void occupy() => File(p('a.bin')).writeAsBytesSync([7]);

      File(p('a.bin')).writeAsBytesSync([1]);
      final tmp = File(p('t.tmp'))..writeAsBytesSync([9]);
      final r = await replaceIfUnchanged(tmp, p('a.bin'), [1], beforeMoveAside: turn, beforeRestore: occupy);
      expect(r.outcome, ReplaceOutcome.changedKept);
      expect(r.keptPath, isNotNull);
      expect(File(r.keptPath!).existsSync(), isTrue);
      expect(File(p('a.bin')).readAsBytesSync(), [7]);

      debugDatalessAbi = null;
      File(r.keptPath!).deleteSync();
      File(p('a.bin')).writeAsBytesSync([1]);
      final d = await deleteFileIfUnchanged(p('a.bin'), [1], beforeMoveAside: turn, beforeRestore: occupy);
      expect(d.outcome, DeleteOutcome.changedKept);
      expect(File(d.keptPath!).existsSync(), isTrue);
      expect(File(p('a.bin')).readAsBytesSync(), [7]);
    }, skip: (Platform.isMacOS || Platform.isIOS) ? 'a real lstat exists: nothing fails closed' : null);

    test('a readable file with a stub beside it is busy before anything moves: no aside, no conflict copy', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      stubOnly('a.bin');
      final tmp = File(p('t.tmp'))..writeAsBytesSync([9]);
      await busy(() => replaceIfUnchanged(tmp, p('a.bin'), [1]));
      await busy(() => replaceIfUnchanged(tmp, p('a.bin'), null, identity: ContentIdentity.ofBytes([1])));
      await busy(() => deleteFileIfUnchanged(p('a.bin'), [1]));
      await busy(() => deleteFileIfMatches(p('a.bin'), identity: ContentIdentity.ofBytes([1])));
      expect(names(), ['.a.bin.icloud', 'a.bin', 't.tmp']);
      expect(File(p('a.bin')).readAsBytesSync(), [1]);
    });

    test('a publish onto a stubbed name is taken: nothing is published', () async {
      stubOnly('a.bin');
      final tmp = File(p('t.tmp'))..writeAsBytesSync([9]);
      expect(await publishExclusive(tmp, p('a.bin')), isFalse);
      expect(names(), ['.a.bin.icloud', 't.tmp']);
    });
  });
}

void deleteTests() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('noted_cad'));
  tearDown(() async => dir.delete(recursive: true));
  String p(String n) => '${dir.path}${Platform.pathSeparator}$n';
  List<String> names() =>
      dir.listSync().map((f) => f.path.split(RegExp(r'[\\/]')).last).toList()..sort();

  group('deleteFileIfUnchanged', () {
    test('equal bytes: deleted, nothing left', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final r = await deleteFileIfUnchanged(p('a.bin'), [1, 2, 3]);
      expect(r.outcome, DeleteOutcome.deleted);
      expect(names(), isEmpty);
    });

    test('no file: absent', () async {
      expect((await deleteFileIfUnchanged(p('a.bin'), [1])).outcome, DeleteOutcome.absent);
    });

    test('different bytes: changed, file untouched', () async {
      File(p('a.bin')).writeAsBytesSync([9]);
      final r = await deleteFileIfUnchanged(p('a.bin'), [1]);
      expect(r.outcome, DeleteOutcome.changed);
      expect(File(p('a.bin')).readAsBytesSync(), [9]);
    });

    test('replaced between the check and the move-aside: put back, byte for byte', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final r = await deleteFileIfUnchanged(
        p('a.bin'),
        [1, 2, 3],
        beforeMoveAside: () => File(p('a.bin')).writeAsBytesSync([4, 5]),
      );
      expect(r.outcome, DeleteOutcome.changed);
      expect(File(p('a.bin')).readAsBytesSync(), [4, 5]);
      expect(names(), ['a.bin']);
    });

    test('a file appears while the changed one is set aside: both kept', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final r = await deleteFileIfUnchanged(
        p('a.bin'),
        [1, 2, 3],
        beforeMoveAside: () => File(p('a.bin')).writeAsBytesSync([4, 5]),
        afterRead: () => File(p('a.bin')).writeAsBytesSync([7]),
      );
      expect(r.outcome, DeleteOutcome.changedKept);
      expect(File(p('a.bin')).readAsBytesSync(), [7]);
      expect(File(r.keptPath!).readAsBytesSync(), [4, 5]);
      expect(r.keptPath!.endsWith(asideSuffix), isTrue);
    });
  });

  group('deleteFileIfMatches', () {
    test('a matching content identity: deleted', () async {
      File(p('a.png')).writeAsBytesSync([1, 2, 3]);
      final id = ContentIdentity.ofBytes([1, 2, 3]);
      expect(await ContentIdentity.ofFile(p('a.png')), id);
      final r = await deleteFileIfMatches(p('a.png'), identity: id);
      expect(r.outcome, DeleteOutcome.deleted);
      expect(names(), isEmpty);
    });

    test('same length, different content: kept, byte for byte', () async {
      File(p('a.png')).writeAsBytesSync([1, 2, 4]);
      final r = await deleteFileIfMatches(p('a.png'), identity: ContentIdentity.ofBytes([1, 2, 3]));
      expect(r.outcome, DeleteOutcome.changed);
      expect(File(p('a.png')).readAsBytesSync(), [1, 2, 4]);
      expect(names(), ['a.png']);
    });

    test('replaced before the move-aside: the newer file is put back', () async {
      File(p('a.png')).writeAsBytesSync([1, 2, 3]);
      final r = await deleteFileIfMatches(
        p('a.png'),
        identity: ContentIdentity.ofBytes([1, 2, 3]),
        beforeMoveAside: () => File(p('a.png')).writeAsBytesSync([8, 8]),
      );
      expect(r.outcome, DeleteOutcome.changed);
      expect(File(p('a.png')).readAsBytesSync(), [8, 8]);
      expect(names(), ['a.png']);
    });

    test('a file appearing while a changed one is set aside: both kept and reported', () async {
      File(p('a.png')).writeAsBytesSync([1, 2, 3]);
      final r = await deleteFileIfMatches(
        p('a.png'),
        identity: ContentIdentity.ofBytes([1, 2, 3]),
        beforeMoveAside: () => File(p('a.png')).writeAsBytesSync([8, 8]),
        afterRead: () => File(p('a.png')).writeAsBytesSync([7]),
      );
      expect(r.outcome, DeleteOutcome.changedKept);
      expect(File(p('a.png')).readAsBytesSync(), [7]);
      expect(File(r.keptPath!).readAsBytesSync(), [8, 8]);
    });

    test('a failed delete whose put-back is blocked names the kept file', () async {
      File(p('a.png')).writeAsBytesSync([1, 2, 3]);
      Object? error;
      try {
        await deleteFileIfMatches(
          p('a.png'),
          bytes: [1, 2, 3],
          beforeDelete: () async {
            File(p('a.png')).writeAsBytesSync([5]);
            throw StateError('boom');
          },
        );
      } on FileSystemException catch (e) {
        error = e;
      }
      expect(error.toString(), contains('kept as'));
      expect(File(p('a.png')).readAsBytesSync(), [5]);
      final kept = names().singleWhere((n) => n.endsWith(asideSuffix));
      expect(File(p(kept)).readAsBytesSync(), [1, 2, 3]);
      // A non-page leftover comes back through the sweep with no extension.
      File(p('a.png')).deleteSync();
      await sweepAsideFiles(dir, extension: '');
      expect(File(p('a.png')).readAsBytesSync(), [1, 2, 3]);
    });

    test('exactly one of bytes and identity is required', () async {
      expect(() => deleteFileIfMatches(p('a')), throwsArgumentError);
      expect(
        () => deleteFileIfMatches(p('a'), bytes: [1], identity: ContentIdentity.ofBytes([1])),
        throwsArgumentError,
      );
    });
  });

  test('conflictCopyName is recognised by conflictCopyOriginalNames', () {
    final n = conflictCopyName('3f2a-b1.canvas');
    expect(conflictCopyOriginalNames(n), contains('3f2a-b1.canvas'));
    expect(n, startsWith('3f2a-b1-conflict-'));
    final a = conflictCopyName('x.png', extension: '.png');
    expect(a, matches(RegExp(r'^x-conflict-[0-9a-f]{8}\.png$')));
    expect(conflictCopyName('noext', extension: ''), startsWith('noext-conflict-'));
  });

  test('PageStore.deleteIfUnchanged deletes only the expected text', () async {
    final store = PageStore(dir);
    final page = NotedPage.create(PageMeta.create(id: 'p1', title: 'A', order: 0));
    await store.save(page);
    final text = await store.readText('p1');
    final changed = await store.deleteIfUnchanged(
      'p1',
      text,
      beforeMoveAside: () => File(store.pathFor('p1')).writeAsStringSync('newer'),
    );
    expect(changed.outcome, DeleteOutcome.changed);
    expect(File(store.pathFor('p1')).readAsStringSync(), 'newer');
    File(store.pathFor('p1')).writeAsStringSync(text);
    expect((await store.deleteIfUnchanged('p1', text)).deleted, isTrue);
    expect(File(store.pathFor('p1')).existsSync(), isFalse);
  });
}

void saveNewTextTests() {
  test('PageStore.saveNewText writes the given text byte for byte, never over a file', () async {
    final dir = await Directory.systemTemp.createTemp('noted_snt');
    addTearDown(() => dir.delete(recursive: true));
    final store = PageStore(dir);
    final page = NotedPage.create(PageMeta.create(id: 'p1', title: 'A', order: 0));
    final text = '${writePage(page)}\r\n';
    expect(await store.saveNewText(page, text), isTrue);
    expect(File(store.pathFor('p1')).readAsStringSync(), text);
    expect(await store.saveNewText(page, 'other'), isFalse);
    expect(File(store.pathFor('p1')).readAsStringSync(), text);
  });
}

void main() => runWithAndWithoutCoordinator(suite);
FileSystemException _busy(String path, [int code = 32]) =>
    FileSystemException('busy', path, OSError('', code));

// A reader that holds a file (a Windows sharing violation) lets go in a moment:
// the save primitives try again where nothing has moved yet.
void sharingTests() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('noted_share');
    debugSharingRetryDelays = List.filled(4, Duration.zero);
    debugSharingAsWindows = true;
  });
  tearDown(() async {
    debugSharingRetryDelays = null;
    debugSharingAsWindows = null;
    await dir.delete(recursive: true);
  });

  String p(String n) => '${dir.path}${Platform.pathSeparator}$n';
  List<String> names() =>
      dir.listSync().map((f) => f.path.split(RegExp(r'[\\/]')).last).toList()..sort();

  group('sharing violation: replaceIfUnchanged', () {
    test('two violations at the move aside, then the publish lands', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      var tries = 0;
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        [1, 2, 3],
        beforeMoveAside: () {
          if (++tries <= 2) throw _busy(p('a.bin'));
        },
      );
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(tries, 3);
      expect(File(p('a.bin')).readAsBytesSync(), [7, 8]);
      expect(names(), ['a.bin']);
    });

    test('a violation on every try: five tries, then the error, the target untouched', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      var tries = 0;
      Object? error;
      try {
        await replaceIfUnchanged(
          tmp,
          p('a.bin'),
          [1, 2, 3],
          beforeMoveAside: () {
            tries++;
            throw _busy(p('a.bin'));
          },
        );
      } on FileSystemException catch (e) {
        error = e;
      }
      expect((error as FileSystemException?)?.osError?.errorCode, 32);
      expect(tries, 5);
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
      expect(names(), ['a.bin', 'a.tmp']);
    });

    test('the target changed between the tries: changed, nothing written', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      var tries = 0;
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        [1, 2, 3],
        beforeMoveAside: () {
          tries++;
          File(p('a.bin')).writeAsBytesSync([9]);
          throw _busy(p('a.bin'));
        },
      );
      expect(r.outcome, ReplaceOutcome.changed);
      expect(tries, 1);
      expect(File(p('a.bin')).readAsBytesSync(), [9]);
    });

    // A regression guard (it passes without the change): another error is
    // never retried.
    test('errno 5 is rethrown at once, after one try', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      var tries = 0;
      Object? error;
      try {
        await replaceIfUnchanged(
          tmp,
          p('a.bin'),
          [1, 2, 3],
          beforeMoveAside: () {
            tries++;
            throw _busy(p('a.bin'), 5);
          },
        );
      } on FileSystemException catch (e) {
        error = e;
      }
      expect((error as FileSystemException?)?.osError?.errorCode, 5);
      expect(tries, 1);
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
    });

    test('the compare read fails with errno 32, then 33: tried again, the save lands', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      var reads = 0;
      debugBeforeCompare = (t) {
        if (++reads <= 2) throw _busy(t, reads == 1 ? 32 : 33);
      };
      addTearDown(() => debugBeforeCompare = null);
      final r = await replaceIfUnchanged(tmp, p('a.bin'), [1, 2, 3]);
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(reads, 3);
      expect(File(p('a.bin')).readAsBytesSync(), [7, 8]);
    });

    test('a file that turns dataless during a wait is busy, not changed', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      var tries = 0;
      await expectLater(
        replaceIfUnchanged(
          tmp,
          p('a.bin'),
          [1, 2, 3],
          beforeMoveAside: () {
            if (++tries > 1) return;
            File(p('.a.bin.icloud')).writeAsStringSync('');
            throw _busy(p('a.bin'));
          },
        ),
        throwsA(isA<StorageBusy>()),
      );
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
      expect(tries, 1);
    });

    test('at the publish, sharing violations do not use up the other errors\' four tries', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      var tries = 0;
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        [1, 2, 3],
        beforePublish: () {
          tries++;
          if (tries <= 2) throw _busy(p('a.tmp'));
          if (tries <= 5) throw const FileSystemException('disk error');
        },
      );
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(tries, 6);
      expect(File(p('a.bin')).readAsBytesSync(), [7, 8]);
    });

    test('a violation at the publish is tried five times in all, then the target is put back', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      var tries = 0;
      Object? error;
      try {
        await replaceIfUnchanged(
          tmp,
          p('a.bin'),
          [1, 2, 3],
          beforePublish: () {
            tries++;
            throw _busy(p('a.tmp'));
          },
        );
      } on FileSystemException catch (e) {
        error = e;
      }
      expect((error as FileSystemException?)?.osError?.errorCode, 32);
      expect(tries, 5);
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
      expect(names().where((n) => n.contains('.cas-')), isEmpty);
    });
  });

  group('R-1 (0305): whether a failed publish was ever at the target', () {
    // The error of a replace whose OS publish is [publish]; [back] is the OS
    // call that puts the original back.
    Future<Object?> failure(void Function(String from, String to) publish, {bool Function(String from, String to)? back, bool Function()? stillAllowed}) async {
      addTearDown(() {
        debugPublishAsAndroid = null;
        nonLinkPublisher = null;
      });
      debugPublishAsAndroid = true;
      nonLinkPublisher = (from, to, hook, {retainLink = false}) {
        hook?.call();
        if (from.endsWith('a.tmp')) publish(from, to);
        if (back != null) return back(from, to);
        if (File(to).existsSync()) return false;
        File(from).renameSync(to); // the original going back
        return true;
      };
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      try {
        final r = await replaceIfUnchanged(tmp, p('a.bin'), [1, 2, 3], stillAllowed: stillAllowed);
        return r;
      } on Object catch (e) {
        return e;
      }
    }

    test('refused by the OS with nothing there: said so, with the OS error, and the original is back', () async {
      final e = await failure((from, to) => throw _busy(to, 5));
      expect(e, isA<PublishNotInstalled>());
      expect((e! as PublishNotInstalled).osError?.errorCode, 5);
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
      expect(names().where((n) => n.contains('.cas-')), isEmpty);
    });

    // Never a plain failure once something is at the name: the caller would
    // write again.
    final inDoubt = isA<ReplaceResult>()
        .having((r) => r.outcome, 'outcome', ReplaceOutcome.supersededKept)
        .having((r) => r.mayBeInstalled, 'mayBeInstalled', isTrue);

    test('a throw with the new file there: not said', () async {
      final e = await failure((from, to) {
        File(from).copySync(to);
        throw const FileSystemException('failed after the call');
      });
      expect(e, inDoubt);
    });

    test('a throw with another file there: not said, and nothing is lost', () async {
      final e = await failure((from, to) {
        File(to).writeAsBytesSync([5]);
        throw const FileSystemException('failed after the call');
      });
      expect(e, inDoubt);
      expect(File(p('a.bin')).readAsBytesSync(), [5]);
      final kept = dir.listSync().whereType<File>().where((f) => f.path.contains('a') && f.readAsBytesSync().length == 3);
      expect(kept, hasLength(1), reason: 'the original is kept beside it');
    });

    // Verification 3, R-8: an empty target and the original back say nothing of
    // the past. Each try must have been refused by the OS for certain. A code
    // is taken in turn by the tries, the last one by the rest.
    void Function(String from, String to) failing(List<int?> codes) {
      var i = 0;
      return (from, to) {
        final code = codes[i < codes.length ? i++ : i - 1];
        throw FileSystemException('failed', to, code == null ? null : OSError('', code));
      };
    }

    for (final windows in [true, false]) {
      final where = windows ? 'Windows' : 'POSIX';
      final certain = windows ? [5, 19, 32, 33, 39, 112] : [1, 13, 28, 30];
      final one = certain.first;
      for (final codes in <List<int?>>[for (final c in certain) [c], [one, certain.last]]) {
        test('$where: every try refused with a definite code (${codes.join(', ')}): said so', () async {
          debugSharingAsWindows = windows;
          expect(await failure(failing(codes)), isA<PublishNotInstalled>());
          expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
        });
      }
      for (final codes in <List<int?>>[
        for (final c in windows ? [2, 3, 17, 53, 59, 64, 65, 67, 121, 1117] : [2, 5, 18, 32, 110, 112]) [c],
        [null],
        [OSError.noErrorCode],
        [OSError.noErrorCode, one],
        [one, 64, one], // one unknown among definite ones, first, between, last
        [64, one],
        [one, one, one, 64],
      ]) {
        test('$where: a try failed with a code that says nothing (${codes.join(', ')}): not said, though the original is back', () async {
          debugSharingAsWindows = windows;
          final e = await failure(failing(codes));
          expect(e, allOf(isA<FileSystemException>(), isNot(isA<PublishNotInstalled>())));
          expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
        });
      }
    }

    // GetLastError can read 0 after a failed move: the try has no code then.
    test('Windows: a try without a code waits as a sharing violation does, and the fifth lands', () async {
      debugSharingRetryDelays = null;
      final waits = <int>[];
      var tries = 0;
      final e = await runZoned(
        () => failure((from, to) {
          if (++tries < 5) throw _busy(to, OSError.noErrorCode);
        }),
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, d, f) {
            if (d > const Duration(seconds: 1)) return parent.createTimer(zone, d, f); // the coordinator's time limit
            waits.add(d.inMilliseconds);
            return parent.createTimer(zone, Duration.zero, f);
          },
        ),
      );
      expect(e, isA<ReplaceResult>().having((r) => r.replaced, 'replaced', isTrue));
      expect(tries, 5);
      expect(waits, [50, 100, 200, 400]);
      expect(File(p('a.bin')).readAsBytesSync(), [7, 8]);
    });

    test('Windows: a try without a code with the target\'s folder gone gets the ordinary tries', () async {
      var tries = 0;
      final e = await failure((from, to) {
        tries++;
        throw _busy(p('gone/a.bin'), OSError.noErrorCode);
      });
      expect(e, isA<FileSystemException>());
      expect(tries, 4);
    });

    test('Windows: installed, the code lost and the file taken away by sync, then refused for certain: still not said', () async {
      var tries = 0;
      final e = await failure((from, to) {
        if (++tries > 1) throw _busy(to);
        File(from).copySync(to);
        File(to).deleteSync();
        throw _busy(to, OSError.noErrorCode);
      });
      expect(tries, greaterThan(1));
      expect(e, allOf(isA<FileSystemException>(), isNot(isA<PublishNotInstalled>())));
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
    });

    test('installed, reported as failed and taken away by sync before the tries end: not said', () async {
      final e = await failure((from, to) {
        File(from).copySync(to);
        File(to).deleteSync();
        throw _busy(to, 64);
      });
      expect(e, allOf(isA<FileSystemException>(), isNot(isA<PublishNotInstalled>())));
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
    });

    for (final (code, may) in [(32, false), (5, false), (64, true), (OSError.noErrorCode, true)]) {
      test('a try failed ($code), the next refused by the caller: the result says whether the file may have been installed', () async {
        var asked = 0;
        final r = await failure((from, to) => throw _busy(to, code), stillAllowed: () => ++asked == 1);
        expect(asked, 2);
        expect(r, isA<ReplaceResult>().having((r) => r.refused, 'refused', isTrue).having((r) => r.mayBeInstalled, 'mayBeInstalled', may));
        expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
      });
    }

    for (final (code, may) in [(32, false), (64, true)]) {
      test('a try failed ($code) with another file there: the result says whether the new one may have been installed', () async {
        debugSharingAsWindows = true;
        var tries = 0;
        final r = await failure((from, to) {
          tries++;
          File(to).writeAsBytesSync([5]);
          throw _busy(to, code);
        }, stillAllowed: () => true);
        expect(tries, 1, reason: 'nothing is left to try');
        expect(
          r,
          isA<ReplaceResult>()
              .having((r) => r.outcome, 'outcome', ReplaceOutcome.supersededKept)
              .having((r) => r.refused, 'refused', isFalse)
              .having((r) => r.mayBeInstalled, 'mayBeInstalled', may),
        );
        expect(File(p('a.bin')).readAsBytesSync(), [5]);
        expect(File((r! as ReplaceResult).keptPath!).readAsBytesSync(), [1, 2, 3]);
      });
    }

    // What the real publishers pass on.
    test('Windows: a new file held by another handle is a definite refusal, with the OS code', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      final held = tmp.openSync();
      addTearDown(held.closeSync);
      // Now and then (under 1% of the calls) GetLastError reads 0 after a failed
      // move. A try without its code is uncertain, so that replace isn't said.
      Object? error;
      for (var i = 0; i < 10 && error is! PublishNotInstalled; i++) {
        try {
          await replaceIfUnchanged(tmp, p('a.bin'), [1, 2, 3]);
        } on Object catch (e) {
          error = e;
        }
        expect(error, isA<FileSystemException>());
        expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
      }
      expect(error, isA<PublishNotInstalled>().having((e) => e.osError?.errorCode, 'code', 32));
    }, skip: !Platform.isWindows);

    test('the Android publisher gives no code, so even a definite errno is not said', () async {
      addTearDown(() => debugLinkErrno = null);
      debugSharingAsWindows = false;
      debugLinkErrno = 28;
      final e = await failure((from, to) => publishByRename(from, to, null));
      expect((e! as FileSystemException).osError, isNull);
      expect(e, isNot(isA<PublishNotInstalled>()));
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
    });

    // A share that drops after the rename: nothing is seen at the target, though
    // the new file is there, and the original can't go back.
    for (final (what, back) in <(String, bool Function(String from, String to))>[
      ('finds the new file', (from, to) => false),
      ('fails', (from, to) => throw _busy(to, 64)),
    ]) {
      test('nothing seen there, but putting the original back $what: not said', () async {
        final e = await failure((from, to) => throw _busy(to, 64), back: back);
        expect(e, allOf(isA<FileSystemException>(), isNot(isA<PublishNotInstalled>())));
        final kept = dir.listSync().whereType<File>().where((f) => f.readAsBytesSync().length == 3);
        expect(kept, hasLength(1), reason: 'the original is kept');
      });
    }

    test('a busy folder stays a busy folder', () async {
      final e = await failure((from, to) => throw StorageBusy(StorageBusyReason.coordination, [to]));
      expect(e, isA<StorageBusy>());
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
    });
  });

  group('sharing violation: deleteFileIfMatches', () {
    test('two violations, then the delete lands', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      var tries = 0;
      final r = await deleteFileIfMatches(
        p('a.bin'),
        bytes: [1, 2, 3],
        beforeMoveAside: () {
          if (++tries <= 2) throw _busy(p('a.bin'));
        },
      );
      expect(r.deleted, isTrue);
      expect(tries, 3);
      expect(names(), isEmpty);
    });

    test('a violation on every try: five tries, then the error, the file untouched', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      var tries = 0;
      Object? error;
      try {
        await deleteFileIfMatches(
          p('a.bin'),
          bytes: [1, 2, 3],
          beforeMoveAside: () {
            tries++;
            throw _busy(p('a.bin'));
          },
        );
      } on FileSystemException catch (e) {
        error = e;
      }
      expect((error as FileSystemException?)?.osError?.errorCode, 32);
      expect(tries, 5);
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
      expect(names(), ['a.bin']);
    });

    test('the file changed between the tries: changed, nothing deleted', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final r = await deleteFileIfMatches(
        p('a.bin'),
        bytes: [1, 2, 3],
        beforeMoveAside: () {
          File(p('a.bin')).writeAsBytesSync([9]);
          throw _busy(p('a.bin'));
        },
      );
      expect(r.outcome, DeleteOutcome.changed);
      expect(File(p('a.bin')).readAsBytesSync(), [9]);
    });

    test('the compare read fails with errno 32, then 33: tried again, the delete lands', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      var reads = 0;
      debugBeforeCompare = (t) {
        if (++reads <= 2) throw _busy(t, reads == 1 ? 32 : 33);
      };
      addTearDown(() => debugBeforeCompare = null);
      final r = await deleteFileIfMatches(p('a.bin'), bytes: [1, 2, 3]);
      expect(r.deleted, isTrue);
      expect(reads, 3);
      expect(names(), isEmpty);
    });

    // A regression guard (it passes without the change).
    test('errno 5 is rethrown at once, after one try', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      var tries = 0;
      Object? error;
      try {
        await deleteFileIfMatches(
          p('a.bin'),
          bytes: [1, 2, 3],
          beforeMoveAside: () {
            tries++;
            throw _busy(p('a.bin'), 5);
          },
        );
      } on FileSystemException catch (e) {
        error = e;
      }
      expect((error as FileSystemException?)?.osError?.errorCode, 5);
      expect(tries, 1);
    });
  });

  test('isSharingViolation: 32 and 33 on Windows only', () {
    expect(isSharingViolation(_busy('x', 32), windows: true), isTrue);
    expect(isSharingViolation(_busy('x', 33), windows: true), isTrue);
    expect(isSharingViolation(_busy('x', 5), windows: true), isFalse);
    expect(isSharingViolation(_busy('x', 32), windows: false), isFalse);
    expect(isSharingViolation(const FileSystemException('x'), windows: true), isFalse);
  });

  test('a publish that fails without a code says so (noErrorCode), not 0', () async {
    final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
    await expectLater(
      publishExclusiveUncoordinated(tmp, p('gone/a.bin')),
      throwsA(isA<FileSystemException>().having((e) => e.osError?.errorCode, 'errorCode', OSError.noErrorCode)),
    );
    expect(tmp.readAsBytesSync(), [7]);
  }, skip: Platform.isWindows);

  // Windows only: a real holder, in this process. Dart's open has no delete
  // sharing, so a rename of the held file fails with 32.
  group('a real holder (Windows)', () {
    setUp(() {
      debugSharingRetryDelays = null;
      debugSharingAsWindows = null;
    });

    test('the publish reports errno 32 for a held temporary file', () async {
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      final raf = tmp.openSync();
      addTearDown(raf.closeSync);
      // A code the runtime overwrote says nothing: the publish is asked again.
      Object? error;
      for (var i = 0; i < 20; i++) {
        try {
          await publishExclusive(tmp, p('a.bin'));
        } on FileSystemException catch (e) {
          error = e;
        }
        if (error case FileSystemException(osError: OSError(errorCode: != OSError.noErrorCode))) break;
      }
      expect((error as FileSystemException?)?.osError?.errorCode, 32);
      expect(isSharingViolation(error!), isTrue);
    }, skip: !Platform.isWindows);

    test('the target held for 300 ms: the save lands', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      final raf = File(p('a.bin')).openSync();
      final timer = Timer(const Duration(milliseconds: 300), raf.closeSync);
      addTearDown(() {
        timer.cancel();
        try {
          raf.closeSync();
        } on FileSystemException {
          // Already closed.
        }
      });
      final r = await replaceIfUnchanged(tmp, p('a.bin'), [1, 2, 3]);
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(File(p('a.bin')).readAsBytesSync(), [7, 8]);
    }, skip: !Platform.isWindows);

    test('the temporary file held for 300 ms at the publish: the save lands', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      RandomAccessFile? raf;
      Timer? timer;
      addTearDown(() {
        timer?.cancel();
        try {
          raf?.closeSync();
        } on FileSystemException {
          // Already closed.
        }
      });
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        [1, 2, 3],
        beforePublish: () {
          if (raf != null) return;
          raf = tmp.openSync();
          timer = Timer(const Duration(milliseconds: 300), raf!.closeSync);
        },
      );
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(File(p('a.bin')).readAsBytesSync(), [7, 8]);
    }, skip: !Platform.isWindows);
  });
}

