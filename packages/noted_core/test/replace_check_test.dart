// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Run 2026-12-15-01, task 2c (R-10): the caller's coordination check rides
// with every destructive step of replaceIfUnchanged and deleteFileIfMatches,
// not only the entry of the coordinated call.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'support/coordination_support.dart';

void main() {
  late Directory dir;
  late String real;
  late RecordingCoordinator c;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('noted_check');
    real = dir.resolveSymbolicLinksSync();
    c = RecordingCoordinator();
    debugSharingRetryDelays = List.filled(4, Duration.zero);
    debugSharingAsWindows = true;
  });
  tearDown(() async {
    debugSharingRetryDelays = null;
    debugSharingAsWindows = null;
    debugBeforeCompare = null;
    debugResetCoordination();
    await dir.delete(recursive: true);
  });

  String p(String n) => '$real${Platform.pathSeparator}$n';
  List<String> names() => [for (final f in Directory(real).listSync()) f.path.split(RegExp(r'[\\/]')).last]..sort();
  FileSystemException busy(String path) => FileSystemException('busy', path, const OSError('', 32));
  bool isStorageBusy(Object e) => e is StorageBusy && e.reason == StorageBusyReason.coordination;

  group('replaceIfUnchanged', () {
    test('(a) a root registered while the compare awaits its read: busy before the target is moved aside', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      final check = captureCoordinationCheck([p('a.bin')]);
      expect(check.coordinated, isFalse);
      debugBeforeCompare = (t) {
        debugBeforeCompare = null;
        registerCoordinator(real, c);
      };
      await expectLater(
        replaceIfUnchanged(tmp, p('a.bin'), [1, 2, 3], expect: check),
        throwsA(predicate(isStorageBusy)),
      );
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
      expect(names(), ['a.bin', 'a.tmp']);
    });

    test('(b) the root released during a sharing-violation retry: the retry moves nothing', () async {
      registerCoordinator(real, c);
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      final check = captureCoordinationCheck([p('a.bin')]);
      var tries = 0;
      await expectLater(
        replaceIfUnchanged(
          tmp,
          p('a.bin'),
          [1, 2, 3],
          expect: check,
          beforeMoveAside: () {
            if (++tries > 1) return;
            unregisterCoordinator(real);
            throw busy(p('a.bin'));
          },
        ),
        throwsA(predicate(isStorageBusy)),
      );
      expect(tries, 1, reason: 'the second try asked the check first');
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
      expect(names(), ['a.bin', 'a.tmp']);
    });

    test('the root released between the last check and the rename (the hook): busy, nothing moved', () async {
      registerCoordinator(real, c);
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      await expectLater(
        replaceIfUnchanged(
          tmp,
          p('a.bin'),
          [1, 2, 3],
          expect: captureCoordinationCheck([p('a.bin')]),
          beforeMoveAside: () => unregisterCoordinator(real),
        ),
        throwsA(predicate(isStorageBusy)),
      );
      expect(names(), ['a.bin', 'a.tmp']);
    });

    test('the root released after the compare (afterRead): the aside is not renamed again and stays under its own name', () async {
      registerCoordinator(real, c);
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      Object? error;
      try {
        await replaceIfUnchanged(
          tmp,
          p('a.bin'),
          [1, 2, 3],
          expect: captureCoordinationCheck([p('a.bin')]),
          afterRead: () => unregisterCoordinator(real),
        );
      } on FileSystemException catch (e) {
        error = e;
      }
      expect(error, isA<FileSystemException>());
      expect(error, isNot(isA<StorageBusy>()), reason: 'says where the original is kept, as a refused publish does');
      expect('$error', contains('kept as'));
      expect(names().where((n) => n.endsWith(verifiedSuffix)), isEmpty, reason: '${names()}');
      final kept = names().where((n) => n.endsWith(asideSuffix)).toList();
      expect(kept, hasLength(1), reason: '${names()}');
      expect(File(p(kept.single)).readAsBytesSync(), [1, 2, 3]);
      expect(File(p('a.bin')).existsSync(), isFalse);
      expect(File(p('a.tmp')).existsSync(), isTrue);
    });

    test('the root released after the target was moved aside, before the publish: nothing is published, the original stays under an aside name', () async {
      registerCoordinator(real, c);
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      Object? error;
      try {
        await replaceIfUnchanged(
          tmp,
          p('a.bin'),
          [1, 2, 3],
          expect: captureCoordinationCheck([p('a.bin')]),
          beforePublish: () => unregisterCoordinator(real),
        );
      } on FileSystemException catch (e) {
        error = e;
      }
      expect(error, isA<FileSystemException>());
      expect('$error', contains('kept as'));
      expect(File(p('a.bin')).existsSync(), isFalse, reason: 'no OS call of this call touched the target after the release');
      final kept = names().where((n) => n.endsWith(verifiedSuffix)).toList();
      expect(kept, hasLength(1), reason: '${names()}');
      expect(File(p(kept.single)).readAsBytesSync(), [1, 2, 3], reason: 'the original is kept, never deleted');
      expect(File(p('a.tmp')).existsSync(), isTrue);
      // The next sweep puts it back (registered again, as a next life does).
      registerCoordinator(real, c);
      expect(await sweepAsideFiles(Directory(real), extension: '.bin'), [p('a.bin')]);
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3]);
    });

    test('the root released after the publish, before the aside drop: the new file stays, the verified aside is kept', () async {
      registerCoordinator(real, c);
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        [1, 2, 3],
        expect: captureCoordinationCheck([p('a.bin')]),
        beforeAsideDelete: (_) async => unregisterCoordinator(real),
      );
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(File(p('a.bin')).readAsBytesSync(), [7, 8]);
      expect(names().where((n) => n.endsWith(verifiedSuffix)), hasLength(1), reason: 'not deleted without the check');
    });

    test('R-2: a page replaced and the root released before the aside drop: unconfirmed, the verified aside is kept', () async {
      registerCoordinator(real, c);
      File(p('a.canvas')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      final r = await replaceIfUnchanged(
        tmp,
        p('a.canvas'),
        [1, 2, 3],
        expect: captureCoordinationCheck([p('a.canvas')]),
        beforeAsideDelete: (_) async {
          File(p('a.canvas')).writeAsBytesSync([1, 2, 3]);
          unregisterCoordinator(real);
        },
      );
      // A page publication that no longer holds is unconfirmed (design
      // t2-uncertain); supersededKept is only a failed exclusive publish.
      expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
      expect(r.keptPath, endsWith(verifiedSuffix), reason: 'no conflict copy is made without the check');
      expect(File(r.keptPath!).readAsBytesSync(), [1, 2, 3]);
      expect(File(p('a.canvas')).readAsBytesSync(), [1, 2, 3]);
    });

    test('the root released during the aside\'s final read: the verified aside is not unlinked', () async {
      registerCoordinator(real, c);
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        [1, 2, 3],
        expect: captureCoordinationCheck([p('a.bin')]),
        afterFinalRead: (_) async => unregisterCoordinator(real), // after the rename's check, before the unlink
      );
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(File(p('a.bin')).readAsBytesSync(), [7, 8]);
      expect(names().where((n) => n.endsWith(verifiedSuffix)), hasLength(1), reason: 'unlinked without the final check');
    });

    test('without expect nothing changes: the same release does not stop it', () async {
      registerCoordinator(real, c);
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        [1, 2, 3],
        beforeMoveAside: () => unregisterCoordinator(real),
      );
      expect(r.outcome, ReplaceOutcome.replaced);
    });
  });

  group('deleteFileIfMatches', () {
    test('the root released during a sharing-violation retry: busy, the file stays', () async {
      registerCoordinator(real, c);
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      var tries = 0;
      await expectLater(
        deleteFileIfMatches(
          p('a.bin'),
          bytes: [1, 2, 3],
          expect: captureCoordinationCheck([p('a.bin')]),
          beforeMoveAside: () {
            if (++tries > 1) return;
            unregisterCoordinator(real);
            throw busy(p('a.bin'));
          },
        ),
        throwsA(predicate(isStorageBusy)),
      );
      expect(tries, 1);
      expect(names(), ['a.bin']);
    });

    test('a root registered while the compare awaits: busy, the file stays', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final check = captureCoordinationCheck([p('a.bin')]);
      debugBeforeCompare = (t) {
        debugBeforeCompare = null;
        registerCoordinator(real, c);
      };
      await expectLater(
        deleteFileIfMatches(p('a.bin'), bytes: [1, 2, 3], expect: check),
        throwsA(predicate(isStorageBusy)),
      );
      expect(names(), ['a.bin']);
    });

    test('the root released during the aside\'s final read: the verified file is not unlinked', () async {
      registerCoordinator(real, c);
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      try {
        await deleteFileIfMatches(
          p('a.bin'),
          bytes: [1, 2, 3],
          expect: captureCoordinationCheck([p('a.bin')]),
          afterFinalRead: (_) async => unregisterCoordinator(real),
        );
      } on FileSystemException {
        // Kept under its aside name: what matters is that it is there.
      }
      final kept = names();
      expect(kept, hasLength(1), reason: 'the data is kept under some name: $kept');
      expect(File(p(kept.single)).readAsBytesSync(), [1, 2, 3]);
    });

    test('the root released after the move aside: the verified file is not deleted', () async {
      registerCoordinator(real, c);
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      Object? error;
      try {
        await deleteFileIfMatches(
          p('a.bin'),
          bytes: [1, 2, 3],
          expect: captureCoordinationCheck([p('a.bin')]),
          beforeDelete: () async => unregisterCoordinator(real),
        );
      } on FileSystemException catch (e) {
        error = e;
      }
      expect(error, isA<FileSystemException>());
      final kept = names();
      expect(kept, hasLength(1), reason: 'the data is kept under some name: $kept');
      expect(File(p(kept.single)).readAsBytesSync(), [1, 2, 3]);
    });
  });
}
