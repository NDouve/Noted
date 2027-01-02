// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Run with: dart .github/scripts/test/slowest_tests_test.dart

import 'dart:convert';
import 'dart:io';

import '../slowest_tests.dart';

void check(bool ok, String what) {
  if (!ok) {
    stderr.writeln('FAILED: $what');
    exit(1);
  }
}

String suite(int id, String path) => jsonEncode({
  'type': 'suite',
  'suite': {'id': id, 'path': path},
  'time': 0,
});

String start(int id, int suiteId, String name, int at) => jsonEncode({
  'type': 'testStart',
  'test': {'id': id, 'name': name, 'suiteID': suiteId},
  'time': at,
});

String done(int id, int at, {bool hidden = false, bool skipped = false}) =>
    jsonEncode({'type': 'testDone', 'testID': id, 'result': 'success', 'hidden': hidden, 'skipped': skipped, 'time': at});

void main() {
  final tests = timedTests([
    suite(1, r'D:\a\Noted\Noted\app\test\a_test.dart'),
    suite(2, '/home/runner/work/Noted/Noted/packages/boxes/note/test/sub/b_test.dart'),
    start(1, 1, 'loading a_test.dart', 0),
    done(1, 90000, hidden: true),
    // Two files at the same time: each test keeps its own start.
    start(2, 1, 'group a|b <i>', 1000),
    start(3, 2, 'quick', 2000),
    done(3, 2100),
    done(2, 13560),
    start(4, 2, 'skipped', 2100),
    done(4, 80000, skipped: true),
    start(5, 2, 'cut off by the timeout', 2100),
    'not json',
    '{"type":"testStart","test":7}',
    '[]',
  ]);
  check(tests.length == 2, 'loading, skipped and unfinished tests are left out, got $tests');
  check(
    tests.last == (ms: 12560, file: 'app/test/a_test.dart', name: 'group a|b <i>'),
    'time, file and name, got ${tests.last}',
  );
  check(tests.first.file == 'packages/boxes/note/test/sub/b_test.dart', 'a package file, got ${tests.first.file}');

  final table = slowestTable(tests).trimRight().split('\n');
  check(table[4] == r'| 12.6 | group a\|b &lt;i> | app/test/a\_test.dart |', 'slowest first, escaped, got ${table[4]}');
  check(table[5].startsWith('| 0.1 | quick |'), 'the quick one second');
  check(slowestTable(const []) == '', 'nothing for no tests');

  final many = [for (var i = 0; i < 30; i++) (ms: i * 1000, file: 'f', name: 't$i')];
  final rows = slowestTable(many).split('\n').where((l) => l.contains('| t')).toList();
  check(rows.length == maxTests, '$maxTests rows, got ${rows.length}');
  check(rows.first.startsWith('| 29.0 |') && rows.last.startsWith('| 10.0 |'), 'the slowest ones, slowest first');
  stdout.writeln('ok');
}
