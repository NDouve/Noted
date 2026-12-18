// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

// Run with: dart .github/scripts/test/quarantine_test.dart
// Plain checks, so no package is needed. Each rule of the quarantine list has
// its own check.

import 'dart:convert';
import 'dart:io';

import '../quarantine.dart';

int failures = 0;

void check(bool ok, String what) {
  if (!ok) {
    stderr.writeln('FAILED: $what');
    failures++;
  }
}

final today = DateTime.utc(2026, 12, 18);

/// The JSON stream of one test file's tests: each [results] entry is a test
/// name and whether it fails. [done] adds the closing `done` event.
List<String> stream(
  String file,
  Map<String, bool> results, {
  String pkg = 'app',
  bool done = true,
  bool skipped = false,
  String urlKey = 'url',
  String root = 'file:///work/noted',
  int? testCount,
  Set<String> unfinished = const {},
  // The `done` event's success: false is a finished, unsuccessful run; null is
  // the reporter's "engine closed prematurely".
  bool? success = false,
  // Whether a failing test is reported with an `error` event.
  Set<String> noError = const {},
  // The testDone result of a failing test: `failure` or `error`.
  String failResult = 'failure',
  // Failing tests whose error is the test runner's own timeout.
  Set<String> timeouts = const {},
}) {
  final out = <String>[];
  var id = 1;
  results.forEach((name, fails) {
    out.add(
      jsonEncode({
        'type': 'testStart',
        'test': {
          'id': id,
          'name': name,
          'line': 3,
          urlKey: '$root/$pkg/test/$file',
        },
      }),
    );
    if (fails && !noError.contains(name)) {
      final timeout = timeouts.contains(name);
      out.add(
        jsonEncode({
          'type': 'error',
          'testID': id,
          'error': timeout
              ? 'TimeoutException after 0:04:00.000000: Test timed out after 4 minutes.'
              : 'boom',
          'stackTrace': '',
          'isFailure': !timeout,
        }),
      );
    }
    if (!unfinished.contains(name)) {
      out.add(
        jsonEncode({
          'type': 'testDone',
          'testID': id,
          'result': fails ? failResult : 'success',
          'skipped': skipped,
          'hidden': false,
        }),
      );
    }
    id++;
  });
  if (testCount != null) {
    out.insert(
      0,
      jsonEncode({
        'type': 'group',
        'group': {
          'id': 0,
          'suiteID': 0,
          'parentID': null,
          'name': null,
          'testCount': testCount,
        },
      }),
    );
  }
  if (done) out.add(jsonEncode({'type': 'done', 'success': success}));
  return out;
}

Map<String, Object?> entry({
  String file = 'app/test/flaky_test.dart',
  String test = 'group flaky one',
  String package = 'app',
  String owner = 'pm',
  String addedRun = '2026-12-16-01',
  String fixByRun = '2026-12-17-01',
  String expires = '2026-12-19',
}) => {
  'file': file,
  'test': test,
  'package': package,
  'owner': owner,
  'addedRun': addedRun,
  'fixByRun': fixByRun,
  'expires': expires,
};

Verdict run(
  List<Map<String, Object?>> list,
  List<String> lines, {
  int code = 1,
  String dir = 'app',
}) => judge(
  jsonLines: lines,
  dir: dir,
  listText: jsonEncode(list),
  exitCode: code,
  today: today,
);

Verdict list(List<Object?> l) => checkList(jsonEncode(l), today);

bool has(Verdict v, String s) => v.lines.any((l) => l.contains(s));

