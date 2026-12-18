// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

// Judges test runs against the quarantine list (.github/quarantine.json, see
// .github/quarantine.md).
//
// Usage:
//   dart quarantine.dart --check <quarantine.json> [--today YYYY-MM-DD]
//     checks the list itself: once, before the package loop.
//   dart quarantine.dart <json file> <package dir> <quarantine.json>
//       <flutter test exit code> [--today YYYY-MM-DD]
//     judges one package's run.
//
// Prints workflow commands and exits 0 (passes), 1 (fails) or 2 (usage).
//
// A run is excused only if its exit code is 1, its stream ends with a `done`
// event with `success: false`, and every failed test (an `error` event or a
// terminal result other than success) is a known test that a valid, unexpired
// entry names (same package, same file, the whole name). Then each failure is
// a `::warning` and the package passes. Anything else fails: another failed
// test, a test the runner timed out, a crash or timeout (any other exit code), a
// stream that was cut (including `success: null`), an
// `error` for a test the stream never started, or a line that can't be read.
// A quarantined test that passed is a `::notice`, so the entry can be
// removed. A skipped test is neither. Nothing here skips or loosens a test:
// the test still runs in full.

import 'dart:convert';
import 'dart:io';

/// The build roles an entry's owner may be. Never a person.
const Set<String> owners = {'pm', 'builder', 'reviewer', 'reviewer-ui'};

/// An entry lasts at most this many days from the day it was added (runs come
/// about daily and CI can't count runs).
const int maxDays = 3;

/// Test files (by path) no entry may name: audit and source checks.
final List<RegExp> forbidden = [
  RegExp(r'(^|/)delete_sites_test\.dart$'),
  RegExp(r'(^|/)write_sites_test\.dart$'),
  RegExp(r'(^|/)storage_busy_sites_test\.dart$'),
  RegExp(r'(^|/)android_publish_sites_test\.dart$'),
  RegExp(r'(^|/)stored_read_test\.dart$'),
  RegExp(r'(^|/)stored_reads_test\.dart$'),
  RegExp(r'(^|/)invariant_test\.dart$'),
  RegExp(r'version_gate\w*_test\.dart$'),
  RegExp(r'recovery_store\w*_test\.dart$'),
  RegExp(r'codec\w*_test\.dart$'),
  // The codec guard tests for invariant 2.
  RegExp(r'disallowed\w*_test\.dart$'),
  RegExp(r'page_merge\w*_test\.dart$'),
  RegExp(r'_source_test\.dart$'),
];

final RegExp _runId = RegExp(r'^\d{4}-\d{2}-\d{2}-\d{2}$');

class Entry {
  Entry(
    this.file,
    this.test,
    this.package,
    this.owner,
    this.addedRun,
    this.fixByRun,
    this.expires,
  );
  final String file;
  final String test;
  final String package;
  final String owner;
  final String addedRun;
  final String fixByRun;
  final String expires;

  String get label => '$package:$file "$test"';

  /// The whole test name, not a prefix.
  bool matches(String name, String? testFile, String dir) =>
      dir == package && testFile == file && name == test;
}

class Verdict {
  final List<String> lines = [];
  bool fail = false;
  void error(String title, String msg) {
    fail = true;
    lines.add('::error title=${_prop(title)}::${_data(msg)}');
  }

  void warning(String title, String msg) =>
      lines.add('::warning title=${_prop(title)}::${_data(msg)}');
  void notice(String title, String msg) =>
      lines.add('::notice title=${_prop(title)}::${_data(msg)}');
}

String _data(String s) =>
    s.replaceAll('%', '%25').replaceAll('\r', '%0D').replaceAll('\n', '%0A');
String _prop(String s) =>
    _data(s).replaceAll(':', '%3A').replaceAll(',', '%2C');

DateTime? _date(Object? s) {
  if (s is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s)) return null;
  final d = DateTime.tryParse('${s}T00:00:00Z');
  // Reject 2026-02-31, which DateTime rolls over.
  return d != null && d.toIso8601String().startsWith(s) ? d : null;
}

