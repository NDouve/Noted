// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/src/storage/exclusive_publish.dart'
    show debugFileIdError, folderIdentity, isFolderOfIdentity, posixFolderIdentity;

// The identity of a chosen binder's folder, by the path: the volume and the
// folder on Windows, the folder's inode elsewhere.
void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('noted_folder_id'));
  tearDown(() {
    debugFileIdError = null;
    root.deleteSync(recursive: true);
  });

  Directory make(String name) => Directory('${root.path}${Platform.pathSeparator}$name')..createSync();

  test('a folder keeps its identity when its files and its name change', () {
    final a = make('Älg notes');
    final id = folderIdentity(a.path);
    expect(id, matches(RegExp(Platform.isWindows ? r'^[0-9a-f]{16}(-[0-9a-f]{16}){2}$' : r'^[0-9a-f]{16}$')));
    File('${a.path}/x.canvas').writeAsStringSync('x');
    expect(folderIdentity(a.path), id);
    expect(folderIdentity(a.renameSync('${root.path}${Platform.pathSeparator}b').path), id);
  });

  test('another folder put at the same path has another identity', () {
    final a = make('a');
    final id = folderIdentity(a.path);
    // The first one stays on the volume, so its id can't be given again.
    a.renameSync('${root.path}${Platform.pathSeparator}old');
    expect(folderIdentity(make('a').path), allOf(isNotNull, isNot(id)));
  });

  test('elsewhere than on Windows it is the inode of a directory, whatever the device number is', () {
    // `struct stat` as each ABI has it: the device number at 0, the inode at 8.
    for (final (abi, modeAt) in [
      (Abi.linuxX64, 24),
      (Abi.linuxArm64, 16),
      (Abi.androidArm64, 16),
      (Abi.macosArm64, 4),
      (Abi.macosX64, 4),
    ]) {
      String? identity({int dev = 1, int ino = 0x2A, int mode = 0x41ED}) {
        final d = ByteData(256)
          ..setInt32(0, dev, Endian.little)
          ..setInt64(8, ino, Endian.little)
          ..setUint16(modeAt, mode, Endian.little);
        return posixFolderIdentity(d.buffer.asUint8List(), abi);
      }

      expect(identity(), '000000000000002a', reason: '$abi');
      expect(identity(dev: 7), identity(), reason: '$abi after a restart');
      expect(identity(ino: 0x2B), isNot(identity()), reason: '$abi');
      expect(identity(mode: 0x81A4), isNull, reason: '$abi: a file');
      expect(identity(mode: 0xA1FF), isNull, reason: '$abi: a link');
    }
  });

  test('the folder at a path is the one of an identity, by a link too; a doubt is a no', () {
    final a = make('a');
    final id = folderIdentity(a.path)!;
    expect(isFolderOfIdentity(a.path, id), isTrue);
    expect(isFolderOfIdentity(make('b').path, id), isFalse);
    expect(isFolderOfIdentity('${root.path}/none', id), isFalse);
    try {
      final link = Link('${root.path}${Platform.pathSeparator}link')..createSync(a.path);
      expect(isFolderOfIdentity(link.path, id), isTrue);
    } on FileSystemException {
      // This account may not make links.
    }
    debugFileIdError = 87;
    expect(isFolderOfIdentity(a.path, id), isFalse);
  });

  test('nothing for a missing path, a file, a link, or a volume without file ids', () {
    expect(folderIdentity('${root.path}/none'), isNull);
    expect(folderIdentity((File('${root.path}/f')..writeAsStringSync('x')).path), isNull);
    final a = make('a');
    try {
      final link = Link('${root.path}${Platform.pathSeparator}link')..createSync(a.path);
      expect(folderIdentity(link.path), isNull);
    } on FileSystemException {
      // This account may not make links.
    }
    debugFileIdError = 87;
    expect(folderIdentity(a.path), isNull);
  });
}
