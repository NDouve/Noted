// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/inbox_view.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugMarkDataless, debugUnmarkDataless;
import 'package:noted_mcp/src/inbox_append.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart';

// The copies of `Inbox.md` and its clean-up in the running app (design
// lane-binder-files-inbox). Every folder is a scratch one.

String entry(String time, String body) => '## $time · W\n\n$body\n';
String hashOf(String e) => inboxEntryHash(utf8.encode(e));
String inboxText(Iterable<String> entries) => '$inboxHeaderLine\n\n${entries.join('\n')}';

void main() {
  late Directory root;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late DateTime clock;
  final sep = Platform.pathSeparator;

  // Tidy is off in the app (inbox_tidy_off_test.dart).
  Future<Notebook> make(String name, {bool recovery = false, List<String> readOnlyRoots = const []}) async {
    final data = await Directory('${root.path}/$name').create();
    final n = Notebook(
      PageStore(await Directory('${data.path}/pages').create()),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: service,
      deviceName: name,
      tidyInbox: true,
      readOnlyRoots: readOnlyRoots,
      recoveryDirectory: recovery ? await Directory('${data.path}/recovery').create() : null,
    );
    n.now = () => clock;
    return n;
  }

  setUp(() async {
    clock = DateTime.now();
    root = await Directory.systemTemp.createTemp('noted_inbox_tidy');
    service = AiAccessService(dataFolder: await Directory('${root.path}/ai').create());
    nb = await make('A', recovery: true);
    await nb.load();
    binderPath = (await nb.addBinder((await Directory('${root.path}/Work').create()).path)).path;
    await nb.createPage(binderPath: binderPath);
    await nb.flush();
  });
  tearDown(() async {
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  // Closes the Inbox page and lets the read it started end. That read is in the test's fake
  // zone, so only pumps move it on; one queued behind it says when it has ended.
  Future<void> leave(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    var ended = false;
    unawaited(nb.refreshInbox(binderPath).whenComplete(() => ended = true));
    for (var i = 0; i < 400 && !ended; i++) {
      // no-fixed-wait: a poll, until the read has ended
      await t.runAsync(() => realIoPause(10));
      await t.pump();
    }
    expect(ended, isTrue, reason: 'the page is done with its files');
  }

  File at(String name) => File('$binderPath$sep$name');
  File main() => at(inboxFileName);
  Map<String, int> counts(File f) => InboxFile.parse(f.readAsBytesSync()).counts;
  Set<String> names() => {
    for (final e in Directory(binderPath).listSync())
      if (e.uri.pathSegments.last.startsWith('Inbox')) e.uri.pathSegments.last,
  };

  final a = entry('2025-01-01T00:00:00Z', 'a'), b = entry('2025-01-02T00:00:00Z', 'b'), c = entry('2025-01-03T00:00:00Z', 'c');

  group('the lines about copies', () {
    Future<List<String>> lines() async => (await nb.refreshInbox(binderPath)).copyLines;

    test('T11 each kind of copy has its line, and none is touched by the read', () async {
      main().writeAsStringSync(inboxText([a]));
      at('Inbox-PC.md').writeAsStringSync(inboxText([a, b, c]));
      at('Inbox (1).md').writeAsStringSync(inboxText([a]));
      at('Inbox (2).md').writeAsStringSync(inboxText([c]));
      at('Inbox-conflict-00000001.md').writeAsStringSync(inboxText([b]));
      at('Inbox-conflict-00000002.md').writeAsStringSync(inboxText([a]));
      at('Inbox-conflict-00000003.md').writeAsStringSync(a);
      at('Inbox-conflict-00000004.md').writeAsBytesSync([...utf8.encode(inboxText([a])), 0xFF]);
      at('Inbox-conflict-00000005.md').writeAsStringSync('<!-- noted-inbox 2: x -->\n\n$b');
      at('Inbox-conflict-00000006.md').writeAsStringSync('$inboxHeaderLine\n\nloose\n\n$b');
      at('Inbox-conflict-00000007.md').writeAsBytesSync(Uint8List(inboxFileMaxBytes + 1));
      at('Inbox-Archive.md').writeAsStringSync(inboxText([b]));
      final before = {for (final n in names()) n: sha256Of(at(n))};
      expect(await lines(), [
        'Everything in Inbox (1).md is in Inbox.md or handled. You can delete Inbox (1).md.',
        "Inbox (2).md may belong to another binder, so it isn't merged. If it does, move it to that binder's folder.",
        "Inbox-Archive.md isn't named like a sync copy, so Noted leaves it as it is.",
        "Inbox-PC.md has 2 entries that aren't in Inbox.md yet.",
        "Inbox-conflict-00000001.md has 1 entry that isn't in Inbox.md yet.",
        'Inbox-conflict-00000003.md has no header line, so Noted leaves it as it is.',
        "Inbox-conflict-00000004.md isn't UTF-8, so Noted leaves it as it is.",
        'Inbox-conflict-00000005.md is from a newer Noted. Update Noted.',
        'Inbox-conflict-00000006.md has text outside its entries, so Noted leaves it as it is.',
        'Inbox-conflict-00000007.md is too large to merge (17 MB), so Noted leaves it as it is.',
      ]);
      expect({for (final n in names()) n: sha256Of(at(n))}, before);
    });

    test('T13 a readable copy is listed when Inbox.md is missing or has no header', () async {
      at('Inbox-conflict-00000001.md').writeAsStringSync(inboxText([b, c]));
      const line = "Inbox-conflict-00000001.md has 2 entries that aren't in Inbox.md yet.";
      expect(await lines(), [line]);
      main().writeAsStringSync('my own notes\n');
      final d = await nb.refreshInbox(binderPath);
      expect(d.copyLines, [line]);
      expect(d.headerless, isTrue);
    });

    test('T11 a copy that is not downloaded is asked for, never read, and looked at again', () async {
      main().writeAsStringSync(inboxText([a]));
      final copy = at('Inbox-PC.md')..writeAsStringSync(inboxText([a, b]));
      final read = <String>[];
      storedReadObserver = read.add;
      addTearDown(() => storedReadObserver = null);
      debugMarkDataless(copy.path);
      addTearDown(() => debugUnmarkDataless(copy.path));
      final d = await nb.refreshInbox(binderPath);
      expect(d.copyLines, ['Inbox-PC.md is still downloading']);
      expect(d.retry, isTrue);
      expect(read.where((p) => p.endsWith('Inbox-PC.md')), isEmpty);
      debugUnmarkDataless(copy.path);
      expect(await lines(), ["Inbox-PC.md has 1 entry that isn't in Inbox.md yet."]);
    });

    test('T11 a file of another binder in the folder holds every copy', () async {
      main().writeAsStringSync(inboxText([a]));
      at('Inbox-conflict-00000001.md').writeAsStringSync(inboxText([a, b]));
      final other = Directory('${root.path}/Other')..createSync();
      final otherPath = (await nb.addBinder(other.path)).path;
      File('$otherPath$sep$binderFileName').copySync(at('noted-binder-PC.json').path);
      expect(await lines(), ["Inbox-conflict-00000001.md may belong to another binder, so it isn't merged. If it does, move it to that binder's folder."]);
    });

    test('a changed copy is seen by the tick', () async {
      main().writeAsStringSync(inboxText([a]));
      await nb.inboxTickForTest();
      at('Inbox-PC.md').writeAsStringSync(inboxText([a, b]));
      await nb.inboxTickForTest();
      expect(nb.inboxData(binderPath)!.copyLines, ["Inbox-PC.md has 1 entry that isn't in Inbox.md yet."]);
    });

    test('T12 while Inbox.md is set aside the page says so, offers no Create, and Create refuses', () async {
      at('Inbox.md.1-a-b.cas-verified').writeAsStringSync(inboxText([a]));
      final d = await nb.refreshInbox(binderPath);
      expect(d.notice, inboxPutBackText);
      expect(d.canCreate, isFalse);
      await expectLater(nb.inboxCreateFile(binderPath), throwsA(isA<NotebookException>().having((e) => e.message, 'message', inboxPutBackText)));
      expect(main().existsSync(), isFalse);
    });

    testWidgets('T13 the page shows the lines', (t) async {
      await t.runAsync(() async {
        main().writeAsStringSync(inboxText([a]));
        at('Inbox-PC.md').writeAsStringSync(inboxText([a, b]));
        await nb.refreshInbox(binderPath);
        await nb.stewardView(binderPath);
      });
      await t.pumpWidget(MaterialApp(home: Scaffold(body: InboxPage(notebook: nb, binderPath: binderPath))));
      await t.pump();
      expect(find.text("Inbox-PC.md has 1 entry that isn't in Inbox.md yet."), findsOneWidget);
      await leave(t);
    });

    testWidgets('the lines about files stand apart from each other and from the last card', (t) async {
      late List<String> lines;
      await t.runAsync(() async {
        main().writeAsStringSync(inboxText([a]));
        at('Inbox-PC.md').writeAsStringSync(inboxText([a, b]));
        at('Inbox-LAPTOP.md').writeAsStringSync(inboxText([a, b]));
        lines = (await nb.refreshInbox(binderPath)).copyLines;
        await nb.stewardView(binderPath);
      });
      expect(lines, hasLength(2));
      await t.pumpWidget(MaterialApp(home: Scaffold(body: InboxPage(notebook: nb, binderPath: binderPath))));
      await t.pump();
      expect(find.byKey(const ValueKey('inbox-total')), findsNothing, reason: 'the first line follows the card');
      final first = t.getRect(find.byKey(ValueKey('inbox-copy-${lines[0]}')).hitTestable().first);
      final second = t.getRect(find.byKey(ValueKey('inbox-copy-${lines[1]}')));
      final card = t.getRect(find.ancestor(of: find.text('File to page…'), matching: find.byType(DecoratedBox)).first);
      expect(first.top - card.bottom, greaterThanOrEqualTo(8));
      expect(second.top - first.bottom, 8);
      await leave(t);
    });
  });
  // Ticks until tidy has had every wait it may ask for, moving only the clock.
  Future<void> settle({Notebook? n, int rounds = 6, Duration step = const Duration(minutes: 2)}) async {
    for (var i = 0; i < rounds; i++) {
      await (n ?? nb).inboxTickForTest();
      clock = clock.add(step);
    }
  }

  // Runs [act] once, when tidy reaches [step].
  void atStep(String step, void Function() act, {Notebook? n}) {
    var done = false;
    (n ?? nb).inboxSeamForTest = (s) {
      if (s != step || done) return null;
      done = true;
      act();
    };
    addTearDown(() => (n ?? nb).inboxSeamForTest = null);
  }

  // What an outside tool does: reads the file, adds an entry, saves it whole.
  void outsideAppend(String text) {
    final f = main();
    final cur = f.existsSync() ? f.readAsStringSync() : '$inboxHeaderLine\n';
    f.writeAsStringSync('$cur\n$text');
  }

  Iterable<File> asides() => Directory(binderPath).listSync().whereType<File>().where((f) => f.path.contains('.cas-'));

  group('the merge', () {
    const explicit = 'Inbox-conflict-00000001.md';
    final e = entry('2025-01-05T00:00:00Z', 'e');

    test('T1 T12 an untouched folder: the copy is merged at the second look, main first, and stays; nothing follows', () async {
      main().writeAsStringSync(inboxText([a, b]));
      at(explicit).writeAsStringSync(inboxText([b, c, c]));
      final before = main().readAsBytesSync(), copy = sha256Of(at(explicit)), state = sha256Of(at(binderFileName));
      await nb.inboxTickForTest();
      expect(main().readAsBytesSync(), before, reason: 'not quiet for two minutes yet');
      clock = clock.add(inboxTidyQuiet - const Duration(seconds: 1));
      await nb.inboxTickForTest();
      expect(main().readAsBytesSync(), before);
      clock = clock.add(const Duration(seconds: 1));
      await nb.inboxTickForTest();
      expect(main().readAsBytesSync().sublist(0, before.length), before);
      expect(counts(main()), {hashOf(a): 1, hashOf(b): 1, hashOf(c): 2});
      final after = sha256Of(main());
      await settle();
      expect(sha256Of(main()), after);
      expect(sha256Of(at(explicit)), copy);
      expect(sha256Of(at(binderFileName)), state, reason: 'tidy writes no state');
      expect(names(), {inboxFileName, explicit});
      expect((await nb.refreshInbox(binderPath)).copyLines, isEmpty);
    });

    test('T2 a likely copy is merged with a shared entry, another one and an unlike name never', () async {
      main().writeAsStringSync(inboxText([a]));
      at('Inbox-PC.md').writeAsStringSync(inboxText([a, b]));
      at('Inbox (1).md').writeAsStringSync(inboxText([c]));
      at('Inbox-Archive.md').writeAsStringSync(inboxText([a, e]));
      await settle();
      expect(counts(main()), {hashOf(a): 1, hashOf(b): 1});
      expect(names(), {inboxFileName, 'Inbox-PC.md', 'Inbox (1).md', 'Inbox-Archive.md'});
      expect((await nb.refreshInbox(binderPath)).copyLines, contains('Everything in Inbox-PC.md is in Inbox.md or handled. You can delete Inbox-PC.md.'));
    });

    test('T11 a pull-only folder, a missing, headerless, newer, dataless or oversized Inbox.md: nothing is written', () async {
      at(explicit).writeAsStringSync(inboxText([a, b]));
      Future<void> untouched(String why) async {
        final before = {for (final n in names()) n: sha256Of(at(n))};
        await settle(rounds: 9);
        expect({for (final n in names()) n: sha256Of(at(n))}, before, reason: why);
      }

      await untouched('missing');
      main().writeAsStringSync('mine\n');
      await untouched('headerless');
      main().writeAsStringSync('<!-- noted-inbox 2: x -->\n\n$a\n$b');
      main().setLastModifiedSync(clock.subtract(const Duration(days: 2)));
      await untouched('newer');
      main().writeAsBytesSync(Uint8List(inboxFileMaxBytes + 1));
      await untouched('oversized');
      main().writeAsStringSync(inboxText([a]));
      debugMarkDataless(main().path);
      try {
        await untouched('not downloaded');
      } finally {
        debugUnmarkDataless(main().path);
      }
      final phone = await make('P', readOnlyRoots: [binderPath]);
      await phone.load();
      await phone.addBinder(binderPath);
      final before = sha256Of(main());
      await settle(n: phone);
      expect(sha256Of(main()), before, reason: 'pull-only');
      phone.dispose();
      await settle();
      expect(counts(main()), {hashOf(a): 1, hashOf(b): 1}, reason: 'the same files, once the folder may be written');
    });

    // Every point tidy's publish can be overtaken at.
    const steps = ['tidy-temp-written', 'tidy-before-aside', 'tidy-aside-read', 'tidy-before-publish', 'tidy-published', 'tidy-before-drop', 'tidy-drop-read'];

    for (final step in steps) {
      test('T4 $step: an append is kept', () async {
        main().writeAsStringSync(inboxText([a, b, b]));
        at(explicit).writeAsStringSync(inboxText([b, c]));
        var ran = false;
        atStep(step, () {
          ran = true;
          outsideAppend(e);
        });
        await settle(rounds: 8);
        expect(ran, isTrue);
        final all = counts(main());
        for (final n in names()) {
          for (final x in counts(at(n)).entries) {
            if (x.value > (all[x.key] ?? 0)) all[x.key] = x.value;
          }
        }
        expect(all, {hashOf(a): 1, hashOf(b): 2, hashOf(c): 1, hashOf(e): 1});
        if (InboxFile.parse(main().readAsBytesSync()).hasHeader) expect(counts(main()), all);
      });

      test('T4 $step: an older version that arrives loses nothing Noted took away', () async {
        main().writeAsStringSync(inboxText([a, b]));
        at(explicit).writeAsStringSync(inboxText([c]));
        atStep(step, () => main().writeAsStringSync(inboxText([a])));
        // Before the move aside it is the other writer that drops b, and only the
        // kept text has it.
        final aside = steps.indexOf(step) > steps.indexOf('tidy-before-aside');
        for (var i = 0; i < 4; i++) {
          await settle(rounds: 1);
          final held = {for (final n in names()) ...counts(at(n)).keys};
          if (aside) expect(held, contains(hashOf(b)), reason: 'in a file after every pass');
        }
        await settle(rounds: 45);
        expect(counts(main()), {hashOf(a): 1, hashOf(b): 1, hashOf(c): 1});
      });

      test('T4 $step: a write in place into the set-aside file is kept', () async {
        main().writeAsStringSync(inboxText([a, b]));
        at(explicit).writeAsStringSync(inboxText([c]));
        var wrote = false;
        atStep(step, () {
          for (final f in asides()) {
            f.writeAsStringSync('\n$e', mode: FileMode.append);
            wrote = true;
          }
        });
        await settle(rounds: 8);
        expect(wrote, steps.indexOf(step) > steps.indexOf('tidy-before-aside'));
        expect(counts(main()), {hashOf(a): 1, hashOf(b): 1, hashOf(c): 1, if (wrote) hashOf(e): 1});
      });

      test('T8 $step: another binder in the folder, or a notebook disposed: nothing is lost and nothing more is written', () async {
        main().writeAsStringSync(inboxText([a, b]));
        at(explicit).writeAsStringSync(inboxText([c]));
        final other = Directory('${root.path}/Other')..createSync();
        final otherPath = (await nb.addBinder(other.path)).path;
        final foreign = File('$otherPath$sep$binderFileName').readAsBytesSync();
        atStep(step, () => at(binderFileName).writeAsBytesSync(foreign));
        await settle(rounds: 4);
        final held = <String, int>{};
        for (final f in Directory(binderPath).listSync().whereType<File>()) {
          if (!f.uri.pathSegments.last.startsWith('Inbox')) continue;
          held.addAll(counts(f));
        }
        expect(held.keys, containsAll([hashOf(a), hashOf(b), hashOf(c)]));
        if (steps.indexOf(step) <= steps.indexOf('tidy-before-publish')) {
          expect(counts(main()), {hashOf(a): 1, hashOf(b): 1}, reason: 'not written for a binder that is not ours');
        }
      });
    }

    test('T4 a writer that held the old text saves it after the merge: the copy gives its entry again', () async {
      main().writeAsStringSync(inboxText([a]));
      at(explicit).writeAsStringSync(inboxText([c]));
      await settle();
      expect(counts(main()), {hashOf(a): 1, hashOf(c): 1});
      main().writeAsStringSync(inboxText([a, e]));
      await settle(rounds: 3);
      expect(counts(main()), {hashOf(a): 1, hashOf(e): 1, hashOf(c): 1}, reason: 'from the kept text');
      main().writeAsStringSync(inboxText([a, e]));
      await settle(rounds: 3);
      expect(counts(main()), {hashOf(a): 1, hashOf(e): 1}, reason: 'not again within the hour');
      await settle(rounds: 35);
      expect(counts(main()), {hashOf(a): 1, hashOf(e): 1, hashOf(c): 1});
    });

    test('T12 after a crash: set aside with no Inbox.md goes back; beside a new one it is a copy; a young one is left', () async {
      at('Inbox.md.1-a-b.cas-old').writeAsStringSync(inboxText([a, b]));
      await nb.inboxTickForTest();
      expect(main().existsSync(), isFalse, reason: 'the call that made it may still run');
      clock = clock.add(inboxTidyQuiet);
      await nb.inboxTickForTest();
      expect(counts(main()), {hashOf(a): 1, hashOf(b): 1});
      expect(asides(), isEmpty);
      at('Inbox.md.1-a-c.cas-verified').writeAsStringSync(inboxText([c]));
      at('Inbox-Archive.md.1-a-c.cas-verified').writeAsStringSync(inboxText([e]));
      await settle();
      expect(counts(main()), {hashOf(a): 1, hashOf(b): 1, hashOf(c): 1});
      expect(asides().single.uri.pathSegments.last, 'Inbox-Archive.md.1-a-c.cas-verified', reason: 'never one of ours');
    });

    test('T8 tidy holds one turn of the folder lock: a job queued during it runs after it', () async {
      main().writeAsStringSync(inboxText([a]));
      at(explicit).writeAsStringSync(inboxText([c]));
      final order = <String>[];
      Future<void>? job;
      nb.inboxSeamForTest = (s) {
        if (s == 'tidy-temp-written') {
          job = nb.folderLocks.run(Directory(binderPath), () async => order.add('job ${counts(main()).length}'));
        }
        if (s.startsWith('tidy')) order.add(s);
        return null;
      };
      await settle(rounds: 2);
      await job!.timeout(const Duration(seconds: 10));
      nb.inboxSeamForTest = null;
      expect(order.last, 'job 2');
      expect(order.where((o) => o.startsWith('job')), hasLength(1));
    });

    test('T8 the notebook disposed before the publish: Inbox.md is as it was', () async {
      main().writeAsStringSync(inboxText([a]));
      at(explicit).writeAsStringSync(inboxText([c]));
      final two = await make('B');
      await two.load();
      await two.addBinder(binderPath);
      atStep('tidy-before-publish', two.dispose, n: two);
      final before = main().readAsBytesSync();
      await two.inboxTickForTest();
      clock = clock.add(inboxTidyQuiet);
      await two.inboxTickForTest();
      expect(main().readAsBytesSync(), before);
      expect(counts(at(explicit)), {hashOf(c): 1});
    });

    test('a union over 16 MB: the copy that does not fit waits, the others are merged', () async {
      final big = entry('2025-01-06T00:00:00Z', 'x' * (inboxFileMaxBytes - 2000));
      main().writeAsStringSync(inboxText([big]));
      at(explicit).writeAsStringSync(inboxText([entry('2025-01-07T00:00:00Z', 'y' * 3000)]));
      at('Inbox-conflict-00000002.md').writeAsStringSync(inboxText([c]));
      await settle();
      expect(counts(main()), {hashOf(big): 1, hashOf(c): 1});
      expect((await nb.refreshInbox(binderPath)).copyLines, ["Inbox.md would be too large with $explicit, so $explicit isn't merged. Delete entries you no longer need from Inbox.md to make room."]);
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('T7 a connector filing that lands while tidy runs is there once, and its retry says so', () async {
      main().writeAsStringSync(inboxText([a]));
      at(explicit).writeAsStringSync(inboxText([c]));
      final request = InboxRequest(connectionId: 'c1', binderId: 'b', folderId: 'f', revision: '1', entryId: 'x', label: 'Chat', text: 'filed');
      InboxContents read() => (bytes: main().readAsBytesSync(), version: sha256Of(main()));
      InboxStep next(InboxReceipt? receipt) =>
          nextInboxStep(request, receipt: receipt, others: const [], current: read(), now: DateTime.utc(2026, 2));
      final stale = next(null) as InboxWrite;
      late InboxWrite landed;
      atStep('tidy-temp-written', () {
        landed = next(null) as InboxWrite;
        main().writeAsBytesSync(landed.bytes);
      });
      await settle(rounds: 8);
      final own = inboxEntryHash(landed.receipt.entry);
      expect(counts(main()), {hashOf(a): 1, own: 1, hashOf(c): 1});
      // No answer came for that write: the retry finds the entry.
      expect((next(landed.receipt) as InboxDone).outcome, InboxOutcome.alreadyFiled);
      // A write decided before tidy is refused by its version and decided again.
      expect(stale.receipt.version, isNot(read().version));
      expect((next(stale.ifRefused) as InboxWrite).bytes.sublist(0, main().lengthSync()), main().readAsBytesSync());
    });

    test('T9 Dismiss queued behind tidy reads the file tidy left', () async {
      main().writeAsStringSync(inboxText([a]));
      at(explicit).writeAsStringSync(inboxText([a, a]));
      await nb.inboxTickForTest();
      clock = clock.add(inboxTidyQuiet);
      Future<void>? dismissed;
      nb.inboxSeamForTest = (s) {
        if (s == 'tidy-temp-written') dismissed = nb.inboxDismiss(binderPath, hashOf(a));
        return null;
      };
      await nb.inboxTickForTest();
      await dismissed!;
      nb.inboxSeamForTest = null;
      expect(counts(main()), {hashOf(a): 2});
      expect(Binder.parse(at(binderFileName).readAsStringSync()).inboxState.entries[hashOf(a)]!.dismissedN, 2);
    });
  });
  group('the removal of a merged copy', () {
    const explicit = 'Inbox-conflict-00000001.md';
    const steps = ['tidy-copy-before-aside', 'tidy-copy-read', 'tidy-copy-before-delete', 'tidy-copy-before-drop', 'tidy-copy-drop-read'];

    // Inbox.md holds what the copy has, as of a day ago.
    void merged() {
      main().writeAsStringSync(inboxText([a, c]));
      main().setLastModifiedSync(clock.subtract(const Duration(hours: 24)));
      at(explicit).writeAsStringSync(inboxText([a, c]));
    }

    test('T12 an untouched folder: merged, and gone a day later; a likely one stays', () async {
      main().writeAsStringSync(inboxText([a]));
      at(explicit).writeAsStringSync(inboxText([c]));
      at('Inbox-PC.md').writeAsStringSync(inboxText([a, b]));
      await settle();
      expect(counts(main()), {hashOf(a): 1, hashOf(b): 1, hashOf(c): 1});
      final modified = main().lastModifiedSync();
      clock = modified.add(inboxTidyCopyAge - const Duration(seconds: 1));
      await nb.inboxTickForTest();
      expect(names(), {inboxFileName, explicit, 'Inbox-PC.md'}, reason: 'a second short of a day');
      clock = clock.add(const Duration(seconds: 1));
      await nb.inboxTickForTest();
      expect(names(), {inboxFileName, 'Inbox-PC.md'});
      expect(asides(), isEmpty);
      await settle(step: const Duration(days: 1));
      expect(names(), {inboxFileName, 'Inbox-PC.md'});
      expect(counts(main()), {hashOf(a): 1, hashOf(b): 1, hashOf(c): 1});
    });

    test('a file that kept an old modified time: the same bytes are seen for ten minutes first', () async {
      merged();
      await nb.inboxTickForTest();
      clock = clock.add(inboxTidyQuiet);
      await nb.inboxTickForTest();
      clock = clock.add(inboxTidyReread - const Duration(seconds: 1));
      await nb.inboxTickForTest();
      expect(names(), {inboxFileName, explicit});
      clock = clock.add(const Duration(seconds: 1));
      await nb.inboxTickForTest();
      expect(names(), {inboxFileName});
    });

    test('a modified time in the future removes nothing', () async {
      merged();
      main().setLastModifiedSync(clock.add(const Duration(days: 9)));
      await settle(step: const Duration(hours: 5), rounds: 12);
      expect(names(), {inboxFileName, explicit});
    });

    test('T5 a copy Noted would not merge is never removed', () async {
      merged();
      at('Inbox-conflict-00000002.md').writeAsStringSync(a);
      at('Inbox-conflict-00000003.md').writeAsStringSync('$inboxHeaderLine\n\nloose\n\n$a');
      at('Inbox-conflict-00000004.md').writeAsStringSync('<!-- noted-inbox 2: x -->\n\n$a');
      at('Inbox-conflict-00000005.md').writeAsBytesSync([...utf8.encode(inboxText([a])), 0xFF]);
      final held = names()..remove(explicit);
      await settle(rounds: 12);
      expect(names(), held);
    });

    for (final step in steps) {
      test('T5 $step: Inbox.md loses the entry: the copy is put back', () async {
        merged();
        var ran = false;
        atStep(step, () {
          ran = true;
          main().writeAsStringSync(inboxText([a]));
        });
        await settle(rounds: 45);
        expect(ran, isTrue);
        expect(counts(main()), {hashOf(a): 1, hashOf(c): 1});
      });

      test('T5 $step: another binder in the folder: the copy is put back', () async {
        merged();
        final other = Directory('${root.path}/Other')..createSync();
        final otherPath = (await nb.addBinder(other.path)).path;
        final foreign = File('$otherPath$sep$binderFileName').readAsBytesSync();
        var ran = false;
        atStep(step, () {
          ran = true;
          at(binderFileName).writeAsBytesSync(foreign);
        });
        await settle(rounds: 12);
        expect(ran, isTrue);
        expect(counts(at(explicit)), {hashOf(a): 1, hashOf(c): 1});
      });
    }

    test('T12 a crash while the copy was set aside: it goes back, and is removed later', () async {
      main().writeAsStringSync(inboxText([a, c]));
      main().setLastModifiedSync(clock.subtract(const Duration(hours: 24)));
      at('$explicit.1-a-b.cas-old').writeAsStringSync(inboxText([c]));
      await settle(rounds: 3);
      expect(names(), {inboxFileName, explicit});
      await settle(rounds: 12);
      expect(names(), {inboxFileName});
    });
  });
  group('handled entries', () {
    const explicit = 'Inbox-conflict-00000001.md';
    late String target, elsewhere;
    File pageFile(String id) => at('$id.canvas');
    NotedPage pageNow(String id) => readPage(pageFile(id).readAsStringSync());
    NotedPage withoutBox() {
      var p = pageNow(target);
      for (final n in p.nodes.whereType<BoxRecord>().toList()) {
        p = p.removeNode(n.id);
      }
      return p;
    }

    // [a] filed into the target page and [b] dismissed, the page closed; [c] new.
    setUp(() async {
      main().writeAsStringSync(inboxText([a, b, c]));
      target = await nb.createPage(binderPath: binderPath);
      expect(await nb.inboxFileToPage(binderPath, hashOf(a), target), isNull);
      await nb.inboxDismiss(binderPath, hashOf(b));
      elsewhere = await nb.createPage(binderPath: binderPath);
      await nb.flush();
      expect(nb.currentId, elsewhere);
    });

    void later([int days = 31]) => clock = clock.add(Duration(days: days));
    final all = {hashOf(a): 1, hashOf(b): 1, hashOf(c): 1};
    final filedKept = {hashOf(a): 1, hashOf(c): 1};

    test('T12 filed and dismissed entries leave after 30 days, the open one stays, and the records are kept', () async {
      final state = sha256Of(at(binderFileName));
      await settle();
      later(29);
      await settle();
      expect(counts(main()), all, reason: '29 days');
      later(2);
      await settle();
      expect(counts(main()), {hashOf(c): 1});
      expect(main().readAsStringSync(), inboxText([c]));
      expect(sha256Of(at(binderFileName)), state);
      expect(names(), {inboxFileName});
      final d = await nb.refreshInbox(binderPath);
      expect(d.items.map((i) => i.hash), [hashOf(c)]);
    });

    test('T6 a copy that still has the removed entries never brings them back, and goes', () async {
      later();
      await settle();
      at(explicit).writeAsStringSync(inboxText([a, b, c]));
      at('Inbox-PC.md').writeAsStringSync(inboxText([a, b, c]));
      for (var i = 0; i < 4; i++) {
        await settle(rounds: 1);
        expect(counts(main()), {hashOf(c): 1}, reason: 'not even for one pass');
      }
      expect((await nb.refreshInbox(binderPath)).copyLines, ['Everything in Inbox-PC.md is in Inbox.md or handled. You can delete Inbox-PC.md.']);
      later(2);
      await settle(rounds: 12);
      expect(names(), {inboxFileName, 'Inbox-PC.md'});
      expect(counts(main()), {hashOf(c): 1});
    });

    test('T5 a removed entry whose box is gone comes back from a copy, and no line says the copy can go before', () async {
      later();
      await settle();
      expect(counts(main()), {hashOf(c): 1});
      pageFile(target).writeAsStringSync(writePage(withoutBox()));
      at('Inbox-PC.md').writeAsStringSync(inboxText([a, b, c]));
      expect((await nb.refreshInbox(binderPath)).copyLines, ["Inbox-PC.md has 1 entry that isn't in Inbox.md yet."]);
      await settle();
      expect(counts(main()), filedKept);
    });

    test('T5 a handled entry of a copy whose page is open: not added, the copy stays, and it is not called done', () async {
      later();
      await settle();
      await nb.open(target);
      at(explicit).writeAsStringSync(inboxText([a, c]));
      at('Inbox-PC.md').writeAsStringSync(inboxText([a, c]));
      later(2);
      await settle(rounds: 12);
      expect(counts(main()), {hashOf(c): 1});
      expect(names(), {inboxFileName, explicit, 'Inbox-PC.md'});
      expect((await nb.refreshInbox(binderPath)).copyLines, isEmpty);
    });

    test('T5 the box deleted: open and unsaved, then held in recovery, then landed: the entry stays all along', () async {
      await nb.open(target);
      later();
      await settle();
      expect(counts(main()), filedKept, reason: 'the page is open');
      await nb.open(elsewhere);
      await nb.flush();
      final store = nb.recoveryStoreForTest!;
      final edited = withoutBox();
      await store.write(folder: binderPath, page: edited, baseText: pageFile(target).readAsStringSync(), time: clock);
      await settle();
      clock = clock.add(inboxTidyIdle);
      await settle();
      expect(pageNow(target).nodes.whereType<BoxRecord>(), isNotEmpty, reason: 'only recovery has the deletion');
      expect(counts(main()), filedKept, reason: 'held in recovery');
      pageFile(target).writeAsStringSync(writePage(edited));
      for (final f in store.directory.listSync()) {
        f.deleteSync(recursive: true);
      }
      await settle(rounds: 40);
      expect(counts(main()), filedKept, reason: 'the box is gone');
    });

    test('T5 a recovery file the index has not listed holds the entry too', () async {
      later();
      final f = File('${nb.recoveryStoreForTest!.directory.path}$sep$target-x.entry.old')..writeAsStringSync('?');
      await settle();
      expect(counts(main()), filedKept);
      f.deleteSync();
      clock = clock.add(inboxTidyIdle);
      await settle();
      expect(counts(main()), {hashOf(c): 1});
    });

    for (final step in ['tidy-before-publish', 'tidy-drop-read']) {
      void Function() change(String what) => switch (what) {
        'the page reverted' => () => pageFile(target).writeAsStringSync(writePage(withoutBox())),
        'the deletion now in recovery' => () => File('${nb.recoveryStoreForTest!.directory.path}$sep$target-x.entry').writeAsStringSync('?'),
        _ => () {
          final b = Binder.parse(at(binderFileName).readAsStringSync());
          at(binderFileName).writeAsStringSync(Binder.tryRead(b.fields.set(inboxStateKey, RawJson.trusted('{"format":1,"entries":{}}')))!.write());
        },
      };
      for (final what in ['the page reverted', 'the deletion now in recovery', 'the records gone']) {
        test('T5 $step: $what: the entry is still in Inbox.md or a copy of it', () async {
          later();
          await nb.inboxTickForTest();
          clock = clock.add(inboxTidyQuiet);
          var ran = false;
          atStep(step, () {
            ran = true;
            change(what)();
          });
          await nb.inboxTickForTest();
          expect(ran, isTrue);
          final held = {for (final n in names()) ...counts(at(n)).keys};
          expect(held, contains(hashOf(a)));
          if (step == 'tidy-before-publish') expect(counts(main()), all);
        });
      }
    }

    test('T4 while the entries leave: an append is kept, and V0 is not put back over it', () async {
      later();
      final e = entry('2025-01-05T00:00:00Z', 'e');
      atStep('tidy-published', () => outsideAppend(e));
      await settle();
      expect(counts(main()), {hashOf(c): 1, hashOf(e): 1});
      // What was published isn't what is there now, so the old text stays as a copy
      // until that is a day old.
      expect(names(), hasLength(2));
      clock = clock.add(inboxTidyCopyAge);
      await settle();
      expect(names(), {inboxFileName}, reason: 'the old text is accounted for, so it goes');
      expect(counts(main()), {hashOf(c): 1, hashOf(e): 1});
    });

    test('T5 repeated entries, one handled twice and one handled later than its heading stay', () async {
      main().writeAsStringSync(inboxText([a, a, b, b, c]));
      later();
      await settle();
      expect(counts(main()), {hashOf(a): 2, hashOf(b): 2, hashOf(c): 1});
    });

    test('T10 a filed box that is encrypted, or a page not downloaded, keeps the entry', () async {
      later();
      final page = pageFile(target).readAsStringSync();
      final box = pageNow(target).nodes.whereType<BoxRecord>().single;
      pageFile(target).writeAsStringSync(page.replaceFirst('"type":"noted.note"', '"type":"noted.encrypted"'));
      expect(pageNow(target).node(box.id), isNotNull);
      await settle();
      expect(counts(main()), filedKept, reason: 'encrypted');
      pageFile(target).writeAsStringSync(page);
      debugMarkDataless(pageFile(target).path);
      try {
        await settle(rounds: 40);
        expect(counts(main()), filedKept, reason: 'not downloaded');
      } finally {
        debugUnmarkDataless(pageFile(target).path);
      }
      await settle(rounds: 40);
      expect(counts(main()), {hashOf(c): 1});
    });

    test('T5 a box edited within 30 days keeps its entry', () async {
      final p = pageNow(target);
      final n = p.nodes.whereType<BoxRecord>().single;
      later();
      final text = pageFile(target).readAsStringSync();
      pageFile(target).writeAsStringSync(text.replaceFirst('"at":${n.editedAt}', '"at":${clock.subtract(const Duration(days: 3)).millisecondsSinceEpoch}'));
      expect(pageNow(target).nodes.whereType<BoxRecord>().single.editedAt, isNot(n.editedAt));
      await settle();
      expect(counts(main()), filedKept);
    });

    test('at most 20 entries leave in one pass; the rest follow', () async {
      final many = [for (var i = 0; i < 25; i++) entry('2025-02-01T00:00:${i.toString().padLeft(2, '0')}Z', 'm$i')];
      main().writeAsStringSync(inboxText([...many, c]));
      final entries = {
        for (final m in many) hashOf(m): {'dismissedN': 1, 'dismissedAt': clock.toUtc().toIso8601String()},
      };
      final b = Binder.parse(at(binderFileName).readAsStringSync());
      at(binderFileName).writeAsStringSync(
        Binder.tryRead(b.fields.set(inboxStateKey, RawJson.trusted(jsonEncode({'format': 1, 'entries': entries}))))!.write(),
      );
      later();
      await settle(rounds: 2);
      expect(counts(main()), hasLength(6));
      await settle(rounds: 3);
      expect(counts(main()), {hashOf(c): 1});
    });

    test('T9 Dismiss before tidy and File behind it: both read the file afresh', () async {
      later();
      await nb.inboxTickForTest();
      clock = clock.add(inboxTidyQuiet);
      Future<String?>? filed;
      nb.inboxSeamForTest = (s) {
        if (s == 'tidy-temp-written') filed = nb.inboxFileToPage(binderPath, hashOf(c), elsewhere);
        return null;
      };
      await nb.inboxTickForTest();
      expect(await filed!, isNull);
      nb.inboxSeamForTest = null;
      expect(counts(main()), {hashOf(c): 1});
      expect((await nb.refreshInbox(binderPath)).items, isEmpty);
    });

    testWidgets('T13 the page says where handled entries go, and that repeated ones stay (T5)', (t) async {
      await t.runAsync(() async {
        await nb.refreshInbox(binderPath);
        await nb.stewardView(binderPath);
      });
      await t.pumpWidget(MaterialApp(home: Scaffold(body: InboxPage(notebook: nb, binderPath: binderPath))));
      await t.pump();
      expect(t.widget<Text>(find.byKey(const ValueKey('inbox-cleanup'))).data, 'Handled entries leave Inbox.md after 30 days. An entry that is in the file more than once stays.');
      await leave(t);
    });
  });

  // A binder's folder gets another name (0280): what tidy remembers is by folder.
  group('the folder gets another name', () {
    final e = entry('2025-01-05T00:00:00Z', 'e');

    // The folder is renamed on disk and followed; a new binder then takes the old path.
    test('text kept from a publish reaches neither a folder made again nor a binder made where it was', () async {
      main().writeAsStringSync(inboxText([a, b]));
      at('Inbox-conflict-00000001.md').writeAsStringSync(inboxText([a, b, e]));
      await settle(rounds: 2);
      expect(counts(main()).keys, contains(hashOf(e)), reason: 'published, and its text kept for ten minutes');
      final old = binderPath;
      Directory(old).renameSync('${root.path}${sep}Moved');
      await nb.checkFolders();
      expect(nb.binders.single.path, '${root.path}${sep}Moved');
      await settle(rounds: 1, step: Duration.zero);
      expect(Directory(old).existsSync(), isFalse, reason: 'nothing makes the old folder again');
      final other = (await nb.addBinder((Directory(old)..createSync()).path)).path;
      final mine = inboxText([c]);
      File('$other$sep$inboxFileName').writeAsStringSync(mine);
      await settle(rounds: 4, step: const Duration(minutes: 1));
      expect(File('$other$sep$inboxFileName').readAsStringSync(), mine, reason: "the other binder's inbox is its own");
      binderPath = '${root.path}${sep}Moved';
      expect(counts(main()).keys, containsAll([hashOf(a), hashOf(b), hashOf(e)]));
    });

    test('a pass that is running when the folder is renamed writes nothing at the old path; the next one merges in the new folder', () async {
      main().writeAsStringSync(inboxText([a, b]));
      at('Inbox-conflict-00000001.md').writeAsStringSync(inboxText([a, b, e]));
      final old = binderPath;
      var renamed = false;
      Future<void>? followed;
      atStep('tidy-temp-written', () {
        Directory(old).renameSync('${root.path}${sep}Moved');
        renamed = true;
        followed = nb.checkFolders(); // while the pass still holds the folder's turn
      });
      await settle(rounds: 3);
      expect(renamed, isTrue);
      await followed;
      await nb.checkFolders();
      expect(Directory(old).existsSync(), isFalse);
      expect(nb.binders.single.path, '${root.path}${sep}Moved');
      binderPath = '${root.path}${sep}Moved';
      await settle(rounds: 6);
      expect(counts(main()).keys, containsAll([hashOf(a), hashOf(b), hashOf(e)]));
      expect(Directory(old).existsSync(), isFalse);
    });
  });
  group('the text kept after a publish', () {
    const explicit = 'Inbox-conflict-00000001.md';
    final e = entry('2025-01-05T00:00:00Z', 'e'), f = entry('2025-01-06T00:00:00Z', 'f');
    void savedOver(String text) => main().writeAsStringSync(inboxText([text]));

    // [c] is merged into an Inbox.md that alone holds [a].
    Future<void> published() async {
      main().writeAsStringSync(inboxText([a]));
      at(explicit).writeAsStringSync(inboxText([c]));
      await nb.inboxTickForTest();
      clock = clock.add(inboxTidyQuiet);
      await nb.inboxTickForTest();
      expect(counts(main()), {hashOf(a): 1, hashOf(c): 1});
      expect(names(), {inboxFileName, explicit});
    }

    Future<void> quietLook() async {
      await nb.inboxTickForTest();
      clock = clock.add(inboxTidyQuiet);
      await nb.inboxTickForTest();
    }

    test('a tool that saw no file saves over the publish: what only Inbox.md had comes back', () async {
      await published();
      savedOver(e);
      await quietLook();
      expect(counts(main()), {hashOf(e): 1, hashOf(a): 1, hashOf(c): 1});
      expect(names(), {inboxFileName, explicit}, reason: 'no new file');
    });

    for (final own in [true, false]) {
      test('it goes with the folder that ${own ? "takes the binder's title" : 'another device renamed'}', () async {
        await published();
        final to = '${root.path}${sep}Named';
        if (own) {
          await nb.updateBinder(binderPath, title: 'Named');
          await nb.renameBinderFolderToTitle(binderPath);
        } else {
          Directory(binderPath).renameSync(to);
          await nb.checkFolders();
        }
        expect(nb.binders.single.path, binderPath = to);
        savedOver(e);
        await quietLook();
        expect(counts(main()), {hashOf(e): 1, hashOf(a): 1, hashOf(c): 1});
      });
    }

    test('a save in the last second of the ten minutes counts, one after them does not', () async {
      await published();
      clock = clock.add(inboxTidyKeep - const Duration(seconds: 1));
      savedOver(e);
      await quietLook();
      expect(counts(main()), {hashOf(e): 1, hashOf(a): 1, hashOf(c): 1});
      clock = clock.add(inboxTidyKeep + inboxTidyRemerge);
      await nb.inboxTickForTest();
      savedOver(f);
      await settle(rounds: 3);
      expect(counts(main()).containsKey(hashOf(a)), isFalse, reason: 'the known limit');
    });

    test('once an hour: another writer that drops the entries again is not answered in turns', () async {
      await published();
      savedOver(e);
      await quietLook();
      final back = main().readAsBytesSync();
      for (var i = 0; i < 4; i++) {
        savedOver(e);
        final theirs = main().readAsBytesSync();
        await quietLook();
        expect(main().readAsBytesSync(), theirs);
      }
      expect(back, isNot(main().readAsBytesSync()));
    });

    test('an entry handled in the meantime is not open again, and one handled long ago is not put back', () async {
      await published();
      await nb.inboxDismiss(binderPath, hashOf(c));
      savedOver(e);
      await quietLook();
      expect(counts(main()), {hashOf(e): 1, hashOf(a): 1, hashOf(c): 1});
      expect((await nb.refreshInbox(binderPath)).items.map((i) => i.hash).toSet(), {hashOf(a), hashOf(e)});
    });

    test('an entry whose old record arrives in the meantime is not put back', () async {
      await published();
      final b = Binder.parse(at(binderFileName).readAsStringSync());
      final old = clock.subtract(const Duration(days: 40)).toUtc().toIso8601String();
      final state = jsonEncode({
        'format': 1,
        'entries': {
          hashOf(a): {'dismissedN': 1, 'dismissedAt': old},
        },
      });
      at(binderFileName).writeAsStringSync(Binder.tryRead(b.fields.set(inboxStateKey, RawJson.trusted(state)))!.write());
      savedOver(e);
      await quietLook();
      expect(counts(main()), {hashOf(e): 1, hashOf(c): 1});
    });

    test('an adopted Inbox.md with no header is covered too', () async {
      main().writeAsStringSync(a);
      await nb.inboxAdopt(binderPath);
      at(explicit).writeAsStringSync(inboxText([c]));
      await quietLook();
      InboxFile now() => InboxFile.parse(main().readAsBytesSync(), adopted: true);
      expect(now().counts, {hashOf(a): 1, hashOf(c): 1});
      main().writeAsStringSync(e);
      await quietLook();
      expect(now().counts, {hashOf(e): 1, hashOf(a): 1, hashOf(c): 1});
    });

    test('nothing is written while Inbox.md holds everything', () async {
      await published();
      final stamp = fileStamp(main().path).toString(), modified = main().lastModifiedSync();
      await settle(rounds: 12);
      expect(fileStamp(main().path).toString(), stamp);
      expect(main().lastModifiedSync(), modified);
    });
  });

  group('folders and files tidy waits for', () {
    const explicit = 'Inbox-conflict-00000001.md';

    test('a copy beside an Inbox.md of a newer Noted is not called too large', () async {
      main().writeAsStringSync('<!-- noted-inbox 2: x -->\n\n$a');
      at(explicit).writeAsStringSync(inboxText([b]));
      expect((await nb.refreshInbox(binderPath)).copyLines, ["$explicit has 1 entry that isn't in Inbox.md yet."]);
    });

    // How many failed passes [n] logs over more than an hour.
    Future<int> failures(Notebook n) async {
      final said = <String?>[];
      final print = debugPrint;
      debugPrint = (m, {wrapWidth}) => said.add(m);
      try {
        await settle(n: n, rounds: 12, step: const Duration(minutes: 6));
      } finally {
        debugPrint = print;
      }
      return said.where((m) => m!.contains('not tidied')).length;
    }

    test('a held folder with a copy is skipped once it is seen held, and looked at when it is ours again', () async {
      main().writeAsStringSync(inboxText([a]));
      at(explicit).writeAsStringSync(inboxText([b]));
      final own = at(binderFileName).readAsBytesSync();
      final other = Directory('${root.path}/Other')..createSync();
      final otherPath = (await nb.addBinder(other.path)).path;
      at(binderFileName).writeAsBytesSync(File('$otherPath$sep$binderFileName').readAsBytesSync());
      expect(await failures(nb), lessThanOrEqualTo(1), reason: 'only the pass that finds it out');
      expect(await failures(nb), 0);
      at(binderFileName).writeAsBytesSync(own);
      await nb.refreshInbox(binderPath);
      await nb.filesChanged([at(binderFileName).path]);
      await settle(rounds: 3);
      expect(counts(main()), {hashOf(a): 1, hashOf(b): 1});
    });

    test('a pull-only folder with a copy is skipped: no failure, no retries', () async {
      main().writeAsStringSync(inboxText([a]));
      at(explicit).writeAsStringSync(inboxText([b]));
      final phone = await make('P', readOnlyRoots: [binderPath]);
      await phone.load();
      await phone.addBinder(binderPath);
      expect(await failures(phone), 0);
      phone.dispose();
    });

    test('T11 no file stamps: size and modified time stand in, and the copy is merged and removed', () async {
      noFileStampsForTest = true;
      addTearDown(() => noFileStampsForTest = false);
      main().writeAsStringSync(inboxText([a]));
      at(explicit).writeAsStringSync(inboxText([b]));
      await nb.inboxTickForTest();
      clock = clock.add(inboxTidyQuiet - const Duration(seconds: 1));
      outsideAppend(c);
      await nb.inboxTickForTest();
      clock = clock.add(const Duration(seconds: 1));
      await nb.inboxTickForTest();
      expect(counts(main()), {hashOf(a): 1, hashOf(c): 1}, reason: 'the append started the two minutes again');
      await settle(rounds: 3);
      expect(counts(main()), {hashOf(a): 1, hashOf(b): 1, hashOf(c): 1});
      clock = clock.add(const Duration(days: 2));
      await settle(rounds: 12);
      expect(names(), {inboxFileName});
    });

    for (final locked in [inboxFileName, explicit]) {
      test('T11 $locked locked by another program: nothing is written, and it is merged once it can be read', () async {
        main().writeAsStringSync(inboxText([a]));
        at(explicit).writeAsStringSync(inboxText([b]));
        final before = main().readAsBytesSync();
        var refused = 0;
        await IOOverrides.runZoned(
          () => settle(rounds: 4),
          createFile: (path) {
            final file = Zone.root.run(() => File(path));
            return path.endsWith('$sep$locked') ? _Locked(file, () => refused++) : file;
          },
        );
        expect(refused, greaterThan(0));
        expect(main().readAsBytesSync(), before);
        expect(names(), {inboxFileName, explicit});
        await settle();
        expect(counts(main()), {hashOf(a): 1, hashOf(b): 1});
      });
    }
  });
}

// A file that is there and can't be read now.
class _Locked implements File {
  _Locked(this.file, this.refused);
  final File file;
  final void Function() refused;

  Never _no() {
    refused();
    throw FileSystemException('locked', file.path, const OSError('used by another process', 32));
  }

  @override
  String get path => file.path;
  @override
  Uri get uri => file.uri;
  @override
  File get absolute => this;
  @override
  String resolveSymbolicLinksSync() => file.resolveSymbolicLinksSync();
  @override
  bool existsSync() => file.existsSync();
  @override
  Future<bool> exists() => file.exists();
  @override
  int lengthSync() => file.lengthSync();
  @override
  Future<int> length() => file.length();
  @override
  FileStat statSync() => file.statSync();
  @override
  Future<FileStat> stat() => file.stat();
  @override
  Uint8List readAsBytesSync() => _no();
  @override
  Future<Uint8List> readAsBytes() async => _no();
  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async => _no();
  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) => _no();
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

String sha256Of(File f) => ContentIdentity.ofBytes(f.readAsBytesSync()).sha256;
