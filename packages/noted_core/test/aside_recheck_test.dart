// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The aside re-check of replaceIfUnchanged and deleteFileIfMatches (steps V1 to
// V5 of the 2026-11-15 design): a fake sync swaps the verified aside, in the
// seams, between the verify and the delete.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths, debugMarkDataless;
import 'package:noted_core/src/storage/drop_verified.dart' show DropKind, dropVerified, noStampsHere;
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugPublishAsAndroid, nonLinkPublisher;
import 'package:noted_core/src/storage/file_stamp.dart' show publicationIdentity;
import 'support/coordination_support.dart';
import 'support/page_save.dart';

/// A file whose next [stat] throws when [fail] says so (a sync client holding
/// it for a moment); everything the library calls is forwarded.
class _StatFile implements File {
  _StatFile(this._f, this.fail);

  final File _f;
  final bool Function() fail;

  @override
  String get path => _f.path;

  @override
  File get absolute => _f.absolute;

  @override
  Future<FileStat> stat() {
    if (fail()) throw const FileSystemException('injected hold');
    return _f.stat();
  }

  @override
  Future<Uint8List> readAsBytes() => _f.readAsBytes();

  @override
  Uint8List readAsBytesSync() => _f.readAsBytesSync();

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) =>
      _f.openSync(mode: mode);

  @override
  Future<int> length() => _f.length();

  @override
  Stream<List<int>> openRead([int? start, int? end]) => _f.openRead(start, end);

  @override
  Future<File> rename(String newPath) => _f.rename(newPath);

  @override
  void deleteSync({bool recursive = false}) =>
      _f.deleteSync(recursive: recursive);

  @override
  Future<bool> exists() => _f.exists();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// A file whose [openSync] gives a handle that runs [onClose] right after it is
/// closed: what another process does once a read has finished (R-1).
class _CloseHookFile implements File {
  _CloseHookFile(this._f, this.onClose);

  final File _f;
  final void Function() onClose;

  @override
  String get path => _f.path;

  @override
  File get absolute => _f.absolute;

  @override
  bool existsSync() => _f.existsSync();

  @override
  FileStat statSync() => _f.statSync();