/// Parses [text]. Entries that are valid are returned; every problem
/// (malformed, forbidden, too long, in the future, expired) is an error on
/// [v].
List<Entry> parseList(String text, DateTime today, Verdict v) {
  final Object? data;
  try {
    data = jsonDecode(text);
  } on FormatException catch (e) {
    v.error('Quarantine list malformed', 'Not valid JSON: ${e.message}');
    return [];
  }
  if (data is! List) {
    v.error('Quarantine list malformed', 'The list must be a JSON array.');
    return [];
  }
  final out = <Entry>[];
  for (var i = 0; i < data.length; i++) {
    final e = data[i];
    final title = 'Quarantine entry $i malformed';
    if (e is! Map) {
      v.error(title, 'Entry $i is not an object.');
      continue;
    }
    String? field(String k) {
      final x = e[k];
      return x is String && x.trim().isNotEmpty ? x : null;
    }

    const names = [
      'file',
      'test',
      'package',
      'owner',
      'addedRun',
      'fixByRun',
      'expires',
    ];
    final missing = [
      for (final k in names)
        if (field(k) == null) k,
    ];
    if (missing.isNotEmpty) {
      v.error(title, 'Entry $i has no usable: ${missing.join(', ')}.');
      continue;
    }
    final entry = Entry(
      field('file')!.replaceAll('\\', '/'),
      field('test')!,
      field('package')!,
      field('owner')!,
      field('addedRun')!,
      field('fixByRun')!,
      field('expires')!,
    );
    final label = entry.label;
    void bad(String why) => v.error(title, '$label: $why');
    if (forbidden.any((r) => r.hasMatch(entry.file))) {
      v.error(
        'Quarantine entry forbidden',
        '$label is an audit or source check; it can never be quarantined.',
      );
      continue;
    }
    if (RegExp(r'\((setUpAll|tearDownAll)\)').hasMatch(entry.test) ||
        entry.test.startsWith('loading ')) {
      bad(
        'a set-up, tear-down or load failure can not be quarantined; name a test.',
      );
      continue;
    }
    if (!owners.contains(entry.owner)) {
      bad('owner "${entry.owner}" is not a build role (${owners.join(', ')}).');
      continue;
    }
    if (!_runId.hasMatch(entry.addedRun) || !_runId.hasMatch(entry.fixByRun)) {
      bad('addedRun and fixByRun must look like YYYY-MM-DD-NN.');
      continue;
    }
    if (entry.fixByRun.compareTo(entry.addedRun) <= 0) {
      bad(
        'fixByRun ${entry.fixByRun} must be later than addedRun ${entry.addedRun}.',
      );
      continue;
    }
    final added = _date(entry.addedRun.substring(0, 10));
    final fixBy = _date(entry.fixByRun.substring(0, 10));
    final expires = _date(entry.expires);
    if (added == null || fixBy == null || expires == null) {
      bad(
        'addedRun and fixByRun must start with a real date and expires must be an ISO date.',
      );
      continue;
    }
    if (added.isAfter(today)) {
      bad('addedRun ${entry.addedRun} is in the future.');
      continue;
    }
    if (expires.isBefore(added)) {
      bad('expires ${entry.expires} is before addedRun ${entry.addedRun}.');
      continue;
    }
    if (expires.isAfter(added.add(const Duration(days: maxDays)))) {
      bad(
        'expires ${entry.expires} is more than $maxDays days after addedRun ${entry.addedRun}.',
      );
      continue;
    }
    if (expires.isBefore(today)) {
      v.error(
        'Quarantine entry expired',
        '$label expired ${entry.expires}; fix the test (fixByRun ${entry.fixByRun}) and remove the entry, or the PM renews it.',
      );
      continue;
    }
    out.add(entry);
  }
  return out;
}

/// Checks the list itself. Run once, before the packages.
Verdict checkList(String listText, DateTime today) {
  final v = Verdict();
  parseList(listText, today, v);
  return v;
}

