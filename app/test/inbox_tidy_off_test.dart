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

import 'support/notebook_folder.dart';
import 'support/real_io.dart';

// Invariant 4: Noted doesn't write `Inbox.md` after making it. The notebook here
// is made as the app makes it, without `tidyInbox`.

String entry(String time, String body) => '## $time · W\n\n$body\n';
String hashOf(String e) => inboxEntryHash(utf8.encode(e));
String inboxText(Iterable<String> entries) => '$inboxHeaderLine\n\n${entries.join('\n')}';

// What no text may say while nothing merges, removes or puts back.
final promise = RegExp(r'merge|\byet\b|put back\b|30 days|\bleaves? Inbox', caseSensitive: false);

void main() {
  late Directory root;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late DateTime clock;
  final sep = Platform.pathSeparator;

  File at(String name) => File('$binderPath$sep$name');
  final a = entry('2025-01-01T00:00:00Z', 'a'), b = entry('2025-01-02T00:00:00Z', 'b');
  final c = entry('2025-01-03T00:00:00Z', 'c'), d = entry('2025-01-04T00:00:00Z', 'd');

  setUp(() async {
    clock = DateTime.now();
    root = await Directory.systemTemp.createTemp('noted_inbox_off');
    service = AiAccessService(dataFolder: await Directory('${root.path}/ai').create());
    nb = Notebook(
      PageStore(await Directory('${root.path}/pages').create()),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}/binders.json'),
      aiAccess: service,
      deviceName: 'A',
      recoveryDirectory: await Directory('${root.path}/recovery').create(),
    )..now = () => clock;
    await nb.load();
    binderPath = (await nb.addBinder((await Directory('${root.path}/Work').create()).path)).path;
  });
  tearDown(() async {
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  // [a] filed into a page and [b] dismissed, both due; [c] open; [d] only in the copies.
  Future<void> due() async {
    at(inboxFileName).writeAsStringSync(inboxText([a, b, c]));
    final target = await nb.createPage(binderPath: binderPath);
    expect(await nb.inboxFileToPage(binderPath, hashOf(a), target), isNull);
    await nb.inboxDismiss(binderPath, hashOf(b));
    await nb.createPage(binderPath: binderPath);
    await nb.flush();
    clock = clock.add(const Duration(days: 31));
  }

  Map<String, String> inboxFiles() => {
    for (final e in Directory(binderPath).listSync().whereType<File>())
      if (e.uri.pathSegments.last.startsWith('Inbox'))
        e.uri.pathSegments.last: '${base64Encode(e.readAsBytesSync())} ${e.lastModifiedSync()}',
  };

  Future<void> ticks() async {
    for (final step in const [Duration(minutes: 2), Duration(hours: 25)]) {
      for (var i = 0; i < 6; i++) {
        await nb.inboxTickForTest();
        clock = clock.add(step);
      }
    }
  }

  test('a due entry and conflict copies: Inbox.md and the copies stay byte for byte', () async {
    await due();
    at('Inbox-conflict-00000001.md').writeAsStringSync(inboxText([c, d]));
    at('Inbox-conflict-00000002.md').writeAsStringSync(inboxText([a, c]));
    at('Inbox-PC.md').writeAsStringSync(inboxText([c, d]));
    final before = inboxFiles();
    expect(before, hasLength(4));
    await ticks();
    expect(inboxFiles(), before);
    final data = await nb.refreshInbox(binderPath);
    expect(data.items.map((i) => i.hash), contains(hashOf(c)));
    expect(data.copyLines, [
      "Inbox-PC.md has 1 entry that isn't in Inbox.md.",
      "Inbox-conflict-00000001.md has 1 entry that isn't in Inbox.md.",
    ], reason: 'the copies are still read');
  });

  test('a set-aside Inbox.md or copy stays, and the page says what the user can do', () async {
    at('Inbox.md.1-a-b.cas-verified').writeAsStringSync(inboxText([a]));
    at('Inbox-conflict-00000001.md.1-a-b.cas-old').writeAsStringSync(inboxText([c]));
    final before = inboxFiles();
    await ticks();
    expect(inboxFiles(), before);
    final data = await nb.refreshInbox(binderPath);
    expect(data.notice, inboxSetAsideText);
    expect(data.notice, isNot(matches(promise)));
    expect(data.canCreate, isFalse);
    await expectLater(
      nb.inboxCreateFile(binderPath),
      throwsA(isA<NotebookException>().having((e) => e.message, 'message', inboxSetAsideText)),
    );
    expect(inboxFiles(), before);
  });

  testWidgets('the page promises no clean-up, merge or put-back', (t) async {
    await t.runAsync(() async {
      await due();
      at('Inbox-PC.md').writeAsStringSync(inboxText([a, d]));
      at('Inbox (2).md').writeAsStringSync(inboxText([d, d]));
      at('Inbox (3).md').writeAsStringSync(inboxText([entry('2025-01-05T00:00:00Z', 'e')]));
      at('Inbox-conflict-00000001.md').writeAsStringSync(inboxText([d, c]));
      at('Inbox-conflict-00000002.md').writeAsStringSync(
        inboxText([entry('2025-01-06T00:00:00Z', 'x' * (inboxFileMaxBytes - 200))]), // too large with Inbox.md
      );
      at('Inbox-conflict-00000003.md').writeAsBytesSync(Uint8List(inboxFileMaxBytes + 1));
      await nb.refreshInbox(binderPath);
      await nb.stewardView(binderPath);
    });
    final lines = nb.inboxData(binderPath)!.copyLines;
    expect(lines, hasLength(6));
    expect(lines, everyElement(isNot(matches(promise))));
    await t.pumpWidget(MaterialApp(home: Scaffold(body: InboxPage(notebook: nb, binderPath: binderPath))));
    await t.pump();
    expect(find.byKey(const ValueKey('inbox-total')), findsOneWidget);
    expect(find.byKey(const ValueKey('inbox-cleanup')), findsNothing);
    expect(find.textContaining(promise), findsNothing);
    await t.pumpWidget(const SizedBox());
    var ended = false;
    unawaited(nb.refreshInbox(binderPath).whenComplete(() => ended = true));
    for (var i = 0; i < 400 && !ended; i++) {
      // no-fixed-wait: a poll, until the read the page started has ended
      await t.runAsync(() => realIoPause(10));
      await t.pump();
    }
    expect(ended, isTrue);
  });

  test('nothing in the app turns it on', () {
    expect(nb.tidyInbox, isFalse);
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (f.path.endsWith('.dart')) expect(f.readAsStringSync(), isNot(contains('tidyInbox:')), reason: f.path);
    }
  });
}
