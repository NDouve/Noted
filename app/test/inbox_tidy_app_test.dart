// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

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

import 'support/notebook_folder.dart';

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

  Future<Notebook> make(String name, {bool recovery = false, List<String> readOnlyRoots = const []}) async {
    final data = await Directory('${root.path}/$name').create();
    final n = Notebook(
      PageStore(await Directory('${data.path}/pages').create()),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: service,
      deviceName: name,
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

  File at(String name) => File('$binderPath$sep$name');
  File main() => at(inboxFileName);
  Set<String> names() => {
    for (final e in Directory(binderPath).listSync())
      if (e.uri.pathSegments.last.startsWith('Inbox')) e.uri.pathSegments.last,
  };

  final a = entry('2026-01-01T00:00:00Z', 'a'), b = entry('2026-01-02T00:00:00Z', 'b'), c = entry('2026-01-03T00:00:00Z', 'c');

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
        "Inbox (2).md may belong to another binder, so it isn't merged.",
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
      expect(await lines(), ["Inbox-conflict-00000001.md may belong to another binder, so it isn't merged."]);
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
      await t.pumpWidget(const SizedBox());
    });
  });
}

String sha256Of(File f) => ContentIdentity.ofBytes(f.readAsBytesSync()).sha256;
