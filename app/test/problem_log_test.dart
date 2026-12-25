// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The problem log: what it keeps of a failure, and that the handlers that
// were there keep working.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/problem_log.dart';

class Zq7MarkerException implements Exception {}

/// Runs [body] with [log] installed over silent handlers, and puts the test
/// framework's own back.
void _installed(ProblemLog log, void Function() body) {
  final flutter = FlutterError.onError;
  final printer = debugPrint;
  FlutterError.onError = (_) {};
  debugPrint = (String? _, {int? wrapWidth}) {};
  final restore = installProblemLog(log);
  try {
    body();
  } finally {
    restore();
    FlutterError.onError = flutter;
    debugPrint = printer;
  }
}

void main() {
  test('the handlers that were there still run, with their arguments and result, and are put back', () {
    final flutter = FlutterError.onError;
    final platform = PlatformDispatcher.instance.onError;
    final printer = debugPrint;
    final seen = <Object?>[];
    void flutterBefore(FlutterErrorDetails d) => seen.add(d);
    bool platformBefore(Object e, StackTrace s) {
      seen.add(e);
      return true;
    }

    void printBefore(String? m, {int? wrapWidth}) => seen.add('$m|$wrapWidth');
    try {
      FlutterError.onError = flutterBefore;
      PlatformDispatcher.instance.onError = platformBefore;
      debugPrint = printBefore;
      final log = ProblemLog();
      final restore = installProblemLog(log);
      final details = FlutterErrorDetails(exception: StateError('x'));
      FlutterError.onError!(details);
      final error = ArgumentError('y');
      expect(
        PlatformDispatcher.instance.onError!(error, StackTrace.empty),
        isTrue,
      );
      debugPrint('Listing recovery failed: z', wrapWidth: 7);
      expect(seen, [details, error, 'Listing recovery failed: z|7']);
      expect(
        [for (final p in log.problems) p.what],
        ['StateError', 'ArgumentError', 'log: Listing recovery failed'],
      );
      restore();
      expect(FlutterError.onError, same(flutterBefore));
      expect(PlatformDispatcher.instance.onError, same(platformBefore));
      expect(debugPrint, same(printBefore));

      // With no platform handler before, the error stays unhandled.
      PlatformDispatcher.instance.onError = null;
      final again = installProblemLog(ProblemLog());
      expect(
        PlatformDispatcher.instance.onError!(error, StackTrace.empty),
        isFalse,
      );
      again();
    } finally {
      FlutterError.onError = flutter;
      PlatformDispatcher.instance.onError = platform;
      debugPrint = printer;
    }
  });

  test('an error keeps its listed type, OS error number and package frames, nothing else', () {
    final log = ProblemLog(clock: () => DateTime.utc(2026, 1, 2, 3, 4, 5, 678));
    final stack = StackTrace.fromString(
      [
        '#0      Zq7Marker.build (file:///home/Zq7Marker/a.dart:1:2)',
        '#1      a (package:noted/src/notebook.dart:12:3)',
        '#2      b (package:Zq7Marker/a.dart:1:2)',
        '#3      c (package:noted_canvas/src/a_b.dart:4)',
        for (var i = 4; i < 12; i++)
          '#$i      d (package:flutter/src/widgets/framework.dart:$i:1)',
      ].join('\n'),
    );
    log.recordError(
      const FileSystemException(
        'Zq7Marker',
        '/Zq7Marker',
        OSError('Zq7Marker', 2),
      ),
      stack,
    );
    log.recordError(Zq7MarkerException(), null);
    final [first, second] = log.problems;
    expect(first.what, 'FileSystemException');
    expect(first.osError, 2);
    expect(first.at, DateTime.utc(2026, 1, 2, 3, 4, 5));
    expect(first.frames, [
      'package:noted/src/notebook.dart:12',
      'package:noted_canvas/src/a_b.dart:4',
      for (var i = 4; i < 8; i++)
        'package:flutter/src/widgets/framework.dart:$i',
    ]);
    expect(second.what, 'other error');
  });

  test('a printed line keeps its listed phrase and OS error number; other lines are dropped', () {
    final log = ProblemLog();
    _installed(log, () {
      debugPrint('Zq7Marker Saving page 1 failed');
      debugPrint('something else, errno = 5');
      debugPrint(
        "Saving page Zq7Marker, errno = 1234) failed: FileSystemException: x, path = '/Zq7Marker' "
        '(OS Error: Zq7Marker, errno = 28)',
      );
      debugPrint(
        'Reading the steward of /Zq7Marker failed: Zq7Marker, errno = 77',
      );
      debugPrint('WebDAV: the folder check failed: StateError');
    });
    expect(
      [for (final p in log.problems) (p.what, p.osError)],
      [
        ('log: Saving page', 28),
        ('log: Reading the steward of', null),
        ('log: WebDAV: the folder check failed', null),
      ],
    );
  });

  test('the log keeps the last 30', () {
    final log = ProblemLog();
    log.recordError(StateError('first'), null);
    for (var i = 0; i < 30; i++) {
      log.recordError(ArgumentError(), null);
    }
    expect(log.problems, hasLength(30));
    expect(log.problems.map((p) => p.what).toSet(), {'ArgumentError'});
  });
}
