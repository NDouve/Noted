// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_sync/src/journal.dart';

void main() {
  late Directory root;
  late BlobStore blobs;
  late File src;
  setUp(() {
    root = Directory.systemTemp.createTempSync('blobs');
    blobs = BlobStore(Directory('${root.path}/base'));
    src = File('${root.path}/src.canvas')..writeAsStringSync('AAA');
  });
  tearDown(() => root.deleteSync(recursive: true));

  String shaOf(String s) => ContentIdentity.ofBytes(utf8.encode(s)).sha256;

  List<String> names() => blobs.dir.existsSync()
      ? [
          for (final e in blobs.dir.listSync())
            e.path.split(RegExp(r'[\\/]')).last,
        ]
      : [];

  test('a copy that is what the name says is kept', () async {
    expect(await blobs.put(src, shaOf('AAA')), isTrue);
    expect(names(), [shaOf('AAA')]);
    expect(blobs.fileFor(shaOf('AAA')).readAsStringSync(), 'AAA');
  });

  test('a blob that is there already is left alone', () async {
    await blobs.put(src, shaOf('AAA'));
    src.writeAsStringSync('BBB');
    expect(await blobs.put(src, shaOf('AAA')), isTrue);
    expect(blobs.fileFor(shaOf('AAA')).readAsStringSync(), 'AAA');
  });

  test('a copy that is not what the name says is dropped, and no part is left', () async {
    // The source changed between hashing it and copying it.
    expect(await blobs.put(src, shaOf('BBB')), isFalse);
    expect(names(), isEmpty);
    expect(await blobs.has(shaOf('BBB')), isFalse);
  });

  test('a source that cannot be read leaves no part and throws', () async {
    await expectLater(
      blobs.put(File('${root.path}/missing'), shaOf('AAA')),
      throwsA(isA<FileSystemException>()),
    );
    expect(names(), isEmpty);
  });

  group('sweepAsideFiles on extensionless names (the keep folder)', () {
    final sha = 'a1' * 32;
    Directory dir() => blobs.dir..createSync(recursive: true);

    test('an aside whose name is free is put back under it', () async {
      File('${dir().path}/$sha.77-1-2.cas-old').writeAsStringSync('KEEP');
      final out = await sweepAsideFiles(blobs.dir, extension: '');
      expect(out, hasLength(1));
      expect(names(), [sha]);
      expect(blobs.fileFor(sha).readAsStringSync(), 'KEEP');
    });

    test('with the name taken, an aside is kept as <sha>-recovered-<8 hex> and a verified one as <sha>-conflict-<8 hex>', () async {
      File('${dir().path}/$sha').writeAsStringSync('OTHER');
      File('${dir().path}/$sha.77-1-2.cas-old').writeAsStringSync('ONE');
      File('${dir().path}/$sha.77-3-4.cas-verified').writeAsStringSync('TWO');
      await sweepAsideFiles(blobs.dir, extension: '');
      expect(blobs.fileFor(sha).readAsStringSync(), 'OTHER');
      final all = names()..sort();
      expect(all, hasLength(3));
      final recovered = all.singleWhere((n) => RegExp('^$sha-recovered-[0-9a-f]{8}\$').hasMatch(n));
      final conflict = all.singleWhere((n) => RegExp('^$sha-conflict-[0-9a-f]{8}\$').hasMatch(n));
      expect(File('${blobs.dir.path}/$recovered').readAsStringSync(), 'ONE');
      expect(File('${blobs.dir.path}/$conflict').readAsStringSync(), 'TWO');
    });
  });

  test('a file at the name that does not hold the hash is set aside, never deleted, and the copy is written', () async {
    final other = File('${root.path}/other')..writeAsStringSync('changed keep');
    Directory('${root.path}/base').createSync(recursive: true);
    await other.copy(blobs.fileFor(shaOf('AAA')).path);
    expect(await blobs.put(src, shaOf('AAA')), isTrue);
    expect(blobs.fileFor(shaOf('AAA')).readAsStringSync(), 'AAA');
    final aside = names().where((n) => n.startsWith('${shaOf('AAA')}-conflict-')).toList();
    expect(aside, hasLength(1));
    expect(File('${blobs.dir.path}/${aside.single}').readAsStringSync(), 'changed keep');
  });

  test('completeNames lists complete files only, never partial copies', () async {
    Directory('${root.path}/base').createSync(recursive: true);
    File('${root.path}/base/${'b2' * 32}').writeAsStringSync('X');
    File('${root.path}/base/${'b2' * 32}.part-12').writeAsStringSync('P');
    expect(await blobs.completeNames(), {'b2' * 32});
    await blobs.sweep(await blobs.completeNames());
    expect(names(), ['b2' * 32]);
  });
}
