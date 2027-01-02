// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async' show Completer, FutureOr, unawaited;
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugMarkDataless, debugUnmarkDataless;

import 'support/binder_seams.dart';
import 'support/marked_file.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';
import 'support/user_move.dart';

// The binder inbox through the running app (design 2026-12-17-01-t4-inbox-part1):
// Create Inbox.md, Use Inbox.md as the inbox, File to page… and Dismiss, what
// the Inbox page shows, and that nothing but the user's click writes.

// A Random whose first draw runs [onFirst] (a writer that arrives between
// Create's checks and its publish), then follows a seeded one.
class _Draws implements Random {
  _Draws(int seed, this.onFirst) : _r = Random(seed);
  final Random _r;
  void Function()? onFirst;

  @override
  int nextInt(int max) {
    final f = onFirst;
    onFirst = null;
    f?.call();
    return _r.nextInt(max);
  }

  @override
  bool nextBool() => _r.nextBool();
  @override
  double nextDouble() => _r.nextDouble();
}

void main() {
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late String pageId;

  Future<Notebook> make(Directory dataDir, {List<String> readOnlyRoots = const [], bool recovery = false, BinderStore Function(Directory)? binderStoreFactory}) async {
    final n = Notebook(
      PageStore(await Directory('${dataDir.path}/pages').create()),
      buildModules(aiAccess: service),
      binderStoreFactory: binderStoreFactory ?? BinderStore.new,
      saveDelay: Duration.zero,
      bindersFile: File('${dataDir.path}/binders.json'),
      aiAccess: service,
      deviceName: dataDir.path.split(RegExp(r'[\\/]')).last,
      readOnlyRoots: readOnlyRoots,
      recoveryDirectory: recovery ? await Directory('${dataDir.path}/recovery').create() : null,
    );
    n.aiApprover = (r) async => true;
    return n;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_inbox_app');
    data = await Directory('${root.path}/data').create();
    service = AiAccessService(dataFolder: data);
    nb = await make(data);
    await nb.load();
    final folder = await Directory('${root.path}/Work').create();
    binderPath = (await nb.addBinder(folder.path)).path;
    await nb.setBinderAiAccess(binderPath, AiAccess.open);
    pageId = await nb.createPage(binderPath: binderPath);
    await nb.open(pageId);
    await nb.flush();
  });
  tearDown(() async {
    nb.inboxSeamForTest = null;
    nb.inboxRandom = Random.secure();
    storedReadObserver = null;
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  final sep = Platform.pathSeparator;
  File inboxFile([String? folder]) => File('${folder ?? binderPath}${sep}Inbox.md');
  File binderFile([String? folder]) => File('${folder ?? binderPath}$sep$binderFileName');
  File pageFile(String id, [String? folder]) => File('${folder ?? binderPath}$sep$id.canvas');
  InboxState state([String? folder]) => Binder.parse(binderFile(folder).readAsStringSync()).inboxState;

  String entry(String time, String who, String body) => '## $time · $who\n\n$body\n';
  String hashOf(String text) => inboxEntryHash(utf8.encode(text));

  // What an outside tool does: reads the file, adds an entry, saves it whole.
  void outsideAppend(String text, [String? folder]) {
    final f = inboxFile(folder);
    if (!f.existsSync()) {
      f.writeAsStringSync('$inboxHeaderLine\n\n$text');
      return;
    }
    final cur = f.readAsStringSync();
    f.writeAsStringSync('$cur${cur.endsWith('\n') ? '\n' : '\n\n'}$text');
  }

  Future<InboxPageData> refresh([Notebook? n, String? path]) => (n ?? nb).refreshInbox(path ?? binderPath);

  Future<InboxItem> item(String hash) async => (await refresh()).items.firstWhere((i) => i.hash == hash);

  int boxesOf(String hash, {String? folder, String? page}) =>
      readPage(pageFile(page ?? pageId, folder).readAsStringSync()).nodes.whereType<BoxRecord>().where((b) => b.toRaw().text.contains(inboxEntryId(hash))).length;

  String sha(File f) => ContentIdentity.ofBytes(f.readAsBytesSync()).sha256;

  // The steward's open inbox-box entries (on main the steward writes the box).
  Future<String> stewardEntry(String text) async {
    final code = await nb.connectBinderSteward(binderPath, 'Mine');
    await nb.stewardView(binderPath);
    await settleNotebooks(notebooks: [nb]);
    final r = await nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: 'add_inbox_entry', args: {'text': text, 'type': 'finding'}));
    expect(r.ok, isTrue, reason: '$r');
    for (var i = 0; i < 100 && nb.stewardBadgeOf(binderPath).count == 0; i++) {
      await realIoPause(20);
      await settleNotebooks(notebooks: [nb]);
    }
    return code;
  }

  group('Create Inbox.md', () {
    test('makes the file with its header from an exclusive temp, then records created and identified; no temp is left', () async {
      expect((await refresh()).canCreate, isTrue);
      await nb.inboxCreateFile(binderPath);
      expect(inboxFile().readAsBytesSync(), inboxNewFileBytes());
      expect(state().created, isNotNull);
      expect(state().identifiedBy, 'header');
      expect(Directory(binderPath).listSync().where((e) => e.path.endsWith('.noted-tmp')), isEmpty);
      final d = await refresh();
      expect(d.canCreate, isFalse);
      expect(d.exists, isTrue);
      expect(d.items, isEmpty);
      // The file is there: a second Create is refused and changes nothing.
      final before = sha(inboxFile());
      await expectLater(nb.inboxCreateFile(binderPath), throwsA(isA<NotebookException>()));
      expect(sha(inboxFile()), before);
    });

    test('a temp already at the drawn name, with other bytes, is untouched and a new name is used (Codex R-7)', () async {
      // The name the seeded draw gives first.
      final probe = Random(7);
      final hex = [for (var k = 0; k < 8; k++) probe.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
      final squatter = File('$binderPath${sep}Inbox.md.$hex.noted-tmp')..writeAsStringSync('someone else\'s bytes');
      nb.inboxRandom = Random(7);
      await nb.inboxCreateFile(binderPath);
      expect(squatter.readAsStringSync(), 'someone else\'s bytes');
      expect(inboxFile().readAsBytesSync(), inboxNewFileBytes());
      // Listed as a problem line, never removed.
      final d = await refresh();
      expect(d.problems.single, startsWith('Inbox.md.$hex.noted-tmp'));
      // Five taken names in a row: busy, nothing published.
      await userDelete(inboxFile());
      for (var i = 0; i < 5; i++) {
        final p = Random(9);
        // The draws of attempt i of a fresh seeded Random(9).
        for (var k = 0; k < i * 8; k++) {
          p.nextInt(256);
        }
        final h = [for (var k = 0; k < 8; k++) p.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
        File('$binderPath${sep}Inbox.md.$h.noted-tmp').writeAsStringSync('taken $i');
      }
      nb.inboxRandom = Random(9);
      await expectLater(nb.inboxCreateFile(binderPath), throwsA(isA<NotebookException>()));
      expect(inboxFile().existsSync(), isFalse);
    });

    test('a headerless Inbox.md that wins the publish: publishExclusive says false, nothing is written to the binder file, the page shows it as headerless', () async {
      final before = binderFile().readAsBytesSync();
      nb.inboxRandom = _Draws(3, () => inboxFile().writeAsStringSync(entry('2026-12-15T09:00:00Z', 'x', 'their own file')));
      await nb.inboxCreateFile(binderPath);
      expect(inboxFile().readAsStringSync(), contains('their own file'));
      expect(inboxFile().readAsStringSync(), isNot(contains(inboxHeaderPrefix)));
      expect(binderFile().readAsBytesSync(), before, reason: 'no state write after a lost publish');
      expect(Directory(binderPath).listSync().where((e) => e.path.endsWith('.noted-tmp')), isEmpty, reason: 'our temp holds only the header and is deleted');
      final d = await refresh();
      expect(d.headerless, isTrue);
      expect(d.canCreate, isFalse);
    });

    test('a headed file that wins the publish is shown as it is, with no state write either', () async {
      final before = binderFile().readAsBytesSync();
      nb.inboxRandom = _Draws(3, () => outsideAppend(entry('2026-12-15T09:00:00Z', 'x', 'theirs')));
      await nb.inboxCreateFile(binderPath);
      expect(binderFile().readAsBytesSync(), before);
      expect((await refresh()).items.single.entry.body.trim(), 'theirs');
    });

    test('two notebooks creating at once: one file, one header', () async {
      final nb2 = await make(await Directory('${root.path}/data2').create());
      try {
        await nb2.load();
        await nb2.addBinder(binderPath);
        final results = await Future.wait([
          nb.inboxCreateFile(binderPath).then((_) => 'ok', onError: (Object e) => '$e'),
          nb2.inboxCreateFile(binderPath).then((_) => 'ok', onError: (Object e) => '$e'),
        ]);
        expect(results, everyElement('ok'), reason: 'the loser shows the winner\'s file and says nothing wrong');
        expect(inboxFile().readAsBytesSync(), inboxNewFileBytes());
        expect(Directory(binderPath).listSync().where((e) => e.path.endsWith('.noted-tmp')), isEmpty);
        expect(state().identifiedBy, 'header');
      } finally {
        await nb2.flush();
        nb2.dispose();
      }
    });

    test('an old leftover temp that holds exactly the header is removed by the next Create, and only by it', () async {
      final left = File('$binderPath${sep}Inbox.md.0123456789abcdef.noted-tmp')..writeAsBytesSync(inboxNewFileBytes());
      left.setLastModifiedSync(DateTime.now().subtract(inboxLiveTempAge + const Duration(minutes: 1)));
      await refresh();
      await nb.inboxTickForTest();
      expect(left.existsSync(), isTrue, reason: 'reading, a tick and a refresh leave it');
      await nb.inboxCreateFile(binderPath);
      expect(left.existsSync(), isFalse);
      expect(inboxFile().existsSync(), isTrue);
    });

    test('a recent header-only temp (another Create may be using it) is left by Create step 1', () async {
      final live = File('$binderPath${sep}Inbox.md.fedcba9876543210.noted-tmp')..writeAsBytesSync(inboxNewFileBytes());
      await nb.inboxCreateFile(binderPath);
      expect(live.existsSync(), isTrue);
      expect(inboxFile().readAsBytesSync(), inboxNewFileBytes());
    });

    test('any file-system failure inside Create (here a full disk after the temp is written) is a message with the OS reason, not a raw exception', () async {
      nb.inboxSeamForTest = (s) {
        if (s == 'create-temp-written') throw FileSystemException('write failed', binderPath, const OSError('There is not enough space on the disk', 112));
      };
      await expectLater(nb.inboxCreateFile(binderPath), throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('not enough space'))));
      expect(inboxFile().existsSync(), isFalse);
    });

    test('a temp removed under a Create before its publish is a lost publish: no raw error, no state write, the page just refreshes', () async {
      nb.inboxSeamForTest = (s) {
        if (s == 'create-temp-written') {
          for (final e in Directory(binderPath).listSync().whereType<File>().where((e) => e.path.endsWith('.noted-tmp'))) {
            e.deleteSync();
          }
        }
      };
      await nb.inboxCreateFile(binderPath);
      expect(inboxFile().existsSync(), isFalse);
      expect(state().created, isNull);
      expect((await refresh()).canCreate, isTrue);
    });
  });

  group('Use Inbox.md as the inbox', () {
    test('a headerless file is shown as headerless, never written, and adopting is one state write', () async {
      final text = entry('2026-12-15T09:00:00Z', 'x', 'plain');
      inboxFile().writeAsStringSync(text);
      final before = sha(inboxFile());
      var d = await refresh();
      expect(d.headerless, isTrue);
      expect(d.items, isEmpty, reason: 'its entries are not shown until adopted (0279)');
      expect(d.canAdopt, isTrue);
      await nb.inboxTickForTest();
      expect(sha(inboxFile()), before);
      await nb.inboxAdopt(binderPath);
      expect(state().adopted, isTrue);
      expect(sha(inboxFile()), before, reason: 'adopting never writes Inbox.md');
      d = await refresh();
      expect(d.items.single.entry.body.trim(), 'plain');
      await nb.inboxDismiss(binderPath, hashOf(text));
      expect(sha(inboxFile()), before);
    });

    final stale = <String, void Function()>{
      'invalid UTF-8': () => inboxFile().writeAsBytesSync([0xff, 0xfe, 0xff, 0x0a]),
      'removed': () => inboxFile().deleteSync(),
      'a folder': () {
        inboxFile().deleteSync();
        Directory(inboxFile().path).createSync();
      },
    };
    for (final when in ['before the click', 'after the job checked it']) {
      for (final change in stale.entries) {
        test('a stale offer is refused and nothing is recorded: ${change.key}, $when (discovery 2, R-6)', () async {
          inboxFile().writeAsStringSync(entry('2026-12-15T09:00:00Z', 'x', 'plain'));
          expect((await refresh()).canAdopt, isTrue);
          final before = binderFile().readAsBytesSync();
          if (when == 'before the click') {
            change.value();
          } else {
            nb.inboxSeamForTest = (s) {
              if (s == 'adopt-checked') change.value();
            };
          }
          await expectLater(
            nb.inboxAdopt(binderPath),
            throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('Inbox.md has changed'))),
          );
          expect(binderFile().readAsBytesSync(), before);
          expect(nb.inboxData(binderPath)!.canAdopt, isFalse, reason: 'the page shows the file as it is now');
        });
      }
    }

    test('an offered file that is downloading, or locked, is refused with that notice (discovery 2, R-6)', () async {
      inboxFile().writeAsStringSync(entry('2026-12-15T09:00:00Z', 'x', 'plain'));
      expect((await refresh()).canAdopt, isTrue);
      final before = binderFile().readAsBytesSync();
      Matcher says(String text) => throwsA(isA<NotebookException>().having((e) => e.message, 'message', text));
      final path = inboxFile().path;
      nb.askDownload = (p) async => null;
      debugMarkDataless(path);
      addTearDown(() => debugUnmarkDataless(path));
      await expectLater(nb.inboxAdopt(binderPath), says('Inbox.md is still downloading'));
      debugUnmarkDataless(path);
      // A read that fails, as of a locked file.
      storedReadObserver = (p) {
        if (!p.endsWith('Inbox.md') || Directory(path).existsSync()) return;
        inboxFile().deleteSync();
        Directory(path).createSync();
      };
      await expectLater(nb.inboxAdopt(binderPath), says("Inbox.md can't be read now."));
      expect(binderFile().readAsBytesSync(), before);
    });

    // Codex 2026-12-29 R-4: the size and the time of a file say nothing of what
    // it holds.
    final sameStat = <String, List<int> Function(int length)>{
      'invalid UTF-8': (n) => [for (var i = 0; i < n; i++) i == 0 ? 0xff : 0x61],
      'a header, so it is the inbox already': (n) => [...inboxNewFileBytes(), for (var i = inboxNewFileBytes().length; i < n; i++) 0x0a],
    };
    for (final change in sameStat.entries) {
      test('a file replaced after the job checked it by one of the same size and time is not adopted: ${change.key}', () async {
        inboxFile().writeAsStringSync(entry('2026-12-15T09:00:00Z', 'x', 'plain ' * 100));
        expect((await refresh()).canAdopt, isTrue);
        final before = binderFile().readAsBytesSync();
        nb.inboxSeamForTest = (s) {
          if (s != 'adopt-checked') return;
          final was = inboxFile().statSync();
          inboxFile().writeAsBytesSync(change.value(was.size));
          inboxFile().setLastModifiedSync(was.modified);
          final now = inboxFile().statSync();
          expect((now.size, now.modified), (was.size, was.modified));
        };
        final adopt = nb.inboxAdopt(binderPath);
        if (change.key.startsWith('invalid')) {
          await expectLater(adopt, throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('Inbox.md has changed'))));
        } else {
          await adopt;
        }
        expect(binderFile().readAsBytesSync(), before);
        expect(state().adopted, isFalse);
        expect(nb.inboxData(binderPath)!.canAdopt, isFalse, reason: 'the page shows the file as it is now');
      });
    }

    test('a file no longer downloaded after the job checked it is not adopted, and that is said', () async {
      inboxFile().writeAsStringSync(entry('2026-12-15T09:00:00Z', 'x', 'plain'));
      expect((await refresh()).canAdopt, isTrue);
      final before = binderFile().readAsBytesSync();
      nb.askDownload = (p) async => null;
      final path = inboxFile().path;
      addTearDown(() => debugUnmarkDataless(path));
      nb.inboxSeamForTest = (s) {
        if (s == 'adopt-checked') debugMarkDataless(path);
      };
      await expectLater(
        nb.inboxAdopt(binderPath),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', 'Inbox.md is still downloading')),
      );
      expect(binderFile().readAsBytesSync(), before);
    });

    test('an entry added after the job checked the file changes nothing about the offer: the file is adopted', () async {
      inboxFile().writeAsStringSync(entry('2026-12-15T09:00:00Z', 'x', 'plain'));
      await refresh();
      nb.inboxSeamForTest = (s) {
        if (s == 'adopt-checked') outsideAppend(entry('2026-12-16T09:00:00Z', 'y', 'later'));
      };
      await nb.inboxAdopt(binderPath);
      expect(state().adopted, isTrue);
      expect(nb.inboxData(binderPath)!.items, hasLength(2));
    });

    test('an entry added after the offer changes nothing about it: the file is adopted', () async {
      inboxFile().writeAsStringSync(entry('2026-12-15T09:00:00Z', 'x', 'plain'));
      await refresh();
      outsideAppend(entry('2026-12-16T09:00:00Z', 'y', 'later'));
      await nb.inboxAdopt(binderPath);
      expect(state().adopted, isTrue);
      expect(nb.inboxData(binderPath)!.items, hasLength(2));
    });

    test('a file that got its header after the offer is the inbox already: nothing is recorded, nothing refused', () async {
      inboxFile().writeAsStringSync(entry('2026-12-15T09:00:00Z', 'x', 'plain'));
      await refresh();
      inboxFile().deleteSync();
      outsideAppend(entry('2026-12-15T09:00:00Z', 'x', 'plain'));
      final before = binderFile().readAsBytesSync();
      await nb.inboxAdopt(binderPath);
      expect(binderFile().readAsBytesSync(), before);
      expect(nb.inboxData(binderPath)!.items, hasLength(1));
    });
  });

  group('the binder file\'s inboxState refuses a write it can\'t make', () {
    late String text, h;
    setUp(() async {
      text = entry('2026-12-15T09:00:00Z', 'A', 'to handle');
      outsideAppend(text);
      h = hashOf(text);
      await refresh();
    });

    void setMember(String raw) {
      final b = Binder.parse(binderFile().readAsStringSync());
      binderFile().writeAsStringSync(Binder.tryRead(b.fields.set(inboxStateKey, RawJson.trusted(raw)))!.write());
    }

    test('a newer format: Dismiss and File refuse with the update text, the binder file and the page are unchanged, and the page shows the text', () async {
      setMember('{"format":2,"entries":{},"future":1}');
      final bytes = binderFile().readAsBytesSync();
      final page = pageFile(pageId).readAsBytesSync();
      await expectLater(nb.inboxDismiss(binderPath, h), throwsA(isA<NotebookException>().having((e) => e.message, 'message', inboxStateNewerText)));
      await expectLater(nb.inboxFileToPage(binderPath, h, pageId), throwsA(isA<NotebookException>().having((e) => e.message, 'message', inboxStateNewerText)));
      expect(binderFile().readAsBytesSync(), bytes);
      expect(pageFile(pageId).readAsBytesSync(), page, reason: 'refused before any box is written');
      final d = await refresh();
      expect(d.refusal, inboxStateNewerText);
      expect(d.writable, isFalse);
      expect(d.items.single.hash, h, reason: 'the entries are still shown');
    });

    test('a member that is not an object: both refuse with the unreadable text and it is never replaced', () async {
      for (final raw in ['"junk"', '[1,2]', '7', 'null']) {
        setMember(raw);
        final bytes = binderFile().readAsBytesSync();
        await expectLater(nb.inboxDismiss(binderPath, h), throwsA(isA<NotebookException>().having((e) => e.message, 'message', inboxStateUnreadableText)), reason: raw);
        await expectLater(nb.inboxFileToPage(binderPath, h, pageId), throwsA(isA<NotebookException>().having((e) => e.message, 'message', inboxStateUnreadableText)), reason: raw);
        await expectLater(nb.inboxAdopt(binderPath), throwsA(isA<NotebookException>()), reason: raw);
        expect(binderFile().readAsBytesSync(), bytes, reason: raw);
        final d = await refresh();
        expect(d.refusal, inboxStateUnreadableText, reason: raw);
        expect(d.writable, isFalse, reason: raw);
      }
    });

    test('a member with a wrong-typed entries or identified refuses like an unreadable one, and its bytes stay', () async {
      for (final raw in ['{"format":1,"entries":"x"}', '{"format":1,"identified":"header","entries":{}}']) {
        setMember(raw);
        final bytes = binderFile().readAsBytesSync();
        await expectLater(nb.inboxDismiss(binderPath, h), throwsA(isA<NotebookException>().having((e) => e.message, 'message', inboxStateUnreadableText)), reason: raw);
        await expectLater(nb.inboxFileToPage(binderPath, h, pageId), throwsA(isA<NotebookException>()), reason: raw);
        expect(binderFile().readAsBytesSync(), bytes, reason: raw);
        expect((await refresh()).refusal, inboxStateUnreadableText, reason: raw);
      }
    });

    for (final dupShape in [
      '{"format":1,"entries":{"HASH":{"dismissedN":1},"HASH":{"dismissedN":1}}}',
      '{"format":1,"entries":{"HASH":{"dismissedN":1,"dismissedN":1}}}',
      '{"format":1,"identified":{"by":"header","by":"header"},"entries":{}}',
    ]) {
      test('a duplicate key in the member refuses Dismiss and writes nothing: $dupShape', () async {
        final m = dupShape.replaceAll('HASH', h);
        setMember(m);
        final before = binderFile().readAsStringSync();
        await expectLater(nb.inboxDismiss(binderPath, h), throwsA(isA<NotebookException>().having((e) => e.message, 'message', inboxStateUnreadableText)));
        expect(binderFile().readAsStringSync(), before);
      });
    }

    test('R-1/R-2: an unrelated Dismiss leaves an unknown field, an unreadable record and a malformed target byte for byte', () async {
      const keep = r'"weight":1.50,"label":"\u0061"';
      const bad = '"zz":{"filed":[{"page":"p","box":{"id":"b"}}],"x":1.0}';
      setMember('{"format":1,$keep,"entries":{$bad}}');
      await nb.inboxDismiss(binderPath, h);
      final text = binderFile().readAsStringSync();
      expect(text, contains(keep));
      expect(text, contains(bad));
      expect(state().record(h)!.dismissedN, 1);
    });

    test('a wrong-typed record for one entry refuses only a write to that entry; its bytes are written back as they were', () async {
      final y = entry('2026-12-16T09:00:00Z', 'B', 'another');
      outsideAppend(y);
      setMember('{"format":1,"entries":{"$h":{"filedN":"2","keep":true}}}');
      await refresh();
      await expectLater(nb.inboxDismiss(binderPath, h), throwsA(isA<NotebookException>().having((e) => e.message, 'message', inboxStateUnreadableText)));
      await expectLater(nb.inboxFileToPage(binderPath, h, pageId), throwsA(isA<NotebookException>().having((e) => e.message, 'message', inboxStateUnreadableText)));
      expect(boxesOf(h), 0, reason: 'refused before any box is written');
      await nb.inboxDismiss(binderPath, hashOf(y));
      final entries = Binder.parse(binderFile().readAsStringSync()).fields[inboxStateKey]!.decode() as Map;
      expect((entries['entries'] as Map)[h], {'filedN': '2', 'keep': true}, reason: 'written back as it was');
      expect(state().record(hashOf(y))!.dismissedN, 1);
    });

    test('R-4 (round 2): a refusal inside the change writes nothing even when the binder file is not in compact form', () async {
      final indented = const JsonEncoder.withIndent('  ').convert({
        ...(jsonDecode(binderFile().readAsStringSync()) as Map<String, Object?>),
        inboxStateKey: {'format': 2, 'entries': {}},
      });
      nb.inboxSeamForTest = (s) {
        if (s == 'box-written') binderFile().writeAsStringSync(indented);
      };
      await expectLater(nb.inboxFileToPage(binderPath, h, pageId), throwsA(isA<NotebookException>().having((e) => e.message, 'message', inboxStateNewerText)));
      expect(binderFile().readAsStringSync(), indented, reason: 'the refused change published nothing');
    });

    test('a write racing in a newer member between the check and the publish is refused inside the change, not replaced', () async {
      // The pre-check passes; the member turns newer before the state write.
      nb.inboxSeamForTest = (s) {
        if (s == 'box-written') setMember('{"format":2,"entries":{}}');
      };
      final bytesBefore = pageFile(pageId).readAsBytesSync();
      await expectLater(nb.inboxFileToPage(binderPath, h, pageId), throwsA(isA<NotebookException>().having((e) => e.message, 'message', inboxStateNewerText)));
      expect(pageFile(pageId).readAsBytesSync(), isNot(bytesBefore), reason: 'the box is on the page: box, no record');
      expect(Binder.parse(binderFile().readAsStringSync()).inboxState.newerFormat, isTrue);
      expect(Binder.parse(binderFile().readAsStringSync()).inboxState.entries, isEmpty);
    });
  });

  group('the Inbox page\'s list', () {
    late String text, h;
    setUp(() async {
      text = entry('2026-12-15T09:00:00Z', 'A', 'to handle');
      outsideAppend(text);
      h = hashOf(text);
      await refresh();
    });

    test('Dismiss hides the entry and counts it in the total; the sidebar count follows', () async {
      expect(nb.inboxCount(binderPath), 1);
      await nb.inboxDismiss(binderPath, h);
      final d = nb.inboxData(binderPath)!;
      expect(d.items, isEmpty);
      expect((d.filedTotal, d.dismissedTotal), (0, 1));
      expect(nb.inboxCount(binderPath), 0);
      expect(state().record(h)!.dismissedN, 1);
      expect(state().record(h)!.dismissedAt, isNotNull);
    });

    test('File to page… hides the entry while its box is held and counts it filed', () async {
      await nb.inboxFileToPage(binderPath, h, pageId);
      final d = nb.inboxData(binderPath)!;
      expect(d.items, isEmpty);
      expect((d.filedTotal, d.dismissedTotal), (1, 0));
      final rec = state().record(h)!;
      expect(rec.filedN, 1);
      expect(rec.filed.single, InboxTarget(pageId, inboxFileBoxId(h, pageId)));
    });

    test('File to page… on a drive that falls silent is refused as busy, and nothing is filed later (0316)', () async {
      final answer = Completer<void>();
      nb.driveGateForTest.limit = const Duration(milliseconds: 60);
      nb.inboxSeamForTest = (s) {
        if (s == 'before-publish') nb.driveGateForTest.question = (_) => answer.future;
      };
      await expectLater(
        nb.inboxFileToPage(binderPath, h, pageId).timeout(const Duration(seconds: 10)),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('Try again in a moment'))),
      );
      answer.complete();
      // no-fixed-wait: nothing says that nothing is filed
      await realIoPause(300);
      expect(boxesOf(h), 0);
      expect(state().record(h), isNull);
    });

    test('a filed box that is gone shows the entry open again with its text, targets kept', () async {
      await nb.inboxFileToPage(binderPath, h, pageId);
      final f = pageFile(pageId);
      f.writeAsStringSync(writePage(readPage(f.readAsStringSync()).removeNode(inboxFileBoxId(h, pageId))));
      final i = await item(h);
      expect(i.boxGone, isTrue);
      expect(i.openCount, 1);
      expect(i.filed, hasLength(1));
      expect(state().record(h)!.filedN, 1, reason: 'the record is kept');
    });

    test('an identical entry appended later shows "1 more occurrence" beyond the filed one (R-12)', () async {
      await nb.inboxFileToPage(binderPath, h, pageId);
      outsideAppend(text);
      final i = await item(h);
      expect((i.count, i.covered, i.openCount), (2, 1, 1));
    });

    test('the Codex R-6 sequence: dismiss one occurrence, append the identical entry, file it, delete its box: one occurrence is open', () async {
      await nb.inboxDismiss(binderPath, h);
      outsideAppend(text);
      await nb.inboxFileToPage(binderPath, h, pageId);
      final rec = state().record(h)!;
      expect((rec.dismissedN, rec.filedN), (1, 2));
      expect((await refresh()).items, isEmpty, reason: 'filed (box held) covers both');
      final f = pageFile(pageId);
      f.writeAsStringSync(writePage(readPage(f.readAsStringSync()).removeNode(inboxFileBoxId(h, pageId))));
      final i = await item(h);
      expect((i.count, i.covered, i.openCount), (2, 1, 1), reason: 'the dismissal covers one; the filing, with its box gone, covers none');
    });

    test('a target page that is not downloaded is held (hidden), its download is asked, and nothing is read from it', () async {
      await nb.inboxFileToPage(binderPath, h, pageId);
      final asked = <String>[];
      nb.askDownload = (p) async {
        asked.add(p);
        return null;
      };
      final path = pageFile(pageId).path;
      debugMarkDataless(path);
      try {
        final d = await refresh();
        expect(d.items, isEmpty, reason: 'held: an unreadable page says nothing about the box');
        expect(asked, contains(isPath(path)));
      } finally {
        debugUnmarkDataless(path);
        nb.askDownload = null;
      }
    });

    FileSystemException locked() => FileSystemException('The process cannot access the file', pageFile(pageId).path, const OSError('sharing violation', 32));

    test('a target page that is locked (a sharing violation) is held at display, not absent', skip: Platform.isWindows ? null : 'a sharing violation is a Windows error', () async {
      await nb.inboxFileToPage(binderPath, h, pageId);
      NotebookSteward.stewardPageReadHookForTest = (phase) {
        if (phase == 'reading') throw locked();
        return null;
      };
      try {
        final d = await refresh();
        expect(d.items, isEmpty, reason: 'held: a lock says nothing about the box');
        expect(d.filedTotal, 1);
      } finally {
        NotebookSteward.stewardPageReadHookForTest = null;
      }
    });

    test('a target page that is access-denied (not a sharing violation) is unreadable: absent, the entry shows open with "Its filed box is gone"', () async {
      await nb.inboxFileToPage(binderPath, h, pageId);
      NotebookSteward.stewardPageReadHookForTest = (phase) {
        if (phase == 'reading') throw FileSystemException('Access is denied', pageFile(pageId).path, const OSError('access denied', 5));
        return null;
      };
      try {
        final i = await item(h);
        expect(i.boxGone, isTrue);
        expect(i.openCount, 1);
      } finally {
        NotebookSteward.stewardPageReadHookForTest = null;
      }
    });

    test('File step 3 finding the page locked writes no record and says to file again', skip: Platform.isWindows ? null : 'a sharing violation is a Windows error', () async {
      nb.inboxSeamForTest = (s) {
        if (s == 'box-written') {
          NotebookSteward.stewardPageReadHookForTest = (phase) {
            if (phase == 'reading') throw locked();
            return null;
          };
        }
      };
      try {
        final note = await nb.inboxFileToPage(binderPath, h, pageId);
        expect(note, inboxFiledUnconfirmedText);
        expect(note, isNot(contains('will confirm')), reason: 'nothing retries it');
        expect(note, contains('File it to the same page again'));
        expect(state().record(h), isNull);
      } finally {
        NotebookSteward.stewardPageReadHookForTest = null;
        nb.inboxSeamForTest = null;
      }
      // The promised second step: filing again to the same page completes it.
      expect(await nb.inboxFileToPage(binderPath, h, pageId), isNull);
      expect(state().record(h)!.filedN, 1);
      expect(boxesOf(h), 1);
    });

    test('File whose box was published, the save then failing and the page unreadable: says to file to the same page again, and that completes it', () async {
      final path = pageFile(pageId).path;
      nb.askDownload = (_) async => null;
      nb.asideDeleteHookForTest = (p) async {
        if (!p.contains(pageId)) return;
        nb.asideDeleteHookForTest = null;
        debugMarkDataless(path);
        throw StateError('the save failed');
      };
      addTearDown(() => debugUnmarkDataless(path));
      expect(await nb.inboxFileToPage(binderPath, h, pageId), inboxFiledUnsureText);
      expect(nb.asideDeleteHookForTest, isNull, reason: 'the hook ran');
      expect(state().record(h), isNull);
      debugUnmarkDataless(path);
      nb.askDownload = null;
      expect(boxesOf(h), 1, reason: 'the box landed');
      expect(await nb.inboxFileToPage(binderPath, h, pageId), isNull);
      expect(state().record(h)!.filedN, 1);
      expect(boxesOf(h), 1);
    });

    test('a target page that is busy is held', () async {
      await nb.inboxFileToPage(binderPath, h, pageId);
      NotebookSteward.stewardPageReadHookForTest = (phase) {
        if (phase == 'reading') throw const NotebookException('busy');
        return null;
      };
      try {
        expect((await refresh()).items, isEmpty);
      } finally {
        NotebookSteward.stewardPageReadHookForTest = null;
      }
    });

    test('note boxes disallowed since the filing: the box counts as held, not gone (the branch reopened it)', () async {
      await nb.inboxFileToPage(binderPath, h, pageId);
      await nb.setBinderBoxType(binderPath, 'noted.note', false);
      final d = await refresh();
      expect(d.items, isEmpty);
      expect(d.filedTotal, 1);
      await nb.setBinderBoxType(binderPath, 'noted.note', null);
      await nb.setBoxType(pageId, 'noted.note', false);
      expect((await refresh()).items, isEmpty, reason: 'the page itself disallows them');
    });

    test('a malformed target page file is absent: the entry shows open (the branch hid it for ever)', () async {
      await nb.inboxFileToPage(binderPath, h, pageId);
      await nb.flush();
      pageFile(pageId).writeAsStringSync('{ not a page');
      final i = await item(h);
      expect(i.boxGone, isTrue);
      expect(i.openCount, 1);
    });

    test('a target page deleted, moved to another binder or replaced by an older sync copy: absent; its Undo brings the filing back', () async {
      final before = pageFile(pageId).readAsBytesSync();
      await nb.inboxFileToPage(binderPath, h, pageId);
      await nb.flush();
      final deleted = await nb.delete(pageId);
      expect((await refresh()).items.single.boxGone, isTrue, reason: 'shown open while the page is deleted (0216)');
      await nb.undoDelete(deleted);
      await nb.flush();
      expect((await refresh()).items, isEmpty, reason: 'Undo restores the page with its box');
      // An older copy of the page file (a sync that brought back earlier bytes).
      final now = pageFile(pageId).readAsBytesSync();
      pageFile(pageId).writeAsBytesSync(before);
      expect((await item(h)).boxGone, isTrue);
      pageFile(pageId).writeAsBytesSync(now);
    });

    test('a record naming a foreign (unmarked) note box at the derived id does not hide the entry', () async {
      final box = inboxFileBoxId(h, pageId);
      final codec = nb.modules.codecs.codecFor('noted.note')!;
      await nb.flush();
      final f = pageFile(pageId);
      f.writeAsStringSync(
        writePage(
          readPage(f.readAsStringSync()).insertNode(
            BoxRecord.create(id: box, typeId: 'noted.note', dataVersion: 1, bounds: const Bounds(0, 0, 100, 100), data: RawJson.encode(codec.encode(codec.create())), snapshotText: '', rev: 'r'),
          ),
        ),
      );
      final b = Binder.parse(binderFile().readAsStringSync());
      binderFile().writeAsStringSync(
        b.withInboxState(InboxState.empty.copyWith(entries: {h: InboxRecord(filedN: 1, filedAt: 't', filed: [InboxTarget(pageId, box)])})).write(),
      );
      final i = await item(h);
      expect(i.boxGone, isTrue, reason: 'an unmarked box is not the filed one');
      expect(i.openCount, 1);
    });
  });

  group('File to page…', () {
    late String text, h;
    setUp(() async {
      text = entry('2026-12-15T09:00:00Z', 'Cloud chat', '# Plan\n\nBuy **milk** [x](https://example.com)\n\n<script>1</script>\n![i](http://x/y.png)');
      outsideAppend(text);
      h = hashOf(text);
      await refresh();
    });

    test('makes one marked note box with the derived id; filing again finds it and makes no second box', () async {
      final note = await nb.inboxFileToPage(binderPath, h, pageId);
      expect(note, isNull);
      final box = inboxFileBoxId(h, pageId);
      final p = readPage(pageFile(pageId).readAsStringSync());
      final n = p.node(box)! as BoxRecord;
      expect(n.typeId, 'noted.note');
      expect(n.toRaw().text, contains('md-$h'));
      expect(state().record(h)!.filed.single, InboxTarget(pageId, box));
      await nb.inboxFileToPage(binderPath, h, pageId).then<void>((_) {}, onError: (Object _) {});
      expect(boxesOf(h), 1);
    });

    test('the entry text stays inert in the box: HTML is text, an image is its alt text and its address as the only link', () async {
      await nb.inboxFileToPage(binderPath, h, pageId);
      final raw = readPage(pageFile(pageId).readAsStringSync()).node(inboxFileBoxId(h, pageId))!.toRaw().text;
      expect(raw, contains('{"insert":"<script>1</script>"}'));
      expect(raw, isNot(contains('"type":"image"')));
      expect(raw, contains('{"insert":"i ("}'));
      expect(raw, contains('{"insert":"http://x/y.png","attributes":{"href":"http://x/y.png"}}'));
    });

    test('a seam between the page write and the state write (a kill), then File again: one box, then the record', () async {
      nb.inboxSeamForTest = (s) {
        if (s == 'box-written') throw StateError('kill');
      };
      await expectLater(nb.inboxFileToPage(binderPath, h, pageId), throwsStateError);
      nb.inboxSeamForTest = null;
      expect(boxesOf(h), 1, reason: 'box, no record');
      expect(state().record(h), isNull);
      expect((await refresh()).items.single.hash, h, reason: 'the entry stays open');
      await nb.inboxFileToPage(binderPath, h, pageId);
      expect(boxesOf(h), 1);
      expect(state().record(h)!.filedN, 1);
      expect((await refresh()).items, isEmpty);
    });

    // Guard: no code change makes this fail (the behaviour is what the design says; it pins it).
    test('two notebooks filing one entry to one page make the one derived box; on two pages, the merged state has both targets', () async {
      final t2 = entry('2026-12-15T10:00:00Z', 'B', 'for two pages');
      outsideAppend(t2);
      final h2 = hashOf(t2);
      final second = await nb.createPage(binderPath: binderPath);
      await nb.flush();
      final replica = await Directory('${root.path}/Work2').create();
      for (final f in Directory(binderPath).listSync().whereType<File>()) {
        f.copySync('${replica.path}$sep${f.uri.pathSegments.last}');
      }
      final nb2 = await make(await Directory('${root.path}/data2').create());
      try {
        await nb2.load();
        await nb2.addBinder(replica.path);
        final base = readPage(pageFile(pageId).readAsStringSync());
        await nb.inboxFileToPage(binderPath, h, pageId);
        await nb2.inboxFileToPage(replica.path, h, pageId);
        // Each device's page holds the box under the same id and revision: the
        // per-box merge of the two is one box.
        BoxRecord box(String folder) => readPage(pageFile(pageId, folder).readAsStringSync()).node(inboxFileBoxId(h, pageId))! as BoxRecord;
        expect(box(replica.path).id, box(binderPath).id);
        expect(box(replica.path).rev, box(binderPath).rev);
        expect(boxesOf(h, folder: replica.path), 1);
        expect(boxesOf(h), 1);
        final merged1 = mergePage(base, readPage(pageFile(pageId).readAsStringSync()), readPage(pageFile(pageId, replica.path).readAsStringSync()), nb.modules.codecs, theirsTime: 1);
        expect(merged1.page.nodes.where((n) => n.id == inboxFileBoxId(h, pageId)), hasLength(1), reason: 'the per-box merge of the two pages is one box');
        expect(merged1.conflictedIds, isEmpty);
        // The second device filed it to another page; its binder file arrives as a
        // same-id copy: the merged state has both targets (the maximum of the counts).
        await nb.inboxFileToPage(binderPath, h2, pageId);
        await nb2.inboxFileToPage(replica.path, h2, second);
        File('${replica.path}$sep$binderFileName').copySync('$binderPath${sep}noted-binder (1).json');
        final merged = InboxState.union([state(), Binder.parse(File('$binderPath${sep}noted-binder (1).json').readAsStringSync()).inboxState]);
        expect(merged.record(h2)!.filed.map((t) => t.box).toSet(), {inboxFileBoxId(h2, pageId), inboxFileBoxId(h2, second)});
        expect(inboxFileBoxId(h2, pageId), isNot(inboxFileBoxId(h2, second)));
        expect(merged.record(h2)!.filedN, 1);
      } finally {
        await nb2.flush();
        nb2.dispose();
      }
    });

    test('a foreign box at the derived id refuses, and nothing is written', () async {
      final box = inboxFileBoxId(h, pageId);
      final codec = nb.modules.codecs.codecFor('noted.note')!;
      await nb.flush();
      final f = pageFile(pageId);
      f.writeAsStringSync(
        writePage(
          readPage(f.readAsStringSync()).insertNode(
            BoxRecord.create(id: box, typeId: 'noted.note', dataVersion: 1, bounds: const Bounds(0, 0, 100, 100), data: RawJson.encode(codec.encode(codec.create())), snapshotText: '', rev: 'r'),
          ),
        ),
      );
      final before = f.readAsBytesSync();
      final binderBefore = binderFile().readAsBytesSync();
      await expectLater(nb.inboxFileToPage(binderPath, h, pageId), throwsA(isA<NotebookException>().having((e) => e.message, 'message', 'A box with this id already exists on this page.')));
      expect(f.readAsBytesSync(), before);
      expect(binderFile().readAsBytesSync(), binderBefore);
    });

    test('a page that disallows note boxes refuses, and nothing is written', () async {
      await nb.setBoxType(pageId, 'noted.note', false);
      await nb.flush();
      final before = pageFile(pageId).readAsBytesSync();
      await expectLater(nb.inboxFileToPage(binderPath, h, pageId), throwsA(isA<NotebookException>().having((e) => e.message, 'message', "That page doesn't allow note boxes.")));
      expect(pageFile(pageId).readAsBytesSync(), before);
      expect(state().record(h), isNull);
    });

    test('the insertion is not an undo step: undoing on the open page leaves the box', () async {
      await nb.inboxFileToPage(binderPath, h, pageId);
      nb.current!.undo();
      await nb.flush();
      expect(boxesOf(h), 1);
      expect((await refresh()).items, isEmpty);
    });

    test('an open page with unsaved edits takes the box in by its merge, and keeps its edits (a replayed base without the box)', () async {
      nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      final mine = nb.current!.page.nodes.length;
      await nb.inboxFileToPage(binderPath, h, pageId);
      await nb.flush();
      expect(boxesOf(h), 1);
      expect(readPage(pageFile(pageId).readAsStringSync()).nodes.length, mine + 1, reason: 'the unsaved box and the filed one');
    });

    test('concurrent jobs in one notebook each give their result and none swallows an error', () async {
      final t2 = entry('2026-12-15T10:00:00Z', 'B', 'second');
      final t3 = entry('2026-12-15T11:00:00Z', 'C', 'third');
      outsideAppend(t2);
      outsideAppend(t3);
      await refresh();
      final second = await nb.createPage(binderPath: binderPath);
      final results = await Future.wait<Object?>([
        nb.inboxFileToPage(binderPath, h, pageId),
        nb.inboxFileToPage(binderPath, hashOf(t2), second),
        nb.inboxDismiss(binderPath, hashOf(t3)),
        refresh(),
      ]);
      expect(results[0], isNull);
      expect(results[1], isNull);
      expect(results[2], isNull);
      expect((results[3]! as InboxPageData).busy, isNull);
      final st = state();
      expect(st.record(h)!.filedN, 1);
      expect(st.record(hashOf(t2))!.filedN, 1);
      expect(st.record(hashOf(t3))!.dismissedN, 1);
      expect(boxesOf(h), 1);
      expect(boxesOf(hashOf(t2), page: second), 1);
      expect((await refresh()).items, isEmpty);
    });
  });

  group('File to page… checks the restrictions from fresh reads (B2, run-diff-10 R-2)', () {
    late String text, h, parent, kid;
    setUp(() async {
      text = entry('2026-12-15T09:00:00Z', 'A', 'to file');
      outsideAppend(text);
      h = hashOf(text);
      parent = await nb.createPage(binderPath: binderPath);
      kid = await nb.createPage(binderPath: binderPath, parentId: parent);
      await nb.flush();
      await refresh();
    });

    void rewrite(String id, NotedPage Function(NotedPage p) f) => pageFile(id).writeAsStringSync(writePage(f(readPage(pageFile(id).readAsStringSync()))));

    test('a parent that disallows note boxes arrived by sync (the notebook has not seen it): refused, nothing written', () async {
      rewrite(parent, (p) => p.withMeta(p.meta.withBoxType('noted.note', false)));
      final before = pageFile(kid).readAsBytesSync();
      await expectLater(nb.inboxFileToPage(binderPath, h, kid), throwsA(isA<NotebookException>().having((e) => e.message, 'message', "That page doesn't allow note boxes.")));
      expect(pageFile(kid).readAsBytesSync(), before);
      expect(state().record(h), isNull);
    });

    test('a reparenting under such a parent, arrived by sync: refused', () async {
      final other = await nb.createPage(binderPath: binderPath);
      await nb.flush();
      rewrite(parent, (p) => p.withMeta(p.meta.withBoxType('noted.note', false)));
      rewrite(other, (p) => p.withMeta(p.meta.withParent(parent)));
      final before = pageFile(other).readAsBytesSync();
      await expectLater(nb.inboxFileToPage(binderPath, h, other), throwsA(isA<NotebookException>().having((e) => e.message, 'message', "That page doesn't allow note boxes.")));
      expect(pageFile(other).readAsBytesSync(), before);
    });

    test('the binder file disallowing note boxes arrived by sync: refused', () async {
      final b = Binder.parse(binderFile().readAsStringSync());
      binderFile().writeAsStringSync(b.withBoxType('noted.note', false).write());
      final before = pageFile(kid).readAsBytesSync();
      await expectLater(nb.inboxFileToPage(binderPath, h, kid), throwsA(isA<NotebookException>()));
      expect(pageFile(kid).readAsBytesSync(), before);
    });

    test('an ancestor that can\'t be read: busy, nothing written', () async {
      final path = pageFile(parent).path;
      debugMarkDataless(path);
      try {
        final before = pageFile(kid).readAsBytesSync();
        await expectLater(nb.inboxFileToPage(binderPath, h, kid), throwsA(isA<NotebookException>().having((e) => e.message, 'message', inboxSettingsUnreadableText)));
        expect(pageFile(kid).readAsBytesSync(), before);
      } finally {
        debugUnmarkDataless(path);
      }
      pageFile(parent).writeAsStringSync('{ not a page');
      await expectLater(nb.inboxFileToPage(binderPath, h, kid), throwsA(isA<NotebookException>().having((e) => e.message, 'message', inboxSettingsUnreadableText)));
    });

    test('an ancestor with two byte order marks can\'t be read; with one it can', () async {
      addByteOrderMark(pageFile(parent));
      addByteOrderMark(pageFile(parent));
      await expectLater(nb.inboxFileToPage(binderPath, h, kid), throwsA(isA<NotebookException>().having((e) => e.message, 'message', inboxSettingsUnreadableText)));
      pageFile(parent).writeAsBytesSync(pageFile(parent).readAsBytesSync().sublist(3));
      await nb.inboxFileToPage(binderPath, h, kid);
      expect(state().record(h), isNotNull);
    });

    test('a chain that leaves the binder, or loops, refuses with "isn\'t in this binder"', () async {
      rewrite(parent, (p) => p.withMeta(p.meta.withParent('not-a-page-of-this-binder')));
      await expectLater(nb.inboxFileToPage(binderPath, h, kid), throwsA(isA<NotebookException>().having((e) => e.message, 'message', "That page isn't in this binder.")));
      rewrite(parent, (p) => p.withMeta(p.meta.withParent(kid)));
      await expectLater(nb.inboxFileToPage(binderPath, h, kid), throwsA(isA<NotebookException>().having((e) => e.message, 'message', "That page isn't in this binder.")));
    });

    test('the filed-box check follows the fresh chain too: a parent that now disallows note boxes makes the box held, not gone', () async {
      await nb.inboxFileToPage(binderPath, h, kid);
      expect((await refresh()).items, isEmpty);
      rewrite(parent, (p) => p.withMeta(p.meta.withBoxType('noted.note', false)));
      expect((await refresh()).items, isEmpty);
      expect((await refresh()).filedTotal, 1);
    });
  });

  // C-1 (2026-12-09 run-diff-2 R-3) and C-2 (2026-12-16 run-diff-10 R-2).
  group('a note box of a type the page disallows is never decoded; a restriction arriving during the folder-lock wait is honoured', () {
    late String text, h, parent, kid;
    setUp(() async {
      text = entry('2026-12-15T09:00:00Z', 'A', 'to file');
      outsideAppend(text);
      h = hashOf(text);
      parent = await nb.createPage(binderPath: binderPath);
      kid = await nb.createPage(binderPath: binderPath, parentId: parent);
      await nb.flush();
      await refresh();
    });

    void rewrite(String id, NotedPage Function(NotedPage p) f) => pageFile(id).writeAsStringSync(writePage(f(readPage(pageFile(id).readAsStringSync()))));
    void disallowNotes() => rewrite(parent, (p) => p.withMeta(p.meta.withBoxType('noted.note', false)));

    test('C-1: the scan for a marked box, with the type disallowed, decodes nothing and holds the entry', () async {
      await nb.inboxFileToPage(binderPath, h, kid);
      // The marked box now sits under another id (a copy); nothing is at the derived id.
      final derived = inboxFileBoxId(h, kid);
      pageFile(kid).writeAsStringSync(pageFile(kid).readAsStringSync().replaceAll(derived, 'copied-box-id'));
      disallowNotes();
      inboxDecodeCountForTest = 0;
      final d = await refresh();
      expect(inboxDecodeCountForTest, 0, reason: 'a disallowed type is not decoded');
      expect(d.items, isEmpty, reason: 'it can\'t be judged: held, not gone');
      expect(d.filedTotal, 1);
    });

    test('C-1: an existing marked box at the derived id with the type disallowed is refused without decoding it', () async {
      nb.inboxSeamForTest = (s) {
        if (s == 'box-written') throw StateError('kill');
      };
      await expectLater(nb.inboxFileToPage(binderPath, h, kid), throwsStateError);
      nb.inboxSeamForTest = null;
      disallowNotes();
      final before = pageFile(kid).readAsBytesSync();
      inboxDecodeCountForTest = 0;
      await expectLater(nb.inboxFileToPage(binderPath, h, kid), throwsA(isA<NotebookException>()));
      expect(inboxDecodeCountForTest, 0);
      expect(pageFile(kid).readAsBytesSync(), before);
      expect(state().record(h), isNull);
    });

    // Holds the binder folder's lock from the 'before-publish' seam, runs [arrive]
    // while File waits for it, then releases.
    Future<void> arrivesDuringWait(void Function() arrive) async {
      final gate = Completer<void>();
      nb.inboxSeamForTest = (s) {
        if (s != 'before-publish') return;
        nb.inboxSeamForTest = null;
        unawaited(nb.folderLocks.run(Directory(binderPath), () => gate.future));
        unawaited(
          realIoPause(150).then((_) {
            arrive();
            gate.complete();
          }),
        );
      };
    }

    test('C-2: an ancestor that disallows note boxes arrives while File waits for the folder lock: refused, nothing written', () async {
      await arrivesDuringWait(disallowNotes);
      final before = pageFile(kid).readAsBytesSync();
      await expectLater(nb.inboxFileToPage(binderPath, h, kid), throwsA(isA<NotebookException>().having((e) => e.message, 'message', "That page doesn't allow note boxes.")));
      expect(pageFile(kid).readAsBytesSync(), before);
      expect(state().record(h), isNull);
    });

    test('C-2: the binder file disallowing note boxes arrives while File waits for the folder lock: refused, nothing written', () async {
      await arrivesDuringWait(() {
        final b = Binder.parse(binderFile().readAsStringSync());
        binderFile().writeAsStringSync(b.withBoxType('noted.note', false).write());
      });
      final before = pageFile(kid).readAsBytesSync();
      await expectLater(nb.inboxFileToPage(binderPath, h, kid), throwsA(isA<NotebookException>()));
      expect(pageFile(kid).readAsBytesSync(), before);
    });
  });

  group('Inbox.md is never written, and copies are never read', () {
    late String text, h;
    setUp(() async {
      text = entry('2026-12-15T09:00:00Z', 'A', 'to handle');
      outsideAppend(text);
      h = hashOf(text);
      await refresh();
    });

    Map<String, String> hashes() => {
      for (final e in Directory(binderPath).listSync().whereType<File>())
        if (!e.path.endsWith('.canvas')) e.path: sha(e),
    };

    test('open, refresh, folder tick, sync round and restart leave Inbox.md, every copy and the binder file byte-identical', () async {
      File('$binderPath${sep}Inbox (conflict copy).md').writeAsStringSync('$inboxHeaderLine\n\n${entry('2026-12-15T12:00:00Z', 'Z', 'copy')}');
      final before = hashes();
      await refresh();
      await nb.inboxTickForTest();
      await nb.refreshInboxes();
      await nb.checkFolders();
      nb.dispose();
      nb = await make(data);
      await nb.load();
      await refresh();
      expect(hashes(), before);
      expect((await refresh()).items.map((i) => i.hash), [h], reason: 'the copy is not listed');
    });

    test('a copy is never read: no stored read of it happens', () async {
      final copy = File('$binderPath${sep}Inbox (conflict copy).md')..writeAsStringSync('$inboxHeaderLine\n\n${entry('2026-12-15T12:00:00Z', 'Z', 'copy')}');
      final seen = <String>[];
      storedReadObserver = seen.add;
      await refresh();
      await nb.inboxTickForTest();
      expect(seen.where(isAt(copy.path)), isEmpty);
    });

    test('Inbox.md changes only by Create: Dismiss, File and Adopt leave its bytes', () async {
      final before = sha(inboxFile());
      await nb.inboxFileToPage(binderPath, h, pageId);
      expect(sha(inboxFile()), before);
      outsideAppend(entry('2026-12-15T13:00:00Z', 'B', 'second'));
      final b2 = sha(inboxFile());
      await nb.inboxDismiss(binderPath, hashOf(entry('2026-12-15T13:00:00Z', 'B', 'second')));
      expect(sha(inboxFile()), b2);
    });

    test('a binder temp and a same-id copy holding a dismissal the file lacks: main\'s checks delete them, the entry shows open, Inbox.md and the pages are unchanged', () async {
      await nb.inboxDismiss(binderPath, h);
      final dismissed = binderFile().readAsBytesSync();
      final b = Binder.parse(binderFile().readAsStringSync());
      // The file loses the record (an older sync version); a copy keeps it.
      binderFile().writeAsStringSync(b.withoutInboxState().write());
      File('$binderPath${sep}noted-binder (1).json').writeAsBytesSync(dismissed);
      final inboxBefore = sha(inboxFile());
      final pageBefore = pageFile(pageId).readAsBytesSync();
      expect((await refresh()).items, isEmpty, reason: 'while the same-id copy exists its dismissal counts');
      nb.questioner = (q, title) async => true;
      await nb.reopenForTest(binderPath);
      await settleNotebooks(notebooks: [nb]);
      final rows = nb.binderCopyRows(nb.binders.single);
      expect(rows, isNotEmpty, reason: 'copies: ${nb.binders.single.copies.length}');
      final copy = rows.first;
      expect(await nb.deleteBinderCopy(binderPath, copy.path), isTrue);
      final d = await refresh();
      expect(d.items.single.hash, h, reason: 'the copy was deleted by main\'s check: the entry shows open');
      expect(sha(inboxFile()), inboxBefore);
      expect(pageFile(pageId).readAsBytesSync(), pageBefore);
    });
  });

  group('the sidebar count and the steward box entries', () {
    test('the count is the open Inbox.md entries plus the steward box entries; a missing or headerless Inbox.md still shows the steward entries', () async {
      await stewardEntry('look at this');
      await refresh();
      expect(nb.inboxCount(binderPath), 1);
      final steward = nb.stewardBadgeOf(binderPath).count;
      expect(steward, 1);
      outsideAppend(entry('2026-12-15T09:00:00Z', 'A', 'x'));
      await refresh();
      expect(nb.inboxCount(binderPath), steward + 1);
      inboxFile().writeAsStringSync('no header at all\n');
      expect((await refresh()).headerless, isTrue);
      expect(nb.stewardBadgeOf(binderPath).count, 1);
    });

    test('a directory named Inbox.md is not a regular file: nothing is read and Create is not offered', () async {
      Directory('$binderPath${sep}Inbox.md').createSync();
      final d = await refresh();
      expect(d.items, isEmpty);
      expect(d.canCreate, isFalse);
    });

    test('a not downloaded Inbox.md asks for the download and offers no Create', () async {
      outsideAppend(entry('2026-12-15T09:00:00Z', 'A', 'x'));
      final asked = <String>[];
      nb.askDownload = (p) async {
        asked.add(p);
        return null;
      };
      debugMarkDataless(inboxFile().path);
      try {
        final d = await refresh();
        expect(asked, contains(isPath(inboxFile().path)));
        expect(d.canCreate, isFalse);
        expect(d.notice, contains('downloading'));
      } finally {
        debugUnmarkDataless(inboxFile().path);
        nb.askDownload = null;
      }
    });
  });

  group('the binder moves under a running job', () {
    test('a binder removed while File waits: the box may be written, no record is made, the maps are forgotten', () async {
      final text = entry('2026-12-15T09:00:00Z', 'A', 'x');
      outsideAppend(text);
      final h = hashOf(text);
      await refresh();
      nb.inboxSeamForTest = (s) {
        if (s == 'box-written') nb.removeBinder(binderPath);
      };
      await expectLater(nb.inboxFileToPage(binderPath, h, pageId), throwsA(isA<NotebookException>()));
      nb.inboxSeamForTest = null;
      expect(state().record(h), isNull, reason: 'the record is not written');
      expect(nb.inboxData(binderPath), isNull);
      expect(boxesOf(h), 1);
    });

    test('RV-4: a steward view read in flight when the binder is replaced at the same path is not stored under the new binder', () async {
      final oldId = Binder.parse(binderFile().readAsStringSync()).id;
      final gate = Completer<void>();
      final reading = Completer<void>();
      var reads = 0;
      NotebookSteward.stewardPageReadHookForTest = (phase) {
        // The binder file is read first (the old id); the next read is held.
        if (phase != 'reading' || ++reads != 2) return null;
        reading.complete();
        return gate.future;
      };
      try {
        final inflight = nb.stewardView(binderPath, settle: false);
        await reading.future;
        await nb.removeBinder(binderPath);
        Directory(binderPath).deleteSync(recursive: true);
        Directory(binderPath).createSync();
        await nb.addBinder(binderPath);
        expect(Binder.parse(binderFile().readAsStringSync()).id, isNot(oldId), reason: 'a different binder is at the path');
        gate.complete();
        await inflight;
      } finally {
        NotebookSteward.stewardPageReadHookForTest = null;
        if (!gate.isCompleted) gate.complete();
      }
      expect(nb.stewardViewOf(binderPath)?.binderId, isNot(oldId), reason: 'the old binder\'s reading is dropped');
    });

    test('a job for a binder that is not listed ends with "That binder is not available."', () async {
      await expectLater(nb.inboxDismiss('${root.path}${sep}nowhere', 'x'), throwsA(isA<NotebookException>().having((e) => e.message, 'message', 'That binder is not available.')));
    });
  });

  // Actions while filing waits: each runs at the 'box-written' seam, between the
  // page write and the state write (design table, 13 rows).
  group('actions while filing waits', () {
    late String text, h;
    setUp(() async {
      text = entry('2026-12-15T09:00:00Z', 'A', 'to file');
      outsideAppend(text);
      h = hashOf(text);
      await refresh();
    });

    Future<void> fileDuring(FutureOr<void> Function() action, {bool elsewhere = false}) async {
      if (elsewhere) {
        await nb.open(await nb.createPage(binderPath: binderPath));
        await nb.flush();
      }
      nb.inboxSeamForTest = (s) async {
        if (s == 'box-written') {
          nb.inboxSeamForTest = null;
          await action();
        }
      };
      try {
        await nb.inboxFileToPage(binderPath, h, pageId);
      } on NotebookException {
        // A refusal is allowed; what must hold is below.
      }
      nb.inboxSeamForTest = null;
      if (elsewhere) await nb.checkFolders();
    }

    Future<void> thenFileAgainOnce() async {
      await nb.inboxFileToPage(binderPath, h, pageId);
      expect(boxesOf(h), 1, reason: 'never a second box');
      expect((await refresh()).items, isEmpty);
    }

    test('page deleted at the seam (Delete target page): no record, the entry shows open; Undo returns the page with its box, the entry is still open and filing again completes', () async {
      List<int>? kept;
      await fileDuring(() {
        kept = pageFile(pageId).readAsBytesSync();
        pageFile(pageId).deleteSync();
      }, elsewhere: true);
      expect(state().record(h), isNull);
      expect((await item(h)).openCount, 1);
      pageFile(pageId).writeAsBytesSync(kept!);
      await nb.checkFolders();
      expect(boxesOf(h), 1, reason: 'the box came back with the page');
      expect((await item(h)).openCount, 1, reason: 'box, no record');
      await thenFileAgainOnce();
    });

    test('page renamed through Noted (Rename page) at the seam: the filing holds', () async {
      await fileDuring(() async => nb.rename(pageId, 'Renamed'));
      expect(nb.treeOfPage(pageId)[pageId]?.title, 'Renamed');
      expect((await refresh()).items, isEmpty);
      expect(boxesOf(h), 1);
      expect(state().record(h)!.filedN, 1);
    });

    test('page moved in the tree through Noted (Move page in tree) at the seam: the filing holds', () async {
      final parent = await nb.createPage(binderPath: binderPath);
      await nb.flush();
      await fileDuring(() async => expect(await nb.move(pageId, parentId: parent), isTrue));
      expect(nb.treeOfPage(pageId).parentIdOf(pageId), parent, reason: 'the move really happened');
      expect((await refresh()).items, isEmpty);
      expect(boxesOf(h), 1);
      expect(state().record(h)!.filedN, 1);
    });

    test('the page opened in the editor during the publication (Open page at the seam): the filing holds', () async {
      // Another page is the open one when filing starts; the target opens at the seam.
      await fileDuring(() async {
        expect(nb.current?.page.id, isNot(pageId));
        await nb.open(pageId);
      }, elsewhere: true);
      expect(nb.current?.page.id, pageId, reason: 'the editor opened it');
      expect((await refresh()).items, isEmpty);
      expect(boxesOf(h), 1);
      expect(state().record(h)!.filedN, 1);
    });

    test('page moved across binders at the seam: this binder writes no record and shows the entry open; the other binder gets none', () async {
      final other = await Directory('${root.path}/Other').create();
      final b2 = (await nb.addBinder(other.path)).path;
      await fileDuring(() async => expect(await nb.moveToLocation(pageId, binderPath: b2), isTrue), elsewhere: true);
      expect(state().record(h), isNull);
      expect((await item(h)).openCount, 1);
      expect(Binder.parse(binderFile(b2).readAsStringSync()).inboxState.entries, isEmpty);
      expect(File('${other.path}$sep$pageId.canvas').readAsStringSync(), contains(inboxEntryId(h)), reason: 'the box travels with the page');
    });

    test('binder folder renamed outside Noted at the seam: box, no record at either path (the rehome is the pull-only group)', () async {
      final to = '${root.path}${sep}Work-renamed';
      await fileDuring(() => userMove(Directory(binderPath), to));
      expect(File('$to$sep$pageId.canvas').existsSync(), isTrue);
      expect(state(to).record(h), isNull, reason: 'no record at the new path');
      expect(Directory(binderPath).existsSync(), isFalse, reason: 'and none at the old one');
      expect(readPage(File('$to$sep$pageId.canvas').readAsStringSync()).nodes.whereType<BoxRecord>().where((b) => b.toRaw().text.contains(inboxEntryId(h))), hasLength(1));
    });

    test('a steward write to the page at the seam, through the steward path: the box and the steward\'s change both stay', () async {
      final code = await nb.connectBinderSteward(binderPath, 'Mine');
      await nb.setBinderAiAccess(binderPath, AiAccess.open);
      await fileDuring(() async {
        final r = await nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: 'rename_page', args: {'page_id': pageId, 'title': 'Steward title'}));
        expect(r.ok, isTrue, reason: '$r');
      });
      expect(boxesOf(h), 1);
      expect(readPage(pageFile(pageId).readAsStringSync()).meta.title, 'Steward title');
      expect(state().record(h)!.filedN, 1);
    });

    test('an older copy of the page arrives by sync: entry open (its box is gone), filing again makes one box', () async {
      final olderText = pageFile(pageId).readAsStringSync();
      await fileDuring(() {});
      expect(boxesOf(h), 1);
      pageFile(pageId).writeAsStringSync(olderText);
      await nb.checkFolders();
      expect(boxesOf(h), 0, reason: 'the older copy has no box');
      expect((await item(h)).boxGone, isTrue);
      await thenFileAgainOnce();
    });

    test('recovery replays an edit based on the older page onto the page that holds the published box: the edit and exactly one filed box survive', () async {
      await nb.flush();
      nb.dispose();
      nb = await make(data, recovery: true);
      await nb.load();
      await refresh();
      final olderText = pageFile(pageId).readAsStringSync();
      await fileDuring(() {});
      expect(boxesOf(h), 1);
      final store = nb.recoveryStoreForTest!;
      // An unsaved edit on the older base (a title), kept by the recovery store.
      final older = readPage(olderText);
      await store.write(folder: binderPath, page: older.withMeta(older.meta.withTitle('Replayed edit')), baseText: olderText, time: DateTime.now());
      await nb.recoverNowForTest();
      expect(store.indexEntries.where((e) => e.pageId == pageId && !store.isLanded(e.gen)), isEmpty, reason: 'the replay ran and retired the entry');
      expect(readPage(pageFile(pageId).readAsStringSync()).meta.title, 'Replayed edit', reason: 'the edit landed');
      expect(boxesOf(h), 1, reason: 'the published box is still there, once');
      expect(state().record(h)!.filedN, 1);
      expect((await refresh()).items, isEmpty);
    });

    test('another device files the same entry to the same page at the seam: one box, one merged record', () async {
      await fileDuring(() {
        final b = Binder.parse(binderFile().readAsStringSync());
        final rec = InboxRecord(filedN: 1, filedAt: 'other', filed: [InboxTarget(pageId, inboxFileBoxId(h, pageId))]);
        binderFile().writeAsStringSync(b.withInboxState(b.inboxState.copyWith(entries: {h: rec})).write());
      });
      expect(boxesOf(h), 1);
      expect(state().record(h)!.filedN, 1);
      expect((await refresh()).items, isEmpty);
    });

    test('an outside append of the identical entry at the seam: one more occurrence shows open', () async {
      await fileDuring(() => outsideAppend(text));
      final i = await item(h);
      expect((i.count, i.covered, i.openCount), (2, 1, 1));
    });

    test('Exit or crash at the seam: box, no record; the entry stays open and a second File completes', () async {
      nb.inboxSeamForTest = (s) {
        if (s == 'box-written') throw StateError('kill');
      };
      await expectLater(nb.inboxFileToPage(binderPath, h, pageId), throwsStateError);
      nb.inboxSeamForTest = null;
      nb.dispose();
      nb = await make(data);
      await nb.load();
      expect((await refresh()).items.single.hash, h);
      await thenFileAgainOnce();
    });
  });

  group('what Inbox.md can be on disk', () {
    test('a stub-only .Inbox.md.icloud: the download is asked, no Create; the refresh signature sees the stub appear', () async {
      expect((await refresh()).canCreate, isTrue);
      File('$binderPath$sep.Inbox.md.icloud').writeAsBytesSync([0]);
      final asked = <String>[];
      nb.askDownload = (p) async {
        asked.add(p);
        return null;
      };
      final d = await nb.refreshInbox(binderPath, onlyIfChanged: true);
      expect(d.notice, 'Inbox.md is still downloading');
      expect(d.canCreate, isFalse);
      expect(asked, isNotEmpty);
      await expectLater(nb.inboxCreateFile(binderPath), throwsA(isA<NotebookException>()));
      expect(inboxFile().existsSync(), isFalse);
      nb.askDownload = null;
    });

    test('a symlink Inbox.md is "not a regular file": never read, never followed, no Create', () async {
      final target = File('${root.path}${sep}elsewhere.md')..writeAsStringSync('$inboxHeaderLine\n\n${entry('2026-12-15T09:00:00Z', 'A', 'x')}');
      try {
        Link(inboxFile().path).createSync(target.path);
      } on FileSystemException {
        markTestSkipped('symbolic links can\'t be made here');
        return;
      }
      final seen = <String>[];
      storedReadObserver = seen.add;
      final d = await refresh();
      expect(d.items, isEmpty);
      expect(d.notice, "Inbox.md isn't a regular file, so Noted doesn't read it.");
      expect(d.canCreate, isFalse);
      expect(seen.where((p) => samePath(p, inboxFile().path) || samePath(p, target.path)), isEmpty);
    });

    test('an oversized Inbox.md is not read and not offered for Create', () async {
      final f = inboxFile().openSync(mode: FileMode.write);
      f.writeStringSync('$inboxHeaderLine\n\n');
      f.truncateSync(inboxFileMaxBytes + 1);
      f.closeSync();
      final seen = <String>[];
      storedReadObserver = seen.add;
      final d = await refresh();
      expect(d.items, isEmpty);
      expect(d.notice, inboxTooLargeText(17));
      expect(d.canCreate, isFalse);
      expect(seen.where(isAt(inboxFile().path)), isEmpty);
    });

    test('a pull-only folder with no Inbox.md: "isn\'t synced to this device yet.", no Create', () async {
      nb.dispose();
      nb = await make(data, readOnlyRoots: [binderPath]);
      await nb.load();
      final d = await refresh();
      expect(d.notice, "Inbox.md isn't synced to this device yet.");
      expect(d.canCreate, isFalse);
      await expectLater(nb.inboxCreateFile(binderPath), throwsA(isA<NotebookException>()));
      expect(inboxFile().existsSync(), isFalse);
    });

    test('a recorded filing whose page file was removed outside Noted is absent at once: the entry is open with "Its filed box is gone"', () async {
      final text = entry('2026-12-15T09:00:00Z', 'A', 'to file');
      outsideAppend(text);
      final h = hashOf(text);
      await refresh();
      await nb.inboxFileToPage(binderPath, h, pageId);
      await nb.flush();
      // The page is still the open one in the notebook, which holds the box in memory.
      await userDelete(pageFile(pageId));
      final i = await item(h);
      expect(i.boxGone, isTrue);
      expect(i.openCount, 1);
    });

    test('a recorded filing whose page moved to another binder: shown open, the box travels', () async {
      final text = entry('2026-12-15T09:00:00Z', 'A', 'to file');
      outsideAppend(text);
      final h = hashOf(text);
      await refresh();
      await nb.inboxFileToPage(binderPath, h, pageId);
      await nb.open((await nb.createPage(binderPath: binderPath)));
      await nb.flush();
      final other = await Directory('${root.path}/Other2').create();
      await nb.addBinder(other.path);
      pageFile(pageId).copySync('${other.path}$sep$pageId.canvas');
      await userDelete(pageFile(pageId));
      await nb.checkFolders();
      expect((await item(h)).boxGone, isTrue);
      expect(File('${other.path}$sep$pageId.canvas').readAsStringSync(), contains(inboxEntryId(h)));
    });
  });

  group('Noted follows a renamed pull-only binder folder (B3)', () {
    test('the rehome forgets the old path\'s inbox data; the new path reads it again; nothing is written', () async {
      final ro = await Directory('${root.path}/onedrive').create();
      final data2 = await Directory('${root.path}/data-ro').create();
      final seedNb = await make(data2);
      await seedNb.load();
      final old = (await seedNb.addBinder((await Directory('${ro.path}/Work').create()).path)).path;
      await seedNb.flush();
      File('$old${sep}Inbox.md').writeAsStringSync('$inboxHeaderLine\n\n${entry('2026-12-15T09:00:00Z', 'A', 'x')}');
      seedNb.dispose();
      final nb2 = await make(data2, readOnlyRoots: [ro.path]);
      try {
        await nb2.load();
        await nb2.discoveryIdle;
        expect((await nb2.refreshInbox(old)).items, hasLength(1));
        expect(nb2.inboxData(old), isNotNull);
        final moved = '${ro.path}${sep}Work-renamed';
        await userMove(Directory(old), moved);
        await nb2.discoverBinders();
        await nb2.discoveryIdle;
        expect(nb2.binders.map((b) => b.path), [moved], reason: 'Noted followed the folder');
        expect(nb2.inboxData(old), isNull, reason: '_inboxForget at the old path');
        expect((await nb2.refreshInbox(moved)).items, hasLength(1));
        await expectLater(nb2.inboxDismiss(old, 'x'), throwsA(isA<NotebookException>().having((e) => e.message, 'message', 'That binder is not available.')));
      } finally {
        nb2.dispose();
      }
    });
  });

  group('a refresh in flight at dispose', () {
    test('ends without notifying a disposed notebook (no assertion, no error)', () async {
      outsideAppend(entry('2026-12-15T09:00:00Z', 'A', 'x'));
      final data3 = await Directory('${root.path}/data3').create();
      final nb3 = await make(data3);
      await nb3.load();
      final path3 = (await nb3.addBinder((await Directory('${root.path}/Work3').create()).path)).path;
      File('$path3${sep}Inbox.md').writeAsStringSync('$inboxHeaderLine\n\n${entry('2026-12-15T09:00:00Z', 'A', 'x')}');
      final pending = nb3.refreshInbox(path3);
      nb3.dispose();
      await pending;
      final again = nb3.inboxCreateFile(path3).then<Object?>((_) => null, onError: (Object e) => e);
      expect(await again, isA<NotebookException>());
    });

    test('R-5 (round 2): Create queued before dispose writes nothing when its turn comes', () async {
      final nb3 = await make(await Directory('${root.path}/data5').create());
      await nb3.load();
      final dir5 = await Directory('${root.path}/Work5').create();
      final path5 = (await nb3.addBinder(dir5.path)).path;
      final before = dir5.listSync().map((e) => e.path).toList()..sort();
      var notified = 0;
      nb3.addListener(() => notified++);
      final queued = nb3.inboxCreateFile(path5).then<Object?>((_) => null, onError: (Object e) => e);
      nb3.dispose();
      expect(await queued, isA<NotebookException>());
      expect(dir5.listSync().map((e) => e.path).toList()..sort(), before, reason: 'no Inbox.md, no temp, no binder-file change');
      expect(notified, 0);
    });

    test('RV-1: File waiting for the binder folder lock when the notebook is disposed writes no record and ends with a NotebookException', () async {
      final nb3 = await make(await Directory('${root.path}/data6').create());
      await nb3.load();
      final dir6 = await Directory('${root.path}/Work6').create();
      final path6 = (await nb3.addBinder(dir6.path)).path;
      final page6 = await nb3.createPage(binderPath: path6);
      await nb3.open(page6);
      await nb3.flush();
      final text = entry('2026-12-15T09:00:00Z', 'A', 'to file');
      inboxFile(path6).writeAsStringSync('$inboxHeaderLine\n\n$text');
      final h = hashOf(text);
      await nb3.refreshInbox(path6);
      final gate = Completer<void>();
      nb3.inboxSeamForTest = (s) {
        if (s != 'box-written') return;
        nb3.inboxSeamForTest = null;
        // The binder folder is held; the job waits for it; the notebook is
        // disposed; the hold ends.
        unawaited(nb3.folderLocks.run(dir6, () => gate.future));
        unawaited(
          realIoPause(150).then((_) {
            nb3.dispose();
            gate.complete();
          }),
        );
      };
      final before = binderFile(path6).readAsBytesSync();
      final r = await nb3.inboxFileToPage(path6, h, page6).then<Object?>((_) => null, onError: (Object e) => e);
      expect(r, isA<NotebookException>());
      expect(binderFile(path6).readAsBytesSync(), before, reason: 'no record after the dispose');
    });

    test('RV-1: File waiting for the folder lock to publish the page, disposed meanwhile, writes no box', () async {
      final nb3 = await make(await Directory('${root.path}/data7').create());
      await nb3.load();
      final dir7 = await Directory('${root.path}/Work7').create();
      final path7 = (await nb3.addBinder(dir7.path)).path;
      final page7 = await nb3.createPage(binderPath: path7);
      await nb3.open(page7);
      await nb3.flush();
      final text = entry('2026-12-15T09:00:00Z', 'A', 'to file');
      inboxFile(path7).writeAsStringSync('$inboxHeaderLine\n\n$text');
      final h = hashOf(text);
      await nb3.refreshInbox(path7);
      final gate = Completer<void>();
      nb3.inboxSeamForTest = (s) {
        if (s != 'before-publish') return;
        nb3.inboxSeamForTest = null;
        unawaited(nb3.folderLocks.run(dir7, () => gate.future));
        unawaited(
          realIoPause(150).then((_) {
            nb3.dispose();
            gate.complete();
          }),
        );
      };
      final pageBefore = pageFile(page7, path7).readAsBytesSync();
      final binderBefore = binderFile(path7).readAsBytesSync();
      final r = await nb3.inboxFileToPage(path7, h, page7).then<Object?>((_) => null, onError: (Object e) => e);
      expect(r, isA<NotebookException>());
      expect(pageFile(page7, path7).readAsBytesSync(), pageBefore, reason: 'no box after the dispose');
      expect(binderFile(path7).readAsBytesSync(), binderBefore);
    });
  });

  // Each write of a job checks the notebook is alive just before it (review
  // RV-6): the notebook is disposed at the named point and the job ends with a
  // NotebookException having written nothing more.
  group('a job on a notebook disposed at each write step (review RV-6)', () {
    late Notebook nb3;
    late String path, page, h;

    setUp(() async {
      nb3 = await make(await Directory('${root.path}/data8').create());
      await nb3.load();
      path = (await nb3.addBinder((await Directory('${root.path}/Work8').create()).path)).path;
      page = await nb3.createPage(binderPath: path);
      await nb3.open(page);
      await nb3.flush();
      final text = entry('2026-12-15T09:00:00Z', 'A', 'to file');
      inboxFile(path).writeAsStringSync('$inboxHeaderLine\n\n$text');
      h = hashOf(text);
      await nb3.refreshInbox(path);
    });

    Future<Object?> ending(Future<Object?> job) async {
      final r = await job.then<Object?>((_) => null, onError: (Object e) => e);
      await realIoPause(50);
      return r;
    }

    test('Create disposed after its temp is written: nothing is published', () async {
      await userDelete(inboxFile(path));
      final binderBefore = binderFile(path).readAsBytesSync();
      nb3.inboxSeamForTest = (s) {
        if (s == 'create-temp-written') nb3.dispose();
      };
      expect(await ending(nb3.inboxCreateFile(path)), isA<NotebookException>());
      expect(inboxFile(path).existsSync(), isFalse, reason: 'no Inbox.md after the dispose');
      expect(binderFile(path).readAsBytesSync(), binderBefore);
    });

    test('Create disposed while it waits for the folder lock: no temp, no Inbox.md', () async {
      await userDelete(inboxFile(path));
      final before = Directory(path).listSync().map((e) => e.path).toList()..sort();
      final gate = Completer<void>();
      unawaited(nb3.folderLocks.run(Directory(path), () => gate.future));
      final job = nb3.inboxCreateFile(path);
      unawaited(
        realIoPause(150).then((_) {
          nb3.dispose();
          gate.complete();
        }),
      );
      expect(await ending(job), isA<NotebookException>());
      expect(Directory(path).listSync().map((e) => e.path).toList()..sort(), before);
    });

    test('File disposed before its page publish: the page is unchanged', () async {
      final pageBefore = pageFile(page, path).readAsBytesSync();
      nb3.inboxSeamForTest = (s) {
        if (s == 'before-publish') nb3.dispose();
      };
      expect(await ending(nb3.inboxFileToPage(path, h, page)), isA<NotebookException>());
      expect(pageFile(page, path).readAsBytesSync(), pageBefore);
    });

    test('File disposed after its box is written: no record is written', () async {
      final binderBefore = binderFile(path).readAsBytesSync();
      nb3.inboxSeamForTest = (s) {
        if (s == 'box-written') nb3.dispose();
      };
      expect(await ending(nb3.inboxFileToPage(path, h, page)), isA<NotebookException>());
      expect(binderFile(path).readAsBytesSync(), binderBefore);
    });

    test('VR-1: Dismiss disposed right before the binder file is published: unchanged bytes, a handled refusal, no notification', () async {
      final seams = Seams();
      final nb4 = await make(await Directory('${root.path}/data9').create(), binderStoreFactory: (d) => SeamStore(d, seams));
      await nb4.load();
      final path4 = (await nb4.addBinder((await Directory('${root.path}/Work9').create()).path)).path;
      final text = entry('2026-12-15T09:00:00Z', 'A', 'to dismiss');
      inboxFile(path4).writeAsStringSync('$inboxHeaderLine\n\n$text');
      await nb4.refreshInbox(path4);
      final before = binderFile(path4).readAsBytesSync();
      seams.beforePublish = nb4.dispose;
      var notified = 0;
      nb4.addListener(() => notified++);
      final r = await ending(nb4.inboxDismiss(path4, hashOf(text)));
      expect(r, isA<NotebookException>());
      expect(binderFile(path4).readAsBytesSync(), before, reason: 'the dismissal was not published');
      expect(notified, 0);
    });

    test('Dismiss on a disposed notebook writes no record', () async {
      final binderBefore = binderFile(path).readAsBytesSync();
      final job = nb3.inboxDismiss(path, h);
      nb3.dispose();
      expect(await ending(job), isA<NotebookException>());
      expect(binderFile(path).readAsBytesSync(), binderBefore);
    });
  });

  group('automatic reads (Codex R-3, R-4)', () {
    test('R-3: when stamps are unavailable, a tick still reads: an outside append shows', () async {
      outsideAppend(entry('2026-12-15T09:00:00Z', 'A', 'one'));
      noFileStampsForTest = true;
      try {
        await refresh();
        expect(nb.inboxData(binderPath)!.items, hasLength(1));
        outsideAppend(entry('2026-12-15T10:00:00Z', 'B', 'two'));
        await nb.inboxTickForTest();
        expect(nb.inboxData(binderPath)!.items, hasLength(2));
      } finally {
        noFileStampsForTest = false;
      }
    });
  });

  // C-4 (round 1, deferred): where the file system gives no file id, a
  // replacement with the same size and the same modified time isn't seen by a
  // tick. Recoverable: the next real change, or a reopen, reads it.
  group('a same-size, same-time replacement on a stat-only volume (C-4, deferred)', () {
    late File f;
    late DateTime stamp;
    late String one, two;
    setUp(() async {
      one = entry('2026-12-15T09:00:00Z', 'A', 'aaaa');
      two = entry('2026-12-15T09:00:00Z', 'A', 'bbbb');
      outsideAppend(one);
      f = inboxFile();
      stamp = f.lastModifiedSync();
      noFileStampsForTest = true;
      await refresh();
      expect(nb.inboxData(binderPath)!.items.single.entry.body, contains('aaaa'));
      // The replacement: the same size, the same modified time.
      f.writeAsStringSync('$inboxHeaderLine\n\n$two');
      f.setLastModifiedSync(stamp);
      expect(f.lengthSync(), utf8.encode('$inboxHeaderLine\n\n$one').length);
    });
    tearDown(() => noFileStampsForTest = false);

    test('the tick does not see it (the limit), and the next real change reads it', () async {
      await nb.inboxTickForTest();
      expect(nb.inboxData(binderPath)!.items.single.entry.body, contains('aaaa'), reason: 'the known limit on a stat-only volume');
      outsideAppend(entry('2026-12-16T09:00:00Z', 'B', 'cccc'));
      await nb.inboxTickForTest();
      final bodies = nb.inboxData(binderPath)!.items.map((i) => i.entry.body).join();
      expect(bodies, contains('bbbb'), reason: 'the replaced content shows once the file really changes');
      expect(bodies, isNot(contains('aaaa')));
    });

    test('a reopened notebook reads it at once', () async {
      await nb.flush();
      nb.dispose();
      nb = await make(data);
      await nb.load();
      final d = await refresh();
      expect(d.items.single.entry.body, contains('bbbb'));
    });
  });

  group('inconclusive reads are retried (Codex R-4)', () {
    test('a box check that met a lock is not cached: after the lock clears, the next tick decides', () async {
      final text = entry('2026-12-15T09:00:00Z', 'A', 'to file');
      outsideAppend(text);
      final h = hashOf(text);
      await refresh();
      await nb.inboxFileToPage(binderPath, h, pageId);
      final f = pageFile(pageId);
      f.writeAsStringSync(writePage(readPage(f.readAsStringSync()).removeNode(inboxFileBoxId(h, pageId))));
      await nb.flush();
      var locked = true;
      NotebookSteward.stewardPageReadHookForTest = (phase) {
        if (locked && phase == 'reading') throw FileSystemException('locked', f.path, const OSError('busy', 32));
        return null;
      };
      try {
        await nb.inboxTickForTest();
        expect(nb.inboxData(binderPath)!.items, isEmpty, reason: 'held while locked');
        locked = false;
        final later = DateTime.now().add(const Duration(seconds: 31));
        inboxNowForTest = () => later;
        await nb.inboxTickForTest();
        expect(nb.inboxData(binderPath)!.items.single.boxGone, isTrue, reason: 'the lock cleared and the retry is due: the box is gone, the entry is open');
      } finally {
        NotebookSteward.stewardPageReadHookForTest = null;
        inboxNowForTest = DateTime.now;
      }
    }, skip: Platform.isWindows ? null : 'a sharing violation is a Windows error');

    test('a busy (not downloaded) Inbox.md is read again by the next tick without any file change', () async {
      outsideAppend(entry('2026-12-15T09:00:00Z', 'A', 'x'));
      await refresh();
      debugMarkDataless(inboxFile().path);
      nb.askDownload = (p) async => null;
      try {
        await nb.inboxTickForTest();
        expect(nb.inboxData(binderPath)!.inconclusive, isTrue);
      } finally {
        debugUnmarkDataless(inboxFile().path);
        nb.askDownload = null;
      }
      await nb.inboxTickForTest();
      expect(nb.inboxData(binderPath)!.items, hasLength(1));
    });
  });

  group('inconclusive reads are retried (review RV-2)', () {
    tearDown(() => inboxNowForTest = DateTime.now);

    test('a same-id binder copy that is not downloaded makes the read inconclusive; once it is here the next due tick counts its dismissal', () async {
      final text = entry('2026-12-15T09:00:00Z', 'A', 'to handle');
      outsideAppend(text);
      final h = hashOf(text);
      await refresh();
      await nb.inboxDismiss(binderPath, h);
      final dismissed = binderFile().readAsBytesSync();
      binderFile().writeAsStringSync(Binder.parse(binderFile().readAsStringSync()).withoutInboxState().write());
      final copy = File('$binderPath${sep}noted-binder (1).json')..writeAsBytesSync(dismissed);
      nb.askDownload = (p) async => null;
      debugMarkDataless(copy.path);
      try {
        await nb.inboxTickForTest();
        expect(nb.inboxData(binderPath)!.inconclusive, isTrue, reason: 'the copy could not be read: nothing is judged from the rest');
      } finally {
        debugUnmarkDataless(copy.path);
        nb.askDownload = null;
      }
      final later = DateTime.now().add(const Duration(seconds: 31));
      inboxNowForTest = () => later;
      await nb.inboxTickForTest();
      expect(nb.inboxData(binderPath)!.inconclusive, isFalse);
      expect(nb.inboxData(binderPath)!.items, isEmpty, reason: 'the copy\'s dismissal counts again');
    });

    // A filed entry whose target page sits under [parent].
    Future<({String h, String parent, List<int> parentBytes})> filedUnderParent() async {
      final text = entry('2026-12-15T09:00:00Z', 'A', 'to file');
      outsideAppend(text);
      final h = hashOf(text);
      final parent = await nb.createPage(binderPath: binderPath);
      await nb.flush();
      expect(await nb.move(pageId, parentId: parent), isTrue);
      await nb.flush();
      await refresh();
      await nb.inboxFileToPage(binderPath, h, pageId);
      await nb.flush();
      return (h: h, parent: parent, parentBytes: pageFile(parent).readAsBytesSync());
    }

    test('a filed box whose ancestor can\'t be read is not judged and not cached: the next due tick decides', () async {
      final f = await filedUnderParent();
      expect((await refresh()).items, isEmpty);
      pageFile(f.parent).writeAsStringSync('{ not a page');
      final later = DateTime.now().add(const Duration(seconds: 31));
      inboxNowForTest = () => later;
      await refresh();
      await nb.inboxTickForTest();
      expect(nb.inboxData(binderPath)!.inconclusive, isTrue, reason: 'the restrictions could not be read');
      expect(nb.inboxData(binderPath)!.items, isEmpty, reason: 'held while it can\'t be judged');
      pageFile(f.parent).writeAsBytesSync(f.parentBytes);
      final again = later.add(const Duration(minutes: 2));
      inboxNowForTest = () => again;
      await nb.inboxTickForTest();
      expect(nb.inboxData(binderPath)!.inconclusive, isFalse);
      expect(nb.inboxData(binderPath)!.items, isEmpty);
    });

    test('N3: a looped parent is a held verdict, not a retry: no retry is scheduled, and breaking the loop resolves it', () async {
      final f = await filedUnderParent();
      final loop = readPage(pageFile(f.parent).readAsStringSync());
      pageFile(f.parent).writeAsStringSync(writePage(loop.withMeta(loop.meta.withParent(pageId))));
      final d = await refresh();
      expect(d.items, isEmpty, reason: 'held');
      expect(d.inconclusive, isFalse, reason: 'a permanent refusal is not retried');
      expect(d.retry, isFalse);
      pageFile(f.parent).writeAsBytesSync(f.parentBytes);
      final again = await nb.refreshInbox(binderPath, onlyIfChanged: true);
      expect(again.items, isEmpty);
      expect(again.filedTotal, 1, reason: 'judged present again once the loop is gone');
    });

    // The filed box of [f] becomes an unmarked note box under another id: while
    // note boxes can't be decoded it can't be judged (held); once they can, the
    // entry is open again with its box gone.
    Future<({String h, String parent})> blockerInsteadOfFiledBox() async {
      final f = await filedUnderParent();
      final derived = inboxFileBoxId(f.h, pageId);
      pageFile(pageId).writeAsStringSync(pageFile(pageId).readAsStringSync().replaceAll(derived, 'other-box-id').replaceAll(inboxEntryId(f.h), 'not-a-marker'));
      return (h: f.h, parent: f.parent);
    }

    void expectHeld(InboxPageData d) {
      expect(d.items, isEmpty, reason: 'held while it can\'t be judged');
      expect(d.filedTotal, 1);
    }

    test('N4: held while an ancestor disallows note boxes; resolved once it allows them again', () async {
      final b = await blockerInsteadOfFiledBox();
      final parentFile = pageFile(b.parent);
      final p = readPage(parentFile.readAsStringSync());
      parentFile.writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType('noted.note', false))));
      expectHeld(await nb.refreshInbox(binderPath, onlyIfChanged: true));
      parentFile.writeAsStringSync(writePage(p));
      final d = await nb.refreshInbox(binderPath, onlyIfChanged: true);
      expect(d.items.single.hash, b.h);
      expect(d.items.single.boxGone, isTrue);
    });

    test('N4: held while the binder disallows note boxes; resolved once it allows them again', () async {
      final h = (await blockerInsteadOfFiledBox()).h;
      final b = Binder.parse(binderFile().readAsStringSync());
      binderFile().writeAsStringSync(b.withBoxType('noted.note', false).write());
      expectHeld(await nb.refreshInbox(binderPath, onlyIfChanged: true));
      binderFile().writeAsStringSync(b.withBoxType('noted.note', true).write());
      final d = await nb.refreshInbox(binderPath, onlyIfChanged: true);
      expect(d.items.single.hash, h);
      expect(d.items.single.boxGone, isTrue);
    });

    test('N4: held while the note module is off; resolved once it is switched on again', () async {
      final h = (await blockerInsteadOfFiledBox()).h;
      nb.modules.codecs.setEnabled('noted.note', false);
      try {
        expectHeld(await nb.refreshInbox(binderPath, onlyIfChanged: true));
      } finally {
        nb.modules.codecs.setEnabled('noted.note', true);
      }
      final d = await nb.refreshInbox(binderPath, onlyIfChanged: true);
      expect(d.items.single.hash, h);
      expect(d.items.single.boxGone, isTrue);
    });

    test('a change to the ancestor of a target page is seen by an on-change refresh', () async {
      final f = await filedUnderParent();
      await refresh();
      inboxReadCountForTest = 0;
      await nb.refreshInbox(binderPath, onlyIfChanged: true);
      expect(inboxReadCountForTest, 0, reason: 'nothing changed');
      final p = readPage(pageFile(f.parent).readAsStringSync());
      pageFile(f.parent).writeAsStringSync(writePage(p.withMeta(p.meta.withTitle('Renamed outside'))));
      await nb.refreshInbox(binderPath, onlyIfChanged: true);
      expect(inboxReadCountForTest, 1, reason: 'the ancestor is part of what the data depends on');
    });
  });

  group('File to page… at the boundary (Codex R-5)', () {
    late String h;
    late String second;
    setUp(() async {
      final text = entry('2026-12-15T09:00:00Z', 'A', 'to file');
      outsideAppend(text);
      h = hashOf(text);
      second = await nb.createPage(binderPath: binderPath);
      await nb.open(second);
      await nb.flush();
      await refresh();
    });

    test('a target page whose file vanished before the read: a message, the entry stays open', () async {
      await userDelete(pageFile(pageId));
      await expectLater(nb.inboxFileToPage(binderPath, h, pageId), throwsA(isA<NotebookException>()));
      expect((await refresh()).items.single.hash, h);
    });

    test('a target page whose file is malformed: a message, nothing written to it', () async {
      pageFile(pageId).writeAsStringSync('{ not a page');
      await expectLater(nb.inboxFileToPage(binderPath, h, pageId), throwsA(isA<NotebookException>()));
      expect(pageFile(pageId).readAsStringSync(), '{ not a page');
      expect(state().record(h), isNull);
    });
  });

  group('what the card renders (Codex round 2 R-6)', () {
    test('an entry that crosses the oversize limit under an unchanged hash is shown as plain text', () async {
      final base = entry('2026-12-15T09:00:00Z', 'A', 'x' * (inboxEntryMaxBytes - 200));
      outsideAppend(base);
      var d = await refresh();
      expect(d.items.single.entry.plain, isFalse);
      final hashBefore = d.items.single.hash;
      // Trailing whitespace is outside the hash and inside the byte length.
      outsideAppend(' ' * 400);
      d = await refresh();
      expect(d.items.single.hash, hashBefore);
      expect(d.items.single.entry.plain, isTrue, reason: 'a restart would render it plain');
    });
  });

  group('ticks do not hammer (coordinator review of R-3, R-4)', () {
    late DateTime now;
    late int notifies;
    late void Function() listener;
    setUp(() {
      now = DateTime(2026, 12, 18, 12);
      inboxNowForTest = () => now;
      inboxReadCountForTest = 0;
      notifies = 0;
      listener = () => notifies++;
      nb.addListener(listener);
    });
    tearDown(() {
      nb.removeListener(listener);
      inboxNowForTest = DateTime.now;
      noFileStampsForTest = false;
    });

    test('an unstamped file that did not change: no re-read and no notify; a real change refreshes at once', () async {
      outsideAppend(entry('2026-12-15T09:00:00Z', 'A', 'one'));
      noFileStampsForTest = true;
      await refresh();
      final reads = inboxReadCountForTest;
      notifies = 0;
      for (var i = 0; i < 3; i++) {
        await nb.inboxTickForTest();
      }
      expect(inboxReadCountForTest, reads);
      expect(notifies, 0);
      outsideAppend(entry('2026-12-15T10:00:00Z', 'B', 'two'));
      await nb.inboxTickForTest();
      expect(nb.inboxData(binderPath)!.items, hasLength(2));
    });

    test('an inconclusive read is retried after 30 s, then 60 s, and a real change reads at once', () async {
      outsideAppend(entry('2026-12-15T09:00:00Z', 'A', 'one'));
      await refresh();
      debugMarkDataless(inboxFile().path);
      nb.askDownload = (p) async => null;
      try {
        await refresh();
        expect(nb.inboxData(binderPath)!.inconclusive, isTrue);
        var reads = inboxReadCountForTest;
        notifies = 0;
        now = now.add(const Duration(seconds: 29));
        await nb.inboxTickForTest();
        await nb.inboxTickForTest();
        expect(inboxReadCountForTest, reads, reason: 'inside the backoff');
        expect(notifies, 0);
        now = now.add(const Duration(seconds: 2));
        await nb.inboxTickForTest();
        expect(inboxReadCountForTest, reads + 1, reason: 'one retry after 30 s');
        expect(notifies, 0, reason: 'the same data is not announced again');
        reads = inboxReadCountForTest;
        now = now.add(const Duration(seconds: 31));
        await nb.inboxTickForTest();
        expect(inboxReadCountForTest, reads, reason: 'the delay doubled to 60 s');
        now = now.add(const Duration(seconds: 30));
        await nb.inboxTickForTest();
        expect(inboxReadCountForTest, reads + 1);
      } finally {
        debugUnmarkDataless(inboxFile().path);
        nb.askDownload = null;
      }
      final reads = inboxReadCountForTest;
      await nb.inboxTickForTest();
      expect(inboxReadCountForTest, reads + 1, reason: 'the file is back: a real change, read at once');
      expect(nb.inboxData(binderPath)!.inconclusive, isFalse);
    });

    test('a completed action starts the retry schedule again', () async {
      final a = entry('2026-12-15T09:00:00Z', 'A', 'to dismiss');
      final b = entry('2026-12-15T10:00:00Z', 'B', 'to file');
      outsideAppend(a);
      outsideAppend(b);
      await refresh();
      await nb.inboxFileToPage(binderPath, hashOf(b), pageId);
      NotebookSteward.stewardPageReadHookForTest = (phase) {
        if (phase == 'reading') throw FileSystemException('locked', pageFile(pageId).path, const OSError('sharing violation', 32));
        return null;
      };
      try {
        await refresh();
        for (final s in [31, 61]) {
          now = now.add(Duration(seconds: s));
          await nb.inboxTickForTest();
        }
        await nb.inboxDismiss(binderPath, hashOf(a));
        final reads = inboxReadCountForTest;
        now = now.add(const Duration(seconds: 31));
        await nb.inboxTickForTest();
        expect(inboxReadCountForTest, reads + 1, reason: 'the schedule restarted at 30 s, not 120 s');
      } finally {
        NotebookSteward.stewardPageReadHookForTest = null;
      }
    }, skip: Platform.isWindows ? null : 'a sharing violation is a Windows error');
  });

  // Run 2026-12-19-01, task 3: Codex run-diff-4 R-1.
  group('a filed target page that is not downloaded when the notebook starts (R-1)', () {
    late String text, h, pagePath;
    final opened = <Notebook>[];

    setUp(() async {
      text = entry('2026-12-15T09:00:00Z', 'A', 'to file');
      outsideAppend(text);
      h = hashOf(text);
      await refresh();
      await nb.inboxFileToPage(binderPath, h, pageId);
      await nb.flush();
      pagePath = pageFile(pageId).path;
    });
    tearDown(() async {
      debugUnmarkDataless(pagePath);
      for (final n in opened) {
        await n.flush();
        n.dispose();
      }
      opened.clear();
      storedReadObserver = null;
    });

    // A notebook started now: the target page is not in its maps.
    Future<Notebook> startFresh(List<String> asked) async {
      final n = await make(await Directory('${root.path}/data_r1_${opened.length}').create());
      opened.add(n);
      n.askDownload = (p) async {
        asked.add(p);
        return null;
      };
      await n.load();
      await n.addBinder(binderPath);
      return n;
    }

    for (final mode in ['dataless', 'stub']) {
      test('$mode: the entry stays filed, the download is asked, the page is not read, a notice says why, File is refused', () async {
        if (mode == 'dataless') {
          debugMarkDataless(pagePath);
        } else {
          await userMove(File(pagePath), '$binderPath$sep.$pageId.canvas.icloud');
        }
        final asked = <String>[];
        final n = await startFresh(asked);
        asked.clear();
        final seen = <String>[];
        storedReadObserver = seen.add;
        final d = await n.refreshInbox(binderPath);
        expect(d.items, isEmpty, reason: 'held: a page that is not here says nothing about the box');
        expect(d.filedTotal, 1);
        expect(d.problems, contains('A filed page is still downloading'));
        expect(d.problems.join(), isNot(contains(pageId)), reason: 'no file id or extension in the notice');
        expect(d.inconclusive, isTrue);
        expect(asked.where((p) => p.endsWith('$pageId.canvas')), hasLength(1), reason: 'asked once per target per scan');
        expect(seen.where((p) => p.toLowerCase().endsWith('$pageId.canvas')), isEmpty, reason: 'nothing read from it');
        await expectLater(n.inboxFileToPage(binderPath, h, pageId), throwsA(isA<NotebookException>()));
        expect(state().record(h)!.filedN, 1);
      });
    }

    test('the page downloaded before it is registered: the notice clears and the entry stays hidden', () async {
      debugMarkDataless(pagePath);
      final n = await startFresh([]);
      expect((await n.refreshInbox(binderPath)).problems, isNotEmpty);
      debugUnmarkDataless(pagePath);
      final d = await n.refreshInbox(binderPath);
      expect(d.problems.where((p) => p.contains('downloading')), isEmpty);
      expect(d.items, isEmpty, reason: 'a readable page that is not registered yet is held, never absent');
    });

    test('D-5: the download finishing, and then the registration, are seen by an automatic refresh with the file stamps unchanged and before the retry deadline', () async {
      debugMarkDataless(pagePath);
      final n = await startFresh([]);
      final first = await n.refreshInbox(binderPath);
      expect(first.problems.where((p) => p.contains('downloading')), isNotEmpty);
      expect(first.inconclusive, isTrue);
      // Settle: the scan now knows its target set, so its signature covers the target.
      final settled = await n.refreshInbox(binderPath, onlyIfChanged: true);
      expect(settled.problems.where((p) => p.contains('downloading')), isNotEmpty);
      // The download finishes: nothing about the files changes but their status.
      debugUnmarkDataless(pagePath);
      final held = await n.refreshInbox(binderPath, onlyIfChanged: true);
      expect(held.problems.where((p) => p.contains('downloading')), isEmpty, reason: 'seen at once, not at the retry deadline');
      expect(held.items, isEmpty);
      expect(held.inconclusive, isTrue, reason: 'readable but not registered yet: held, asked again');
      // The page is registered (a folder check): again nothing but its registration changed.
      await n.checkFolders();
      final done = await n.refreshInbox(binderPath, onlyIfChanged: true);
      expect(done.inconclusive, isFalse, reason: 'the registration was seen at once');
      expect(done.items, isEmpty, reason: 'the filed box is there: the entry stays filed');
    });

    test('D-5: the same entry is not filed onto another available page while its target is still downloading', () async {
      final other = await nb.createPage(binderPath: binderPath);
      await nb.flush();
      debugMarkDataless(pagePath);
      final n = await startFresh([]);
      final d = await n.refreshInbox(binderPath);
      expect(d.items, isEmpty);
      await expectLater(n.inboxFileToPage(binderPath, h, other), throwsA(isA<NotebookException>()));
      expect(boxesOf(h, page: other), 0, reason: 'nothing was written to the other page');
      expect(state().record(h)!.filedN, 1);
    });

    // The target page's file is moved to a copy-shaped name (0215): only that is in the folder.
    String copyName() => '$pageId-HOST (1).canvas';
    String copyPath() => '$binderPath$sep${copyName()}';

    for (final mode in ['dataless', 'stub']) {
      test('R-1 remainder, $mode: the target page exists only under a copy-shaped name: held, the download asked once, the copy not read, File to another page refused', () async {
        final other = await nb.createPage(binderPath: binderPath);
        await nb.flush();
        await userMove(File(pagePath), copyPath());
        if (mode == 'dataless') {
          debugMarkDataless(copyPath());
        } else {
          await userMove(File(copyPath()), '$binderPath$sep.${copyName()}.icloud');
        }
        final asked = <String>[];
        final n = await startFresh(asked);
        asked.clear();
        final seen = <String>[];
        storedReadObserver = seen.add;
        final d = await n.refreshInbox(binderPath);
        addTearDown(() => debugUnmarkDataless(copyPath()));
        expect(d.items, isEmpty, reason: 'held: the page is here under another name, not downloaded');
        expect(d.filedTotal, 1);
        expect(d.problems, contains('A filed page is still downloading'));
        expect(d.inconclusive, isTrue);
        expect(asked.where((p) => p.endsWith(copyName())), hasLength(1), reason: 'asked once per scan');
        expect(seen.where((p) => p.contains('HOST')), isEmpty, reason: 'the copy is not read');
        await expectLater(n.inboxFileToPage(binderPath, h, other), throwsA(isA<NotebookException>()));
        expect(state().record(h)!.filedN, 1);
      });
    }

    test('R-1 remainder: a copy-shaped file of the page that is not a page (unreadable) holds the entry, never absent', () async {
      await userDelete(File(pagePath));
      File(copyPath()).writeAsStringSync('this is not a page');
      final n = await startFresh([]);
      final d = await n.refreshInbox(binderPath);
      expect(d.items, isEmpty, reason: 'an unverifiable copy holds the entry (0124)');
      expect(d.inconclusive, isTrue);
    });

    test('a copy-shaped file with two byte order marks is not a page, whatever id it holds: it holds the entry', () async {
      final other = await nb.createPage(binderPath: binderPath);
      await nb.flush();
      final otherBytes = pageFile(other).readAsBytesSync();
      await userDelete(File(pagePath));
      File(copyPath()).writeAsBytesSync(otherBytes);
      addByteOrderMark(File(copyPath()));
      addByteOrderMark(File(copyPath()));
      final n = await startFresh([]);
      final d = await n.refreshInbox(binderPath);
      expect(d.items, isEmpty);
      expect(d.inconclusive, isTrue);
    });

    test('R-1 remainder: a copy-shaped file whose page id is readable and different is ignored: the entry reopens', () async {
      final other = await nb.createPage(binderPath: binderPath);
      await nb.flush();
      final otherBytes = pageFile(other).readAsBytesSync();
      await userDelete(File(pagePath));
      File(copyPath()).writeAsBytesSync(otherBytes);
      final n = await startFresh([]);
      final i = (await n.refreshInbox(binderPath)).items.single;
      expect((i.boxGone, i.openCount), (true, 1));
    });

    test('R-1 remainder: the signature covers the copy: its download is seen by an automatic refresh with nothing else changed', () async {
      await userMove(File(pagePath), copyPath());
      debugMarkDataless(copyPath());
      addTearDown(() => debugUnmarkDataless(copyPath()));
      final n = await startFresh([]);
      expect((await n.refreshInbox(binderPath)).problems.where((p) => p.contains('downloading')), isNotEmpty);
      await n.refreshInbox(binderPath, onlyIfChanged: true);
      final seen = <String>[];
      storedReadObserver = seen.add;
      final again = await n.refreshInbox(binderPath, onlyIfChanged: true);
      expect(again.problems.where((p) => p.contains('downloading')), isNotEmpty);
      expect(seen, isEmpty, reason: 'an unchanged tick reads nothing');
      debugUnmarkDataless(copyPath());
      final done = await n.refreshInbox(binderPath, onlyIfChanged: true);
      expect(done.problems.where((p) => p.contains('downloading')), isEmpty, reason: 'seen at once, not at the retry deadline');
      // D-5 (R-5): the readable same-id copy is not the page's absence.
      expect(done.items, isEmpty, reason: 'the filing stays hidden');
      expect(done.filedTotal, 1, reason: 'one filed occurrence');
      expect(done.inconclusive, isTrue, reason: 'a readable copy that is not registered yet is held, asked again');
      await n.checkFolders();
      final registered = await n.refreshInbox(binderPath, onlyIfChanged: true);
      expect(registered.items, isEmpty);
      expect(registered.filedTotal, 1);
      expect(registered.inconclusive, isFalse, reason: 'the registration was seen: a conclusive verdict');
    });

    test('D-3 (R-3): five entries filed onto one deleted page: one copy index and one verdict per scan, not one listing per entry', () async {
      for (var i = 0; i < 4; i++) {
        final t = entry('2026-12-15T1$i:00:00Z', 'B$i', 'more $i');
        outsideAppend(t);
        await refresh();
        await nb.inboxFileToPage(binderPath, hashOf(t), pageId);
      }
      await nb.flush();
      await userDelete(File(pagePath));
      final n = await startFresh([]);
      await n.refreshInbox(binderPath);
      final before = inboxListCountForTest;
      final d = await n.refreshInbox(binderPath);
      expect(d.items, hasLength(5), reason: 'the page is gone: every entry is open');
      expect(inboxListCountForTest - before, lessThanOrEqualTo(2), reason: 'the signature lists once and the scan once');
    });

    test('VR-2: five distinct missing pages: every listing of the scan counted, bounded, one per the signature and one per the read', () async {
      for (var i = 0; i < 4; i++) {
        final p = await nb.createPage(binderPath: binderPath);
        final t = entry('2026-12-15T1$i:00:00Z', 'C$i', 'again $i');
        outsideAppend(t);
        await refresh();
        await nb.inboxFileToPage(binderPath, hashOf(t), p);
        await nb.flush();
        await userDelete(File(pageFile(p).path));
      }
      await userDelete(File(pagePath));
      final n = await startFresh([]);
      await n.refreshInbox(binderPath);
      final before = inboxListCountForTest;
      final d = await n.refreshInbox(binderPath);
      expect(d.items, hasLength(5));
      expect(inboxListCountForTest - before, lessThanOrEqualTo(2));
    });

    test('VR-2: a failed listing holds the read as busy, with no further listings', () async {
      final bytes = File(pagePath).readAsBytesSync();
      await userDelete(File(pagePath));
      final n = await startFresh([]);
      await n.refreshInbox(binderPath);
      File(pagePath).writeAsBytesSync(bytes);
      addTearDown(() => inboxListFailsForTest = false);
      inboxListFailsForTest = true;
      final before = inboxListCountForTest;
      final d = await n.refreshInbox(binderPath);
      inboxListFailsForTest = false;
      expect(d.busy, isNotNull, reason: 'held busy, retried');
      expect(d.items, isEmpty);
      expect(inboxListCountForTest - before, lessThanOrEqualTo(2), reason: 'the signature once and the read once: no per-target listings');
    });

    test('VR-1: the original renamed to a copy-shaped name while File waits for its read: File onto another page is refused', () async {
      final other = await nb.createPage(binderPath: binderPath);
      await nb.flush();
      final bytes = File(pagePath).readAsBytesSync();
      await userDelete(File(pagePath));
      final n = await startFresh([]);
      File(pagePath).writeAsBytesSync(bytes);
      var renamed = false;
      NotebookSteward.stewardPageReadHookForTest = (phase) async {
        if (phase == 'reading' && !renamed) {
          renamed = true;
          await userMove(File(pagePath), copyPath());
        }
      };
      addTearDown(() => NotebookSteward.stewardPageReadHookForTest = null);
      await expectLater(n.inboxFileToPage(binderPath, h, other), throwsA(isA<NotebookException>()));
      expect(renamed, isTrue);
      expect(boxesOf(h, page: other), 0, reason: 'nothing was written to the other page');
      expect(state().record(h)!.filedN, 1);
    });

    for (final mode in ['still downloading', 'an unreadable copy']) {
      test('a new identical occurrence is filed onto another page while the first target is $mode (run diff 2, R-3)', () async {
        final other = await nb.createPage(binderPath: binderPath);
        await nb.flush();
        outsideAppend(text);
        if (mode == 'still downloading') {
          debugMarkDataless(pagePath);
        } else {
          File(pagePath).deleteSync();
          File(copyPath()).writeAsStringSync('this is not a page');
        }
        final n = await startFresh([]);
        final i = (await n.refreshInbox(binderPath)).items.single;
        expect((i.count, i.covered, i.boxGone), (2, 1, false));
        await n.inboxFileToPage(binderPath, h, other);
        expect(boxesOf(h, page: other), 1);
        expect(state().record(h)!.filedN, 2);
        expect(state().record(h)!.filed.map((t) => t.page), [pageId, other]);
        expect((await n.refreshInbox(binderPath)).items, isEmpty);
        // Nothing is open now: it can't be filed once more.
        await expectLater(n.inboxFileToPage(binderPath, h, other), throwsA(isA<NotebookException>()));
        expect(state().record(h)!.filedN, 2);
      });
    }

    test('a target that turns up again during File holds back only its own occurrence: a new one is filed (run diff 2, R-3)', () async {
      final other = await nb.createPage(binderPath: binderPath);
      await nb.flush();
      outsideAppend(text);
      final bytes = File(pagePath).readAsBytesSync();
      File(pagePath).deleteSync();
      final n = await startFresh([]);
      File(pagePath).writeAsBytesSync(bytes);
      var renamed = false;
      NotebookSteward.stewardPageReadHookForTest = (phase) {
        if (phase == 'reading' && !renamed) {
          renamed = true;
          File(pagePath).renameSync(copyPath());
        }
        return null;
      };
      addTearDown(() => NotebookSteward.stewardPageReadHookForTest = null);
      await n.inboxFileToPage(binderPath, h, other);
      expect(renamed, isTrue);
      expect(boxesOf(h, page: other), 1);
      expect(state().record(h)!.filedN, 2);
    });

    test('D-4 (R-4): two entries filed onto a page whose copy is evicted while it is read: the download is asked once', () async {
      final t = entry('2026-12-15T11:00:00Z', 'B', 'second');
      outsideAppend(t);
      await refresh();
      await nb.inboxFileToPage(binderPath, hashOf(t), pageId);
      await nb.flush();
      // The page is not registered when the notebook starts; its copy arrives readable afterwards.
      final bytes = File(pagePath).readAsBytesSync();
      await userDelete(File(pagePath));
      final asked = <String>[];
      final n = await startFresh(asked);
      File(copyPath()).writeAsBytesSync(bytes);
      asked.clear();
      var reads = 0;
      NotebookSteward.stewardPageReadHookForTest = (phase) {
        // The first steward read of the scan is the page's own file; the second is the copy's.
        if (phase == 'reading' && ++reads == 2) debugMarkDataless(copyPath());
        return null;
      };
      addTearDown(() {
        NotebookSteward.stewardPageReadHookForTest = null;
        debugUnmarkDataless(copyPath());
      });
      final d = await n.refreshInbox(binderPath);
      expect(reads, greaterThanOrEqualTo(2), reason: 'the copy was read, and evicted at that read');
      expect(d.items, isEmpty);
      expect(d.problems, contains('A filed page is still downloading'));
      expect(asked.where((p) => p.endsWith(copyName())), hasLength(1), reason: 'asked once per scan');
    });

    test('D-1 (R-1): the page opened under a copy-shaped name, the copy then replaced by the original\'s stub: held, the original\'s download asked, File to another page refused', () async {
      final other = await nb.createPage(binderPath: binderPath);
      await nb.flush();
      await userMove(File(pagePath), copyPath());
      final asked = <String>[];
      final n = await startFresh(asked);
      // Sync removes the copy and supplies the original's stub; the removal is processed.
      await userMove(File(copyPath()), '$binderPath$sep.$pageId.canvas.icloud');
      await n.checkFile(copyPath());
      asked.clear();
      final d = await n.refreshInbox(binderPath);
      expect(d.items, isEmpty, reason: 'held: the original is coming back');
      expect(d.problems, contains('A filed page is still downloading'));
      expect(d.inconclusive, isTrue);
      expect(asked.where((p) => p.toLowerCase().endsWith('$pageId.canvas')), hasLength(1), reason: 'the original asked once');
      await expectLater(n.inboxFileToPage(binderPath, h, other), throwsA(isA<NotebookException>()));
      expect(state().record(h)!.filedN, 1);
    });

    test('D-1 (R-1): the original\'s stub arriving is seen by an automatic refresh with the other files unchanged', () async {
      await userMove(File(pagePath), copyPath());
      final n = await startFresh([]);
      await userDelete(File(copyPath()));
      await n.checkFile(copyPath());
      final first = await n.refreshInbox(binderPath);
      expect(first.items, hasLength(1), reason: 'nothing there: open');
      await n.refreshInbox(binderPath, onlyIfChanged: true);
      File('$binderPath$sep.$pageId.canvas.icloud').writeAsStringSync('');
      final again = await n.refreshInbox(binderPath, onlyIfChanged: true);
      expect(again.items, isEmpty, reason: 'the stub was seen at once');
      expect(again.problems, contains('A filed page is still downloading'));
    });

    test('controls: a deleted target, and a target that is not a page, still show the entry open with its box gone', () async {
      await userDelete(File(pagePath));
      var n = await startFresh([]);
      var i = (await n.refreshInbox(binderPath)).items.single;
      expect((i.boxGone, i.openCount), (true, 1));
      File(pagePath).writeAsStringSync('this is not a page');
      n = await startFresh([]);
      i = (await n.refreshInbox(binderPath)).items.single;
      expect((i.boxGone, i.openCount), (true, 1));
    });
  });

  group('a registered target whose file sync renamed to a copy (run diff 2, R-2)', () {
    late String text, h, other;
    String copyPath() => '$binderPath$sep$pageId-HOST (1).canvas';

    setUp(() async {
      text = entry('2026-12-15T09:00:00Z', 'A', 'to file');
      outsideAppend(text);
      h = hashOf(text);
      await refresh();
      await nb.inboxFileToPage(binderPath, h, pageId);
      other = await nb.createPage(binderPath: binderPath);
      await nb.open(other);
      await nb.flush();
      nb.askDownload = (p) async => null;
    });
    tearDown(() => debugUnmarkDataless(copyPath()));

    for (final mode in ['readable', 'not downloaded', 'not a page']) {
      test('$mode: the entry stays filed and File onto another page is refused', () async {
        pageFile(pageId).renameSync(copyPath());
        if (mode == 'not downloaded') debugMarkDataless(copyPath());
        if (mode == 'not a page') File(copyPath()).writeAsStringSync('this is not a page');
        final d = await refresh();
        expect(d.items, isEmpty);
        expect(d.filedTotal, 1);
        expect(d.inconclusive, isTrue, reason: 'held, asked again');
        expect(d.problems.contains('A filed page is still downloading'), mode == 'not downloaded');
        await expectLater(nb.inboxFileToPage(binderPath, h, other), throwsA(isA<NotebookException>()));
        expect(boxesOf(h, page: other), 0);
        expect(state().record(h)!.filedN, 1);
      });
    }

    test('renamed while File reads it: found before the filing, which is refused', () async {
      var renamed = false;
      NotebookSteward.stewardPageReadHookForTest = (phase) {
        if (phase == 'reading' && !renamed) {
          renamed = true;
          pageFile(pageId).renameSync(copyPath());
        }
        return null;
      };
      addTearDown(() => NotebookSteward.stewardPageReadHookForTest = null);
      await expectLater(
        nb.inboxFileToPage(binderPath, h, other),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains("can't be checked now"))),
      );
      expect(renamed, isTrue);
      expect(boxesOf(h, page: other), 0);
      expect(state().record(h)!.filedN, 1);
    });

    test('a copy that arrives after the page file went is seen by an automatic refresh', () async {
      final bytes = pageFile(pageId).readAsBytesSync();
      pageFile(pageId).deleteSync();
      expect((await refresh()).items.single.boxGone, isTrue, reason: 'no file and no copy: open');
      await nb.refreshInbox(binderPath, onlyIfChanged: true);
      File(copyPath()).writeAsBytesSync(bytes);
      expect((await nb.refreshInbox(binderPath, onlyIfChanged: true)).items, isEmpty);
    });

    String withoutBox() => writePage(readPage(pageFile(pageId).readAsStringSync()).removeNode(inboxFileBoxId(h, pageId)));

    for (final main in ['a version without the box', 'an empty file']) {
      for (final copy in ['with the box', 'not downloaded', 'not a page']) {
        test('$main in its place and a copy $copy: the entry stays filed and File onto another page is refused', () async {
          final put = main == 'an empty file' ? '' : withoutBox();
          pageFile(pageId).renameSync(copyPath());
          pageFile(pageId).writeAsStringSync(put);
          if (copy == 'not downloaded') debugMarkDataless(copyPath());
          if (copy == 'not a page') File(copyPath()).writeAsStringSync('this is not a page');
          final d = await refresh();
          expect(d.items, isEmpty);
          expect(d.filedTotal, 1);
          expect(d.inconclusive, isTrue, reason: 'held, asked again');
          expect(d.problems.contains('A filed page is still downloading'), copy == 'not downloaded');
          await expectLater(nb.inboxFileToPage(binderPath, h, other), throwsA(isA<NotebookException>()));
          expect(boxesOf(h, page: other), 0);
          expect(state().record(h)!.filedN, 1);
        });
      }

      test('$main and a copy without the box, or no copy: the entry is open', () async {
        final without = withoutBox();
        pageFile(pageId).writeAsStringSync(main == 'an empty file' ? '' : without);
        expect((await refresh()).items.single.boxGone, isTrue);
        File(copyPath()).writeAsStringSync(without);
        expect((await refresh()).items.single.boxGone, isTrue);
        await nb.inboxFileToPage(binderPath, h, other);
        expect(boxesOf(h, page: other), 1);
      });
    }

    test('a copy with the box that arrives beside a page without it is seen by an automatic refresh', () async {
      final bytes = pageFile(pageId).readAsBytesSync();
      pageFile(pageId).writeAsStringSync(withoutBox());
      expect((await refresh()).items.single.boxGone, isTrue);
      await nb.refreshInbox(binderPath, onlyIfChanged: true);
      File(copyPath()).writeAsBytesSync(bytes);
      expect((await nb.refreshInbox(binderPath, onlyIfChanged: true)).items, isEmpty);
    });

    test('a copy is not read while the page holds the box', () async {
      pageFile(pageId).copySync(copyPath());
      final seen = <String>[];
      storedReadObserver = seen.add;
      final d = await refresh();
      expect(d.items, isEmpty);
      expect(d.inconclusive, isFalse);
      expect(seen.where((p) => p.contains('HOST')), isEmpty);
    });

    test('a new identical occurrence is still filed onto another page', () async {
      outsideAppend(text);
      pageFile(pageId).renameSync(copyPath());
      final i = (await refresh()).items.single;
      expect((i.count, i.covered, i.boxGone), (2, 1, false));
      await nb.inboxFileToPage(binderPath, h, other);
      expect(boxesOf(h, page: other), 1);
      expect(state().record(h)!.filedN, 2);
    });

    test('control: the page file gone with no copy: the entry is open and filed onto another page', () async {
      pageFile(pageId).deleteSync();
      expect((await refresh()).items.single.boxGone, isTrue);
      await nb.inboxFileToPage(binderPath, h, other);
      expect(boxesOf(h, page: other), 1);
    });
  });

  // Run 2026-12-19-01, task 3: Codex run-diff-4 R-2.
  group('Create Inbox.md keeps its coordination and binder checks to the end (R-2)', () {
    late String real;

    setUp(() {
      real = root.resolveSymbolicLinksSync();
      registerCoordinator(real, _PassThrough());
    });
    tearDown(() => debugResetCoordination([real]));

    Future<Object?> ending(Future<Object?> job) => job.then<Object?>((_) => null, onError: (Object e) => e);

    test('(a) the binder is removed and its coordinator unregistered at create-temp-written: no Inbox.md, the binder file unchanged', () async {
      final before = binderFile().readAsBytesSync();
      Future<void>? removing;
      nb.inboxSeamForTest = (s) {
        if (s == 'create-temp-written') {
          unregisterCoordinator(real);
          removing = nb.removeBinder(binderPath);
        }
      };
      expect(await ending(nb.inboxCreateFile(binderPath)), isA<NotebookException>());
      await removing;
      expect(inboxFile().existsSync(), isFalse, reason: 'nothing is published into a folder the binder lost');
      expect(binderFile().readAsBytesSync(), before);
    });

    test('the binder is removed alone (the coordinator stays): no Inbox.md, the binder file unchanged', () async {
      final before = binderFile().readAsBytesSync();
      Future<void>? removing;
      nb.inboxSeamForTest = (s) {
        if (s == 'create-temp-written') removing = nb.removeBinder(binderPath);
      };
      expect(await ending(nb.inboxCreateFile(binderPath)), isA<NotebookException>());
      await removing;
      expect(inboxFile().existsSync(), isFalse);
      expect(binderFile().readAsBytesSync(), before);
    });

    test('the coordinator is unregistered alone: the publish is refused as busy, no Inbox.md, no state', () async {
      final before = binderFile().readAsBytesSync();
      nb.inboxSeamForTest = (s) {
        if (s == 'create-temp-written') unregisterCoordinator(real);
      };
      expect(await ending(nb.inboxCreateFile(binderPath)), isA<NotebookException>().having((e) => e.message, 'message', contains('busy')));
      expect(inboxFile().existsSync(), isFalse);
      expect(binderFile().readAsBytesSync(), before);
    });

    test('(b) the notebook is disposed at create-temp-written, a coordinator registered: no Inbox.md, the binder file unchanged', () async {
      final nb5 = await make(await Directory('${root.path}/data_r2b').create());
      await nb5.load();
      final path5 = (await nb5.addBinder((await Directory('${root.path}/Work_r2b').create()).path)).path;
      final before = binderFile(path5).readAsBytesSync();
      nb5.inboxSeamForTest = (s) {
        if (s == 'create-temp-written') nb5.dispose();
      };
      expect(await ending(nb5.inboxCreateFile(path5)), isA<NotebookException>());
      expect(inboxFile(path5).existsSync(), isFalse);
      expect(binderFile(path5).readAsBytesSync(), before);
    });

    test('(c) another tool creates Inbox.md between the temp and the publish: nothing is overwritten, no state is written, the page lists the tool\'s file', () async {
      final before = binderFile().readAsBytesSync();
      final theirs = entry('2026-12-15T09:00:00Z', 'tool', 'their own entry');
      nb.inboxSeamForTest = (s) {
        if (s == 'create-temp-written') inboxFile().writeAsStringSync('$inboxHeaderLine\n\n$theirs');
      };
      await nb.inboxCreateFile(binderPath);
      expect(inboxFile().readAsStringSync(), '$inboxHeaderLine\n\n$theirs');
      expect(binderFile().readAsBytesSync(), before);
      expect((await refresh()).items.single.entry.body.trim(), 'their own entry');
    });

    List<File> temps([String? folder]) => Directory(folder ?? binderPath).listSync().whereType<File>().where((e) => e.path.endsWith('.noted-tmp')).toList();

    test('recovery (1): the cleanup of a lost Create\'s temp finds it changed: the temp is kept with its bytes, no state is written', () async {
      final before = binderFile().readAsBytesSync();
      final theirs = entry('2026-12-15T09:00:00Z', 'tool', 'their own entry');
      var armed = false;
      final hooked = _Hooked();
      unregisterCoordinator(real);
      registerCoordinator(real, hooked);
      nb.inboxSeamForTest = (s) {
        if (s != 'create-temp-written') return;
        inboxFile().writeAsStringSync('$inboxHeaderLine\n\n$theirs');
        armed = true;
        hooked.calls = 0;
        // The publish is the first call after this; the temp's cleanup is the second.
        hooked.onCall = (n) {
          if (armed && n == 2) {
            for (final t in temps()) {
              t.writeAsStringSync('changed by someone else');
            }
          }
        };
      };
      await nb.inboxCreateFile(binderPath);
      expect(temps().single.readAsStringSync(), 'changed by someone else', reason: 'delete-if-unchanged saw other bytes: kept');
      expect(inboxFile().readAsStringSync(), '$inboxHeaderLine\n\n$theirs');
      expect(binderFile().readAsBytesSync(), before, reason: 'no false inboxState');
    });

    test('recovery (2): the temp is changed before the publish: nothing is published over it, nothing is deleted, no state', () async {
      final before = binderFile().readAsBytesSync();
      nb.inboxSeamForTest = (s) {
        if (s == 'create-temp-written') {
          for (final t in temps()) {
            t.writeAsStringSync('changed by someone else');
          }
        }
      };
      expect(await ending(nb.inboxCreateFile(binderPath)), isA<NotebookException>());
      expect(inboxFile().existsSync(), isFalse);
      expect(temps().single.readAsStringSync(), 'changed by someone else');
      expect(binderFile().readAsBytesSync(), before);
    });

    test('recovery (3): a headerless Inbox.md created by another tool during Create keeps its bytes and is listed as headerless', () async {
      final before = binderFile().readAsBytesSync();
      final theirs = entry('2026-12-15T09:00:00Z', 'tool', 'their own entry');
      nb.inboxSeamForTest = (s) {
        if (s == 'create-temp-written') inboxFile().writeAsStringSync(theirs);
      };
      await nb.inboxCreateFile(binderPath);
      expect(inboxFile().readAsStringSync(), theirs);
      expect(binderFile().readAsBytesSync(), before);
      expect(temps(), isEmpty, reason: 'our temp holds only the header and goes');
      final d = await refresh();
      expect(d.headerless, isTrue);
      expect(d.canCreate, isFalse);
    });

    // The folder as it is on disk: names and bytes.
    Map<String, List<int>> folderBytes(String folder) => {
      for (final f in Directory(folder).listSync().whereType<File>()) f.path: f.readAsBytesSync(),
    };

    test('recovery (4a): revoked at create-published, then a fresh notebook: the published Inbox.md survives, the state is unchanged, every file stays', () async {
      final nb7 = await make(await Directory('${root.path}/data_r2f').create());
      await nb7.load();
      final path7 = (await nb7.addBinder((await Directory('${root.path}/Work_r2f').create()).path)).path;
      final before = binderFile(path7).readAsBytesSync();
      nb7.inboxSeamForTest = (s) {
        if (s == 'create-published') nb7.dispose();
      };
      expect(await ending(nb7.inboxCreateFile(path7)), isNull, reason: 'a loss of access after the publish says nothing');
      final after = folderBytes(path7);
      final fresh = await make(await Directory('${root.path}/data_r2c').create());
      try {
        await fresh.load();
        await fresh.addBinder(path7);
        expect(folderBytes(path7).keys.toSet(), after.keys.toSet(), reason: 'nothing is removed or added by the restart');
        expect(inboxFile(path7).readAsBytesSync(), inboxNewFileBytes());
        expect(binderFile(path7).readAsBytesSync(), before);
        expect((await fresh.refreshInbox(path7)).exists, isTrue);
        expect(binderFile(path7).readAsBytesSync(), before, reason: 'a read writes nothing');
      } finally {
        await fresh.flush();
        fresh.dispose();
      }
    });

    test('recovery (4b): revoked right before the binder update publishes, then a fresh notebook: the published Inbox.md survives, the state is unchanged', () async {
      final seams = Seams();
      final nb6 = await make(await Directory('${root.path}/data_r2d').create(), binderStoreFactory: (d) => SeamStore(d, seams));
      await nb6.load();
      final path6 = (await nb6.addBinder((await Directory('${root.path}/Work_r2d').create()).path)).path;
      final before = binderFile(path6).readAsBytesSync();
      seams.beforePublish = nb6.dispose;
      expect(await ending(nb6.inboxCreateFile(path6)), isA<NotebookException>());
      expect(inboxFile(path6).readAsBytesSync(), inboxNewFileBytes());
      expect(binderFile(path6).readAsBytesSync(), before, reason: 'the state record was not published');
      final after = folderBytes(path6);
      final fresh = await make(await Directory('${root.path}/data_r2e').create());
      try {
        await fresh.load();
        await fresh.addBinder(path6);
        expect(folderBytes(path6).keys.toSet(), after.keys.toSet());
        expect(inboxFile(path6).readAsBytesSync(), inboxNewFileBytes());
        expect(binderFile(path6).readAsBytesSync(), before);
        expect((await fresh.refreshInbox(path6)).exists, isTrue);
      } finally {
        await fresh.flush();
        fresh.dispose();
      }
    });

    // A notebook whose binder store has the shared seams, over a new binder folder.
    Future<({Notebook n, String path, Seams seams})> seamed(String tag) async {
      final seams = Seams();
      final n = await make(await Directory('${root.path}/data_$tag').create(), binderStoreFactory: (d) => SeamStore(d, seams));
      await n.load();
      final path = (await n.addBinder((await Directory('${root.path}/Work_$tag').create()).path)).path;
      return (n: n, path: path, seams: seams);
    }

    List<File> binderTemps(String folder) => Directory(folder).listSync().whereType<File>().where((f) => f.path.contains('$binderFileName.') && f.path.endsWith('.tmp')).toList();

    test('D-1: the state write\'s temp is part-written and coordination is released before it fails: the part-written temp is kept, not deleted uncoordinated', () async {
      final s = await seamed('d1');
      final before = binderFile(s.path).readAsBytesSync();
      s.seams.partialTempWrite = true;
      s.seams.afterPartialTemp = (_) => unregisterCoordinator(real);
      expect(await ending(s.n.inboxCreateFile(s.path)), isA<NotebookException>());
      expect(binderFile(s.path).readAsBytesSync(), before);
      expect(inboxFile(s.path).readAsBytesSync(), inboxNewFileBytes(), reason: 'the published file stays');
      expect(binderTemps(s.path), hasLength(1), reason: 'a delete under a released coordination is refused: the part-written temp is kept');
    });

    test('D-2: the coordinator refuses the publish and the registration stays: the answer is busy, not "not available"; nothing is written', () async {
      final before = binderFile().readAsBytesSync();
      final hooked = _Hooked();
      unregisterCoordinator(real);
      registerCoordinator(real, hooked);
      nb.inboxSeamForTest = (s) {
        if (s != 'create-temp-written') return;
        hooked.calls = 0;
        hooked.onCall = (_) => throw StorageBusy(StorageBusyReason.coordination, [binderPath]);
      };
      final e = await ending(nb.inboxCreateFile(binderPath));
      expect(e, isA<NotebookException>().having((x) => x.message, 'message', allOf(contains('busy'), isNot(contains('not available')))));
      expect(inboxFile().existsSync(), isFalse);
      expect(binderFile().readAsBytesSync(), before);
      hooked.onCall = null;
      expect((await refresh()).canCreate, isTrue, reason: 'the binder is still available: retrying works');
    });

    for (final unusable in [false, true]) {
      test('a state write published in doubt${unusable ? ', a state this build can\'t use put back' : ''} is told as "may have been saved", never as refused', () async {
        final s = await seamed('doubt$unusable');
        outsideAppend(entry('10:00', 'Tool', 'An entry'), s.path);
        final data = await refresh(s.n, s.path);
        await settleNotebooks(notebooks: [s.n]);
        final older = binderFile(s.path).readAsStringSync();
        final back = unusable ? older.replaceFirst('{', '{"inboxState":5,') : older;
        var publishes = 0;
        s.seams.beforeFinalCheck = (path) async {
          if (!path.contains('.cas-')) return;
          publishes++;
          binderFile(s.path).writeAsStringSync(back);
        };
        final e = await ending(s.n.inboxDismiss(s.path, data.items.single.hash));
        s.seams.beforeFinalCheck = null;
        expect(publishes, unusable ? 1 : greaterThan(0));
        expect(e, isA<NotebookException>().having((x) => x.message, 'message', '$binderUnconfirmedText.'));
      });
    }

    for (final kind in ['link', 'directory', 'long file']) {
      test('D-3: the temp is replaced by a $kind before the publish: it is never read, nothing is published', () async {
        final before = binderFile().readAsBytesSync();
        final decoy = File('${root.path}${sep}decoy.md')..writeAsBytesSync(inboxNewFileBytes());
        final seen = <String>[];
        var made = kind;
        nb.inboxSeamForTest = (s) {
          if (s != 'create-temp-written') return;
          final t = temps().single.path;
          temps().single.deleteSync();
          if (kind == 'link') {
            try {
              Link(t).createSync(decoy.path);
            } on FileSystemException {
              made = 'directory (a link could not be made here)';
              Directory(t).createSync();
            }
          } else if (kind == 'directory') {
            Directory(t).createSync();
          } else {
            File(t).writeAsBytesSync([...inboxNewFileBytes(), ...List.filled(4096, 65)]);
          }
          storedReadObserver = seen.add;
        };
        expect(await ending(nb.inboxCreateFile(binderPath)), isA<NotebookException>(), reason: made);
        storedReadObserver = null;
        expect(seen.where((p) => p.endsWith('.noted-tmp')), isEmpty, reason: 'a nonregular or longer replacement is never read ($made)');
        expect(inboxFile().existsSync(), isFalse);
        expect(binderFile().readAsBytesSync(), before);
      });
    }

    test('D-4: the coordinator is released right before the binder update publishes: refused, the original stays under its aside, and the next open restores it byte-identical', () async {
      final s = await seamed('d4');
      final before = binderFile(s.path).readAsBytesSync();
      final names = Directory(s.path).listSync().map((e) => e.path.split(RegExp(r'[\\/]')).last).toSet();
      s.seams.beforePublish = () => unregisterCoordinator(real);
      expect(await ending(s.n.inboxCreateFile(s.path)), isA<NotebookException>());
      expect(inboxFile(s.path).readAsBytesSync(), inboxNewFileBytes(), reason: 'Create published the file before the state write, and never removes it');
      // The original is not put back while the coordination is gone: it is kept under its aside.
      final aside = Directory(s.path).listSync().whereType<File>().where((f) => f.readAsBytesSync().length == before.length && _sameList(f.readAsBytesSync(), before) && !samePath(f.path, binderFile(s.path).path)).toList();
      expect(aside, isNotEmpty, reason: 'the original bytes are kept beside the binder file');
      s.n.dispose();
      registerCoordinator(real, _PassThrough());
      final fresh = await make(await Directory('${root.path}/data_d4b').create());
      try {
        await fresh.load();
        await fresh.addBinder(s.path);
        expect(binderFile(s.path).readAsBytesSync(), before, reason: 'the sweep restored the original binder file');
        expect(inboxFile(s.path).readAsBytesSync(), inboxNewFileBytes());
        expect(state(s.path).created, isNull, reason: 'no creation state appears');
        final now = Directory(s.path).listSync().map((e) => e.path.split(RegExp(r'[\\/]')).last).toSet();
        expect(now.containsAll(names), isTrue, reason: 'no file that was there is lost');
      } finally {
        await fresh.flush();
        fresh.dispose();
      }
    });

    test('R-2: an iCloud stub of Inbox.md arrives during the guard\'s reads: nothing is published, the stub stays, the binder file is unchanged', () async {
      final before = binderFile().readAsBytesSync();
      final stub = File('$binderPath$sep.Inbox.md.icloud');
      nb.inboxSeamForTest = (s) {
        if (s != 'create-temp-written') return;
        storedReadObserver = (p) {
          if (p.endsWith('.noted-tmp') && !stub.existsSync()) stub.writeAsBytesSync([0]);
        };
      };
      expect(await ending(nb.inboxCreateFile(binderPath)), isA<NotebookException>());
      storedReadObserver = null;
      expect(stub.existsSync(), isTrue, reason: 'the stub is intact');
      expect(inboxFile().existsSync(), isFalse, reason: 'no Inbox.md beside the placeholder');
      expect(binderFile().readAsBytesSync(), before);
    });

    test('R-1: the notebook is disposed at the move-aside seam while the coordinator stays registered: the binder file is never moved aside', () async {
      final s = await seamed('r1a');
      final before = binderFile(s.path).readAsBytesSync();
      final names = Directory(s.path).listSync().map((e) => e.path.split(RegExp(r'[\\/]')).last).toSet();
      var reads = 0;
      s.seams.beforeMoveAside = s.n.dispose;
      s.seams.afterRead = () => reads++;
      expect(await ending(s.n.inboxCreateFile(s.path)), isA<NotebookException>());
      expect(reads, 0, reason: 'the aside file was never read: the binder file was not renamed');
      expect(binderFile(s.path).readAsBytesSync(), before);
      expect(inboxFile(s.path).readAsBytesSync(), inboxNewFileBytes(), reason: 'the published header survives');
      expect(state(s.path).created, isNull, reason: 'no creation record');
      final now = Directory(s.path).listSync().map((e) => e.path.split(RegExp(r'[\\/]')).last).toSet();
      expect(now.difference(names), {'Inbox.md'}, reason: 'no aside or temp file is left beside the binder file');
    });

    test('R-1 remainder: authority lost and the coordinator released after the move-aside: the binder file is kept under its aside name, nothing is deleted, the next open restores it', () async {
      final s = await seamed('r1b');
      final before = binderFile(s.path).readAsBytesSync();
      final names = Directory(s.path).listSync().map((e) => e.path.split(RegExp(r'[\\/]')).last).toSet();
      s.seams.afterRead = () {
        s.n.dispose();
        unregisterCoordinator(real);
      };
      expect(await ending(s.n.inboxCreateFile(s.path)), isA<NotebookException>());
      final aside = Directory(s.path).listSync().whereType<File>().where((f) => !samePath(f.path, binderFile(s.path).path) && _sameList(f.readAsBytesSync(), before)).toList();
      expect(aside, isNotEmpty, reason: 'the original bytes are kept beside the binder file');
      registerCoordinator(real, _PassThrough());
      final fresh = await make(await Directory('${root.path}/data_r1b2').create());
      try {
        await fresh.load();
        await fresh.addBinder(s.path);
        expect(binderFile(s.path).readAsBytesSync(), before, reason: 'the sweep restored the binder file');
        expect(inboxFile(s.path).readAsBytesSync(), inboxNewFileBytes());
        expect(state(s.path).created, isNull);
        final now = Directory(s.path).listSync().map((e) => e.path.split(RegExp(r'[\\/]')).last).toSet();
        expect(now.containsAll(names), isTrue, reason: 'nothing that was there is lost');
      } finally {
        await fresh.flush();
        fresh.dispose();
      }
    });

    test('the binder is removed after the publish and before the state write: the published file stays, the binder file is unchanged', () async {
      final before = binderFile().readAsBytesSync();
      Future<void>? removing;
      nb.inboxSeamForTest = (s) {
        if (s == 'create-published') {
          unregisterCoordinator(real);
          removing = nb.removeBinder(binderPath);
        }
      };
      expect(await ending(nb.inboxCreateFile(binderPath)), isNull, reason: 'a loss of access after the publish says nothing');
      await removing;
      expect(inboxFile().readAsBytesSync(), inboxNewFileBytes(), reason: 'a published file is never removed');
      expect(binderFile().readAsBytesSync(), before);
    });
  });
}

bool _sameList(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Runs every call's body at once, after telling [onCall] its number.
class _Hooked implements StorageCoordinator {
  int calls = 0;
  void Function(int n)? onCall;

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) {
    onCall?.call(++calls);
    return body();
  }
}

/// Runs every call's body at once.
class _PassThrough implements StorageCoordinator {
  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) => body();
}
