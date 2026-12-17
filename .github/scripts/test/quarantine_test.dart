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
/// name and whether it fails.
List<String> stream(
  String file,
  Map<String, bool> results, {
  String pkg = 'app',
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
          'url': 'file:///work/noted/$pkg/test/$file',
        },
      }),
    );
    if (fails) {
      out.add(
        jsonEncode({
          'type': 'error',
          'testID': id,
          'error': 'boom',
          'stackTrace': '',
        }),
      );
    }
    out.add(
      jsonEncode({
        'type': 'testDone',
        'testID': id,
        'result': fails ? 'failure' : 'success',
        'hidden': false,
      }),
    );
    id++;
  });
  return out;
}

Map<String, Object?> entry({
  String file = 'app/test/flaky_test.dart',
  String test = 'group flaky one',
  String package = 'app',
  String owner = 'pm',
  String addedRun = '2026-12-16-01',
  String fixByRun = '2026-12-17-01',
  String expires = '2026-12-20',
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

bool has(Verdict v, String s) => v.lines.any((l) => l.contains(s));

void main() {
  final flaky = stream('flaky_test.dart', {
    'group flaky one': true,
    'other': false,
  });

  // quarantined failure: a warning naming entry, owner, fixByRun; the job passes
  var v = run([entry()], flaky);
  check(!v.fail, 'a quarantined failure does not fail');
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

  // a unique prefix of the name covers the test
  v = run([entry(test: 'group flaky')], flaky);
  check(!v.fail && has(v, '::warning'), 'a name prefix quarantines');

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
  v = run([entry()], flaky.take(0).toList());
  check(
    v.fail && has(v, '::error'),
    'a failed run with no failed test (timeout) fails',
  );

  // a clean run with an empty list passes quietly
  v = run([], stream('flaky_test.dart', {'a': false}), code: 0);
  check(!v.fail && v.lines.isEmpty, 'a clean run with no entries is quiet');

  // forbidden entries
  for (final f in [
    'app/test/delete_sites_test.dart',
    'app/test/stored_reads_test.dart',
    'packages/noted_mcp/test/invariant_test.dart',
    'packages/noted_mcp/test/version_gate_test.dart',
    'app/test/recovery_store_test.dart',
    'packages/boxes/note/test/note_codec_test.dart',
    'app/test/sealed_writers_source_test.dart',
    'packages/boxes/note/test/paste_wait_source_test.dart',
  ]) {
    v = run([entry(file: f)], stream('x_test.dart', {'a': false}), code: 0);
    check(v.fail && has(v, '::error') && has(v, 'forbidden'), 'forbidden: $f');
    // even when the test fails, the entry excuses nothing
    final name = f.split('/').last;
    v = run([entry(file: f)], stream(name, {'group flaky one': true}));
    check(v.fail, 'forbidden entry does not excuse a failure: $f');
  }

  // expired
  v = run(
    [entry(expires: '2026-12-17')],
    stream('x_test.dart', {'a': false}),
    code: 0,
  );
  check(v.fail && has(v, 'expired'), 'an expired entry fails');
  v = run(
    [entry(expires: '2026-12-18')],
    stream('x_test.dart', {'a': false}),
    code: 0,
  );
  check(!v.fail, 'an entry expiring today still holds');
  v = run([entry(expires: '2026-12-17')], flaky);
  check(v.fail, 'an expired entry excuses nothing');

  // more than 7 days
  v = run([entry(expires: '2026-12-24')], flaky, code: 0);
  check(
    v.fail && has(v, '7 days'),
    'expires more than 7 days after addedRun fails',
  );
  v = run([entry(expires: '2026-12-23')], flaky);
  check(!v.fail, 'exactly 7 days is allowed');

  // malformed
  final bad = <String, String>{
    'not JSON': '{',
    'not an array': '{"a":1}',
    'entry not an object': '[1]',
  };
  bad.forEach((what, text) {
    final r = judge(
      jsonLines: flaky,
      dir: 'app',
      listText: text,
      exitCode: 0,
      today: today,
    );
    check(r.fail && has(r, '::error'), 'malformed ($what) fails');
  });
  for (final k in entry().keys) {
    final e = entry()..remove(k);
    v = run([e], flaky, code: 0);
    check(v.fail && has(v, k), 'missing $k fails');
  }
  v = run([entry(owner: 'Jane Doe')], flaky, code: 0);
  check(v.fail, 'an owner that is not a build role fails');
  v = run([entry(expires: 'soon')], flaky, code: 0);
  check(v.fail, 'a non-ISO expires fails');
  v = run([entry(expires: '2026-02-31')], flaky, code: 0);
  check(v.fail, 'an impossible date fails');
  v = run([entry(test: '')], flaky, code: 0);
  check(v.fail, 'an empty test name fails');
  v = run([entry(), entry(file: 'app/test/delete_sites_test.dart')], flaky);
  check(v.fail, 'one bad entry fails the job even when the valid one matches');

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

  if (failures > 0) exit(1);
  stdout.writeln('ok');
}