void main() {
  final flaky = stream('flaky_test.dart', {
    'group flaky one': true,
    'other': false,
  });

  // quarantined failure: a warning naming entry, owner, fixByRun; the job passes
  var v = run([entry()], flaky);
  check(!v.fail, 'a quarantined failure does not fail: ${v.lines}');
  check(
    v.lines.any((l) => l.startsWith('::warning')),
    'a quarantined failure is a warning',
  );
  check(
    has(v, 'owner pm') &&
        has(v, 'fixByRun 2026-12-17-01') &&
        has(v, 'flaky_test.dart'),
    'the warning names entry, owner and fixByRun: ${v.lines}',
  );

  // the whole name is matched, not a prefix
  v = run([entry(test: 'group flaky')], flaky);
  check(v.fail, 'a name prefix does not quarantine');
  v = run([
    entry(test: 'group flaky one'),
  ], stream('flaky_test.dart', {'group flaky one two': true}));
  check(v.fail, 'a longer test name is not excused by a shorter entry');
  v = run([
    entry(test: 'group'),
  ], stream('flaky_test.dart', {'group (setUpAll)': true}));
  check(v.fail, 'a (setUpAll) failure is not excused by a prefix');
  v = run([
    entry(test: 'group (tearDownAll)'),
  ], stream('flaky_test.dart', {'group (tearDownAll)': true}));
  check(v.fail, 'a (tearDownAll) failure is never excused');
  v = run([
    entry(test: 'loading test/flaky_test.dart'),
  ], stream('flaky_test.dart', {'loading test/flaky_test.dart': true}));
  check(v.fail, 'a load failure is never excused');
  check(
    list([entry(test: 'g (setUpAll)')]).fail &&
        list([entry(test: 'g (tearDownAll)')]).fail &&
        list([entry(test: 'loading test/a_test.dart')]).fail,
    'an entry naming a set-up, tear-down or load is rejected',
  );

  // other failure: fails
  v = run([
    entry(),
  ], stream('flaky_test.dart', {'group flaky one': true, 'real': true}));
  check(v.fail, 'a failure outside the list fails');
  v = run([entry()], stream('other_test.dart', {'group flaky one': true}));
  check(v.fail, 'same name in another file is not quarantined');
  v = run([entry(package: 'packages/x')], flaky);
  check(v.fail, 'same file in another package is not quarantined');
  v = run([], flaky);
  check(v.fail, 'an empty list excuses nothing');
  v = run([entry()], <String>[]);
  check(v.fail && has(v, '::error'), 'a failed run with no stream fails');

  // a quarantined failure excuses nothing else about the run
  v = run([entry()], flaky, code: 255);
  check(v.fail, 'exit code 255 with a quarantined failure fails');
  v = run([entry()], flaky, code: 124);
  check(v.fail, 'exit code 124 with a quarantined failure fails');
  v = run([
    entry(),
  ], stream('flaky_test.dart', {'group flaky one': true}, done: false));
  check(v.fail, 'a stream with no done event fails');
  v = run(
    [entry()],
    [
      ...flaky.take(flaky.length - 1),
      jsonEncode({
        'type': 'error',
        'testID': 99,
        'error': 'x',
        'stackTrace': '',
      }),
      flaky.last,
    ],
  );
  check(v.fail, 'an error for an unknown test fails');
  v = run([entry()], ['{"type":"testStart","test":{"id":"x"}}', ...flaky]);
  check(v.fail, 'an unparseable testStart fails');
  v = run([entry()], ['not json', ...flaky]);
  check(v.fail, 'a line that is not JSON fails');

  // a clean run with an empty list passes quietly
  v = run([], stream('flaky_test.dart', {'a': false}), code: 0);
  check(!v.fail && v.lines.isEmpty, 'a clean run with no entries is quiet');

  // test urls: root_url wins; a Windows file URL
  v = run([
    entry(),
  ], stream('flaky_test.dart', {'group flaky one': true}, urlKey: 'root_url'));
  check(!v.fail, 'root_url is used to find the file: ${v.lines}');
  v = run(
    [entry()],
    stream('flaky_test.dart', {
      'group flaky one': true,
    }, root: 'file:///D:/a/noted/noted'),
  );
  check(!v.fail, 'a Windows file URL finds the file: ${v.lines}');
  final both = stream('flaky_test.dart', {'group flaky one': true})
      .map(
        (l) => l.replaceFirst(
          '"url":',
          '"url":"file:///x/other/test/z.dart","root_url":',
        ),
      )
      .toList();
  v = run([entry()], both);
  check(!v.fail, 'root_url beats url: ${v.lines}');

  // skipped tests are neither a pass nor a fail
  v = run(
    [entry()],
    stream('flaky_test.dart', {'group flaky one': false}, skipped: true),
    code: 0,
  );
  check(v.lines.isEmpty, 'a skipped quarantined test says nothing: ${v.lines}');

  // forbidden entries
  for (final f in [
    'app/test/delete_sites_test.dart',
    'app/test/write_sites_test.dart',
    'app/test/storage_busy_sites_test.dart',
    'app/test/android_publish_sites_test.dart',
    'packages/noted_core/test/stored_read_test.dart',
    'app/test/stored_reads_test.dart',
    'packages/noted_mcp/test/invariant_test.dart',
    'packages/noted_mcp/test/version_gate_test.dart',
    'app/test/recovery_store_test.dart',
    'packages/boxes/note/test/note_codec_test.dart',
    'app/test/sealed_writers_source_test.dart',
    'packages/boxes/note/test/paste_wait_source_test.dart',
    'app/test/disallowed_merge_test.dart',
    'app/test/disallowed_focus_test.dart',
    'packages/boxes/note/test/disallowed_type_test.dart',
    'app/test/page_merge_test.dart',
  ]) {
    v = list([entry(file: f)]);
    check(v.fail && has(v, '::error') && has(v, 'forbidden'), 'forbidden: $f');
    final name = f.split('/').last;
    v = run([entry(file: f)], stream(name, {'group flaky one': true}));
    check(v.fail, 'forbidden entry does not excuse a failure: $f');
  }

  // expired
  v = list([entry(expires: '2026-12-17')]);
  check(v.fail && has(v, 'expired'), 'an expired entry fails');
  check(!list([entry(expires: '2026-12-18')]).fail, 'expiring today holds');
  v = run([entry(expires: '2026-12-17')], flaky);
  check(v.fail, 'an expired entry excuses nothing');

  // lifetime: at most 3 days after addedRun
  v = list([entry(expires: '2026-12-20')]);
  check(v.fail && has(v, '3 days'), 'more than 3 days after addedRun fails');
  check(
    !list([entry(expires: '2026-12-19')]).fail,
    'exactly 3 days is allowed',
  );
  v = list([entry(expires: '2026-12-15')]);
  check(v.fail, 'expires before addedRun fails');
  v = list([
    entry(
      addedRun: '2026-12-19-01',
      fixByRun: '2026-12-20-01',
      expires: '2026-12-20',
    ),
  ]);
  check(v.fail && has(v, 'future'), 'addedRun later than today fails');
  v = list([entry(fixByRun: '2026-12-16-01')]);
  check(v.fail, 'fixByRun equal to addedRun fails');
  v = list([entry(fixByRun: '2026-12-15-09')]);
  check(v.fail, 'fixByRun before addedRun fails');
  v = list([entry(fixByRun: 'next run')]);
  check(v.fail && has(v, 'fixByRun'), 'fixByRun must look like a run id');
  v = list([entry(addedRun: 'yesterday')]);
  check(v.fail, 'addedRun must look like a run id');
  v = list([entry(fixByRun: '2026-13-40-01')]);
  check(v.fail && has(v, 'fixByRun'), 'an impossible fixByRun date fails');
  v = list([entry(fixByRun: '2026-12-32-01')]);
  check(v.fail, 'a rolled-over fixByRun date fails');
  v = list([entry(addedRun: '2026-13-40-01', fixByRun: '2026-13-41-01')]);
  check(v.fail, 'an impossible addedRun date fails');

  // the run must have completed unsuccessfully
  final one = {'group flaky one': true};
  v = run([entry()], stream('flaky_test.dart', one, success: null));
  check(v.fail, 'done with success null (engine closed) fails: ${v.lines}');
  v = run([entry()], stream('flaky_test.dart', one, success: true));
  check(v.fail, 'done with success true and exit 1 fails: ${v.lines}');
  v = run([entry()], stream('flaky_test.dart', one, success: false));
  check(!v.fail, 'done with success false is excused: ${v.lines}');

  // every terminal result is a failure, with or without an error event
  v = run(
    [entry()],
    stream(
      'flaky_test.dart',
      {'group flaky one': true, 'other': true},
      noError: {'other'},
    ),
  );
  check(v.fail, 'a failed testDone with no error event fails: ${v.lines}');
  v = run(
    [entry()],
    stream(
      'flaky_test.dart',
      {'group flaky one': true, 'other': true},
      failResult: 'error',
      noError: {'other'},
    ),
  );
  check(v.fail, 'a testDone with result error fails: ${v.lines}');
  v = run([
    entry(),
  ], stream('flaky_test.dart', one, noError: {'group flaky one'}));
  check(
    !v.fail && v.lines.any((l) => l.startsWith('::warning')),
    'a quarantined failed testDone with no error event is a warning: ${v.lines}',
  );

  // a quarantined test's own timeout is not excused
  v = run([
    entry(),
  ], stream('flaky_test.dart', one, timeouts: {'group flaky one'}));
  check(
    v.fail && has(v, 'timed out'),
    'a quarantined timeout fails: ${v.lines}',
  );
  check(
    !v.lines.any((l) => l.startsWith('::warning')),
    'a timeout is not a warning: ${v.lines}',
  );
  v = run([], stream('flaky_test.dart', one, timeouts: {'group flaky one'}));
  check(
    v.fail && has(v, 'Test timed out in') && !has(v, 'Quarantined test'),
    'an unquarantined timeout fails without naming the quarantine: ${v.lines}',
  );
  // a test's own wait that fails is an ordinary failure, so it is excused
  v = run(
    [entry()],
    stream(
      'flaky_test.dart',
      one,
    ).map((l) => l.replaceAll('boom', 'pumpAndSettle timed out')).toList(),
  );
  check(!v.fail, 'pumpAndSettle timed out is an ordinary failure: ${v.lines}');
  // only the runner's own text is a timeout: other wording is an ordinary failure
  for (final text in [
    'watcher timed out after 5 s',
    'TimeoutException after 0:00:05.000000: Future not completed',
  ]) {
    v = run(
      [entry()],
      stream(
        'flaky_test.dart',
        one,
      ).map((l) => l.replaceAll('boom', text)).toList(),
    );
    check(!v.fail, 'a failure saying "$text" is excused: ${v.lines}');
  }

  // a stream that contradicts itself fails. The quarantined failure is in each
  // stream, so only the contradiction stands between the run and an excuse.
  final okTest = stream('flaky_test.dart', {
    'group flaky one': true,
    'other': false,
  });
  v = run(
    [entry()],
    [
      ...okTest.take(okTest.length - 1),
      jsonEncode({
        'type': 'error',
        'testID': 2,
        'error': 'late',
        'stackTrace': '',
      }),
      okTest.last,
    ],
  );
  check(v.fail, 'an error after a successful testDone fails: ${v.lines}');
  final twice = stream('flaky_test.dart', {
    'group flaky one': true,
    'other': true,
  });
  v = run(
    [entry()],
    [
      ...twice.take(twice.length - 1),
      jsonEncode({
        'type': 'testDone',
        'testID': 2,
        'result': 'success',
        'skipped': false,
        'hidden': false,
      }),
      twice.last,
    ],
  );
  check(v.fail, 'a test done twice (failure, then success) fails: ${v.lines}');
  final hidden =
      stream(
            'flaky_test.dart',
            {'group flaky one': true, 'x (setUpAll)': true},
            failResult: 'error',
            noError: {'x (setUpAll)'},
          )
          .map(
            (l) => l.contains('"testID":2')
                ? l.replaceAll('"hidden":false', '"hidden":true')
                : l,
          )
          .toList();
  v = run([entry()], hidden);
  check(v.fail, 'a hidden testDone with result error fails: ${v.lines}');

  // malformed
  final bad = <String, String>{
    'not JSON': '{',
    'not an array': '{"a":1}',
    'entry not an object': '[1]',
  };
  bad.forEach((what, text) {
    final r = checkList(text, today);
    check(r.fail && has(r, '::error'), 'malformed ($what) fails');
  });
  for (final k in entry().keys) {
    final e = entry()..remove(k);
    v = list([e]);
    check(v.fail && has(v, k), 'missing $k fails');
  }
  check(list([entry(owner: 'Jane Doe')]).fail, 'a person is not an owner');
  check(list([entry(expires: 'soon')]).fail, 'a non-ISO expires fails');
  check(list([entry(expires: '2026-02-31')]).fail, 'an impossible date fails');
  check(list([entry(test: '')]).fail, 'an empty test name fails');
  check(!list([]).fail && list([]).lines.isEmpty, 'the empty list is valid');
  check(!list([entry()]).fail, 'a valid entry passes the check');
  // judging does not repeat the list's errors, but an invalid entry excuses nothing
  v = run([entry(owner: 'x')], stream('x_test.dart', {'a': false}), code: 0);
  check(!v.fail && v.lines.isEmpty, 'judge leaves list errors to checkList');
  v = run([entry(owner: 'x')], flaky);
  check(v.fail, 'an invalid entry excuses nothing');

  // a quarantined test that passes: a notice, the job passes
  v = run(
    [entry()],
    stream('flaky_test.dart', {'group flaky one': false}),
    code: 0,
  );
  check(!v.fail, 'a quarantined pass does not fail');
  check(
    v.lines.any((l) => l.startsWith('::notice')) && has(v, 'can be removed'),
    'a quarantined pass is a notice: ${v.lines}',
  );
  v = run([entry()], stream('flaky_test.dart', {'a': false}), code: 0);
  check(v.lines.isEmpty, 'an entry whose test did not run says nothing');

  // a started test that never finished: the tester died in the middle of it
  v = run(
    [entry()],
    stream(
      'flaky_test.dart',
      {'group flaky one': true, 'other': false},
      unfinished: {'other'},
    ),
  );
  check(v.fail, 'a started test with no testDone fails: ${v.lines}');
  v = run(
    [entry()],
    stream(
      'flaky_test.dart',
      {'group flaky one': true},
      unfinished: {'group flaky one'},
    ),
  );
  check(v.fail, 'a quarantined test with no testDone fails');

  // the suite announced more tests than the stream started
  final counted = {'group flaky one': true, 'other': false};
  v = run([entry()], stream('flaky_test.dart', counted, testCount: 2));
  check(!v.fail, 'a complete count passes: ${v.lines}');
  v = run([entry()], stream('flaky_test.dart', counted, testCount: 3));
  check(v.fail, 'a shortfall against testCount fails');

  // an entry that matches more than one started test (duplicate names)
  v = run(
    [entry()],
    stream('flaky_test.dart', {'group flaky one': true}) +
        stream('flaky_test.dart', {'group flaky one': false})
            .map((l) {
              // the second suite's test gets another id
              return l
                  .replaceAll('"id":1', '"id":2')
                  .replaceAll('"testID":1', '"testID":2');
            })
            .where((l) => !l.contains('"type":"done"'))
            .toList(),
  );
  check(
    v.fail && has(v, 'more than one'),
    'a duplicated name fails: ${v.lines}',
  );
  v = run(
    [entry()],
    stream('flaky_test.dart', {'group flaky one': false}) +
        stream('flaky_test.dart', {'group flaky one': false})
            .map(
              (l) => l
                  .replaceAll('"id":1', '"id":2')
                  .replaceAll('"testID":1', '"testID":2'),
            )
            .toList(),
    code: 0,
  );
  check(
    v.fail && has(v, 'more than one'),
    'a duplicated name fails on a clean run',
  );

  checkMain();

  if (failures > 0) exit(1);
  stdout.writeln('ok');
}

