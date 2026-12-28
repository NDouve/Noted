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

/// Frames and real time until [nb] has nothing under way, for 5 s at most: a test may
/// hold some of it on purpose. For after a test's own rounds of frames, whose number
/// is no measure of a slow disk. The test clock moves 1 ms a round.
Future<void> letWorkEnd(WidgetTester t, Notebook nb) async {
  final going = inRealTime(const Duration(seconds: 5));
  while (nb.inFlightForTest != null && going()) {
    await t.pump(const Duration(milliseconds: 1));
    await t.runAsync(() => realIoPause(10));
  }
}
