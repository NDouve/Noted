// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Run with: dart .github/scripts/test/measure_shards_test.dart

import 'dart:convert';
import 'dart:io';

import '../measure_shards.dart';

int failures = 0;

void check(bool ok, String what) {
  if (!ok) {
    stderr.writeln('FAILED: $what');
    failures++;
  }
}

void main() {
  // A job log as GitHub gives it, with CRLF and the packages one after another.
  const jobLog =
      '\uFEFF2026-01-01T10:00:00.0000000Z ##[group]flutter test packages/boxes/a\r\n'
      '2026-01-01T10:01:30.0000000Z 00:00 +0: loading D:/a/N/N/packages/boxes/a/test/x_test.dart\r\n'
      '2026-01-01T10:01:30.0000000Z 01:20 +1: All tests passed!\r\n'
      '2026-01-01T10:01:30.0000000Z ##[group]flutter test app\r\n'
      '2026-01-01T10:05:00.0000000Z 00:00 +0: loading D:/a/N/N/app/test/one_test.dart\r\n'
      '2026-01-01T10:05:00.0000000Z 00:10 +0: D:/a/N/N/app/test/one_test.dart: first\r\n'
      '2026-01-01T10:05:00.0000000Z 00:30 +1 -1: D:/a/N/N/app/test/sub/two_test.dart: second [E]\r\n'
      '2026-01-01T10:05:00.0000000Z   some 00:31 +1: output, not progress\r\n'
      '2026-01-01T10:05:00.0000000Z 01:00 +2 ~1: D:/a/N/N/app/test/one_test.dart: third\r\n'
      '2026-01-01T10:05:00.0000000Z 01:05 +3: All tests passed!\r\n'
      '2026-01-01T10:05:00.0000000Z ##[endgroup]\r\n';
  final log = logTimes(const LineSplitter().convert(jobLog));
  check(log['packages/boxes/a'] == 90, 'a package takes its group: $log');
  // The last line names no file: it ends one_test's time, which is 30 s up to
  // two_test's line and 5 s up to the end.
  check(log['test/one_test.dart'] == 35, 'the time to the next line: $log');
  check(log['test/sub/two_test.dart'] == 30, 'a file in a folder: $log');
  check(log.length == 3, 'nothing else: $log');

  // One package's test-*.log has no group line.
  final alone = logTimes([
    '00:00 +0: loading /x/packages/b/test/y_test.dart',
    '00:42 +9: /x/packages/b/test/y_test.dart: last',
  ]);
  check(alone['packages/b'] == 42, 'the last time of the run: $alone');
  final summed = logTimes([
    '00:00 +0: loading /x/packages/b/test/y_test.dart',
    '00:42 +9: /x/packages/b/test/y_test.dart: last',
    '00:50 +10: All tests passed!',
  ]);
  check(summed['packages/b'] == 50, 'up to the summary line: $summed');

  String suite(int id, String path) => jsonEncode({
        'type': 'suite',
        'time': 0,
        'suite': {'id': id, 'path': path},
      });
  String start(int id, int suite, int at) => jsonEncode({
        'type': 'testStart',
        'time': at,
        'test': {'id': id, 'suiteID': suite, 'name': 't'},
      });
  String done(int id, int at) =>
      jsonEncode({'type': 'testDone', 'time': at, 'testID': id});
  final json = jsonTimes([
    suite(1, r'D:\a\N\N\app\test\one_test.dart'),
    suite(2, r'D:\a\N\N\app\test\two_test.dart'),
    start(1, 1, 1000),
    start(2, 2, 3000),
    done(1, 8000),
    done(2, 9000),
    '{"cut',
  ]);
  check(json['test/one_test.dart'] == 3, 'from a json stream: $json');
  check(json['test/two_test.dart'] == 5, 'files side by side: $json');
  final package = jsonTimes([
    suite(1, '/x/packages/boxes/a/test/z_test.dart'),
    start(1, 1, 1000),
    done(1, 2000),
    jsonEncode({'type': 'done', 'time': 7000}),
  ]);
  check(package['packages/boxes/a'] == 7, 'a package stream: $package');

  final times = largest([
    {'test/one_test.dart': 20, 'packages/b': 10},
    {'test/one_test.dart': 30, 'test/small_test.dart': 4},
    {'test/one_test.dart': 25},
  ]);
  check(times['test/one_test.dart'] == 30, 'the largest time: $times');
  check(times['test/small_test.dart'] == 4 && times['packages/b'] == 10,
      'a key of one input: $times');
  final text = table(times, 'a test');
  check(text.contains("  'test/one_test.dart': 30,"), 'a slow file is listed');
  check(!text.contains('small_test'), 'a fast file is not');
  check(text.contains('const int otherFileSeconds = 4;'), 'the default file');
  check(text.contains('const int otherPackageSeconds = 10;'), 'and package');

  if (failures > 0) exit(1);
  stdout.writeln('measure_shards_test: ok');
}