/// The command line: argument count, files, `--today`.
void checkMain() {
  final dir = Directory.systemTemp.createTempSync('quarantine_test');
  try {
    final json = File('${dir.path}/t.json')
      ..writeAsStringSync(
        stream('flaky_test.dart', {'group flaky one': true}).join('\n'),
      );
    final good = File('${dir.path}/q.json')
      ..writeAsStringSync(jsonEncode([entry()]));
    final broken = File('${dir.path}/b.json')..writeAsStringSync('{');
    final j = json.path, g = good.path, b = broken.path;
    const t = ['--today', '2026-12-18'];
    final missingList = '${dir.path}/none.json';
    final missingJson = '${dir.path}/none-t.json';

    var r = cli([j, 'app', g, '1', ...t]);
    check(
      r.$1 == 0 && r.$2.any((l) => l.startsWith('::warning')),
      'cli: a quarantined failure passes with a warning: $r',
    );
    r = cli([j, 'app', g, '255', ...t]);
    check(r.$1 == 1, 'cli: exit code 255 fails: $r');
    r = cli([j, 'app', missingList, '1', ...t]);
    check(
      r.$1 == 1 && r.$2.any((l) => l.contains('::error')),
      'cli: a missing list fails: $r',
    );
    r = cli(['--check', missingList, ...t]);
    check(r.$1 == 1, 'cli: --check of a missing list fails: $r');
    r = cli(['--check', b, ...t]);
    check(r.$1 == 1, 'cli: --check of a broken list fails: $r');
    r = cli(['--check', g, ...t]);
    check(r.$1 == 0, 'cli: --check of a good list passes: $r');
    r = cli(['--check', g, '--today', '2027-01-01']);
    check(r.$1 == 1, 'cli: --check of an expired list fails: $r');
    r = cli([missingJson, 'app', g, '1', ...t]);
    check(r.$1 == 1, 'cli: a missing json file with a failed run fails: $r');
    r = cli([missingJson, 'app', g, '0', ...t]);
    check(r.$1 == 0, 'cli: a missing json file with a clean run passes: $r');
    r = cli([j, 'app', g, '1', '--today', 'tomorrow']);
    check(r.$1 == 2, 'cli: a bad --today is a usage error: $r');
    r = cli([j, 'app', g, '1', '--today']);
    check(r.$1 == 2, 'cli: --today without a date is a usage error: $r');
    r = cli([j, 'app', g]);
    check(r.$1 == 2, 'cli: too few arguments is a usage error: $r');
    r = cli([j, 'app', g, 'x', ...t]);
    check(r.$1 == 2, 'cli: an exit code that is not a number: $r');
    r = cli([j, 'app', g, '1', 'extra', ...t]);
    check(r.$1 == 2, 'cli: too many arguments is a usage error: $r');
    r = cli(['--check', ...t]);
    check(r.$1 == 2, 'cli: --check with no list is a usage error: $r');
  } finally {
    dir.deleteSync(recursive: true);
  }
}
