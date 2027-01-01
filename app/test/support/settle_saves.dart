// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';

import 'notebook_folder.dart';
import 'real_io.dart';

/// Lets all the work of [nb] finish inside a widget test, before teardown: the
/// saves and also the reads and file checks (see `notebook_folder.dart`).
///
/// A save that starts inside the test's fake-time zone (the autosave timer
/// fires there) can't finish from `runAsync`: its callbacks wait for that
/// zone's microtasks, so `await nb.flush()` from `runAsync` waited forever and
/// once hung CI for the whole test timeout. [settleNotebooks] advances fake
/// time past the autosave delay and alternates it with short real delays so
/// the file IO can complete. It is bounded: if work is still running after
/// [limit] the test fails and names it.
Future<void> settleSaves(
  WidgetTester tester,
  Notebook nb, {
  Duration limit = const Duration(seconds: 20),
}) => settleNotebooks(tester: tester, notebooks: [nb], limit: limit);

/// The real time given to file IO in one turn of a loop below. It is not
/// scaled on CI: the loops end on a condition, so only their limit is.
const Duration _turn = Duration(milliseconds: 5);

/// Moves the test clock [turns] times by [step], with a short real turn after
/// each, then pumps until none of [notebooks] has work in flight for three
/// turns in a row. Fails after [limit] (scaled by [realIoScale]) naming the
/// work. It does not see work the notebook does not report (a new page or
/// binder folder, a template, the inbox, a search, a dialog's own reads): use
/// [pumpUntil] with what the test needs for those, and [settleLong] before a
/// check that something did not happen.
Future<void> settleIdle(
  WidgetTester tester,
  Iterable<Notebook> notebooks, {
  int turns = 6,
  Duration step = const Duration(milliseconds: 100),
  Duration limit = const Duration(seconds: 20),
}) async {
  for (var i = 0; i < turns; i++) {
    await tester.pump(step);
    await tester.runAsync(() => Future<void>.delayed(_turn));
  }
  final clock = Stopwatch()..start();
  var quiet = 0;
  while (true) {
    final busy = inFlightOf(notebooks);
    quiet = busy == null ? quiet + 1 : 0;
    // Not pumped again: a timer could start work that nobody then looks at.
    if (quiet == 3) return;
    if (busy != null && clock.elapsed > limit * realIoScale) {
      fail('Notebook work did not finish within ${limit * realIoScale}: $busy.');
    }
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(() => Future<void>.delayed(_turn));
  }
}

/// Pumps for [real] time, then until [notebooks] are idle. For a check that
/// something did not happen: nothing says when a job that should not run is
/// over, so a late one gets this long to show itself.
Future<void> settleLong(
  WidgetTester tester,
  Iterable<Notebook> notebooks, {
  Duration real = const Duration(milliseconds: 1500),
}) async {
  final clock = Stopwatch()..start();
  while (clock.elapsed < real) {
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
  }
  await settleIdle(tester, notebooks, turns: 0);
}

/// Pumps until [done]: each turn moves the test clock by [step] and gives real
/// IO [pause]. Fails after [limit] of real time (scaled by [realIoScale])
/// saying [what] it waited for.
Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() done,
  String what, {
  Duration step = const Duration(milliseconds: 10),
  Duration pause = const Duration(milliseconds: 10),
  Duration limit = const Duration(seconds: 30),
}) async {
  final clock = Stopwatch()..start();
  while (!done()) {
    if (clock.elapsed > limit * realIoScale) fail('Gave up waiting for $what.');
    await tester.pump(step);
    await tester.runAsync(() => Future<void>.delayed(pause));
  }
}
