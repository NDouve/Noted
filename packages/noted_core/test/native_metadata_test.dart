// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// `fileStamp` and `publicationStamp` read a file's native metadata through one
// reader, and keep their own meanings of what can't be told.

import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/src/storage/dataless.dart' show lstatSymbolFor, statLayoutFor;
import 'package:noted_core/src/storage/drop_verified.dart' show noStampsHere;
import 'package:noted_core/src/storage/exclusive_publish.dart'
    show WindowsMetadata, publicationStamp, publicationStampOfWindows, readWindowsMetadata;
import 'package:noted_core/src/storage/file_stamp.dart';

// The publication identity and the file stamp of one file, in the same terms.
void expectAgreement(String path) {
  final stamp = fileStamp(path);
  final published = publicationStamp(path);
  expect(stamp, isNotNull);
  if (Platform.isWindows) {
    final (int volume, String id, int size, int ticks) = published! as (int, String, int, int);
    final hex = id.split(',').reversed.map((b) => int.parse(b).toRadixString(16).padLeft(2, '0')).join();
    expect(stamp, FileStamp(volume: volume, fileId: hex, size: size, modifiedNs: (ticks - 116444736000000000) * 100));
  } else {
    final (int dev, int ino, int size, int sec, int nsec) = published! as (int, int, int, int, int);
    expect(stamp, FileStamp(volume: dev, fileId: ino.toRadixString(16), size: size, modifiedNs: sec * 1000000000 + nsec));
  }
}

