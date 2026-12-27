// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart' show fail;

/// How much longer to let real file IO run in widget tests on a CI runner
/// (GitHub Actions sets `CI=true`), whose disk is much slower than a
/// development machine's. Tests alternate the test clock with short real
/// delays so IO started from a frame can finish; on CI those delays were
/// sometimes too short and a different test failed each run.
final int realIoScale = Platform.environment['CI'] == 'true' ? 4 : 1;

/// A real delay of [ms] milliseconds, scaled by [realIoScale]. In steps of 100 ms at
/// most: a [TestClock] takes a longer timer for one of the app, and that one ends only
/// when the test moves the clock (with CI's scale: never).
Future<void> realIoPause(int ms) async {
  for (var left = ms * realIoScale; left > 0; left -= 100) {
    await Future<void>.delayed(Duration(milliseconds: left < 100 ? left : 100));
  }
}

/// Real time until [done], polled every 10 ms: waits on the condition itself
/// rather than a delay that is long enough on one machine. Fails after
/// [limit] (scaled by [realIoScale]) saying what it waited for.
Future<void> realIoUntil(
  bool Function() done,
  String what, {
  Duration limit = const Duration(seconds: 10),
}) async {
  final end = DateTime.now().add(limit * realIoScale);
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting for $what');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// The text of [file] now, for a wait: empty while it can't be read. A save moves the old
/// file aside before the new one is in place, so for a moment there is none, and Windows
/// refuses a read of one that is being written.
String textNow(File file) {
  try {
    return file.readAsStringSync();
  } on FileSystemException {
    return '';
  }
}

/// Test-clock time until [done], polled every 10 ms, for a widget test whose
/// caller pumps the clock while real IO runs between pumps. Fails after
/// [limit] of test-clock time, which does not shrink on a loaded machine.
Future<void> fakeUntil(
  bool Function() done,
  String what, {
  Duration limit = const Duration(seconds: 10),
}) async {
  const step = Duration(milliseconds: 10);
  for (var waited = Duration.zero; !done(); waited += step) {
    if (waited >= limit) fail('timed out waiting for $what');
    await Future<void>.delayed(step);
  }
}
