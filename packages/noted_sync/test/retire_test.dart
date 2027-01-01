// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart' show contentHash;
import 'package:noted_sync/noted_sync.dart';

import 'faulty_disk.dart';
import 'harness.dart';

/// [retireCopy]: the end of a working copy.
void main() {
  late Harness h;

  setUp(() async {
    h = await Harness.create(rootName: 'Trips');
    h.engine = h.newEngine(binderRoot: true);
    h.fake
      ..addFile('Trips/noted-binder.json', Harness.b('{}'))
      ..addFile('Trips/a.canvas', Harness.b('a'))
      ..addFile('Trips/b.canvas', Harness.b('b'));
    expect((await h.round()).error, isNull);
  });
  tearDown(() => h.close());

  Future<List<String>> retire() async => [
    for (final p in await retireCopy(workingCopy: h.work, stateDir: h.state))
      p.split(RegExp(r'[\\/]')).last,
  ]..sort();

  test('an untouched copy goes whole, with its state', () async {
    expect(await retire(), isEmpty);
    expect(h.work.existsSync(), isFalse);
    expect(h.state.existsSync(), isFalse);
    expect(await retire(), isEmpty, reason: 'made again');
  });

  test('a file the journal does not list, and one that was changed here, stay '
      'and are named', () async {
    h
      ..write('mine.txt', 'mine')
      ..write('own/deep.txt', 'mine')
      ..write('a.canvas', 'changed');
    File('${h.state.path}/base/note').writeAsStringSync('mine');
    expect(await retire(), [
      'a.canvas',
      'deep.txt',
      'journal.json',
      'mine.txt',
      'note',
    ]);
    expect(h.tree(), ['a.canvas', 'mine.txt', 'own/deep.txt']);
    expect(h.read('a.canvas'), 'changed');
  });

  test('what a round that was cut short leaves in the state goes too, and '
      'nothing else there', () async {
    final sha = contentHash(utf8.encode('late'));
    for (final (name, text) in [
      ('tmp/7.dl', 'half'),
      ('tmp/mine.dl', 'mine'),
      ('base/$sha', 'late'),
      ('base/$sha.part-12', 'la'),
      ('keep/$sha', 'other bytes'),
    ]) {
      File('${h.state.path}/$name')
        ..parent.createSync()
        ..writeAsStringSync(text);
    }
    expect(await retire(), ['mine.dl', sha]..sort());
  });

  test('a copy whose first round never kept a journal goes whole', () async {
    await h.work.delete(recursive: true);
    await h.work.create();
    syncJournalFile(h.state).deleteSync();
    File('${h.state.path}/tmp/1.dl').writeAsStringSync('half');
    expect(await retire(), isEmpty);
    expect(h.state.existsSync(), isFalse);
  });

  test('a journal that can not be read leaves everything', () async {
    syncJournalFile(h.state).writeAsStringSync('{"v":1');
    final before = h.tree();
    expect(await retire(), containsAll(['a.canvas', 'journal.json']));
    expect(h.tree(), before);
  });

  group('journalFirst', () {
    late FaultyDisk disk;
    setUp(() => disk = FaultyDisk()..install());
    tearDown(() => disk.remove());

    Future<List<String>> give() async => [
      for (final p in await retireCopy(
        workingCopy: h.work,
        stateDir: h.state,
        journalFirst: true,
      ))
        p.split(RegExp(r'[\\/]')).last,
    ]..sort();

    test('the copy goes whole', () async {
      expect(await give(), isEmpty);
      expect(h.work.existsSync() || h.state.existsSync(), isFalse);
      expect(await give(), isEmpty, reason: 'made again');
    });

    test('nothing else goes before the journal, and it goes whatever stays', () async {
      disk.keeps = (path) => path.endsWith('journal.json');
      final before = h.tree();
      expect(await give(), containsAll(['a.canvas', 'journal.json']));
      expect(h.tree(), before);
      disk.keeps = (path) => path.endsWith('.canvas');
      expect(await give(), ['a.canvas', 'b.canvas']);
      expect(syncJournalFile(h.state).existsSync(), isFalse);
    });

    test('one that can not be read goes too, and leaves the rest', () async {
      syncJournalFile(h.state).writeAsStringSync('{"v":1');
      final before = h.tree();
      expect(await give(), allOf(contains('a.canvas'), isNot(contains('journal.json'))));
      expect(h.tree(), before);
    });
  });

  test('a link is never followed: not at the copy, not at a file in it', () async {
    final elsewhere = await Directory.systemTemp.createTemp('retire');
    addTearDown(() => elsewhere.delete(recursive: true));
    for (final n in ['a.canvas', 'b.canvas']) {
      File('${elsewhere.path}/$n').writeAsStringSync(n[0]);
    }
    // The copy's own folder is now a link to a folder with the same files.
    await h.work.delete(recursive: true);
    await Link(h.work.path).create(elsewhere.path);
    addTearDown(() async {
      if (FileSystemEntity.isLinkSync(h.work.path)) {
        await Link(h.work.path).delete();
      }
    });
    expect(await retire(), ['work']);
    expect(elsewhere.listSync(), hasLength(2));
  });
}