void main() {
  group('one file through both readers', () {
    late Directory dir;
    late String path;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('noted_meta');
      path = '${dir.path}${Platform.pathSeparator}a.canvas';
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('created, edited, renamed over, linked and missing', () {
      expect(fileStamp(path), isNull);
      expect(publicationStamp(path), isNull);

      File(path).writeAsStringSync('page');
      expectAgreement(path);
      final made = fileStamp(path);

      File(path).writeAsStringSync(' and more', mode: FileMode.append);
      expectAgreement(path);
      expect(fileStamp(path), isNot(made));
      expect(fileStamp(path)!.fileId, made!.fileId);

      File('$path.new')
        ..writeAsStringSync('page and more')
        ..renameSync(path);
      expectAgreement(path);
      expect(fileStamp(path)!.fileId, isNot(made.fileId));

      // A link is stamped as itself, and is no publication.
      final link = '$path.link';
      try {
        Link(link).createSync(path);
      } on FileSystemException {
        return; // this account may not make one
      }
      expect(rawFileInfo(link)!.isLink, isTrue);
      expect(fileStamp(link), isNot(fileStamp(path)));
      expect(publicationStamp(link), isNull);

      File(path).deleteSync();
      expect(fileStamp(path), isNull);
      expect(publicationStamp(path), isNull);
    });
  });

  group('recorded struct stat buffers', () {
    // (ABI, mode offset and width, dev width, size, mtime, flags), from the
    // platforms' headers.
    for (final (abi, modeAt, modeWide, devWide, sizeAt, mtimeAt, flagsAt) in <(Abi, int, bool, bool, int, int, int?)>[
      (Abi.linuxX64, 24, true, true, 48, 88, null),
      (Abi.androidX64, 24, true, true, 48, 88, null),
      (Abi.linuxArm64, 16, true, true, 48, 88, null),
      (Abi.androidArm64, 16, true, true, 48, 88, null),
      (Abi.linuxRiscv64, 16, true, true, 48, 88, null),
      (Abi.macosX64, 4, false, false, 96, 48, 116),
      (Abi.macosArm64, 4, false, false, 96, 48, 116),
      (Abi.iosX64, 4, false, false, 96, 48, 116),
      (Abi.iosArm64, 4, false, false, 96, 48, 116),
    ]) {
      test('$abi', () {
        final bytes = Uint8List(256);
        final d = ByteData.sublistView(bytes);
        devWide ? d.setInt64(0, 0x100000002, Endian.little) : d.setInt32(0, 7, Endian.little);
        d.setUint64(8, 0xabc, Endian.little);
        modeWide ? d.setUint32(modeAt, 0x41ed, Endian.little) : d.setUint16(modeAt, 0x41ed, Endian.little);
        d.setInt64(sizeAt, 123, Endian.little);
        d.setInt64(mtimeAt, 5, Endian.little);
        d.setInt64(mtimeAt + 8, 6, Endian.little);
        if (flagsAt != null) d.setUint32(flagsAt, 0x40000000, Endian.little);
        final info = rawFileInfoOfStat(statLayoutFor(abi)!, bytes);
        expect(info.stamp, FileStamp(volume: devWide ? 0x100000002 : 7, fileId: 'abc', size: 123, modifiedNs: 5000000006));
        expect(info.isDirectory, isTrue);
        expect(info.isLink, isFalse);
        expect(info.placeholder, flagsAt != null);
      });
    }

    test('an ABI not known has no layout and no symbol', () {
      for (final abi in [Abi.linuxArm, Abi.linuxIA32, Abi.androidArm, Abi.windowsX64]) {
        expect(statLayoutFor(abi), isNull, reason: '$abi');
        expect(lstatSymbolFor(abi), isNull, reason: '$abi');
      }
    });
  });

  group('recorded Windows buffers', () {
    // A metadata reader whose queries fill the buffer as
    // GetFileInformationByHandleEx does; [failing] maps a class to its error.
    (WindowsMetadata, List<int>) recorded({int attributes = 0x20, int tag = 0, Map<int, int> failing = const {}}) {
      final d = ByteData(WindowsMetadata.bufferSize);
      d.setInt64(16, 116444736000000000 + 42, Endian.little);
      d.setUint32(32, attributes, Endian.little);
      d.setInt64(48, 9, Endian.little);
      final asked = <int>[];
      final m = WindowsMetadata(d, (infoClass, at, length) {
        asked.add(infoClass);
        if (failing[infoClass] case final error?) return error;
        if (infoClass == 9) d.setUint32(at + 4, tag, Endian.little);
        if (infoClass == 18) {
          d.setInt64(at, 3, Endian.little);
          for (var i = 0; i < 16; i++) {
            d.setUint8(at + 8 + i, i + 1);
          }
        }
        return null;
      });
      return (m, asked);
    }

    const id = '100f0e0d0c0b0a090807060504030201';
    const stamp = FileStamp(volume: 3, fileId: id, size: 9, modifiedNs: 4200);
    const published = (3, '1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16', 9, 116444736000000042);

    test('a plain file: the same facts to both', () {
      expect(rawFileInfoOfWindows(recorded().$1).stamp, stamp);
      expect(publicationStampOfWindows(recorded().$1), published);
    });

    test('a cloud reparse point is no link; a symlink, a mount point and an unread tag are', () {
      for (final (tag, failing, isLink) in [
        (0x9000001A, const <int, int>{}, false),
        (0xA000000C, const <int, int>{}, true),
        (0xA0000003, const <int, int>{}, true),
        (0, const {9: 5}, true),
      ]) {
        final info = rawFileInfoOfWindows(recorded(attributes: 0x400, tag: tag, failing: failing).$1);
        expect(info.isLink, isLink);
        expect(info.stamp, stamp);
        expect(publicationStampOfWindows(recorded(attributes: 0x400, tag: tag, failing: failing).$1), isLink ? isNull : published);
      }
    });

    test('a folder or data not here: a stamp, and doubt for a publication that asks no file id', () {
      for (final attributes in [0x10, 0x1000, 0x40000, 0x400000]) {
        final info = rawFileInfoOfWindows(recorded(attributes: attributes).$1);
        expect(info.stamp, stamp);
        expect(info.isDirectory, attributes == 0x10);
        expect(info.placeholder, attributes != 0x10);
        final (m, asked) = recorded(attributes: attributes);
        expect(publicationStampOfWindows(m), isNull);
        expect(asked, isEmpty);
      }
    });

    test('no file id: no stamp; a publication tells "no file ids" from doubt', () {
      for (final (error, answer) in [(87, noStampsHere), (5, null)]) {
        expect(rawFileInfoOfWindows(recorded(failing: {18: error}).$1).stamp, isNull);
        expect(publicationStampOfWindows(recorded(failing: {18: error}).$1), answer);
      }
    });
  });

  test('what a failed query needs is looked up before the file is opened', () {
    final src = File('lib/src/storage/exclusive_publish.dart').readAsStringSync();
    final start = src.indexOf('T? readWindowsMetadata<T>(');
    final body = src.substring(start, src.indexOf('// --- POSIX', start));
    final open = body.indexOf('_createFile(');
    expect(open, isPositive);
    final before = body.substring(0, open), after = body.substring(open);
    for (final name in ['_getInfoLeaf', '_lastError', '_close', '_freeLocal']) {
      expect(before, matches(RegExp('\\b$name\\b')), reason: name);
    }
    // Called once too: a first use compiles the call.
    expect(before, contains('lastError?.call();'), reason: 'warm up');
    // And asked again when the error was lost all the same.
    expect(after, contains('if (e != 0 || tries == 3) return e;'), reason: 'ask again');
    // No top-level lookup is first used once the file is open.
    final cached = RegExp(r'^final \S+ (_\w+) = _k32\.', multiLine: true).allMatches(src).map((m) => m.group(1)!).toList();
    expect(cached, contains('_lastError'));
    for (final name in cached.where((n) => n != '_createFile')) {
      expect(after, isNot(matches(RegExp('\\b$name\\b'))), reason: name);
    }
  });

  // The same for a move or a link whose error decides what happens next.
  for (final (file, function, warmUp) in [
    ('exclusive_publish', '_moveWindows(String', 'lastError();'),
    ('exclusive_move', 'int _moveWindows(', 'lastError();'),
    ('exclusive_move', 'int _moveApple(', 'errno();'),
    ('exclusive_move', 'int _moveLinux(', 'errno();'),
    ('exclusive_move', 'int _linkOnce(', 'errno();'),
  ]) {
    test('$file $function: the error reader is called before the OS call', () {
      final src = File('lib/src/storage/$file.dart').readAsStringSync();
      final start = src.indexOf(function);
      expect(start, isPositive);
      final before = src.substring(start, src.indexOf('hook?.call();', src.indexOf('try {', start)));
      expect(before, matches(RegExp('^\\s*${RegExp.escape(warmUp)}', multiLine: true)));
    });
  }

  test(
    'a failed query gives its Windows error in a new isolate, where nothing is looked up yet',
    () async {
      final dir = Directory.systemTemp.createTempSync('noted_meta');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}${Platform.pathSeparator}a.canvas';
      File(path).writeAsStringSync('page');
      // No information class has this number.
      final error = await Isolate.run(() => readWindowsMetadata(path, (m) => m.query(1000, 0, 40), withError: true));
      expect(error, isNotNull);
      expect(error, isNot(0));
    },
    skip: Platform.isWindows ? false : 'Windows only',
  );

  test('the handle metadata and the struct stat are each read in one library', () {
    final sources = {
      for (final f in Directory('lib/src').listSync(recursive: true).whereType<File>())
        f.path.split(RegExp(r'[\\/]')).last: f.readAsStringSync(),
    };
    List<String> having(RegExp what) => [
      for (final e in sources.entries)
        if (what.hasMatch(e.value)) e.key,
    ]..sort();
    expect(having(RegExp("'GetFileInformationByHandleEx'")), ['exclusive_publish.dart']);
    // A buffer read as a `struct stat`: by its offsets or a layout of its own.
    expect(having(RegExp(r'class _?StatLayout\b|getUint16\(4, Endian')), ['dataless.dart']);
  });
}
