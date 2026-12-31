// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

// Two devices with a folder each and a cloud between them that delivers every
// file on its own, late and in any order, and keeps both versions of a file
// changed on two sides (design lane-binder-files-inbox, T6). Nothing is shared
// between the devices but what the cloud delivers.

final String _sep = Platform.pathSeparator;

class _Cloud {
  final Map<String, List<int>> files = {};
  int copies = 0;
}

// One device's folder and what the cloud client last agreed on for each file.
class _Device {
  _Device(this.name, this.folder, this.cloud);
  final String name;
  final String folder;
  final _Cloud cloud;
  final Map<String, List<int>> base = {};
  late Notebook nb;

  File file(String n) => File('$folder$_sep$n');
  Set<String> get local => {
    for (final f in Directory(folder).listSync().whereType<File>())
      if (!f.path.contains('.cas-') && !f.path.endsWith('.noted-tmp')) f.uri.pathSegments.last,
  };

  // Brings one file up to date, either way. True: something moved.
  bool sync(String n, String Function(String host, int k) copyName) {
    final mine = file(n).existsSync() ? file(n).readAsBytesSync() : null;
    final theirs = cloud.files[n], was = base[n];
    bool same(List<int>? x, List<int>? y) => x == null || y == null ? x == null && y == null : listEquals(x, y);
    void agree(List<int>? b) => b == null ? base.remove(n) : base[n] = b;
    if (same(mine, theirs)) {
      agree(mine);
      return false;
    }
    if (same(mine, was) || mine == null) {
      // Only the cloud's changed, or a delete here lost to a change there.
      if (mine == null && same(theirs, was)) {
        cloud.files.remove(n);
        agree(null);
      } else {
        theirs == null ? file(n).deleteSync() : file(n).writeAsBytesSync(theirs);
        agree(theirs);
      }
      return true;
    }
    if (same(theirs, was) || theirs == null) {
      cloud.files[n] = mine;
      agree(mine);
      return true;
    }
    // Both changed: the cloud's stays at the name, this device's becomes a copy.
    final copy = copyName(name, ++cloud.copies);
    file(copy).writeAsBytesSync(mine);
    cloud.files[copy] = mine;
    base[copy] = mine;
    file(n).writeAsBytesSync(theirs);
    agree(theirs);
    return true;
  }
}

String _entry(int i, String body) => '## 2025-01-01T00:${(i ~/ 60).toString().padLeft(2, '0')}:${(i % 60).toString().padLeft(2, '0')}Z · W\n\n$body\n';
String _hash(String e) => inboxEntryHash(utf8.encode(e));

