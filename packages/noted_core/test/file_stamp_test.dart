// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show statLayoutFor;
import 'package:noted_core/src/storage/file_stamp.dart' show lstatSymbolFor, rawFileInfoOfStat;
import 'support/page_save.dart';

void main() {
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('noted_stamp'));
  tearDown(() async => dir.delete(recursive: true));

  final sep = Platform.pathSeparator;
  String p(String n) => '${dir.path}$sep$n';

  NotedPage page(String id, {String title = ''}) =>
      NotedPage.create(PageMeta.create(id: id, title: title, order: 0));

  group('fileStamp', () {
    test('a file has a stamp, and two reads of it are equal', () {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final a = fileStamp(p('a.bin'));
      expect(a, isNotNull);
      expect(a!.size, 3);
      expect(fileStamp(p('a.bin')), a);
      expect(fileStamp(p('a.bin')).hashCode, a.hashCode);
    });

    test('a folder has a stamp', () {
      expect(fileStamp(dir.path), isNotNull);
    });

    test('is equal across a rename (same folder and another)', () {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final before = fileStamp(p('a.bin'));
      File(p('a.bin')).renameSync(p('b.bin'));
      expect(fileStamp(p('b.bin')), before);
      Directory(p('sub')).createSync();
      File(p('b.bin')).renameSync(p('sub${sep}c.bin'));
      expect(fileStamp(p('sub${sep}c.bin')), before);
    });

    test('differs after an append', () {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final before = fileStamp(p('a.bin'));
      File(p('a.bin')).writeAsBytesSync([4], mode: FileMode.append);
      expect(fileStamp(p('a.bin')), isNot(before));
    });

    test('differs after a replace by a file of the same size', () {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final before = fileStamp(p('a.bin'));
      File(p('a.bin')).deleteSync();
      File(p('a.bin'))
        ..writeAsBytesSync([4, 5, 6])
        ..setLastModifiedSync(DateTime.now().add(const Duration(seconds: 7)));
      expect(fileStamp(p('a.bin')), isNot(before));
    });

    test('differs when only the modification time changes', () {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final before = fileStamp(p('a.bin'));
      File(p('a.bin'))
          .setLastModifiedSync(DateTime.now().add(const Duration(seconds: 11)));
      expect(fileStamp(p('a.bin')), isNot(before));
    });

    test('is null for a missing file', () {
      expect(fileStamp(p('nope')), isNull);
    });

    test('is null, not a throw, on an error from the platform call', () {
      File(p('a.bin')).writeAsBytesSync([1]);
      expect(fileStamp(p('a.bin$sep${'child'}')), isNull);
      expect(fileStamp(p('bad\u0000name')), isNull);
    });
  });

  group('lstatSymbolFor', () {
    test(r'macOS x86-64 reads the 64-bit-inode lstat; the other Apple ABIs and Linux the plain one', () {
      expect(lstatSymbolFor(Abi.macosX64), r'lstat$INODE64');
      for (final abi in [
        Abi.macosArm64,
        Abi.iosArm64,
        Abi.iosX64,
        Abi.linuxX64,
        Abi.linuxArm64,
        Abi.linuxRiscv64,
        Abi.androidX64,
        Abi.androidArm64,
        Abi.androidArm,
        Abi.androidIA32,
      ]) {
        expect(lstatSymbolFor(abi), 'lstat', reason: '$abi');
      }
    });

    // A `struct stat` as bionic lays it out on 32-bit Android (the header's
    // __STAT64_BODY): ARM aligns its 64-bit fields to 8 bytes, x86 to 4. Every
    // field holds its own value, the cut 32-bit `__st_ino` at 12 included, so a
    // wrong offset reads a wrong number.
    Uint8List bionic32({required bool arm}) {
      final b = ByteData(128);
      void u64(int at, int v) => b.setUint64(at, v, Endian.little);
      void u32(int at, int v) => b.setUint32(at, v, Endian.little);
      u64(0, 0x0000000000b30011); // st_dev
      u32(12, 0x0badcafe); // __st_ino (cut)
      u32(16, 0x41ed); // st_mode: a directory, 0755
      u32(20, 2); // st_nlink
      u32(24, 10123); // st_uid
      u32(28, 10123); // st_gid
      u64(32, 0x77); // st_rdev
      // x86 aligns a 64-bit field to 4, not 8: no padding before st_size
      // (4 bytes earlier) nor before st_blocks (8 bytes earlier from there on).
      final o = arm ? 0 : -4;
      final o2 = arm ? 0 : -8;
      u64(48 + o, 4096); // st_size
      u32(56 + o, 512); // st_blksize
      u64(64 + o2, 8); // st_blocks
      u32(72 + o2, 1700000001); // st_atim
      u32(76 + o2, 11);
      u32(80 + o2, 1700000002); // st_mtim
      u32(84 + o2, 222222222);
      u32(88 + o2, 1700000003); // st_ctim
      u32(92 + o2, 33);
      u64(96 + o2, 0x123456789abc); // st_ino (64-bit)
      return b.buffer.asUint8List();
    }

    for (final arm in [true, false]) {
      test('32-bit Android ${arm ? 'ARM' : 'x86'}: a recorded stat buffer gives the volume, inode, size, time and type', () {
        final info = rawFileInfoOfStat(statLayoutFor(arm ? Abi.androidArm : Abi.androidIA32)!, bionic32(arm: arm));
        expect(
          info.stamp,
          const FileStamp(volume: 0xb30011, fileId: '123456789abc', size: 4096, modifiedNs: 1700000002 * 1000000000 + 222222222),
        );
        expect(info.isDirectory, isTrue);
        expect(info.isLink, isFalse);
        expect(info.placeholder, isFalse);
      });
    }

    test(
      'an ABI the stat layouts do not cover has no symbol (a null stamp)',
      () {
        expect(lstatSymbolFor(Abi.linuxArm), isNull);
        expect(lstatSymbolFor(Abi.linuxIA32), isNull);
        expect(lstatSymbolFor(Abi.windowsX64), isNull);
      },
    );
  });

  group('ContentIdentity.ofFileSync', () {
    test('equals ofFile, for small, empty and multi-chunk files', () async {
      for (final size in [0, 1, 65536, 65537, 200000]) {
        final f = File(p('f$size'))
          ..writeAsBytesSync(List.generate(size, (i) => i % 251));
        expect(
          ContentIdentity.ofFileSync(f.path),
          await ContentIdentity.ofFile(f.path),
          reason: '$size',
        );
        expect(
          ContentIdentity.ofFileSync(f.path),
          ContentIdentity.ofBytes(f.readAsBytesSync()),
        );
      }
    });

    test('throws for a missing file', () {
      expect(
        () => ContentIdentity.ofFileSync(p('nope')),
        throwsA(isA<FileSystemException>()),
      );
    });
  });

  group('PageStore.scan(stamps:)', () {
    test('stamps readable files only, and not without the flag', () async {
      final store = PageStore(dir);
      await store.save(page('p1'));
      File(p('broken.canvas')).writeAsStringSync('{oops');
      final entries = await PageStore(dir).scan(stamps: true);
      final readable = entries.whereType<ReadablePage>().single;
      expect(readable.stamp, isNotNull);
      expect(readable.stamp, fileStamp(readable.path));
      expect(entries.whereType<UnreadablePage>().single, isA<UnreadablePage>());
      expect(
        (await PageStore(dir).scan()).whereType<ReadablePage>().single.stamp,
        isNull,
      );
    });

    test('gives no stamp to a file that changed during its read', () async {
      await PageStore(dir).save(page('p1'));
      final entries = await PageStore(dir).scan(
        stamps: true,
        afterFileRead: (path) =>
            File(path).writeAsStringSync(' ', mode: FileMode.append),
      );
      expect(entries.whereType<ReadablePage>().single.stamp, isNull);
    });

    test(
      'a page file that is a link gets no stamp (the read follows it)',
      () async {
        if (Platform.isWindows) return; // links need privileges there
        final real = File(p('real.txt'))
          ..writeAsStringSync(writePage(page('p1')));
        Link(p('p1.canvas')).createSync(real.path);
        final entries = await PageStore(dir).scan(stamps: true);
        expect(entries.whereType<ReadablePage>().single.stamp, isNull);
      },
    );

    test('a conflict copy is not stamped as a page', () async {
      final text = writePage(page('p1'));
      File(p('p1.canvas')).writeAsStringSync(text);
      File(p('p1-DESKTOP-4QK2N8L.canvas')).writeAsStringSync(text);
      final entries = await PageStore(dir).scan(stamps: true);
      expect(entries.whereType<ConflictCopyPage>(), hasLength(1));
      expect(entries.whereType<ReadablePage>().single.stamp, isNotNull);
    });
  });

  group('onPublishStamp', () {
    test('saveNew reports the stamp of the published file', () async {
      final store = PageStore(dir);
      final stamps = <FileStamp?>[];
      expect(
        await store.saveNew(page('p1'), onPublishStamp: stamps.add),
        isTrue,
      );
      expect(stamps, hasLength(1));
      expect(stamps.single, isNotNull);
      expect(stamps.single, fileStamp(store.pathFor('p1')));
    });

    test('saveNewText reports it too', () async {
      final store = PageStore(dir);
      final stamps = <FileStamp?>[];
      final pg = page('p1', title: 'T');
      expect(
        await store.saveNewText(pg, writePage(pg), onPublishStamp: stamps.add),
        isTrue,
      );
      expect(stamps.single, fileStamp(store.pathFor('p1')));
    });

    test('is not called when the publish did not land', () async {
      final store = PageStore(dir);
      await store.saveNew(page('p1'));
      final before = File(store.pathFor('p1')).readAsBytesSync();
      var calls = 0;
      expect(
        await store.saveNew(
          page('p1', title: 'Other'),
          onPublishStamp: (_) => calls++,
        ),
        isFalse,
      );
      expect(calls, 0);
      expect(File(store.pathFor('p1')).readAsBytesSync(), before);
    });

    test(
      'saveIfUnchanged reports the stamp of the file it published',
      () async {
        final store = PageStore(dir);
        final first = page('p1');
        await store.save(first);
        final expected = File(store.pathFor('p1')).readAsStringSync();
        final stamps = <FileStamp?>[];
        final r = await store.saveIfUnchanged(
          page('p1', title: 'New'),
          expected,
          onPublishStamp: stamps.add,
        );
        expect(r.replaced, isTrue);
        expect(stamps, hasLength(1));
        expect(stamps.single, isNotNull);
        expect(stamps.single, fileStamp(store.pathFor('p1')));
      },
    );

    test('saveIfUnchanged does not call it when the file changed', () async {
      final store = PageStore(dir);
      await store.save(page('p1'));
      var calls = 0;
      final r = await store.saveIfUnchanged(
        page('p1', title: 'New'),
        'not what is there',
        onPublishStamp: (_) => calls++,
      );
      expect(r.replaced, isFalse);
      expect(calls, 0);
    });

    test(
      'a stamp from a publish equals the one a scan takes of the file',
      () async {
        final store = PageStore(dir);
        FileStamp? published;
        await store.saveNew(page('p1'), onPublishStamp: (s) => published = s);
        final scanned = (await PageStore(dir).scan(stamps: true))
            .whereType<ReadablePage>()
            .single;
        expect(scanned.stamp, published);
      },
    );
  });
}
