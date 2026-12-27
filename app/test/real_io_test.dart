// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The waits of the tests read files that Noted is replacing: one that is not
// there, or is held, for a moment is waited for, and any other error is not.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'support/held_reads.dart';
import 'support/icloud_world.dart' show waitFor;
import 'support/real_io.dart';
import 'support/trouble_world.dart' show until;

FileSystemException _error(int code) =>
    FileSystemException('Cannot open file', 'p.canvas', OSError('', code));

void main() {
  final waits = <String, Future<void> Function(bool Function() done)>{
    'realIoUntil': (done) =>
        realIoUntil(done, 'the save', limit: const Duration(milliseconds: 50)),
    'fakeUntil': (done) =>
        fakeUntil(done, 'the save', limit: const Duration(milliseconds: 50)),
    'until': (done) => until(
      done,
      what: 'the save',
      within: const Duration(milliseconds: 200),
    ),
    'waitFor': (done) => waitFor(
      done,
      what: 'the save',
      within: const Duration(milliseconds: 200),
    ),
  };
  for (final MapEntry(key: name, value: wait) in waits.entries) {
    test(
      '$name: a page that a save has aside at one look is read at the next',
      () async {
        final dir = Directory.systemTemp.createTempSync('noted_waits');
        addTearDown(() => dir.deleteSync(recursive: true));
        final page = File('${dir.path}/p.canvas');
        var looks = 0;
        await wait(() {
          if (++looks == 2) page.writeAsStringSync('new');
          return page.readAsStringSync() == 'new';
        });
        expect(looks, 2);
      },
    );

    test('$name: a file that stays away is named when time runs out', () async {
      await expectLater(
        wait(() => throw _error(2)),
        throwsA(
          predicate(
            (e) =>
                '$e'.contains('timed out waiting for the save') &&
                '$e'.contains('errno = 2'),
          ),
        ),
      );
    });

    test('$name: any other error goes through at once', () async {
      for (final error in [
        _error(28),
        const FileSystemException('no code'),
        StateError('a fault'),
      ]) {
        var looks = 0;
        await expectLater(
          wait(() {
            looks++;
            throw error;
          }),
          throwsA(same(error)),
        );
        expect(looks, 1);
      }
    });
  }

  test('a file that is held is waited for on Windows only', () {
    for (final code in [3, 5, 32, 33]) {
      expect(
        Polled(() => throw _error(code), windows: true).holds(),
        isFalse,
        reason: '$code',
      );
      expect(
        Polled(() => throw _error(code), windows: false).holds,
        throwsA(isA<FileSystemException>()),
        reason: '$code',
      );
    }
  });

  test(
    'a held read that was asked and never ended ends with the test',
    () async {
      final dir = Directory.systemTemp.createTempSync('noted_waits');
      final page = File('${dir.path}/p.canvas')..writeAsStringSync('old');
      late final Future<Object> read;
      // Runs after the one of HeldReads, which is added later.
      addTearDown(() async {
        await read.timeout(const Duration(seconds: 5));
        dir.deleteSync(recursive: true);
      });
      final hold = HeldReads.install().hold(page.path);
      read = FolderLocks().run(dir, () => File(page.path).readAsBytes());
      await realIoUntil(() => hold.asked, 'the read');
    },
  );
}