class _T {
  _T(this.name, this.file);
  final String name;
  final String? file;
  // Failed: an `error` event, or a terminal result other than `success`.
  bool failed = false;
  // The test runner's own timeout (the text "Test timed out after ..."), not a
  // test's own wait that fails (a `.timeout()` TimeoutException, `fail(...)`):
  // that is an ordinary failure.
  bool timedOut = false;
  bool passed = false;
  bool finished = false;
  bool visible = false;
}

String? _repoFile(String? url, String dir) {
  if (url == null || !url.startsWith('file:')) return null;
  final path = Uri.parse(url).toFilePath().replaceAll('\\', '/');
  final i = path.lastIndexOf('/$dir/test/');
  return i < 0 ? null : path.substring(i + 1);
}

/// Judges one package's run. [exitCode] is `flutter test`'s. Problems in the
/// list are [checkList]'s to report; an invalid entry here excuses nothing.
Verdict judge({
  required Iterable<String> jsonLines,
  required String dir,
  required String listText,
  required int exitCode,
  required DateTime today,
}) {
  final v = Verdict();
  final entries = parseList(listText, today, Verdict());
  final tests = <int, _T>{};
  // A `done` event with `success: false`: the run completed and failed. A null
  // success is the reporter's "engine closed prematurely".
  var done = false;
  var expectedTests = 0;
  // Anything in the stream that can't be read or tied to a started test.
  var unreadable = false;
  for (final raw in jsonLines) {
    try {
      final ev = jsonDecode(raw);
      if (ev is! Map<String, dynamic>) {
        unreadable = true;
        continue;
      }
      switch (ev['type']) {
        case 'testStart':
          final t = ev['test'] as Map<String, dynamic>;
          tests[t['id'] as int] = _T(
            t['name'] as String,
            _repoFile((t['root_url'] ?? t['url']) as String?, dir),
          );
        case 'error':
          final t = tests[ev['testID']];
          if (t == null) {
            unreadable = true;
          } else {
            t.failed = true;
            final text = '${ev['error']}';
            if (text.contains('Test timed out after')) {
              t.timedOut = true;
            }
          }
        case 'testDone':
          final t = tests[ev['testID']];
          if (t != null) {
            t.finished = true;
            t.visible = ev['hidden'] != true;
            // Every terminal result but success is a failure, whether or not
            // an `error` event came.
            if (ev['result'] != 'success') t.failed = true;
          }
          if (t != null &&
              ev['result'] == 'success' &&
              ev['hidden'] != true &&
              ev['skipped'] != true) {
            t.passed = true;
          }
        case 'group':
          // A suite's top group says how many tests it holds.
          final g = ev['group'] as Map<String, dynamic>;
          final n = g['testCount'];
          if (g['parentID'] == null && n is int) expectedTests += n;
        case 'done':
          done = ev['success'] == false;
      }
    } on FormatException {
      unreadable = true;
    } on TypeError {
      unreadable = true;
    }
  }
  final failedTests = [
    for (final t in tests.values)
      if (t.failed) t,
  ];
  final used = <Entry>{};
  var unquarantined = 0;
  for (final t in failedTests) {
    if (t.timedOut) {
      // Decision 0288: a timeout fails, quarantined or not.
      unquarantined++;
      if (entries.any((e) => e.matches(t.name, t.file, dir))) {
        v.error(
          'Quarantined test timed out in $dir',
          '${t.name} timed out (the test runner\'s timeout); a timeout is never excused.',
        );
      } else {
        v.error(
          'Test timed out in $dir',
          '${t.name} timed out (the test runner\'s timeout).',
        );
      }
      continue;
    }
    final hit = entries.where((e) => e.matches(t.name, t.file, dir));
    if (hit.isEmpty) {
      unquarantined++;
      continue;
    }
    final e = hit.first;
    used.add(e);
    v.warning(
      'Quarantined test failed in $dir',
      '${t.name} (entry ${e.label}, owner ${e.owner}, fixByRun ${e.fixByRun}) failed and is quarantined, so it does not fail the job.',
    );
  }
  for (final e in entries.where((e) => e.package == dir && !used.contains(e))) {
    final ran = tests.values.where(
      (t) => t.passed && !t.failed && e.matches(t.name, t.file, dir),
    );
    if (ran.isNotEmpty) {
      v.notice(
        'Quarantined test passes',
        '${e.label} passed (owner ${e.owner}, fixByRun ${e.fixByRun}); the entry can be removed.',
      );
    }
  }
  // An entry must name one test: a duplicated full name would excuse both.
  for (final e in entries.where((e) => e.package == dir)) {
    final n = tests.values.where((t) => e.matches(t.name, t.file, dir)).length;
    if (n > 1) {
      v.error(
        'Quarantine entry ambiguous',
        '${e.label} matches more than one started test ($n); a duplicated name can not be quarantined.',
      );
    }
  }
  if (unquarantined > 0) v.fail = true;
  // A test that started and never finished (the tester died), or fewer tests
  // than the suites announced: the run is not wholly known.
  final incomplete =
      tests.values.any((t) => !t.finished) ||
      (expectedTests > 0 &&
          tests.values.where((t) => t.visible).length < expectedTests);
  if (exitCode != 0 || failedTests.isNotEmpty) {
    // Only an ordinary test failure, wholly accounted for, is excused.
    final excused =
        exitCode == 1 &&
        failedTests.isNotEmpty &&
        done &&
        !unreadable &&
        !incomplete &&
        !v.fail &&
        unquarantined == 0;
    if (!excused && !v.fail) {
      v.error(
        'Tests failed in $dir',
        'flutter test exited with $exitCode; the run is not wholly explained by the quarantine list'
            '${done ? '' : ' (the stream has no done event with success false)'}'
            '${unreadable ? ' (the stream has an unreadable line or an error for no known test)' : ''}'
            '${incomplete ? ' (a test never finished, or fewer tests ran than announced)' : ''}.',
      );
    }
    v.fail = v.fail || !excused;
  }
  return v;
}

