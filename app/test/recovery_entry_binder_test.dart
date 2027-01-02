// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The optional `binder` key of a recovery entry, in the store.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/device_storage.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

NotedPage _page(String title) => NotedPage.create(PageMeta.create(id: 'p1', title: title, order: 0));

void main() {
  const a = 'aaaaaaaaaaaaaaaa', b = 'bbbbbbbbbbbbbbbb';
  late Directory dir;
  String? now; // the binder in the folder
  final t = DateTime.utc(2026, 10, 25, 10), later = t.add(const Duration(minutes: 1));

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('noted_entry_binder_key');
    now = null;
  });
  tearDown(() => deleteTestFolder(dir));

  RecoveryStore store() => RecoveryStore(dir, windows: false)..binderOf = (_) => now;
  List<File> files([String ext = '.entry']) => [for (final f in dir.listSync().whereType<File>()) if (f.path.endsWith(ext)) f];
  Map<String, Object?> meta(File f) => jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
  Future<RecoveryEntry> write(RecoveryStore s, String title, {DateTime? time}) =>
      s.write(folder: '/Notes', page: _page(title), baseText: null, time: time ?? t);

  test('a write names the binder in its folder, the generation does not, and no binder is no key', () async {
    final s = store();
    final plain = await write(s, 'kept');
    expect(meta(plain.file).keys, ['format', 'folder', 'pageId', 'time', 'base', 'page']);
    now = a;
    final named = await write(s, 'kept');
    expect(named.gen, plain.gen);
    final read = (await store().list()).entries.single;
    expect([named.binder, read.binder, meta(read.file)['binder']], [a, a, a]);
  });

  for (final (what, hers) in [('of another binder', b), ('that names no binder', null)]) {
    test('files of an older Noted with the same edits, one $what: each is found, marked and settled by itself', () async {
      // Written as such a version does: the store never makes two of these itself.
      final page = writePage(_page('kept'));
      String old(String? binder) => jsonEncode({
        'format': 2,
        'folder': '/Notes',
        'pageId': 'p1',
        'time': t.toIso8601String(),
        'base': null,
        'page': page,
        'binder': ?binder,
      });
      now = a;
      final mine = (await write(store(), 'kept')).file, theirs = File('${mine.path.substring(0, mine.path.length - 6)}_dup2.entry');
      expect(meta(mine), jsonDecode(old(a)), reason: 'set-up: the format is the same');
      mine.writeAsStringSync(old(a));
      theirs.writeAsStringSync(old(hers));

      var s = store();
      var l = (await s.list()).entries;
      RecoveryEntry at(File f) => l.singleWhere((e) => e.file.path == f.path);
      expect({for (final e in l) e.gen}, {s.generationFor('/Notes', t, null, page)}, reason: 'the generation is what it was');
      s.markLanded(at(mine).name);
      expect([s.isLanded(at(mine).name), s.isLanded(at(theirs).name)], [true, false]);
      expect(await s.writeLandedMark(at(mine), const RecoveryLanded.done()), LandedMarkOutcome.published);
      expect(meta(mine), {...jsonDecode(old(a)) as Map, 'landed': {'done': true}}, reason: 'nothing else is stored');
      expect(theirs.readAsStringSync(), old(hers));

      // After a restart the mark is found again, for that file alone.
      s = store();
      l = (await s.list()).entries;
      expect([s.isLanded(at(mine).name), s.isLanded(at(theirs).name)], [true, false]);
      await s.delete(at(mine));
      expect([mine.existsSync(), theirs.readAsStringSync()], [false, old(hers)]);
      l = (await store().list()).entries;
      expect(at(theirs).gen, l.single.gen);
    });
  }

  test('a write never replaces an entry of another binder', () async {
    final s = store();
    now = a;
    await write(s, "a's");
    now = b;
    await write(s, "b's", time: later);
    await write(s, "b's again", time: later);
    final l = (await store().list()).entries;
    expect({for (final e in l) e.binder: e.page.meta.title}, {a: "a's", b: "b's again"});
  });

  test('an unfinished write of one binder is not dropped for a later entry of another', () async {
    final s = store();
    now = b;
    final e = await write(s, "b's", time: later);
    final other = {...meta(e.file), 'binder': a, 'time': t.toIso8601String()};
    File('${e.file.path}.1-1.tmp').writeAsStringSync(jsonEncode(other));
    final l = (await store().list()).entries;
    expect({for (final e in l) e.binder}, {a, b});
    expect(files('.tmp'), isEmpty);
  });

  test('marking the binder changes that key alone, whatever marks are there', () async {
    final s = store();
    now = a;
    final e = await write(s, 'kept');
    e.file.writeAsStringSync(jsonEncode({...meta(e.file), 'later': {'x': 1}}));
    expect(await s.writeLandedMark(e, const RecoveryLanded.done()), LandedMarkOutcome.published);
    final was = meta(e.file);
    expect(await s.transaction((tx) => tx.markBinder(e, b)), LandedMarkOutcome.published);
    expect(meta(e.file), {...was, 'binder': b});
    expect([s.indexEntries.single.binder, s.indexEntries.single.isDone], [b, true]);
    // Another generation in the file is not touched.
    final old = s.indexEntries.single;
    now = b;
    await s.delete(old);
    await write(s, 'newer', time: later);
    expect(await s.transaction((tx) => tx.markBinder(old, a)), LandedMarkOutcome.newer);
    expect(meta(files().single)['binder'], b);
  });

  test('what another binder keeps of the page does not count as held for this one', () async {
    final s = store();
    now = a;
    final mine = await write(s, "a's");
    now = b;
    await write(s, "b's", time: later);
    List<HeldPage>? others;
    s.mayGo = (going, by, rest, looks) async {
      others = rest();
      return () => false;
    };
    expect(await s.transaction((tx) => tx.mayGo(mine)), isFalse);
    expect(others, isEmpty);
  });

  test('mobile: the re-key keeps the key', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      resetDeviceStorage();
    });
    resetDeviceStorage();
    final docs = Directory('${dir.path}/Documents')..createSync();
    await initDeviceStorage(documents: () async => docs, cache: () async => docs, support: () async => docs);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    now = a;
    await store().write(folder: '${docs.path}/Noted/pages', page: _page('kept'), baseText: null, time: t);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    now = null;
    expect((await store().list()).entries.single.binder, a);
    final m = meta(files().single);
    expect([m['folder'], m['binder']], [startsWith('@documents/'), a]);
  });

  // What is asked about an unfinished write is asked for the binder that it is of.
  for (final newer in [false, true]) {
    test('an unfinished write of edits that another binder keeps too is asked about as its own, ${newer ? 'going over an older entry' : 'left by a newer one'}', () async {
      final s = store();
      now = a;
      final first = await write(s, 'same', time: later);
      now = b;
      final own = await s.write(folder: '/Notes', page: _page('own'), baseText: null, time: newer ? t : later.add(const Duration(minutes: 1)), freshSlot: true);
      final next = store();
      final hash = (await next.list()).entries.firstWhere((e) => e.binder == a).key;
      File('${first.file.path}.1-1.tmp').writeAsStringSync(jsonEncode({...meta(own.file), 'time': later.toIso8601String(), 'page': writePage(_page('same'))}));
      next.notedBinder = (key) => key == hash ? a : null; // noted for a's entry, by its key
      final said = <(String, String?)>[];
      next.mayGo = (going, by, rest, looks) async {
        for (final h in [going, ?by]) {
          said.add((readPage(h.page).meta.title, h.binder));
        }
        return () => true;
      };
      await next.list();
      expect(said, contains(('same', b)));
      expect(said, isNot(contains(('same', a))));
    });
  }
}
