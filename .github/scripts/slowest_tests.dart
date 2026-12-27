// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Prints the slowest tests of one or more `flutter test --file-reporter
// json:<file>` streams as a Markdown table for the job summary.
//
// Usage: dart .github/scripts/slowest_tests.dart <json file>...
//
// A time is from the test's start event to its done event, so it includes
// waiting for a processor the other test files use. Loading a file is not a
// test, and a test that never finished has no time.

import 'dart:convert';
import 'dart:io';

const int maxTests = 20;

typedef Timed = ({int ms, String file, String name});

/// The finished tests of [jsonLines], in the order they finished.
List<Timed> timedTests(Iterable<String> jsonLines) {
  final suites = <Object?, String>{};
  final started = <Object?, ({int at, String file, String name})>{};
  final out = <Timed>[];
  for (final raw in jsonLines) {
    try {
      final event = jsonDecode(raw);
      if (event is! Map<String, dynamic>) continue;
      switch (event['type']) {
        case 'suite':
          final s = event['suite'] as Map<String, dynamic>;
          suites[s['id']] = repoFile(s['path'] as String? ?? '');
        case 'testStart':
          final t = event['test'] as Map<String, dynamic>;
          started[t['id']] = (
            at: event['time'] as int,
            file: suites[t['suiteID']] ?? '',
            name: t['name'] as String,
          );
        case 'testDone':
          final t = started.remove(event['testID']);
          if (t == null || event['hidden'] == true || event['skipped'] == true) break;
          out.add((ms: (event['time'] as int) - t.at, file: t.file, name: t.name));
      }
    } on FormatException {
      continue; // a line cut off when the run was killed
    } on TypeError {
      continue; // a malformed event
    }
  }
  return out;
}

/// The part of a test file's [path] from its package on, so no runner folder
/// is shown.
String repoFile(String path) {
  final p = path.replaceAll('\\', '/');
  return RegExp(r'(?:^|.*/)((?:app|packages/(?:boxes/)?[^/]+)/test/.*)$').firstMatch(p)?.group(1) ??
      p.split('/').last;
}

/// The [count] slowest of [tests] as Markdown, or nothing when there are none.
String slowestTable(List<Timed> tests, {int count = maxTests}) {
  if (tests.isEmpty) return '';
  final sorted = [...tests]..sort((a, b) => b.ms - a.ms);
  final out = StringBuffer('#### Slowest tests\n\n| Seconds | Test | File |\n| ---: | --- | --- |\n');
  for (final t in sorted.take(count)) {
    out.writeln('| ${(t.ms / 1000).toStringAsFixed(1)} | ${_cell(t.name)} | ${_cell(t.file)} |');
  }
  return '$out\n';
}

/// [s] as plain text in a table cell.
String _cell(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAllMapped(RegExp(r'[\\`*_\[\]|~]'), (m) => '\\${m[0]}')
    .replaceAll(RegExp(r'\s+'), ' ');

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('usage: slowest_tests.dart <json file>...');
    exit(2);
  }
  final all = <Timed>[];
  for (final path in args) {
    final file = File(path);
    // A run killed part way can leave a cut multi-byte character.
    if (file.existsSync()) {
      all.addAll(timedTests(const LineSplitter().convert(utf8.decode(file.readAsBytesSync(), allowMalformed: true))));
    }
  }
  stdout.write(slowestTable(all));
}
