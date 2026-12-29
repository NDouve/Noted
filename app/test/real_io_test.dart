// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The waits of the tests read files that Noted is replacing: one that is not
// there, or is held, for a moment is waited for, and any other error is not.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/drop_verified.dart' show debugDeleteSharingAsWindows;

import 'support/held_reads.dart';
import 'support/icloud_world.dart' show waitFor;
import 'support/io_probe.dart';
import 'support/io_trace.dart';
import 'support/real_io.dart';
import 'support/test_clock.dart';
import 'support/trouble_world.dart' show until;

FileSystemException _error(int code) =>
    FileSystemException('Cannot open file', 'p.canvas', OSError('', code));

void main() {
  // [within] is short only where time has to run out.
  const short = Duration(milliseconds: 200);
  const long = Duration(seconds: 20);
  final waits = <String, Future<void> Function(bool Function() done, Duration within)>{
    'realIoUntil': (done, within) => realIoUntil(done, 'the save', limit: within),
    'fakeUntil': (done, within) => fakeUntil(done, 'the save', limit: within),
    'until': (done, within) => until(done, what: 'the save', within: within),
    'waitFor': (done, within) => waitFor(done, what: 'the save', within: within),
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
        }, long);
        expect(looks, 2);
      },
    );

    test('$name: a file that stays away is named when time runs out', () async {
      await expectLater(
        wait(() => throw _error(2), short),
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
          }, long),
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

  group('on a TestClock', () {
    late Directory dir;
    late File page;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('noted_waits');
      page = File('${dir.path}/p.canvas')..writeAsStringSync('old');
      final (rules, files) = (ioRules, IOOverrides.current);
      IOOverrides.global = ProbeIoOverrides();
      addTearDown(() {
        ioRules = rules;
        IOOverrides.global = files;
        debugSharingAsWindows = debugDeleteSharingAsWindows = null;
        dir.deleteSync(recursive: true);
      });
    });

    // Each in its own file of noted_core, and each with a pause of 200 ms or more.
    for (final (step, what) in [('1', 'moved aside'), ('2', 'deleted once it is replaced')]) {
      test('a file that another process has open is tried again when it is $what, though nobody moves the clock', () => TestClock().run(() async {
        final probe = ioProbeOf({'NOTED_IO_SHARE': step})!..sharingAsWindows();
        ioRules = probe;
        var over = false;
        final next = File('${dir.path}/next.tmp')..writeAsStringSync('new');
        unawaited(replaceIfUnchanged(next, page.path, utf8.encode('old')).whenComplete(() => over = true));
        await realIoUntil(() => over, 'the replace');
        expect((page.readAsStringSync(), dir.listSync().length, probe.refusals), ('new', 1, 3));
      }));
    }

    test('a wait that runs out of time names what is outstanding, and the timers of the clock', () => TestClock().run(() async {
      final timer = Timer(const Duration(milliseconds: 500), () => fail('the clock stands still'));
      String? told;
      try {
        await realIoUntil(() => false, 'the save', limit: short, outstanding: () => 'one save at the stop');
      } on TestFailure catch (e) {
        told = e.message;
      }
      timer.cancel();
      expect(told, allOf(startsWith('timed out waiting for the save (one save at the stop; the clock has 500 ms from '), contains('real_io_test.dart')));
    }));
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

  testWidgets('pumpRealUntil: a file step begun in the test\'s own zone gets its time and its frames, however many it takes', (t) async {
    final dir = Directory.systemTemp.createTempSync('noted_waits');
    addTearDown(() => dir.deleteSync(recursive: true));
    var steps = 0;
    Future<void> work() async {
      for (; steps < 40; steps++) {
        await File('${dir.path}/$steps').writeAsString('$steps');
      }
    }

    unawaited(work());
    await pumpRealUntil(t, () => steps == 40, 'the files');
    await expectLater(
      pumpRealUntil(t, () => false, 'what never comes', limit: const Duration(milliseconds: 50)),
      throwsA(isA<TestFailure>().having((e) => e.message, 'message', contains('what never comes'))),
    );
  });
}
