// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

// What the Inbox page shows after a restart equals what it showed before, for
// a seeded run of outside appends, filings and dismissals, and for two
// notebooks that only share files (design 2026-12-17-01-t4-inbox-part1).
void main() {
  late Directory root;
  final sep = Platform.pathSeparator;

  Future<(Notebook, AiAccessService, String, String)> open(String name, {String? existing}) async {
    final data = await Directory('${root.path}/$name-data').create();
    final service = AiAccessService(dataFolder: data);
    final nb = Notebook(
      PageStore(await Directory('${data.path}/pages').create()),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: service,
      deviceName: name,
    );
    await nb.load();
    final folder = existing ?? (await Directory('${root.path}/$name-Work').create()).path;
    final path = (await nb.addBinder(folder)).path;
    final page = existing == null ? await nb.createPage(binderPath: path) : Directory(path).listSync().whereType<File>().map((e) => e.uri.pathSegments.last).firstWhere((n) => n.endsWith('.canvas')).replaceAll('.canvas', '');
    await nb.flush();
    return (nb, service, path, page);
  }

  setUp(() async => root = await Directory.systemTemp.createTemp('noted_inbox_equiv'));
  tearDown(() async => deleteTestFolder(root));

  String entry(String time, String who, String body) => '## $time · $who\n\n$body\n';
  String hashOf(String t) => inboxEntryHash(utf8.encode(t));
  String sha(File f) => ContentIdentity.ofBytes(f.readAsBytesSync()).sha256;

  List<String> summary(InboxPageData d) => [
    for (final i in d.items) '${i.hash}:${i.count}:${i.covered}:${i.boxGone}',
    'filed=${d.filedTotal}',
    'dismissed=${d.dismissedTotal}',
  ];

  test('a seeded run: the page after a restart equals the page before; Inbox.md and the binder file are not touched by the restart', () async {
    final (nb, service, path, page) = await open('a');
    final inbox = File('$path${sep}Inbox.md');
    final rnd = Random(42);
    final texts = [for (var i = 0; i < 4; i++) entry('2026-12-1${i}T09:00:00Z', 'S$i', 'body $i')];
    inbox.writeAsStringSync('$inboxHeaderLine\n\n');
    await nb.refreshInbox(path);
    for (var step = 0; step < 14; step++) {
      final t = texts[rnd.nextInt(texts.length)];
      switch (rnd.nextInt(3)) {
        case 0:
          final cur = inbox.readAsStringSync();
          inbox.writeAsStringSync('$cur${cur.endsWith('\n') ? '\n' : '\n\n'}$t');
        case 1:
          final d = await nb.refreshInbox(path);
          final open = d.items.where((i) => i.hash == hashOf(t));
          if (open.isNotEmpty) await nb.inboxFileToPage(path, hashOf(t), page);
        default:
          final d = await nb.refreshInbox(path);
          final open = d.items.where((i) => i.hash == hashOf(t));
          if (open.isNotEmpty) await nb.inboxDismiss(path, hashOf(t));
      }
    }
    final before = summary(await nb.refreshInbox(path));
    await nb.flush();
    nb.dispose();
    service.dispose();
    final inboxHash = sha(inbox);
    final binderHash = sha(File('$path$sep$binderFileName'));
    final (nb2, service2, path2, _) = await open('a', existing: path);
    final after = summary(await nb2.refreshInbox(path2));
    expect(after, before);
    expect(sha(inbox), inboxHash);
    expect(sha(File('$path$sep$binderFileName')), binderHash, reason: 'opening and reading write nothing');
    nb2.dispose();
    service2.dispose();
  });

  test('two notebooks that share files only: one filing and one dismissal, copied across, give the same open entries on both', () async {
    final (a, sa, pathA, pageA) = await open('a');
    final text = entry('2026-12-15T09:00:00Z', 'X', 'shared');
    final other = entry('2026-12-15T10:00:00Z', 'Y', 'other');
    File('$pathA${sep}Inbox.md').writeAsStringSync('$inboxHeaderLine\n\n$text\n$other');
    await a.refreshInbox(pathA);
    await a.inboxFileToPage(pathA, hashOf(text), pageA);
    await a.flush();
    // The sync client copies the folder to the other device.
    final folderB = await Directory('${root.path}/b-Work').create();
    for (final f in Directory(pathA).listSync().whereType<File>()) {
      f.copySync('${folderB.path}$sep${f.uri.pathSegments.last}');
    }
    final (b, sb, pathB, _) = await open('b', existing: folderB.path);
    final onB = await b.refreshInbox(pathB);
    expect(onB.items.map((i) => i.hash), [hashOf(other)]);
    await b.inboxDismiss(pathB, hashOf(other));
    // And back: the binder file of B replaces A's (a later version of it).
    File('$pathB$sep$binderFileName').copySync('$pathA$sep$binderFileName');
    final onA = await a.refreshInbox(pathA);
    expect(onA.items, isEmpty);
    expect((onA.filedTotal, onA.dismissedTotal), (1, 1));
    expect(summary(onA), summary(await b.refreshInbox(pathB)));
    for (final n in [a, b]) {
      await n.flush();
      n.dispose();
    }
    sa.dispose();
    sb.dispose();
  });

  test('a kill between the page write and the state write, then a restart: the entry is open and filing again makes one box', () async {
    final (nb, service, path, page) = await open('a');
    final text = entry('2026-12-15T09:00:00Z', 'X', 'kill me');
    File('$path${sep}Inbox.md').writeAsStringSync('$inboxHeaderLine\n\n$text');
    await nb.refreshInbox(path);
    nb.inboxSeamForTest = (s) {
      if (s == 'box-written') throw StateError('kill');
    };
    await expectLater(nb.inboxFileToPage(path, hashOf(text), page), throwsStateError);
    nb.dispose();
    service.dispose();
    final (nb2, service2, path2, _) = await open('a', existing: path);
    expect((await nb2.refreshInbox(path2)).items.single.hash, hashOf(text));
    await nb2.inboxFileToPage(path2, hashOf(text), page);
    final boxes = readPage(File('$path$sep$page.canvas').readAsStringSync()).nodes.whereType<BoxRecord>().where((b) => b.toRaw().text.contains(inboxEntryId(hashOf(text))));
    expect(boxes, hasLength(1));
    expect((await nb2.refreshInbox(path2)).items, isEmpty);
    nb2.dispose();
    service2.dispose();
  });
}
