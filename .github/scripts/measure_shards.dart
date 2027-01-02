// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Writes shard_times.dart, the table shard_tests.dart deals by.
//
// To renew it: save the logs of the Windows "Analyze and test" jobs of green
// runs (gh api repos/<owner>/<repo>/actions/jobs/<id>/logs), then
//
//   dart .github/scripts/measure_shards.dart --from "runs 1, 2" <log>...
//       > .github/scripts/shard_times.dart
//
// An input is a job log, or one package's test-*.log or test-*.json
// (--file-reporter json) from the test-logs artifact. A time is the largest
// over the inputs that have it, so give runs of branches that differ: a file
// that grew, or one only some branches have, isn't counted short.
//
// A package's time is from its group line to the next one (without group
// lines, the last time of its test run). An app file's time is its share of
// the run: the time from each progress line to the next goes to the file the
// line names, since test files run side by side. A progress line that names no
// file, as the summary at the end, ends that time and takes none.

import 'dart:convert';
import 'dart:io';

/// App files under this many seconds are left to the default.
const int listedFrom = 15;

typedef Times = Map<String, double>;

final _stamp = RegExp(r'^\uFEFF?(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z) ?');
final _progress = RegExp(r'^(\d+):(\d\d) \+\d+(?: ~\d+)?(?: -\d+)?: (.*)$');
final _testFile = RegExp(r'(app|packages/(?:boxes/)?[^/: ]+)/(test/[^: ]*_test\.dart)');

/// The table key of the app file or package that [text] names, or null.
String? _keyOf(String text) {
  final m = _testFile.firstMatch(text.replaceAll('\\', '/'));
  if (m == null) return null;
  return m[1] == 'app' ? m[2] : m[1];
}

/// Adds the time between events, each (seconds, key), to the earlier one's key;
/// an event without a key only ends that time.
void _credit(Times into, List<(double, String?)> events) {
  for (var i = 0; i < events.length; i++) {
    final (at, key) = events[i];
    final next = i + 1 < events.length ? events[i + 1].$1 : at;
    if (key == null) continue;
    into[key] = (into[key] ?? 0) + (next - at);
  }
}

/// The times in one job log or test log.
Times logTimes(Iterable<String> lines) {
  final out = <String, double>{};
  final grouped = <String, double>{};
  var run = <(double, String?)>[];
  String? group;
  DateTime? groupStart;

  void endRun() {
    if (run.isEmpty) return;
    if (run.first.$2!.startsWith('test/')) {
      _credit(out, run);
    } else {
      out[run.first.$2!] = run.last.$1;
    }
    run = [];
  }

  void endGroup(DateTime? at) {
    if (group != null && group != 'app' && at != null && groupStart != null) {
      grouped[group!] = at.difference(groupStart).inMilliseconds / 1000;
    }
    group = null;
    endRun();
  }

  for (var line in lines) {
    DateTime? at;
    final s = _stamp.firstMatch(line);
    if (s != null) {
      at = DateTime.parse(s[1]!);
      line = line.substring(s.end);
    }
    line = line.trimRight();
    final start = RegExp(r'^(?:##\[group\]|::group::)flutter test (\S+)$').firstMatch(line);
    if (start != null) {
      endGroup(at);
      group = start[1];
      groupStart = at;
    } else if (line.startsWith('##[endgroup]') || line.startsWith('::endgroup::')) {
      if (group != null) endGroup(at);
    } else {
      final p = _progress.firstMatch(line);
      final key = p == null ? null : _keyOf(p[3]!);
      // A run's first line names a file.
      if (p == null || (key == null && run.isEmpty)) continue;
      run.add((int.parse(p[1]!) * 60.0 + int.parse(p[2]!), key));
    }
  }
  endRun();
  return {...out, ...grouped};
}

/// The times in one --file-reporter json stream.
Times jsonTimes(Iterable<String> lines) {
  final suites = <Object?, String?>{};
  final suiteOf = <Object?, Object?>{};
  final events = <(double, String)>[];
  var end = 0.0;
  for (final raw in lines) {
    try {
      final event = jsonDecode(raw);
      if (event is! Map<String, dynamic>) continue;
      final at = event['time'] is int ? (event['time'] as int) / 1000 : null;
      if (at != null && at > end) end = at;
      switch (event['type']) {
        case 'suite':
          final s = event['suite'] as Map<String, dynamic>;
          suites[s['id']] = _keyOf(s['path'] as String? ?? '');
        case 'testStart':
          final t = event['test'] as Map<String, dynamic>;
          suiteOf[t['id']] = t['suiteID'];
          final key = suites[t['suiteID']];
          if (key != null) events.add((at!, key));
        case 'testDone':
          final key = suites[suiteOf[event['testID']]];
          if (key != null) events.add((at!, key));
      }
    } on FormatException {
      continue; // a line cut off when the run was killed
    } on TypeError {
      continue; // a malformed event
    }
  }
  final out = <String, double>{};
  if (events.isEmpty) return out;
  if (events.first.$2.startsWith('test/')) {
    _credit(out, events);
  } else {
    out[events.first.$2] = end;
  }
  return out;
}

/// Each key's largest time over [inputs].
Times largest(List<Times> inputs) {
  final out = <String, double>{};
  for (final input in inputs) {
    input.forEach((k, v) {
      if (v >= (out[k] ?? 0)) out[k] = v;
    });
  }
  return out;
}

int _mean(Iterable<double> values, int ifNone) =>
    values.isEmpty ? ifNone : (values.reduce((a, b) => a + b) / values.length).round();

/// The source of shard_times.dart.
String table(Times times, String from) {
  final files = times.keys.where((k) => k.startsWith('test/')).toList();
  final packages = times.keys.where((k) => !k.startsWith('test/')).toList();
  final listed = [...files.where((k) => times[k]! >= listedFrom), ...packages]..sort();
  final other = _mean([for (final k in files) if (times[k]! < listedFrom) times[k]!], 5);
  final otherPackageTime = _mean([for (final k in packages) times[k]!], 60);
  return [
    '// This Source Code Form is subject to the terms of the Mozilla Public',
    '// License, v. 2.0. If a copy of the MPL was not distributed with this',
    '// file, You can obtain one at https://mozilla.org/MPL/2.0/.',
    '',
    '// Written by measure_shards.dart, which says how to renew it. Seconds of a',
    '// Windows shard: app test files (test/...) from $listedFrom s, and every package.',
    '// From: $from.',
    'const Map<String, int> testSeconds = {',
    for (final k in listed) "  '$k': ${times[k]!.round()},",
    '};',
    '',
    '/// An app test file that is not in the table.',
    'const int otherFileSeconds = ${other < 1 ? 1 : other};',
    '',
    '/// A package that is not in the table.',
    'const int otherPackageSeconds = $otherPackageTime;',
    '',
  ].join('\n');
}

void main(List<String> args) {
  var from = 'unnamed inputs';
  final inputs = <Times>[];
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--from' && i + 1 < args.length) {
      from = args[++i];
    } else {
      final lines = const LineSplitter().convert(
        utf8.decode(File(args[i]).readAsBytesSync(), allowMalformed: true),
      );
      inputs.add(args[i].endsWith('.json') ? jsonTimes(lines) : logTimes(lines));
    }
  }
  final times = largest(inputs);
  if (times.isEmpty) {
    stderr.writeln('usage: measure_shards.dart [--from <text>] <log or json>...');
    exit(2);
  }
  stdout.write(table(times, from));
}