  @override
  int lengthSync() => _f.lengthSync();

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) =>
      _CloseHookRaf(_f.openSync(mode: mode), onClose);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _CloseHookRaf implements RandomAccessFile {
  _CloseHookRaf(this._r, this.onClose);

  final RandomAccessFile _r;
  final void Function() onClose;

  @override
  int readIntoSync(List<int> buffer, [int start = 0, int? end]) =>
      _r.readIntoSync(buffer, start, end);

  @override
  Uint8List readSync(int count) => _r.readSync(count);

  @override
  int lengthSync() => _r.lengthSync();

  @override
  void closeSync() {
    _r.closeSync();
    onClose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// A file whose synchronous read runs [onRead], then fails as a lock does;
/// everything else the library calls is forwarded (VR-2).
class _FailingReadFile extends _StatFile {
  _FailingReadFile(File f, this.onRead) : super(f, () => false);

  final void Function() onRead;

  @override
  Uint8List readAsBytesSync() {
    onRead();
    throw const FileSystemException('injected hold');
  }
}

void suite() {
  late Directory dir;

  setUp(
    () async => dir = await Directory.systemTemp.createTemp('noted_recheck'),
  );
  tearDown(() async => dir.delete(recursive: true));

  String p(String n) => '${dir.path}${Platform.pathSeparator}$n';
  List<String> names() =>
      dir.listSync().map((f) => f.path.split(RegExp(r'[\\/]')).last).toList()
        ..sort();
  List<String> recovered() =>
      names().where((n) => n.contains('-recovered-')).toList();
  File tmpFile() => File(p('a.tmp'))..writeAsBytesSync([7, 8]);
  void seed() => File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
  bool redundant() {
    try {
      final b = File(p('b.bin')).readAsBytesSync();
      return b.length == 3 && b[0] == 1 && b[1] == 2 && b[2] == 3;
    } on FileSystemException {
      return false;
    }
  }

  group('save (replaceIfUnchanged)', () {
    test('7. no swap: the aside is gone and nothing is left over', () async {
      seed();
      final r = await replaceIfUnchanged(tmpFile(), p('a.bin'), [1, 2, 3]);
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(r.keptPath, isNull);
      expect(names(), ['a.bin']);
    });

    test(
      '1. aside rewritten at beforeAsideDelete: kept as a -recovered- copy',
      () async {
        seed();
        final r = await replaceIfUnchanged(
          tmpFile(),
          p('a.bin'),
          [1, 2, 3],
          beforeAsideDelete: (path) async =>
              File(path).writeAsBytesSync([9, 9, 9, 9]),
        );
        expect(r.outcome, ReplaceOutcome.replaced);
        expect(File(p('a.bin')).readAsBytesSync(), [7, 8]);
        expect(File(r.keptPath!).readAsBytesSync(), [9, 9, 9, 9]);
        expect(r.keptPath, contains('-recovered-'));
        expect(names(), hasLength(2));
      },
    );

    test(
      '1. aside rewritten at the .cas-old name in afterRead: kept',
      () async {
        seed();
        final r = await replaceIfUnchanged(
          tmpFile(),
          p('a.bin'),
          [1, 2, 3],
          afterRead: () {
            final aside = dir
                .listSync()
                .map((f) => f.path)
                .singleWhere((s) => s.endsWith(asideSuffix));
            File(aside).writeAsBytesSync([9, 9, 9, 9]);
          },
        );
        expect(r.outcome, ReplaceOutcome.replaced);
        expect(File(r.keptPath!).readAsBytesSync(), [9, 9, 9, 9]);
        expect(File(p('a.bin')).readAsBytesSync(), [7, 8]);
      },
    );

    test('2. drop file rewritten at beforeFinalCheck: kept', () async {
      seed();
      final r = await replaceIfUnchanged(tmpFile(), p('a.bin'), [
        1,
        2,
        3,
      ], beforeFinalCheck: (path) async => File(path).writeAsBytesSync([9, 9]));
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(r.keptPath, contains('-recovered-'));
      expect(File(r.keptPath!).readAsBytesSync(), [9, 9]);
      expect(names(), hasLength(2));
    });

    test(
      '2. a late file at the old name (V5): kept, and the drop file deleted',
      () async {
        seed();
        late String old;
        final r = await replaceIfUnchanged(
          tmpFile(),
          p('a.bin'),
          [1, 2, 3],
          beforeAsideDelete: (path) async => old = path,
          beforeFinalCheck: (_) async => File(old).writeAsBytesSync([5, 5]),
        );
        expect(r.outcome, ReplaceOutcome.replaced);
        expect(r.keptPath, contains('-recovered-'));
        expect(File(r.keptPath!).readAsBytesSync(), [5, 5]);
        expect(r.alsoKept, isEmpty);
        expect(File(old).existsSync(), isFalse);
        expect(names(), hasLength(2));
      },
    );

    test('2. both a swapped drop file and a late file: first is keptPath, second alsoKept', () async {
      seed();
      late String old;
      final r = await replaceIfUnchanged(
        tmpFile(),
        p('a.bin'),
        [1, 2, 3],
        beforeAsideDelete: (path) async => old = path,
        beforeFinalCheck: (drop) async {
          File(drop).writeAsBytesSync([9, 9]);
          File(old).writeAsBytesSync([5, 5]);
        },
      );
      expect(File(r.keptPath!).readAsBytesSync(), [9, 9]);
      expect(r.alsoKept, hasLength(1));
      expect(File(r.alsoKept.single).readAsBytesSync(), [5, 5]);
      expect(recovered(), hasLength(2));
    });

    test('3. drop file replaced after the read (second stat): kept', () async {
      seed();
      final r = await replaceIfUnchanged(
        tmpFile(),
        p('a.bin'),
        [1, 2, 3],
        afterFinalRead: (path) async =>
            File(path).writeAsBytesSync([9, 9, 9, 9, 9]),
      );
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(File(r.keptPath!).readAsBytesSync(), [9, 9, 9, 9, 9]);
    });

    test('3. the same by identity', () async {
      seed();
      final r = await replaceIfUnchanged(
        tmpFile(),
        p('a.bin'),
        null,
        identity: ContentIdentity.ofBytes([1, 2, 3]),
        afterFinalRead: (path) async =>
            File(path).writeAsBytesSync([9, 9, 9, 9, 9]),
      );
      expect(File(r.keptPath!).readAsBytesSync(), [9, 9, 9, 9, 9]);
    });

    test('6. the aside gone at V1: nothing kept, replaced', () async {
      seed();
      final r = await replaceIfUnchanged(tmpFile(), p('a.bin'), [
        1,
        2,
        3,
      ], beforeAsideDelete: (path) async => File(path).deleteSync());
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(r.keptPath, isNull);
      expect(names(), ['a.bin']);
    });

    test('6. the drop file turned into a directory: nothing deleted', () async {
      seed();
      final r = await replaceIfUnchanged(
        tmpFile(),
        p('a.bin'),
        [1, 2, 3],
        beforeFinalCheck: (path) async {
          File(path).deleteSync();
          Directory(path).createSync();
          File('$path${Platform.pathSeparator}x').writeAsBytesSync([1]);
        },
      );
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(r.keptPath, isNotNull);
      final dirs = dir.listSync().whereType<Directory>().toList();
      expect(dirs, hasLength(1));
      expect(
        File('${dirs.single.path}${Platform.pathSeparator}x').existsSync(),
        isTrue,
      );
    });
  });

  group('delete (deleteFileIfMatches)', () {
    for (final byIdentity in [false, true]) {
      final how = byIdentity ? 'identity' : 'bytes';
      Future<DeleteResult> del({
        Future<void> Function(String)? beforeAsideDelete,
        Future<void> Function(String)? beforeFinalCheck,
        Future<void> Function(String)? afterFinalRead,
        bool Function()? stillRedundant,
      }) => deleteFileIfMatches(
        p('a.bin'),
        bytes: byIdentity ? null : [1, 2, 3],
        identity: byIdentity ? ContentIdentity.ofBytes([1, 2, 3]) : null,
        beforeAsideDelete: beforeAsideDelete,
        beforeFinalCheck: beforeFinalCheck,
        afterFinalRead: afterFinalRead,
        stillRedundant: stillRedundant,
      );

      test('7. no swap deletes and leaves nothing ($how)', () async {
        seed();
        expect((await del()).deleted, isTrue);
        expect(names(), isEmpty);
      });

      test(
        '4. a swap at beforeAsideDelete is put back at the target ($how)',
        () async {
          seed();
          final r = await del(
            beforeAsideDelete: (path) async =>
                File(path).writeAsBytesSync([9, 9, 9, 9]),
          );
          expect(r.outcome, DeleteOutcome.changed);
          expect(File(p('a.bin')).readAsBytesSync(), [9, 9, 9, 9]);
          expect(names(), ['a.bin']);
        },
      );

      test('4. a swap at beforeFinalCheck is put back ($how)', () async {
        seed();
        final r = await del(
          beforeFinalCheck: (path) async =>
              File(path).writeAsBytesSync([9, 9, 9, 9]),
        );
        expect(r.outcome, DeleteOutcome.changed);
        expect(File(p('a.bin')).readAsBytesSync(), [9, 9, 9, 9]);
        expect(names(), ['a.bin']);
      });

      test(
        '4. a swap after the read (second stat) is put back ($how)',
        () async {
          seed();
          final r = await del(
            afterFinalRead: (path) async =>
                File(path).writeAsBytesSync([9, 9, 9, 9, 9]),
          );
          expect(r.outcome, DeleteOutcome.changed);
          expect(File(p('a.bin')).readAsBytesSync(), [9, 9, 9, 9, 9]);
        },
      );

      test(
        '4. a swap with the target taken meanwhile: changedKept ($how)',
        () async {
          seed();
          final r = await del(
            beforeFinalCheck: (path) async {
              File(path).writeAsBytesSync([9, 9, 9, 9]);
              File(p('a.bin')).writeAsBytesSync([4]);
            },
          );
          expect(r.outcome, DeleteOutcome.changedKept);
          expect(r.keptPath, contains('-recovered-'));
          expect(File(r.keptPath!).readAsBytesSync(), [9, 9, 9, 9]);
          expect(File(p('a.bin')).readAsBytesSync(), [4]);
        },
      );

      test(
        '6. the aside gone at V1: absent, or changed if the target is occupied ($how)',
        () async {
          seed();
          var r = await del(
            beforeAsideDelete: (path) async => File(path).deleteSync(),
          );
          expect(r.outcome, DeleteOutcome.absent);
          expect(names(), isEmpty);
          seed();
          r = await del(
            beforeAsideDelete: (path) async {
              File(path).deleteSync();
              File(p('a.bin')).writeAsBytesSync([4]);
            },
          );
          expect(r.outcome, DeleteOutcome.changed);
          expect(File(p('a.bin')).readAsBytesSync(), [4]);
        },
      );
    }

    test(
      '4. a late file at the old name is put back at the free target',
      () async {
        seed();
        late String old;
        final r = await deleteFileIfMatches(
          p('a.bin'),
          bytes: [1, 2, 3],
          beforeAsideDelete: (path) async => old = path,
          beforeFinalCheck: (_) async => File(old).writeAsBytesSync([5, 5]),
        );
        expect(r.outcome, DeleteOutcome.changed);
        expect(File(p('a.bin')).readAsBytesSync(), [5, 5]);
        expect(names(), ['a.bin']);
      },
    );

    test('6. the drop file is a directory: kept, never deleted', () async {
      seed();
      final r = await deleteFileIfMatches(
        p('a.bin'),
        bytes: [1, 2, 3],
        beforeFinalCheck: (path) async {
          File(path).deleteSync();
          Directory(path).createSync();
        },
      );
      expect(r.deleted, isFalse);
      expect(dir.listSync().whereType<Directory>(), hasLength(1));
    });

    test('5. the redundant copy replaced at beforeFinalCheck: aside put back, changed', () async {
      seed();
      File(p('b.bin')).writeAsBytesSync([1, 2, 3]);
      final r = await deleteFileIfMatches(
        p('a.bin'),
        bytes: [1, 2, 3],
        stillRedundant: redundant,
        beforeFinalCheck: (_) async => File(p('b.bin')).writeAsBytesSync([0]),
      );
      expect(r.outcome, DeleteOutcome.changed);
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
      expect(names(), ['a.bin', 'b.bin']);
    });

    test('5. the redundant copy replaced at afterFinalRead: aside put back, changed', () async {
      seed();
      File(p('b.bin')).writeAsBytesSync([1, 2, 3]);
      final r = await deleteFileIfMatches(
        p('a.bin'),
        bytes: [1, 2, 3],
        stillRedundant: redundant,
        afterFinalRead: (_) async => File(p('b.bin')).deleteSync(),
      );
      // The sync check above throws on a missing file; it must not delete.
      expect(r.deleted, isFalse);
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
    });
  });

  group('a late file with the drop file vanished or stuck (V5 on every way out)', () {
    test(
      'replace: the drop file vanished at the re-check: the late file is kept',
      () async {
        seed();
        late String old;
        final r = await replaceIfUnchanged(
          tmpFile(),
          p('a.bin'),
          [1, 2, 3],
          beforeAsideDelete: (path) async => old = path,
          beforeFinalCheck: (drop) async {
            File(drop).deleteSync();
            File(old).writeAsBytesSync([5, 5]);
          },
        );
        expect(r.outcome, ReplaceOutcome.replaced);
        expect(r.keptPath, contains('-recovered-'));
        expect(File(r.keptPath!).readAsBytesSync(), [5, 5]);
        expect(File(old).existsSync(), isFalse);
        expect(names(), hasLength(2));
      },
    );

    test('delete: the drop file vanished at the re-check: the late file goes back to the target', () async {
      seed();
      late String old;
      final r = await deleteFileIfMatches(
        p('a.bin'),
        bytes: [1, 2, 3],
        beforeAsideDelete: (path) async => old = path,
        beforeFinalCheck: (drop) async {
          File(drop).deleteSync();
          File(old).writeAsBytesSync([5, 5]);
        },
      );
      expect(r.outcome, DeleteOutcome.changed);
      expect(File(p('a.bin')).readAsBytesSync(), [5, 5]);
      expect(names(), ['a.bin']);
    });

    // An open handle stops the unlink on Windows only.
    final windows = Platform.isWindows;

    test(
      'replace: the delete fails with a late file: both are kept',
      () async {
        seed();
        late String old;
        RandomAccessFile? hold;
        final r = await replaceIfUnchanged(
          tmpFile(),
          p('a.bin'),
          [1, 2, 3],
          beforeAsideDelete: (path) async => old = path,
          beforeFinalCheck: (drop) async {
            hold = File(drop).openSync();
            File(old).writeAsBytesSync([5, 5]);
          },
        );
        hold!.closeSync();
        expect(r.outcome, ReplaceOutcome.replaced);
        expect(File(r.keptPath!).readAsBytesSync(), [
          1,
          2,
          3,
        ], reason: 'the stuck verified file');
        expect(r.alsoKept, hasLength(1));
        expect(r.alsoKept.single, contains('-recovered-'));
        expect(File(r.alsoKept.single).readAsBytesSync(), [5, 5]);
      },
      skip: windows
          ? false
          : 'needs a delete that fails (open handle, Windows)',
    );

    test(
      'delete: the delete fails with a late file: the late file is back at the target, the error names the other',
      () async {
        seed();
        late String old;
        RandomAccessFile? hold;
        await expectLater(
          deleteFileIfMatches(
            p('a.bin'),
            bytes: [1, 2, 3],
            beforeAsideDelete: (path) async => old = path,
            beforeFinalCheck: (drop) async {
              hold = File(drop).openSync();
              File(old).writeAsBytesSync([5, 5]);
            },
          ),
          throwsA(isA<FileSystemException>()),
        );
        hold!.closeSync();
        expect(File(p('a.bin')).readAsBytesSync(), [5, 5]);
        expect(File(old).existsSync(), isFalse);
      },
      skip: windows
          ? false
          : 'needs a delete that fails (open handle, Windows)',
    );

    test(
      'delete: the delete fails with a late file and the target taken: the error carries both kept paths',
      () async {
        seed();
        late String old;
        late String dropPath;
        RandomAccessFile? hold;
        Object? error;
        try {
          await deleteFileIfMatches(
            p('a.bin'),
            bytes: [1, 2, 3],
            beforeAsideDelete: (path) async => old = path,
            beforeFinalCheck: (drop) async {
              dropPath = drop;
              hold = File(drop).openSync();
              File(old).writeAsBytesSync([5, 5]);
              File(p('a.bin')).writeAsBytesSync([4]);
            },
          );
        } on Object catch (e) {
          error = e;
        }
        hold!.closeSync();
        expect(error, isA<KeptFileSystemException>());
        final kept = (error as KeptFileSystemException).keptPaths;
        expect(kept, contains(dropPath));
        final recovered = kept.singleWhere((k) => k.contains('-recovered-'));
        expect(File(recovered).readAsBytesSync(), [5, 5]);
        expect(File(p('a.bin')).readAsBytesSync(), [4]);
        expect(error.message, contains(recovered));
      },
      skip: windows
          ? false
          : 'needs a delete that fails (open handle, Windows)',
    );
  });

  group('V2 retries a brief I/O error before keeping the file', () {
    test(
      'a stat that fails once, then succeeds: replace deletes normally',
      () async {
        seed();
        final tmp = tmpFile();
        var failed = false;
        final r = await IOOverrides.runZoned(
          () => replaceIfUnchanged(tmp, p('a.bin'), [1, 2, 3]),
          createFile: (path) => _StatFile(Zone.root.run(() => File(path)), () {
            if (failed || !path.endsWith(verifiedSuffix)) return false;
            return failed = true;
          }),
        );
        expect(failed, isTrue);
        expect(r.outcome, ReplaceOutcome.replaced);
        expect(r.keptPath, isNull);
        expect(names(), ['a.bin']);
      },
    );

    test(
      'a stat that fails once, then succeeds: delete deletes normally',
      () async {
        seed();
        var failed = false;
        final r = await IOOverrides.runZoned(
          () => deleteFileIfMatches(p('a.bin'), bytes: [1, 2, 3]),
          createFile: (path) => _StatFile(Zone.root.run(() => File(path)), () {
            if (failed || !path.endsWith(verifiedSuffix)) return false;
            return failed = true;
          }),
        );
        expect(failed, isTrue);
        expect(r.deleted, isTrue);
        expect(names(), isEmpty);
      },
    );
  });

  group('the final full-content read (equal length, time put back)', () {
    // Rewrites [path] with other bytes of the same length and puts the
    // modified time back: only a read of the content can see it.
    Future<void> Function(String) sneak(List<int> bytes) {
      DateTime? time;
      return (path) async {
        final f = File(path);
        time ??= f.lastModifiedSync();
        f.writeAsBytesSync(bytes);
        f.setLastModifiedSync(time!);
      };
    }

    List<List<int>> allBytes() => [
      for (final f in dir.listSync().whereType<File>()) f.readAsBytesSync(),
    ];

    test('replace by bytes: kept as -recovered-', () async {
      seed();
      final r = await replaceIfUnchanged(
        tmpFile(),
        p('a.bin'),
        [1, 2, 3],
        afterFinalRead: sneak([9, 9, 9]),
      );
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(r.keptPath, contains('-recovered-'));
      expect(File(r.keptPath!).readAsBytesSync(), [9, 9, 9]);
    });

    test('replace by identity: kept as -recovered-', () async {
      seed();
      final r = await replaceIfUnchanged(
        tmpFile(),
        p('a.bin'),
        null,
        identity: ContentIdentity.ofBytes([1, 2, 3]),
        afterFinalRead: sneak([9, 9, 9]),
      );
      expect(File(r.keptPath!).readAsBytesSync(), [9, 9, 9]);
    });

    for (final byIdentity in [false, true]) {
      test('delete by ${byIdentity ? 'identity' : 'bytes'}: put back', () async {
        seed();
        final r = await deleteFileIfMatches(
          p('a.bin'),
          bytes: byIdentity ? null : [1, 2, 3],
          identity: byIdentity ? ContentIdentity.ofBytes([1, 2, 3]) : null,
          afterFinalRead: sneak([9, 9, 9]),
        );
        expect(r.deleted, isFalse);
        expect(allBytes(), [
          [9, 9, 9],
        ]);
      });
    }

    test('a lock held for one try only is redone: deleted, no -recovered-', () async {
      seed();
      RandomAccessFile? hold;
      var calls = 0;
      final r = await deleteFileIfMatches(
        p('a.bin'),
        bytes: [1, 2, 3],
        afterFinalRead: (path) async {
          if (++calls > 1) return;
          hold = File(path).openSync()..lockSync(FileLock.exclusive);
          Timer(const Duration(milliseconds: 40), () {
            hold!.closeSync();
            hold = null;
          });
        },
      );
      hold?.closeSync();
      expect(calls, greaterThan(1));
      expect(r.deleted, isTrue);
      expect(names(), isEmpty);
    }, skip: Platform.isWindows ? false : 'needs a read that fails (lock, Windows)');

    test('a lock held for every try: kept, never deleted', () async {
      seed();
      RandomAccessFile? hold;
      DeleteResult? r;
      Object? error;
      try {
        r = await deleteFileIfMatches(
          p('a.bin'),
          bytes: [1, 2, 3],
          afterFinalRead: (path) async {
            hold ??= File(path).openSync()..lockSync(FileLock.exclusive);
          },
        );
      } on Object catch (e) {
        error = e;
      }
      hold?.closeSync();
      expect(r?.deleted ?? false, isFalse, reason: '$error');
      expect(allBytes(), [
        [1, 2, 3],
      ]);
    }, skip: Platform.isWindows ? false : 'needs a read that fails (lock, Windows)');

    test('truncated after the read: kept', () async {
      seed();
      final r = await deleteFileIfMatches(
        p('a.bin'),
        identity: ContentIdentity.ofBytes([1, 2, 3]),
        afterFinalRead: (path) async => File(path).writeAsBytesSync([1]),
      );
      expect(r.deleted, isFalse);
      expect(allBytes(), [
        [1],
      ]);
    });

    test('a drop that is not downloaded at the final read: kept', () async {
      seed();
      addTearDown(() => debugDatalessPaths = null);
      final r = await deleteFileIfMatches(
        p('a.bin'),
        bytes: [1, 2, 3],
        afterFinalRead: (path) async => debugMarkDataless(path),
      );
      expect(r.deleted, isFalse);
      debugDatalessPaths = null;
      expect(allBytes(), [
        [1, 2, 3],
      ]);
    });
  });

  // R-2 (area-data-integrity 2026-12-20): a page file's verified aside is
  // dropped only while the target still holds exactly what was published.
  // A is the page before, P the publication, T the target at the drop.
  group('R-2: the publication is re-checked before a page\'s aside goes', () {
    const a = [1, 2, 3];
    const pub = [7, 8];
    String t() => p('a.canvas');
    File tmpPage() => File(p('a.tmp'))..writeAsBytesSync(pub);
    void seedPage() => File(t()).writeAsBytesSync(a);
    List<String> copies(String label) => names().where((n) => n.contains('-$label-')).toList();
    Future<ReplaceResult> save({
      Future<void> Function(String aside)? atDrop,
      Future<void> Function(String drop)? afterFinalRead,
      bool Function()? stillRedundant,
      bool byIdentity = false,
    }) => replaceIfUnchanged(
      tmpPage(),
      t(),
      byIdentity ? null : a,
      identity: byIdentity ? ContentIdentity.ofBytes(a) : null,
      beforeAsideDelete: atDrop,
      afterFinalRead: afterFinalRead,
      stillRedundant: stillRedundant,
    );
    Future<void> Function(String) older() => (_) async => File(t()).writeAsBytesSync(a);

    // Verification R-2 (V-2): the publication confirmed in the first try, then
    // the drop's final read throws; the page is put back during the wait, and
    // the retry's reads keep failing. The first try's verdict must not stand.
    test('V-2: a retry that never reaches the publication check: unconfirmed, the file kept', () async {
      final aside = File(p('a.aside'))..writeAsBytesSync(a);
      var published = true;
      var finalReads = 0;
      var reads = 0;
      final r = await dropVerified(
        aside,
        p('a.drop'),
        (f) async {
          if (++reads > 1) throw const FileSystemException('held');
          return true;
        },
        (f) {
          finalReads++;
          Timer.run(() => published = false);
          throw const FileSystemException('held');
        },
        publicationHolds: () => published,
      );
      expect(finalReads, 1);
      expect(published, isFalse, reason: 'the page was put back during the wait');
      expect(r.kind, DropKind.keep);
      expect(r.publicationHeld, isNot(isTrue));
      expect(File(p('a.drop')).readAsBytesSync(), a);
    });

    // Verification 2, R-2 (VR-2): a throw after the publication was confirmed
    // and before the last identity check leaves it unconfirmed, on every way
    // out: the exhausted reads, and any other error of the drop's read or of
    // stillRedundant. The page is put back to its older version at the throw.
    for (final stamps in [true, false]) {
      final how = stamps ? 'stamps' : 'no stampOf';
      for (final (name, error, throwsAt, inRedundant) in <(String, Object, int, bool)>[
        ('all four final reads fail, the page replaced during the fourth', const FileSystemException('held'), 4, false),
        ('the final read fails for good, the page replaced during it', StateError('read'), 1, false),
        ('stillRedundant throws, the page replaced during it', StateError('redundant'), 1, true),
      ]) {
        test('VR-2 ($how): $name: unconfirmed, the file kept', () async {
          seedPage();
          File(t()).writeAsBytesSync(pub);
          final aside = File(p('a.aside'))..writeAsBytesSync(a);
          var calls = 0;
          Never fail() {
            if (++calls == throwsAt) File(t()).writeAsBytesSync(a);
            throw error;
          }

          final r = await dropVerified(
            aside,
            p('a.drop'),
            (_) async => true,
            (_) => inRedundant ? true : fail(),
            stillRedundant: inRedundant ? () => fail() : null,
            publicationHolds: () => ContentIdentity.ofFileSync(t()) == ContentIdentity.ofBytes(pub),
            publicationPath: stamps ? t() : null,
            stampOf: stamps ? publicationIdentity : null,
          );
          expect(calls, throwsAt);
          expect(File(t()).readAsBytesSync(), a, reason: 'the page was put back');
          expect(r.kind, DropKind.keep);
          expect(r.publicationHeld, isFalse);
          expect(r.asideVerified, isFalse);
          expect(File(p('a.drop')).readAsBytesSync(), a);
        });
      }
    }

    test('VR-2: a save whose final reads all fail, the page replaced during the fourth: unconfirmed, the aside kept', () async {
      seedPage();
      var reads = 0;
      final r = await IOOverrides.runZoned(
        save,
        createFile: (path) {
          final f = Zone.root.run(() => File(path));
          if (!path.endsWith(verifiedSuffix)) return f;
          return _FailingReadFile(f, () {
            if (++reads == 4) Zone.root.run(() => File(t()).writeAsBytesSync(a));
          });
        },
      );
      expect(reads, 4);
      expect(File(t()).readAsBytesSync(), a, reason: 'the page was put back');
      expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
      expect(File(r.keptPath!).readAsBytesSync(), a);
    });

    test('exact publication (control): the aside is dropped, replaced', () async {
      seedPage();
      final r = await save();
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(r.keptPath, isNull);
      expect(names(), ['a.canvas']);
      expect(File(t()).readAsBytesSync(), pub);
    });

    for (final byIdentity in [false, true]) {
      test('older replacement (${byIdentity ? 'identity' : 'bytes'}): the verified aside is a conflict copy, superseded', () async {
        seedPage();
        final r = await save(atDrop: older(), byIdentity: byIdentity);
        expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
        expect(r.keptPath, contains('-conflict-'));
        expect(File(r.keptPath!).readAsBytesSync(), a);
        expect(File(t()).readAsBytesSync(), a, reason: 'the rival is untouched');
        expect(names(), hasLength(2));
      });
    }

    test('newer file containing the edit: still not proof, superseded', () async {
      seedPage();
      final r = await save(atDrop: (_) async => File(t()).writeAsBytesSync([7, 8, 9]));
      expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
      expect(File(r.keptPath!).readAsBytesSync(), a);
      expect(File(t()).readAsBytesSync(), [7, 8, 9]);
    });

    test('missing target: the aside is kept, superseded', () async {
      seedPage();
      final r = await save(atDrop: (_) async => File(t()).deleteSync());
      expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
      expect(File(r.keptPath!).readAsBytesSync(), a);
      expect(File(t()).existsSync(), isFalse);
    });

    test('unreadable target (a folder): the aside is kept, superseded', () async {
      seedPage();
      final r = await save(atDrop: (_) async {
        File(t()).deleteSync();
        Directory(t()).createSync();
      });
      expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
      expect(File(r.keptPath!).readAsBytesSync(), a);
      expect(Directory(t()).existsSync(), isTrue);
    });

    test('target not downloaded: the aside is kept, superseded', () async {
      seedPage();
      addTearDown(() => debugDatalessPaths = null);
      final r = await save(atDrop: (_) async => debugMarkDataless(t()));
      debugDatalessPaths = null;
      expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
      expect(File(r.keptPath!).readAsBytesSync(), a);
      expect(File(t()).readAsBytesSync(), pub);
    });

    test('same size, time put back: the content decides, superseded', () async {
      seedPage();
      final r = await save(atDrop: (_) async {
        final f = File(t());
        final time = f.lastModifiedSync();
        f.writeAsBytesSync([9, 9]);
        f.setLastModifiedSync(time);
      });
      expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
      expect(File(r.keptPath!).readAsBytesSync(), a);
      expect(File(t()).readAsBytesSync(), [9, 9]);
    });

    test('replaced after the last awaited seam (afterFinalRead): superseded', () async {
      seedPage();
      final r = await save(afterFinalRead: (_) async => File(t()).writeAsBytesSync(a));
      expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
      expect(File(r.keptPath!).readAsBytesSync(), a);
    });

    test('aside changed, exact target (control): a -recovered- copy, replaced', () async {
      seedPage();
      final r = await save(atDrop: (aside) async => File(aside).writeAsBytesSync([5, 5, 5, 5]));
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(r.keptPath, contains('-recovered-'));
      expect(File(r.keptPath!).readAsBytesSync(), [5, 5, 5, 5]);
    });

    test('aside changed and target replaced: the target row wins, a -recovered- copy, superseded', () async {
      seedPage();
      final r = await save(atDrop: (aside) async {
        File(aside).writeAsBytesSync([5, 5, 5, 5]);
        File(t()).writeAsBytesSync(a);
      });
      expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
      expect(r.keptPath, contains('-recovered-'));
      expect(File(r.keptPath!).readAsBytesSync(), [5, 5, 5, 5]);
      expect(File(t()).readAsBytesSync(), a);
    });

    test('aside missing, exact target (control): replaced, nothing kept', () async {
      seedPage();
      final r = await save(atDrop: (aside) async => File(aside).deleteSync());
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(r.keptPath, isNull);
    });

    test('aside missing and target replaced: superseded with nothing to keep', () async {
      seedPage();
      final r = await save(atDrop: (aside) async {
        File(aside).deleteSync();
        File(t()).writeAsBytesSync(a);
      });
      expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
      expect(r.keptPath, isNull);
      expect(r.alsoKept, isEmpty);
    });

    test('rename fails (exact target, control): replaced, the verified aside stays for the sweep', () async {
      seedPage();
      final r = await save(atDrop: (_) async => throw const FileSystemException('injected'));
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(r.keptPath, endsWith(verifiedSuffix));
    });

    test('rename fails and target replaced (interrupted cleanup): superseded; the sweep keeps it as a conflict copy', () async {
      seedPage();
      final r = await save(atDrop: (_) async {
        File(t()).writeAsBytesSync(a);
        throw const FileSystemException('injected');
      });
      expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
      expect(r.keptPath, endsWith(verifiedSuffix));
      expect(File(r.keptPath!).readAsBytesSync(), a);
      final swept = await sweepAsideFiles(dir);
      expect(swept.single, contains('-conflict-'));
      expect(File(swept.single).readAsBytesSync(), a);
      expect(names().where((n) => n.contains('.cas-')), isEmpty);
    });

    test('rollover control: stillRedundant false keeps a -recovered- copy, replaced', () async {
      seedPage();
      final r = await save(stillRedundant: () => false);
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(copies('recovered'), hasLength(1));
    });

    test('rollover with the target replaced: superseded', () async {
      seedPage();
      final r = await save(stillRedundant: () => false, atDrop: older());
      expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
      expect(File(r.keptPath!).readAsBytesSync(), a);
    });

    // Discovery R-1: the publication's read finishes on a handle whose name
    // another writer has taken meanwhile; the hash matches, the file does not.
    test('R-1: the target replaced right after the publication read: unconfirmed, the aside kept', () async {
      seedPage();
      var armed = false;
      var swapped = false;
      void swap() => Zone.root.run(() {
        final f = File(t());
        final time = f.lastModifiedSync();
        File('${t()}.swap')
          ..writeAsBytesSync([9, 9])
          ..setLastModifiedSync(time)
          ..renameSync(t());
        swapped = true;
      });
      final r = await IOOverrides.runZoned(
        () => save(afterFinalRead: (_) async => armed = true),
        createFile: (path) {
          final f = Zone.root.run(() => File(path));
          if (!armed || swapped || path != t()) return f;
          return _CloseHookFile(f, () {
            armed = false;
            swap();
          });
        },
      );
      expect(swapped, isTrue);
      expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
      expect(File(r.keptPath!).readAsBytesSync(), a, reason: 'the aside survives the doubt');
      expect(File(t()).readAsBytesSync(), [9, 9], reason: 'the rival is untouched');
    });

    test('R-1: identity in doubt: the aside is kept, unconfirmed (0128)', () async {
      seedPage();
      stampDoubtForTest = true;
      addTearDown(() => stampDoubtForTest = false);
      final r = await save();
      stampDoubtForTest = false;
      expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
      expect(File(r.keptPath!).readAsBytesSync(), a);
      expect(File(t()).readAsBytesSync(), pub, reason: 'published all the same');
    });

    test('stamped volume: a same-byte file swapped in during the read: unconfirmed, the aside kept', () async {
      seedPage();
      var armed = false;
      var swapped = false;
      // A whole second, so both files get exactly the same time.
      final time = DateTime.utc(2026, 1, 2, 3, 4, 5);
      void swap() => Zone.root.run(() {
        File('${t()}.swap')
          ..writeAsBytesSync(pub)
          ..setLastModifiedSync(time)
          ..renameSync(t());
        swapped = true;
      });
      final r = await IOOverrides.runZoned(
        () => save(afterFinalRead: (_) async {
          Zone.root.run(() => File(t()).setLastModifiedSync(time));
          armed = true;
        }),
        createFile: (path) {
          final f = Zone.root.run(() => File(path));
          if (!armed || swapped || path != t()) return f;
          return _CloseHookFile(f, () {
            armed = false;
            swap();
          });
        },
      );
      expect(swapped, isTrue);
      expect(File(t()).readAsBytesSync(), pub, reason: 'the bytes are what was published');
      expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
      expect(File(r.keptPath!).readAsBytesSync(), a);
    });

    group('a volume that gives no file stamps', () {
      setUp(() => noFileStampsForTest = true);
      tearDown(() => noFileStampsForTest = false);

      test('equal bytes: replaced, no conflict copy', () async {
        seedPage();
        final r = await save();
        expect(r.outcome, ReplaceOutcome.replaced);
        expect(r.keptPath, isNull);
        expect(names(), ['a.canvas']);
        expect(File(t()).readAsBytesSync(), pub);
      });

      test('different bytes: unconfirmed, the aside is a conflict copy', () async {
        seedPage();
        final r = await save(atDrop: (_) async => File(t()).writeAsBytesSync([9, 9]));
        expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
        expect(copies('conflict'), hasLength(1));
        expect(File(r.keptPath!).readAsBytesSync(), a);
        expect(File(t()).readAsBytesSync(), [9, 9], reason: 'the rival is untouched');
      });

      test('the page gone: unconfirmed, the aside is a conflict copy', () async {
        seedPage();
        final r = await save(atDrop: (_) async => File(t()).deleteSync());
        expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
        expect(File(r.keptPath!).readAsBytesSync(), a);
      });

      test('the aside changed: replaced, kept as a -recovered- copy', () async {
        seedPage();
        final r = await save(atDrop: (aside) async => File(aside).writeAsBytesSync([5, 5]));
        expect(r.outcome, ReplaceOutcome.replaced);
        expect(copies('recovered'), hasLength(1));
        expect(File(r.keptPath!).readAsBytesSync(), [5, 5]);
      });

      test('stillRedundant false: the aside is kept', () async {
        seedPage();
        final r = await save(stillRedundant: () => false);
        expect(r.outcome, ReplaceOutcome.replaced);
        expect(copies('recovered'), hasLength(1));
      });
    });

    // The answers in the order dropVerified asks for them: the publication
    // before and after its read, and at the unlink; the drop before its read
    // and at the unlink. A single answer stands for all.
    for (final (name, page, drop, held, dropped) in <(String, List<Object?>, List<Object?>, bool, bool)>[
      ('stamps throughout (control)', ['p'], ['d'], true, true),
      ('no stamps throughout', [noStampsHere], [noStampsHere], true, true),
      ('doubt throughout', [null], [null], false, false),
      ('a stamp, then none', ['p', noStampsHere], ['d'], false, false),
      ('none, then a stamp', [noStampsHere, 'p'], [noStampsHere], false, false),
      ('none, then doubt', [noStampsHere, null], [noStampsHere], false, false),
      ('none, a stamp at the unlink', [noStampsHere, noStampsHere, 'p'], [noStampsHere], false, false),
      ('a stamp, none at the unlink', ['p', 'p', noStampsHere], ['d'], false, false),
      ('the page none, the aside a stamp', [noStampsHere], ['d'], false, false),
      ('the page none, the aside a stamp at the unlink', [noStampsHere], [noStampsHere, noStampsHere, 'd'], false, false),
      ('the page a stamp, the aside none', ['p'], [noStampsHere], false, false),
      ('the page none, the aside in doubt', [noStampsHere], [null], true, false),
    ]) {
      test('stamp answers: $name: ${held ? 'confirmed' : 'unconfirmed'}, the aside ${dropped ? 'goes' : 'stays'}', () async {
        final aside = File(p('a.aside'))..writeAsBytesSync(a);
        var pages = 0, drops = 0;
        Object? next(List<Object?> of, int i) => of[i < of.length ? i : of.length - 1];
        final r = await dropVerified(
          aside,
          p('a.drop'),
          (_) async => true,
          (_) => true,
          publicationHolds: () => true,
          publicationPath: t(),
          stampOf: (path) => path == t()
              ? next(page, pages++)
              : path == p('a.drop')
              ? next(drop, drops++)
              : null,
        );
        expect(r.publicationHeld, held);
        expect(File(p('a.drop')).existsSync(), !dropped);
      });
    }

    test('V-2 with no stamps: a retry that never reaches the publication check: unconfirmed, the file kept', () async {
      final aside = File(p('a.aside'))..writeAsBytesSync(a);
      var reads = 0;
      final r = await dropVerified(
        aside,
        p('a.drop'),
        (f) async {
          if (++reads > 1) throw const FileSystemException('held');
          return true;
        },
        (f) => throw const FileSystemException('held'),
        publicationHolds: () => true,
        publicationPath: t(),
        stampOf: (_) => noStampsHere,
      );
      expect(r.publicationHeld, isFalse);
      expect(File(p('a.drop')).readAsBytesSync(), a);
    });

    // Discovery R-2: the long publication read comes before the aside's final
    // read and stillRedundant, so neither answer is stale at the unlink.
    String? dropIn() => dir
        .listSync()
        .map((f) => f.path)
        .where((n) => n.endsWith(verifiedSuffix))
        .firstOrNull;

    test('R-2: the aside rewritten during the publication read: kept as a -recovered- copy', () async {
      seedPage();
      var armed = false;
      storedReadObserver = (path) {
        if (!armed || path != t()) return;
        armed = false;
        File(dropIn()!).writeAsBytesSync([5, 5, 5]);
      };
      addTearDown(() => storedReadObserver = null);
      final r = await save(afterFinalRead: (_) async => armed = true);
      storedReadObserver = null;
      expect(armed, isFalse, reason: 'the publication was read after afterFinalRead');
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(r.keptPath, contains('-recovered-'));
      expect(File(r.keptPath!).readAsBytesSync(), [5, 5, 5]);
    });

    test('R-2: stillRedundant turns false during the publication read: the aside is kept', () async {
      seedPage();
      var armed = false;
      var redundant = true;
      storedReadObserver = (path) {
        if (!armed || path != t()) return;
        armed = false;
        redundant = false;
      };
      addTearDown(() => storedReadObserver = null);
      final r = await save(afterFinalRead: (_) async => armed = true, stillRedundant: () => redundant);
      storedReadObserver = null;
      expect(redundant, isFalse);
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(copies('recovered'), hasLength(1));
      expect(File(r.keptPath!).readAsBytesSync(), a);
    });

    // Discovery R-9: a retained second link of a kept copy (POSIX fallback) is
    // dropped only while the published copy still holds its bytes.
    test('R-9: the published copy replaced during the leftover link\'s check: the source survives the sweep', () async {
      seedPage();
      debugPublishAsAndroid = true;
      // A publisher that leaves its source behind, as a failed unlink does.
      nonLinkPublisher = (from, to, before, {retainLink = false}) {
        before?.call();
        if (File(to).existsSync()) return false;
        File(from).copySync(to);
        return true;
      };
      addTearDown(() {
        debugPublishAsAndroid = null;
        nonLinkPublisher = null;
        storedReadObserver = null;
      });
      var reads = 0;
      String? copy;
      storedReadObserver = (path) {
        if (path.contains('-conflict-')) copy = path;
        if (!path.endsWith(verifiedSuffix) || copy == null) return;
        // The second read of the dropped link is its final one: another
        // writer replaces the published copy just then.
        if (++reads == 2) File(copy!).writeAsBytesSync([6, 6]);
      };
      final r = await replaceIfUnchanged(
        tmpPage(),
        t(),
        a,
        beforePublish: () => File(t()).writeAsBytesSync([4, 4]),
      );
      storedReadObserver = null;
      debugPublishAsAndroid = null;
      nonLinkPublisher = null;
      expect(r.outcome, ReplaceOutcome.supersededKept);
      final left = names().where((n) => n.contains('.cas-')).toList();
      expect(left, hasLength(1), reason: 'the source was not dropped');
      expect(reads, greaterThanOrEqualTo(2));
      expect(File(r.keptPath!).readAsBytesSync(), [6, 6], reason: 'the copy was replaced');
      final swept = await sweepAsideFiles(dir);
      expect(swept.where((s) => File(s).readAsBytesSync().length == 3 && File(s).readAsBytesSync()[0] == 1), hasLength(1));
      expect(names().where((n) => n.contains('.cas-')), isEmpty);
    });

    test('a file that is not a page: the publication is checked too', () async {
      seed();
      final r = await replaceIfUnchanged(
        tmpFile(),
        p('a.bin'),
        [1, 2, 3],
        beforeAsideDelete: (_) async => File(p('a.bin')).writeAsBytesSync([1, 2, 3]),
      );
      expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
      expect(File(r.keptPath!).readAsBytesSync(), [1, 2, 3]);
    });
  });

  group('PageStore', () {
    test('saveIfUnchanged passes the seams through', () async {
      final store = PageStore(dir);
      final page = NotedPage.create(
        PageMeta.create(id: 'p1', title: 'Old', order: 0),
      );
      await store.save(page);
      final text = await store.readText('p1');
      var seen = false;
      final r = await store.saveIfUnchanged(
        NotedPage.create(PageMeta.create(id: 'p1', title: 'New', order: 0)),
        text,
        beforeFinalCheck: (path) async {
          seen = true;
          File(path).writeAsStringSync('swapped');
        },
      );
      expect(seen, isTrue);
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(File(r.keptPath!).readAsStringSync(), 'swapped');
    });
  });
}

void main() => runWithAndWithoutCoordinator(suite);
