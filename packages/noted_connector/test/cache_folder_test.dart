// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/data_folder.dart';
import 'package:noted_connector/src/mirror.dart';

void main() {
  final key = 'ab' * 32, other = 'cd' * 32;
  late Directory temp;
  late String root, elsewhere;
  late DataFolder folder;
  late CacheFolder cache;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('noted_connector_cache');
    folder = DataFolder.open('${temp.path}/data', create: true);
    root = '${folder.path}/${DataFolder.cacheName}';
    cache = CacheFolder(StoreFiles(folder));
    elsewhere = '${temp.path}/elsewhere';
    for (final f in ['work', 'state', '1/work', '1/state', '$key/1/work', '$key/1/state']) {
      Directory('$elsewhere/$f').createSync(recursive: true);
    }
    File('$elsewhere/work/mine.txt').writeAsStringSync('mine');
  });
  tearDown(() {
    folder.close();
    temp.deleteSync(recursive: true);
  });

  // A junction on Windows, a symbolic link elsewhere: neither needs rights.
  void link(String at, String target) => Platform.isWindows
      ? Process.runSync('cmd', ['/c', 'mklink', '/J', at.replaceAll('/', r'\'), target.replaceAll('/', r'\')])
      : Link(at).createSync(target);

  List<String> tree() => [for (final e in Directory(elsewhere).listSync(recursive: true, followLinks: false)) e.path]..sort();

  test('a copy\'s folders are made, listed and dropped when they are empty', () {
    expect(cache.copies(), isEmpty);
    expect(cache.isThere(key, 1), isFalse);
    cache
      ..make(key, 10)
      ..make(key, 9)
      ..make(other, 1);
    for (final odd in ['$root/letters', '$root/$key/x', '$root/$key/01']) {
      Directory(odd).createSync();
    }
    expect(cache.copies(), {key: [9, 10], other: [1]});
    expect(cache.isThere(key, 9), isTrue);
    expect(cache.dropEmpty(key, 9), isTrue);
    File('${cache.folders(other, 1).work.path}/a').writeAsStringSync('a');
    expect(cache.dropEmpty(other, 1), isFalse);
    expect(cache.copies(), {key: [10], other: [1]});
    expect(File('${cache.folders(other, 1).work.path}/a').existsSync(), isTrue);
  });

  test('a copy made beside another is used only once it is settled, also after a restart', () async {
    final copies = Copies(cache, () => false);
    expect(copies.make(key), 1);
    expect(copies.makeBeside(key), 2);
    expect(copies.of(key), 1);
    copies.end(key, butLast: true);
    await copies.idle;
    expect(cache.copies(), {key: [1, 2]}, reason: 'both are in use');

    final later = Copies(cache, () => false);
    expect(later.of(key), 1);
    later.end(key, butLast: true);
    await later.idle;
    expect(cache.copies(), {key: [1]}, reason: 'nobody goes on with the second');
    final number = later.makeBeside(key);
    expect(number, greaterThan(2));
    later.settle(key, number);
    expect(later.of(key), number);
    expect(Copies(cache, () => false).of(key), number);
    await later.idle;
    expect(cache.copies(), {key: [number]});

    // Everything of a key goes, whatever it was made for.
    later
      ..makeBeside(key)
      ..end(key);
    await later.idle;
    expect(Directory('$root/$key').existsSync(), isFalse);
    expect(later.left, isEmpty);
  });

  for (final (what, at, target) in [
    ('the cache', '', ''),
    ('a key\'s folder', '/$key', '/$key'),
    ('a copy\'s folder', '/$key/1', '/1'),
    ('a copy\'s files', '/$key/1/work', '/work'),
    ('a copy\'s state', '/$key/1/state', '/state'),
  ]) {
    test('no link is followed: $what', () async {
      if (at.isNotEmpty) Directory('$root$at').parent.createSync(recursive: true);
      link('$root$at', '$elsewhere$target');
      for (final n in ['work', 'state']) {
        final f = Directory('$root/$key/1/$n');
        if (at.startsWith('/$key/1/') && !f.existsSync()) f.createSync();
      }
      final before = tree();
      expect(cache.isThere(key, 1), isFalse);
      expect(() => cache.make(key, 1), throwsA(isA<FileSystemException>()));
      cache.dropEmpty(key, 1);
      final copies = Copies(cache, () => false);
      expect(copies.of(key), isNull);
      for (final k in copies.keys) {
        copies.end(k);
      }
      await copies.idle;
      expect(tree(), before);
      expect(FileSystemEntity.isLinkSync('$root$at'), isTrue);
    });
  }

  test('nothing is made or removed after a stop', () {
    cache.make(key, 1);
    final files = StoreFiles(folder)..stopWriting();
    // The stop refuses it, and so does the folder once it is closed.
    for (final ended in [CacheFolder(files), cache]) {
      if (ended == cache) folder.close();
      expect(() => ended.make(key, 2), throwsA(isA<FileSystemException>()));
      expect(() => ended.dropEmpty(key, 1), throwsA(isA<FileSystemException>()));
    }
    expect(Directory('$root/$key/1/work').existsSync(), isTrue);
    expect(Directory('$root/$key/2').existsSync(), isFalse);
  });

  group('a refusal', () {
    test('is on the disk before anything else runs, with or without a copy, and outlasts a restart', () {
      cache.make(key, 1);
      final copies = Copies(cache, () => false);
      for (final k in [key, other]) {
        expect(copies.refuse(k), isTrue);
        expect(Directory('$root/$k/refused').existsSync(), isTrue);
        expect(Copies(cache, () => false).isRefused(k), isTrue);
      }
      expect(copies.refusals, 2);
      copies.refuse(key);
      expect(copies.refusals, 2, reason: 'it was refused already');
    });

    test('ends by a listing that came after it only', () {
      final copies = Copies(cache, () => false);
      final before = copies.observe();
      copies
        ..refuse(key)
        ..listed(key, before);
      expect(copies.isRefused(key), isTrue);
      final after = copies.observe();
      copies.refuse(key);
      copies.listed(key, after);
      expect(copies.isRefused(key), isTrue, reason: 'refused again since');
      copies.listed(key, copies.observe());
      expect([copies.isRefused(key), Copies(cache, () => false).isRefused(key)], [false, false]);
    });

    test('is written through no link', () {
      link(root, elsewhere);
      final before = tree();
      final copies = Copies(cache, () => false);
      expect(copies.refuse(key), isFalse);
      expect(copies.isRefused(key), isTrue);
      expect(tree(), before);
    });
  });

  test('a folder whose name holds a backslash is not the copy its last part names', () {
    Directory('$root/x\\$key').createSync(recursive: true);
    expect(cache.copies(), isEmpty);
  }, skip: Platform.isWindows ? 'A name can\'t hold a backslash on Windows.' : null);
}