/// Runs the command line; returns the exit code and the lines to print.
(int, List<String>) cli(List<String> args) {
  const usage =
      'usage: quarantine.dart --check <list> [--today D] | '
      '<json file> <package dir> <list> <exit code> [--today D]';
  final rest = [...args];
  var today = DateTime.now().toUtc();
  final t = rest.indexOf('--today');
  if (t >= 0) {
    final d = t + 1 < rest.length ? _date(rest[t + 1]) : null;
    if (d == null) return (2, [usage]);
    today = d;
    rest.removeRange(t, t + 2);
  }
  today = DateTime.utc(today.year, today.month, today.day);
  if (rest.isNotEmpty && rest.first == '--check') {
    if (rest.length != 2) return (2, [usage]);
    final list = File(rest[1]);
    final v = list.existsSync()
        ? checkList(list.readAsStringSync(), today)
        : (Verdict()
            ..error('Quarantine list missing', '${rest[1]} not found.'));
    return (v.fail ? 1 : 0, v.lines);
  }
  final code = rest.length == 4 ? int.tryParse(rest[3]) : null;
  if (code == null) return (2, [usage]);
  final json = File(rest[0]);
  final list = File(rest[2]);
  final v = list.existsSync()
      ? judge(
          jsonLines: json.existsSync() ? json.readAsLinesSync() : const [],
          dir: rest[1],
          listText: list.readAsStringSync(),
          exitCode: code,
          today: today,
        )
      : (Verdict()..error('Quarantine list missing', '${rest[2]} not found.'));
  return (v.fail ? 1 : 0, v.lines);
}

void main(List<String> args) {
  final (code, lines) = cli(args);
  if (code == 2) {
    lines.forEach(stderr.writeln);
  } else {
    lines.forEach(stdout.writeln);
  }
  exit(code);
}
