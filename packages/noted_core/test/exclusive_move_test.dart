// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/exclusive_publish.dart' show windowsPath;
import 'package:noted_core/src/storage/file_stamp.dart' show allocWide, freeNative;
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessAbi, debugResetDataless;
import 'support/coordination_support.dart';
import 'package:noted_core/src/storage/exclusive_move.dart'
    show MoveStrategy, debugCreateFolderErrno, debugMoveStrategy, debugNoFolderIdentity, debugNoReplaceErrno, moveExclusiveUncoordinated;

void suite() {
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('noted_move'));
  tearDown(() async {
    debugMoveStrategy = null;
    debugNoReplaceErrno = null;
    await dir.delete(recursive: true);
  });

  final sep = Platform.pathSeparator;
  String p(String n) => '${dir.path}$sep$n';

  group('moveExclusive', () {
    test('moves a file, keeping its bytes', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3, 250]);
      expect(await moveExclusive(p('a.bin'), p('b.bin')), MoveOutcome.moved);
      expect(File(p('a.bin')).existsSync(), isFalse);
      expect(File(p('b.bin')).readAsBytesSync(), [1, 2, 3, 250]);
    });

    test('moves a folder with its files', () async {
      Directory(p('src/sub')).createSync(recursive: true);
      File(p('src/x.txt')).writeAsStringSync('x');
      File(p('src/sub/y.txt')).writeAsStringSync('y');
      expect(await moveExclusive(p('src'), p('dst')), MoveOutcome.moved);
      expect(Directory(p('src')).existsSync(), isFalse);
      expect(File(p('dst/x.txt')).readAsStringSync(), 'x');
      expect(File(p('dst/sub/y.txt')).readAsStringSync(), 'y');
    });

    test('handles non-ASCII names', () async {
      File(p('é.bin')).writeAsBytesSync([7]);
      expect(await moveExclusive(p('é.bin'), p('é ü.bin')), MoveOutcome.moved);
      expect(File(p('é ü.bin')).readAsBytesSync(), [7]);
    });

    test('a file at the target is targetExists, both untouched', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      File(p('b.bin')).writeAsBytesSync([2]);
      expect(await moveExclusive(p('a.bin'), p('b.bin')), MoveOutcome.targetExists);
      expect(File(p('a.bin')).readAsBytesSync(), [1]);
      expect(File(p('b.bin')).readAsBytesSync(), [2]);
    });

    test('an empty folder at the target is targetExists (never replaced)', () async {
      Directory(p('src')).createSync();
      File(p('src/x.txt')).writeAsStringSync('x');
      Directory(p('dst')).createSync();
      expect(await moveExclusive(p('src'), p('dst')), MoveOutcome.targetExists);
      expect(File(p('src/x.txt')).existsSync(), isTrue);
      expect(Directory(p('dst')).listSync(), isEmpty);
    });

    test('a full folder at the target is targetExists, both untouched', () async {
      Directory(p('src')).createSync();
      File(p('src/x.txt')).writeAsStringSync('x');
      Directory(p('dst')).createSync();
      File(p('dst/z.txt')).writeAsStringSync('z');
      expect(await moveExclusive(p('src'), p('dst')), MoveOutcome.targetExists);
      expect(File(p('src/x.txt')).readAsStringSync(), 'x');
      expect(File(p('dst/z.txt')).readAsStringSync(), 'z');
      expect(File(p('dst/x.txt')).existsSync(), isFalse);
    });

    test('a file at the target is not replaced by a folder move, and the other way', () async {
      Directory(p('src')).createSync();
      File(p('dst')).writeAsStringSync('f');
      expect(await moveExclusive(p('src'), p('dst')), MoveOutcome.targetExists);
      File(p('f.txt')).writeAsStringSync('f');
      Directory(p('d2')).createSync();
      expect(await moveExclusive(p('f.txt'), p('d2')), MoveOutcome.targetExists);
      expect(File(p('f.txt')).readAsStringSync(), 'f');
    });

    test('a target made between the check and the call is not replaced', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      var calls = 0;
      final outcome = await moveExclusive(
        p('a.bin'),
        p('b.bin'),
        beforeOsCall: () {
          calls++;
          File(p('b.bin')).writeAsBytesSync([9]);
        },
      );
      expect(calls, 1);
      expect(outcome, MoveOutcome.targetExists);
      expect(File(p('a.bin')).readAsBytesSync(), [1]);
      expect(File(p('b.bin')).readAsBytesSync(), [9]);
    });

    test(
      'a folder target made between the check and the call is not replaced',
      () async {
        Directory(p('src')).createSync();
        File(p('src/x.txt')).writeAsStringSync('x');
        final outcome = await moveExclusive(
          p('src'),
          p('dst'),
          beforeOsCall: () => Directory(p('dst')).createSync(),
        );
        expect(outcome, MoveOutcome.targetExists);
        expect(File(p('src/x.txt')).existsSync(), isTrue);
        expect(Directory(p('dst')).listSync(), isEmpty);
      },
    );

    test('a present target makes no OS call', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      File(p('b.bin')).writeAsBytesSync([2]);
      var calls = 0;
      await moveExclusive(p('a.bin'), p('b.bin'), beforeOsCall: () => calls++);
      expect(calls, 0);
    });

    test('a missing source throws', () async {
      await expectLater(
        () => moveExclusive(p('nope'), p('b')),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('a source that vanishes before the call throws', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      await expectLater(
        () => moveExclusive(
          p('a.bin'),
          p('b.bin'),
          beforeOsCall: () => File(p('a.bin')).deleteSync(),
        ),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('a missing target folder throws', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      await expectLater(
        () => moveExclusive(p('a.bin'), p('nodir/b.bin')),
        throwsA(isA<FileSystemException>()),
      );
      expect(File(p('a.bin')).existsSync(), isTrue);
    });

    test('a missing target folder throws although the source is held open (Windows)', () async {
      if (!Platform.isWindows) return;
      File(p('a.bin')).writeAsBytesSync([1]);
      // A program (a scanner, a sync client) holding the file without sharing
      // delete: MoveFileExW fails with a sharing violation.
      final handle = _holdWithoutDeleteShare(p('a.bin'));
      try {
        await expectLater(
          () => moveExclusive(p('a.bin'), p('nodir/b.bin')),
          throwsA(isA<FileSystemException>()),
        );
      } finally {
        _closeHandle(handle);
      }
      expect(File(p('a.bin')).existsSync(), isTrue);
    });

    test('a held source with a target folder that exists is busy (Windows)', () async {
      if (!Platform.isWindows) return;
      File(p('a.bin')).writeAsBytesSync([1]);
      final handle = _holdWithoutDeleteShare(p('a.bin'));
      try {
        expect(await moveExclusive(p('a.bin'), p('b.bin')), MoveOutcome.busy);
      } finally {
        _closeHandle(handle);
      }
      expect(File(p('b.bin')).existsSync(), isFalse);
    });

    test('another failure code with a missing target folder keeps its mapping (busy)', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      // 53 is "network path not found" on Windows (an unreachable share): it
      // must stay busy, so a caller retries, and not read as a missing folder.
      debugNoReplaceErrno = Platform.isWindows ? 53 : 5;
      expect(await moveExclusive(p('a.bin'), p('nodir/b.bin')), MoveOutcome.busy);
      expect(File(p('a.bin')).existsSync(), isTrue);
    });

    // The runtime can overwrite the error code between the call and the read.
    test('a missing target folder throws although the error code was lost', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      debugNoReplaceErrno = -1;
      await expectLater(
        () => moveExclusive(p('a.bin'), p('nodir/b.bin')),
        throwsA(isA<FileSystemException>()),
      );
      expect(await moveExclusive(p('a.bin'), p('b.bin')), MoveOutcome.busy, reason: 'the folder is there');
      expect(File(p('a.bin')).existsSync(), isTrue);
    });

    test('a sharing violation code with a missing target folder throws (Windows)', () async {
      if (!Platform.isWindows) return;
      File(p('a.bin')).writeAsBytesSync([1]);
      for (final code in [32, 33]) {
        debugNoReplaceErrno = code;
        await expectLater(
          () => moveExclusive(p('a.bin'), p('nodir/b.bin')),
          throwsA(isA<FileSystemException>()),
          reason: 'code $code',
        );
      }
    });

    test('a link is moved, not followed', () async {
      if (Platform.isWindows) return; // links need privileges on Windows
      File(p('real')).writeAsStringSync('r');
      Link(p('l')).createSync(p('real'));
      expect(await moveExclusive(p('l'), p('m')), MoveOutcome.moved);
      expect(Link(p('m')).targetSync(), p('real'));
      expect(File(p('real')).readAsStringSync(), 'r');
    });

    test('runs in a real isolate', () async {
      File(p('a.bin')).writeAsBytesSync([5]);
      final from = p('a.bin'), to = p('b.bin');
      final outcome = await Isolate.run(() => moveExclusiveUncoordinated(from, to));
      expect(outcome, MoveOutcome.moved);
      expect(File(to).readAsBytesSync(), [5]);
    });

    test('moveOutcomeForErrorCode follows the table', () async {
      MoveOutcome w(int c) => moveOutcomeForErrorCode(c, windows: true);
      MoveOutcome x(int c) => moveOutcomeForErrorCode(c, windows: false);
      for (final c in [5, 32, 33]) {
        expect(w(c), MoveOutcome.busy, reason: '$c');
      }
      expect(w(17), MoveOutcome.cannotRename);
      expect(w(358), MoveOutcome.cannotRename);
      expect(w(426), MoveOutcome.cannotRename);
      expect(w(9999), MoveOutcome.busy);
      for (final c in [1, 13, 16, 26]) {
        expect(x(c), MoveOutcome.busy, reason: '$c');
      }
      expect(x(18), MoveOutcome.cannotRename); // EXDEV
      expect(x(22), MoveOutcome.cannotRename); // EINVAL
      expect(x(9999), MoveOutcome.busy);
    });

    test('the Linux and Apple codes for no support map to cannotRename', () async {
      if (Platform.isMacOS || Platform.isIOS) {
        expect(moveOutcomeForErrorCode(78), MoveOutcome.cannotRename); // ENOSYS
        await expectLater(
          moveOutcomeForErrorCode(45),
          MoveOutcome.cannotRename,
        ); // ENOTSUP
      } else if (Platform.isLinux || Platform.isAndroid) {
        expect(moveOutcomeForErrorCode(38), MoveOutcome.cannotRename); // ENOSYS
        await expectLater(
          moveOutcomeForErrorCode(95),
          MoveOutcome.cannotRename,
        ); // ENOTSUP
      }
    });
  });

  group('the no-replace fallback (lstat, then rename)', () {
    setUp(() => debugMoveStrategy = MoveStrategy.lstatRename);

    test('moves a file and a folder', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      expect(await moveExclusive(p('a.bin'), p('b.bin')), MoveOutcome.moved);
      expect(File(p('b.bin')).readAsBytesSync(), [1]);
      Directory(p('src')).createSync();
      File(p('src/x')).writeAsStringSync('x');
      expect(await moveExclusive(p('src'), p('dst')), MoveOutcome.moved);
      expect(File(p('dst/x')).readAsStringSync(), 'x');
    });

    // These make the target in the hook, after moveExclusive's own check, so
    // only the fallback's lstat stands between the rename and a replace.
    test('a file target present at the call is not replaced', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      await expectLater(
        await moveExclusive(
          p('a.bin'),
          p('b.bin'),
          beforeOsCall: () => File(p('b.bin')).writeAsBytesSync([2]),
        ),
        MoveOutcome.targetExists,
      );
      expect(File(p('b.bin')).readAsBytesSync(), [2]);
      expect(File(p('a.bin')).readAsBytesSync(), [1]);
    });

    test('a folder target present at the call is not replaced', () async {
      Directory(p('src')).createSync();
      File(p('src/x')).writeAsStringSync('x');
      await expectLater(
        await moveExclusive(
          p('src'),
          p('dst'),
          beforeOsCall: () => Directory(p('dst')).createSync(),
        ),
        MoveOutcome.targetExists,
      );
      expect(File(p('src/x')).readAsStringSync(), 'x');
      expect(Directory(p('dst')).listSync(), isEmpty);
    });

    test(
      'a target made by the hook, after the first check, is not replaced',
      () async {
        File(p('a.bin')).writeAsBytesSync([1]);
        final outcome = await moveExclusive(
          p('a.bin'),
          p('b.bin'),
          beforeOsCall: () => File(p('b.bin')).writeAsBytesSync([9]),
        );
        expect(outcome, MoveOutcome.targetExists);
        expect(File(p('b.bin')).readAsBytesSync(), [9]);
        expect(File(p('a.bin')).readAsBytesSync(), [1]);
      },
    );
  });

  group('Linux', () {
    final linux = Platform.isLinux;

    test('the raw system call path moves and never replaces', () async {
      debugMoveStrategy = MoveStrategy.linuxSyscall;
      File(p('a.bin')).writeAsBytesSync([1]);
      expect(await moveExclusive(p('a.bin'), p('b.bin')), MoveOutcome.moved);
      File(p('c.bin')).writeAsBytesSync([3]);
      final outcome = await moveExclusive(
        p('c.bin'),
        p('d.bin'),
        beforeOsCall: () => File(p('d.bin')).writeAsBytesSync([4]),
      );
      expect(outcome, MoveOutcome.targetExists);
      expect(File(p('d.bin')).readAsBytesSync(), [4]);
    }, skip: linux ? false : 'Linux only');

    test(
      'another file system is cannotRename (/dev/shm)',
      () async {
        final shm = Directory('/dev/shm');
        File(p('a.bin')).writeAsBytesSync([1]);
        final to =
            '${shm.path}/noted_move_${DateTime.now().microsecondsSinceEpoch}';
        try {
          expect(await moveExclusive(p('a.bin'), to), MoveOutcome.cannotRename);
          expect(File(p('a.bin')).existsSync(), isTrue);
          expect(File(to).existsSync(), isFalse);
        } finally {
          if (File(to).existsSync()) File(to).deleteSync();
        }
      },
      skip: linux && Directory('/dev/shm').existsSync()
          ? false
          : 'needs /dev/shm',
    );
  });

  group('Windows', () {
    final win = Platform.isWindows;

    test('a file open in a folder makes the folder move busy', () async {
      Directory(p('src')).createSync();
      final f = File(p('src/x.txt'))..writeAsStringSync('x');
      final open = f.openSync();
      try {
        expect(await moveExclusive(p('src'), p('dst')), MoveOutcome.busy);
        expect(Directory(p('dst')).existsSync(), isFalse);
      } finally {
        open.closeSync();
      }
      expect(await moveExclusive(p('src'), p('dst')), MoveOutcome.moved);
    }, skip: win ? false : 'Windows only');

    test('an open file is busy to move', () async {
      final f = File(p('a.bin'))..writeAsBytesSync([1]);
      final open = f.openSync();
      try {
        expect(await moveExclusive(p('a.bin'), p('b.bin')), MoveOutcome.busy);
      } finally {
        open.closeSync();
      }
      expect(await moveExclusive(p('a.bin'), p('b.bin')), MoveOutcome.moved);
    }, skip: win ? false : 'Windows only');

    test('a reserved or trailing-dot name throws', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      await expectLater(
        () => moveExclusive(p('a.bin'), p('NUL.txt')),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        () => moveExclusive(p('a.bin'), p('b.')),
        throwsA(isA<FileSystemException>()),
      );
      expect(File(p('a.bin')).existsSync(), isTrue);
    }, skip: win ? false : 'Windows only');

    test('a path over 260 characters moves', () async {
      var deep = '\\\\?\\${dir.path}';
      while (deep.length < 300) {
        deep = '$deep\\${'d' * 40}';
      }
      Directory(deep).createSync(recursive: true);
      File('$deep\\a.bin').writeAsBytesSync([8]);
      expect(await moveExclusive('$deep\\a.bin', '$deep\\b.bin'), MoveOutcome.moved);
      expect(File('$deep\\b.bin').readAsBytesSync(), [8]);
      // The same pair spelled without the prefix gets it added.
      final plain = deep.substring(4);
      await expectLater(
        await moveExclusive('$plain\\b.bin', '$plain\\c.bin'),
        MoveOutcome.moved,
      );
      expect(File('$deep\\c.bin').existsSync(), isTrue);
    }, skip: win ? false : 'Windows only');

    test('another drive is cannotRename', () async {
      final here = dir.path.substring(0, 1).toUpperCase();
      Directory? other;
      for (final letter in 'DEFGHIJKLMNOPQRSTUVWXYZ'.split('')) {
        if (letter == here) continue;
        final root = Directory('$letter:\\');
        try {
          if (!root.existsSync()) continue;
        } on FileSystemException {
          continue;
        }
        try {
          other = root.createTempSync('noted_move');
          break;
        } on FileSystemException {
          continue;
        }
      }
      if (other == null) {
        markTestSkipped('no second writable drive');
        return;
      }
      try {
        File(p('a.bin')).writeAsBytesSync([1]);
        Directory(p('src')).createSync();
        await expectLater(
          await moveExclusive(p('a.bin'), '${other.path}\\a.bin'),
          MoveOutcome.cannotRename,
        );
        await expectLater(
          await moveExclusive(p('src'), '${other.path}\\src'),
          MoveOutcome.cannotRename,
        );
        expect(File(p('a.bin')).existsSync(), isTrue);
      } finally {
        other.deleteSync(recursive: true);
      }
    }, skip: win ? false : 'Windows only');

    test('syncRootOf is null outside a sync root, and does not throw', () async {
      expect(syncRootOf(p('missing/deeper')), isNull);
      expect(syncRootOf(dir.path), isNull);
    }, skip: win ? false : 'Windows only');
  });

  group('import rules', () {
    // The import, export and part lines only (comments may name the files).
    String src(String path) =>
        File(path)
            .readAsLinesSync()
            .where((l) => RegExp(r'^\s*(import|export|part)\b').hasMatch(l))
            .join('\n');
    final dirPath = File('lib/src/storage/exclusive_publish.dart').existsSync()
        ? 'lib'
        : '../lib';

    test('exclusive_publish.dart does not import exclusive_move.dart', () async {
      await expectLater(
        src('$dirPath/src/storage/exclusive_publish.dart'),
        isNot(contains('exclusive_move')),
      );
    });

    test('noted_core_read does not export it, nor the file stamp', () async {
      final read = src('$dirPath/noted_core_read.dart');
      expect(read, isNot(contains('exclusive_move')));
      expect(read, isNot(contains('file_stamp')));
      expect(read, isNot(contains('page_store')));
    });

    test('file_stamp.dart does not import exclusive_move.dart (the page store imports it)', () async {
      await expectLater(
        src('$dirPath/src/storage/file_stamp.dart'),
        isNot(contains('exclusive_move')),
      );
    });

    test('the page store imports the stamp and the mover', () async {
      final store = src('$dirPath/src/storage/page_store.dart');
      expect(store, contains("import 'file_stamp.dart';"));
      expect(store, contains("import 'exclusive_move.dart';"));
    });
  });

  group('placeholderState', () {
    test('an ordinary file and folder are not placeholders', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      expect(placeholderState(p('a.bin')), PlaceholderState.notPlaceholder);
      expect(placeholderState(dir.path), PlaceholderState.notPlaceholder);
    });

    test('a missing path is unknown', () async {
      expect(placeholderState(p('nope')), PlaceholderState.unknown);
    });
  });

  group('files that are not downloaded', () {
    tearDown(() {
      debugDatalessAbi = null;
      debugResetDataless();
    });

    test('a stub-only source stays where it is: busy, never missing', () async {
      File(p('.a.bin.icloud')).writeAsStringSync('');
      expect(await moveExclusive(p('a.bin'), p('b.bin')), MoveOutcome.busy);
      expect(
        () => moveExclusiveUncoordinated(p('a.bin'), p('b.bin')),
        throwsA(isA<StorageBusy>().having((e) => e.reason, 'reason', StorageBusyReason.dataless)),
      );
      expect(File(p('.a.bin.icloud')).existsSync(), isTrue);
      expect(File(p('b.bin')).existsSync(), isFalse);
    });

    test('a stubbed name is taken: the move reports targetExists and moves nothing', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      File(p('.b.bin.icloud')).writeAsStringSync('');
      expect(await moveExclusive(p('a.bin'), p('b.bin')), MoveOutcome.targetExists);
      expect(File(p('a.bin')).readAsBytesSync(), [1]);
      debugMoveStrategy = MoveStrategy.lstatRename;
      expect(await moveExclusive(p('a.bin'), p('b.bin')), MoveOutcome.targetExists);
      expect(File(p('a.bin')).existsSync(), isTrue);
    });

    test('a dataless source stays where it is', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      debugDatalessAbi = Abi.macosX64; // no lstat$INODE64 off Apple: every existing file fails closed
      debugResetDataless();
      expect(await moveExclusive(p('a.bin'), p('b.bin')), MoveOutcome.busy);
      debugDatalessAbi = null;
      expect(File(p('a.bin')).existsSync(), isTrue);
      expect(File(p('b.bin')).existsSync(), isFalse);
    }, skip: (Platform.isMacOS || Platform.isIOS) ? 'a real lstat exists: nothing fails closed' : null);
  });

  group('createFolderExclusiveMade', () {
    tearDown(() => debugCreateFolderErrno = null);

    test('makes a folder that is not there', () async {
      expect((await createFolderExclusiveMade(p('new'))).outcome, CreateOutcome.created);
      expect(Directory(p('new')).existsSync(), isTrue);
    });

    test('an existing folder, file or link is exists, and untouched', () async {
      Directory(p('d')).createSync();
      File(p('d/keep.txt')).writeAsStringSync('k');
      File(p('f')).writeAsStringSync('f');
      expect((await createFolderExclusiveMade(p('d'))).outcome, CreateOutcome.exists);
      expect((await createFolderExclusiveMade(p('f'))).outcome, CreateOutcome.exists);
      expect(File(p('d/keep.txt')).readAsStringSync(), 'k');
      expect(File(p('f')).readAsStringSync(), 'f');
    });

    test('a missing parent throws', () async {
      await expectLater(createFolderExclusiveMade(p('nope/child')), throwsA(isA<FileSystemException>()));
    });

    test('a failed call that may pass (a sharing violation, a busy folder) is busy and makes nothing', () async {
      debugCreateFolderErrno = Platform.isWindows ? 32 : 11;
      expect((await createFolderExclusiveMade(p('x'))).outcome, CreateOutcome.busy);
      expect(Directory(p('x')).existsSync(), isFalse);
    });

    test('access denied and a read-only place throw, with the reason (they will not pass by waiting)', () async {
      for (final code in Platform.isWindows ? [5, 19] : [13, 30]) {
        debugCreateFolderErrno = code;
        await expectLater(
          createFolderExclusiveMade(p('y')),
          throwsA(isA<FileSystemException>().having((e) => e.osError?.errorCode, 'code', code).having((e) => e.message, 'message', isNot(isEmpty))),
          reason: '$code',
        );
        expect(Directory(p('y')).existsSync(), isFalse);
      }
    });
  });

  group('madeFolder and madeFolderIntact', () {
    tearDown(() => debugNoFolderIdentity = false);

    Future<MadeFolder> make(String name) async {
      expect((await createFolderExclusiveMade(p(name))).outcome, CreateOutcome.created);
      return madeFolder(p(name));
    }

    // Makes [path] a link to [target]; false where links can't be made here.
    bool linkTo(String path, String target) {
      try {
        Link(path).createSync(target);
        return true;
      } on FileSystemException {
        return false;
      }
    }

    test('the folder just made, still empty, is intact; its identity was read', () async {
      final made = await make('a');
      expect(made.hasIdentity, isTrue, reason: 'the test volume gives a folder identity');
      expect(madeFolderIntact(made), isTrue);
    });

    // Moved aside, not deleted: ext4 gives a deleted folder's id to the next one.
    test('another folder put under the same name is refused: its identity differs', () async {
      final made = await make('a');
      Directory(p('a')).renameSync(p('a.moved'));
      Directory(p('a')).createSync();
      expect(madeFolderIntact(made), isFalse);
    });

    test('anything inside refuses, except an allowed plain file; an allowed name that is a folder refuses', () async {
      final made = await make('a');
      final tmp = File(p('a${sep}x.tmp'))..writeAsStringSync('t');
      expect(madeFolderIntact(made), isFalse);
      expect(madeFolderIntact(made, allow: {tmp.path}), isTrue);
      tmp.deleteSync();
      Directory(tmp.path).createSync();
      expect(madeFolderIntact(made, allow: {tmp.path}), isFalse);
    });

    test('a missing folder, and a link put in its place, refuse', () async {
      final made = await make('a');
      Directory(p('a')).deleteSync();
      expect(madeFolderIntact(made), isFalse);
      Directory(p('target')).createSync();
      if (!linkTo(p('a'), p('target'))) {
        markTestSkipped('links can not be made here');
        return;
      }
      expect(madeFolderIntact(made), isFalse);
    });

    test('without an identity: a plain empty folder is accepted; anything inside or a link refuses', () async {
      debugNoFolderIdentity = true;
      final made = await make('a');
      expect(made.hasIdentity, isFalse);
      expect(madeFolderIntact(made), isTrue);
      final f = File(p('a${sep}keep.txt'))..writeAsStringSync('k');
      expect(madeFolderIntact(made), isFalse);
      f.deleteSync();
      Directory(p('a')).deleteSync();
      Directory(p('target')).createSync();
      if (!linkTo(p('a'), p('target'))) {
        markTestSkipped('links can not be made here');
        return;
      }
      expect(madeFolderIntact(made), isFalse);
    });

    test('createFolderExclusiveMade gives the identity of the folder it made, and none for an existing one', () async {
      final made = await createFolderExclusiveMade(p('a'));
      expect(made.outcome, CreateOutcome.created);
      expect(made.folder!.hasIdentity, isTrue);
      expect(madeFolderIntact(made.folder!), isTrue);
      final again = await createFolderExclusiveMade(p('a'));
      expect(again.outcome, CreateOutcome.exists);
      expect(again.folder, isNull);
    });

    test('madeFolderSame: whatever is in the folder; not another folder, nor one without an identity', () async {
      final made = await make('a');
      File(p('a${sep}x.txt')).writeAsStringSync('x');
      expect(madeFolderSame(made), isTrue);
      Directory(p('a')).renameSync(p('a.moved'));
      Directory(p('a')).createSync();
      expect(madeFolderSame(made), isFalse);
      debugNoFolderIdentity = true;
      expect(madeFolderSame(await make('b')), isFalse);
    });

    test('removeMadeFolderIfIntact removes only the same, empty folder, and only while allowed', () async {
      final made = await make('a');
      expect(await removeMadeFolderIfIntact(made, stillAllowed: () => false), isFalse);
      final f = File(p('a${sep}x.txt'))..writeAsStringSync('x');
      expect(await removeMadeFolderIfIntact(made), isFalse);
      expect(f.readAsStringSync(), 'x');
      f.deleteSync();
      Directory(p('a')).renameSync(p('a.moved'));
      Directory(p('a')).createSync();
      expect(await removeMadeFolderIfIntact(made), isFalse);
      expect(Directory(p('a')).existsSync(), isTrue);
      Directory(p('a')).deleteSync();
      Directory(p('a.moved')).renameSync(p('a'));
      expect(await removeMadeFolderIfIntact(made), isTrue);
      expect(Directory(p('a')).existsSync(), isFalse);
    });

    test('createFolderExclusiveMade makes nothing when stillAllowed says no', () async {
      final made = await createFolderExclusiveMade(p('a'), stillAllowed: () => false);
      expect(made.outcome, CreateOutcome.busy);
      expect(made.folder, isNull);
      expect(Directory(p('a')).existsSync(), isFalse);
    });

    for (final identity in [true, false]) {
      test('removeEmptyFolder removes a plain, empty folder ${identity ? '' : 'with no identity '}only while allowed', () async {
        debugNoFolderIdentity = !identity;
        Directory(p('a')).createSync();
        expect(await removeEmptyFolder(p('a'), stillAllowed: () => false), isFalse);
        expect(plainFolder(p('a')), isTrue);
        final f = File(p('a${sep}x.txt'))..writeAsStringSync('x');
        expect(await removeEmptyFolder(p('a')), isFalse);
        expect(f.readAsStringSync(), 'x');
        f.deleteSync();
        expect(await removeEmptyFolder(p('a')), isTrue);
        expect(Directory(p('a')).existsSync(), isFalse);
        expect(await removeEmptyFolder(p('a')), isFalse, reason: 'nothing there');
        expect(plainFolder(p('a')), isFalse);
      });
    }

    test('removeEmptyFolder leaves a link to an empty folder, and a file, as they are', () async {
      File(p('f')).writeAsStringSync('f');
      expect(await removeEmptyFolder(p('f')), isFalse);
      expect(File(p('f')).readAsStringSync(), 'f');
      Directory(p('target')).createSync();
      if (!linkTo(p('a'), p('target'))) {
        markTestSkipped('links can not be made here');
        return;
      }
      expect(await removeEmptyFolder(p('a')), isFalse);
      expect(plainFolder(p('a')), isFalse);
      expect(Link(p('a')).existsSync(), isTrue);
    });

    test('a check that no longer holds makes no folder (busy) and removes none', () async {
      final ended = captureCoordinationCheck([dir.path]).also(() => false);
      expect((await createFolderExclusiveMade(p('a'), expect: ended)).outcome, CreateOutcome.busy);
      expect(Directory(p('a')).existsSync(), isFalse);

      final made = (await createFolderExclusiveMade(p('a'), expect: captureCoordinationCheck([dir.path]))).folder!;
      await expectLater(removeMadeFolderIfIntact(made, expect: ended), throwsA(isA<StorageBusy>()));
      await expectLater(removeEmptyFolder(p('a'), expect: ended), throwsA(isA<StorageBusy>()));
      expect(Directory(p('a')).existsSync(), isTrue);
      expect(await removeMadeFolderIfIntact(made, expect: captureCoordinationCheck([dir.path])), isTrue);
    });
  });
}

void main() => runWithAndWithoutCoordinator(suite);

// Windows: opens [path] for reading with no share mode at all (so a rename or
// delete of it fails with a sharing violation) and returns the handle.
int _holdWithoutDeleteShare(String path) {
  final create = DynamicLibrary.open('kernel32.dll').lookupFunction<
    IntPtr Function(Pointer<Uint16>, Uint32, Uint32, Pointer<Void>, Uint32, Uint32, Pointer<Void>),
    int Function(Pointer<Uint16>, int, int, Pointer<Void>, int, int, Pointer<Void>)
  >('CreateFileW');
  final name = allocWide(windowsPath(path));
  try {
    // GENERIC_READ, share none, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL.
    final h = create(name, 0x80000000, 0, nullptr, 3, 0x80, nullptr);
    expect(h, isNot(-1), reason: 'the file could be opened');
    return h;
  } finally {
    freeNative(name.cast());
  }
}

void _closeHandle(int handle) {
  DynamicLibrary.open('kernel32.dll').lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle')(handle);
}
