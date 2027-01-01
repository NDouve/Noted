// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Twice on Windows a test process of this package ended inside a file's first
// test and nothing said so (CI 51617588179 and 51927463065): `flutter test`
// drops a tester's exit code there, and lists the file's tests as "did not
// complete". The trail is what such a process leaves behind: one file per
// process id, written line by line as things happen.
//
// How to read one:
// - no "file ended" line: the process ended early, in the last test that has a
//   "start" and no "end";
// - an "exit" line before that: code in the process called `exit`, and the
//   stack says where;
// - neither: it was ended from outside, or crashed in native code;
// - two processes in one file: their id was used again, and the times say
//   whether the first was still being ended when the second started.

/// The trail of one test process.
class TestTrail {
  TestTrail(Directory folder) : file = File('${folder.path}/test-trail-noted_mcp-$pid.log');

  final File file;

  /// Adds one line. Written before it returns, so it outlives the process.
  void add(String line) {
    try {
      file.writeAsStringSync('${DateTime.now().toUtc().toIso8601String()} $line\n', mode: FileMode.append, flush: true);
    } on FileSystemException {
      // A trail that can't be written never fails a test.
    }
  }

  /// Notes the start and end of each test of the file, by number, and of the
  /// file. (The run's log names the tests that did not complete.)
  void follow() {
    var n = 0;
    add('file started');
    setUp(() => add('start test ${++n}'));
    tearDown(() => add('end test $n'));
    tearDownAll(() => add('file ended'));
  }
}

/// Notes every `exit` of the process on [trail] before it happens.
base class ExitTrail extends IOOverrides {
  ExitTrail(this.trail, {this.leave});

  final TestTrail trail;

  /// Called instead of the exit itself, for a test of this class.
  final Never Function(int code)? leave;

  @override
  Never exit(int code) {
    trail.add('exit($code) called\n${StackTrace.current}');
    leave?.call(code);
    super.exit(code);
  }
}
