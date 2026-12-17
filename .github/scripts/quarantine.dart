// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

// Judges one package's test run against the quarantine list
// (.github/quarantine.json, see .github/quarantine.md).
//
// Usage: dart .github/scripts/quarantine.dart <json file> <package dir>
//        <quarantine.json> <flutter test exit code> [--today YYYY-MM-DD]
//
// Prints workflow commands and exits 0 (the package passes) or 1 (it fails).
// - exit code 0 and a valid list: passes;
// - a failed test that a valid, unexpired entry names: `::warning`, no failure;
// - any other failed test, a run that failed with no failed test in the
//   stream (a timeout, a crash), or an invalid, expired or forbidden entry:
//   fails (`::error` for the entries; the failed tests are annotated by
//   test_annotations.dart as before);
// - a quarantined test that passed: `::notice`, so the entry can be removed.
// Nothing here skips or loosens a test: the test still runs in full.

import 'dart:convert';
import 'dart:io';

/// The build roles an entry's owner may be. Never a person.
const Set<String> owners = {'pm', 'builder', 'reviewer', 'reviewer-ui'};

/// An entry lasts at most this many days from the day it was added.
const int maxDays = 7;

/// Test files (by path pattern) no entry may name: audit and source checks.
final List<RegExp> forbidden = [
  RegExp(r'(^|/)delete_sites_test\.dart$'),
  RegExp(r'(^|/)stored_reads_test\.dart$'),
  RegExp(r'(^|/)invariant_test\.dart$'),
  RegExp(r'version_gate\w*_test\.dart$'),
  RegExp(r'recovery_store\w*_test\.dart$'),
  RegExp(r'codec\w*_test\.dart$'),
  RegExp(r'_source_test\.dart$'),
];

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

  bool matches(String name, String? testFile, String dir) =>
      dir == package && testFile == file && name.startsWith(test);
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

/// Parses [text] into entries. Problems (malformed, forbidden, expired) are
/// reported as errors on [v]; only entries that are valid are returned.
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

    final names = [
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
    if (forbidden.any((r) => r.hasMatch(entry.file))) {
      v.error(
        'Quarantine entry forbidden',
        '$label is an audit or source check; it can never be quarantined.',
      );
      continue;
    }
    if (!owners.contains(entry.owner)) {
      v.error(
        title,
        '$label: owner "${entry.owner}" is not a build role (${owners.join(', ')}).',
      );
      continue;
    }
    final expires = _date(entry.expires);
    final added = _date(
      entry.addedRun.length >= 10
          ? entry.addedRun.substring(0, 10)
          : entry.addedRun,
    );
    if (expires == null || added == null) {
      v.error(
        title,
        '$label: expires must be an ISO date and addedRun a run id starting with one.',
      );
      continue;
    }
    if (expires.isAfter(added.add(const Duration(days: maxDays)))) {
      v.error(
        title,
        '$label: expires ${entry.expires} is more than $maxDays days after addedRun ${entry.addedRun}.',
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

class _T {
  _T(this.name, this.file);
  final String name;
  final String? file;
  bool failed = false;
  bool passed = false;
}

String? _repoFile(String? url, String dir) {
  if (url == null || !url.startsWith('file:')) return null;
  final path = Uri.parse(url).toFilePath().replaceAll('\\', '/');
  final i = path.lastIndexOf('/$dir/test/');
  return i < 0 ? null : path.substring(i + 1);
}

/// Judges one package's run. [exitCode] is `flutter test`'s.
Verdict judge({
  required Iterable<String> jsonLines,
  required String dir,
  required String listText,
  required int exitCode,
  required DateTime today,
}) {
  final v = Verdict();
  final entries = parseList(listText, today, v);
  final tests = <int, _T>{};
  for (final raw in jsonLines) {
    try {
      final ev = jsonDecode(raw);
      if (ev is! Map<String, dynamic>) continue;
      switch (ev['type']) {
        case 'testStart':
          final t = ev['test'] as Map<String, dynamic>;
          tests[t['id'] as int] = _T(
            t['name'] as String,
            _repoFile((t['root_url'] ?? t['url']) as String?, dir),
          );
        case 'error':
          final t = tests[ev['testID']];
          if (t != null) t.failed = true;
        case 'testDone':
          final t = tests[ev['testID']];
          if (t != null && ev['result'] == 'success' && ev['hidden'] != true) {
            t.passed = true;
          }
      }
    } on FormatException {
      continue;
    } on TypeError {
      continue;
    }
  }
  final failedTests = [
    for (final t in tests.values)
      if (t.failed) t,
  ];
  final used = <Entry>{};
  var unquarantined = 0;
  for (final t in failedTests) {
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
  if (unquarantined > 0) v.fail = true;
  if (exitCode != 0 && failedTests.isEmpty) {
    // A timeout or crash: nothing in the stream to excuse.
    v.error(
      'Tests failed in $dir',
      'flutter test exited with $exitCode and no failed test was reported.',
    );
  }
  return v;
}

void main(List<String> args) {
  final rest = [...args];
  var today = DateTime.now().toUtc();
  final t = rest.indexOf('--today');
  if (t >= 0 && t + 1 < rest.length) {
    today = _date(rest[t + 1]) ?? today;
    rest.removeRange(t, t + 2);
  }
  today = DateTime.utc(today.year, today.month, today.day);
  final code = rest.length == 4 ? int.tryParse(rest[3]) : null;
  if (code == null) {
    stderr.writeln(
      'usage: quarantine.dart <json file> <package dir> <list> <exit code> [--today YYYY-MM-DD]',
    );
    exit(2);
  }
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
  v.lines.forEach(stdout.writeln);
  exit(v.fail ? 1 : 0);
}