void main() {
  late Directory root;
  late AiAccessService service;
  late DateTime clock;
  var opened = 0;

  Future<Notebook> open(_Device d) async {
    final data = await Directory('${root.path}/data-${opened++}').create();
    final n = Notebook(
      PageStore(await Directory('${data.path}/pages').create()),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: service,
      deviceName: d.name,
      tidyInbox: true,
    )..now = () => clock;
    await n.load();
    await n.addBinder(d.folder);
    await n.flush();
    return n;
  }

  setUp(() async {
    clock = DateTime.now();
    opened = 0;
    root = await Directory.systemTemp.createTemp('noted_inbox_replicas');
    service = AiAccessService(dataFolder: await Directory('${root.path}/ai').create());
  });
  tearDown(() async {
    service.dispose();
    await deleteTestFolder(root);
  });

  Future<void> run(int seed) async {
    final rnd = Random(seed);
    final cloud = _Cloud();
    final a = _Device('A', (await Directory('${root.path}/A').create()).path, cloud);
    final b = _Device('B', (await Directory('${root.path}/B').create()).path, cloud);
    a.nb = await open(a);
    String copyName(String host, int k) => switch (rnd.nextInt(3)) {
      0 => 'Inbox-DESKTOP-$host-$k.md',
      1 => 'Inbox (conflicted copy 2026-02-01 ${k.toString().padLeft(6, '0')}).md',
      _ => 'Inbox_conflict-20260201-${k.toString().padLeft(6, '0')}.md',
    };
    // The first entry is on both from the start, so a copy shares it.
    final made = <String, int>{};
    var next = 0;
    String fresh() {
      final e = _entry(next, 'entry $next');
      next++;
      made[_hash(e)] = 1;
      return e;
    }

    a.file(inboxFileName).writeAsStringSync('$inboxHeaderLine\n\n${fresh()}');
    for (final d in [a, b]) {
      for (final n in {...a.local, ...cloud.files.keys}) {
        d.sync(n, copyName);
      }
    }
    b.nb = await open(b);
    final handled = <String>{};

    void append(File f) => f.writeAsStringSync('${f.readAsStringSync()}\n${fresh()}');
    Future<void> tick(_Device d) => d.nb.inboxTickForTest();
    bool syncAll() {
      var moved = false;
      for (final d in [a, b, a]) {
        for (final n in ({...d.local, ...cloud.files.keys, ...d.base.keys}.toList()..sort())) {
          moved = d.sync(n, copyName) || moved;
        }
      }
      return moved;
    }

    for (var i = 0; i < 40; i++) {
      final d = rnd.nextBool() ? a : b;
      switch (rnd.nextInt(8)) {
        case 0:
          if (d.file(inboxFileName).existsSync()) append(d.file(inboxFileName));
        case 1:
          // A tool that writes to the cloud itself.
          final at = cloud.files[inboxFileName];
          if (at != null) cloud.files[inboxFileName] = utf8.encode('${utf8.decode(at)}\n${fresh()}');
        case 2:
          // Only A handles entries, so the binder file has one writer here.
          final items = (await a.nb.refreshInbox(a.folder)).items;
          if (items.isNotEmpty) {
            final h = items[rnd.nextInt(items.length)].hash;
            await a.nb.inboxDismiss(a.folder, h);
            handled.add(h);
          }
        case 3 || 4 || 5:
          final all = {...d.local, ...cloud.files.keys, ...d.base.keys}.toList()..sort();
          d.sync(all[rnd.nextInt(all.length)], copyName);
        case 6:
          await tick(d);
          clock = clock.add(Duration(minutes: 1 + rnd.nextInt(4)));
          await tick(d);
        case 7:
          if (rnd.nextInt(3) == 0) {
            await d.nb.flush();
            d.nb.dispose();
            d.nb = await open(d);
          }
          clock = clock.add(Duration(hours: rnd.nextInt(60)));
      }
      // Nothing may be missing from every place at any moment.
      final somewhere = <String>{
        for (final x in [a, b])
          for (final f in Directory(x.folder).listSync().whereType<File>())
            if (f.uri.pathSegments.last.startsWith('Inbox')) ...InboxFile.parse(f.readAsBytesSync()).counts.keys,
        for (final e in cloud.files.entries)
          if (e.key.startsWith('Inbox')) ...InboxFile.parse(e.value).counts.keys,
      };
      expect(somewhere, containsAll(made.keys.toSet().difference(handled)), reason: 'seed $seed, step $i');
    }

    Future<void> quiet() async {
      for (var i = 0; i < 60; i++) {
        final moved = syncAll();
        await tick(a);
        await tick(b);
        clock = clock.add(Duration(minutes: i.isEven ? 11 : 60));
        if (!moved && i > 40) break;
      }
    }

    await quiet();
    clock = clock.add(const Duration(days: 31));
    await quiet();
    final want = {for (final h in made.keys) if (!handled.contains(h)) h: 1};
    for (final d in [a, b]) {
      expect(InboxFile.parse(d.file(inboxFileName).readAsBytesSync()).counts, want, reason: 'seed $seed, ${d.name}');
      expect(
        d.local.where((n) => inboxCopyKindOf(n) == InboxCopyKind.explicit),
        isEmpty,
        reason: 'seed $seed, ${d.name}: a merged copy goes',
      );
      expect((await d.nb.refreshInbox(d.folder)).items.map((i) => i.hash).toSet(), want.keys.toSet(), reason: 'seed $seed, ${d.name}');
    }
    // And it stays so.
    final before = [for (final d in [a, b]) d.file(inboxFileName).readAsBytesSync()];
    await quiet();
    expect([for (final d in [a, b]) d.file(inboxFileName).readAsBytesSync()], before, reason: 'seed $seed: no further write');
    for (final d in [a, b]) {
      await d.nb.flush();
      d.nb.dispose();
    }
    await a.nb.flush();
    Directory(a.folder).deleteSync(recursive: true);
    Directory(b.folder).deleteSync(recursive: true);
  }

  for (var seed = 1; seed <= 12; seed++) {
    test('T6 two devices, seed $seed: every unfiled entry is there once, and what was handled goes', () => run(seed), timeout: const Timeout(Duration(minutes: 3)));
  }
}
