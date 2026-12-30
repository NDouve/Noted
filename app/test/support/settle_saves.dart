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

/// `nb.flush()` in a widget test whose saves may be under way: awaited in `runAsync`
/// while a save of the test's zone goes on, it waits for ever ([settleSaves]), so that
/// one ends first. For the end of a test: work begun in `runAsync` after it can wait for
/// ever behind the save that ended in the test's zone.
Future<void> flushSaves(WidgetTester t, Notebook nb) async {
  await settleSaves(t, nb);
  await t.runAsync(nb.flush);
}

/// [Notebook.load], and the replay of the kept edits with it. Noted waits 5 s for a step
/// of that, and then shows the pages while it goes on: on a slow disk a test would look
/// too early.
Future<void> loadAndReplay(Notebook nb) async {
  await nb.load();
  await replayEnded(nb);
}

/// Passes of the recovery of [nb] until [done]. One is enough on a quick disk; a pass
/// that meets a step of over 5 s leaves the rest to the next. Real time passes between
/// them: one that recovery refuses ends at once, and would never let that step return.
Future<void> recoverUntil(Notebook nb, bool Function() done, String what) async {
  final inTime = inRealTime();
  while (true) {
    await nb.recoverNowForTest();
    await replayEnded(nb);
    if (done()) return;
    if (!inTime()) fail('timed out waiting for $what');
    await realIoPause(10);
  }
}

/// Real time until no replay of kept edits is under way in [nb].
Future<void> replayEnded(Notebook nb) => realIoUntil(
  () => !RegExp('recoverPending|a step of the replay').hasMatch(nb.inFlightForTest ?? ''),
  'the replay of the kept edits to end',
);

/// Frames and real time until [nb] has nothing under way. For after a test's own rounds
/// of frames, whose number is no measure of a slow disk. The test clock moves 1 ms a
/// round, so a change that waits for a longer autosave delay counts as nothing: only the
/// test's clock saves it, and real time is no use. Fails after [limit] of real time,
/// naming what was running: work that waits for something else of the test's.
///
/// Not for a change made inside `runAsync`: its autosave timer runs in real time, so that
/// save can still come after this returns. Use [settleSaves] there.
Future<void> letWorkEnd(WidgetTester t, Notebook nb, {Duration limit = const Duration(seconds: 20)}) async {
  final going = inRealTime(limit);
  for (String? work; (work = _workOf(nb)) != null;) {
    if (!going()) fail('Notebook work did not end in real time alone: $work.');
    await pumpIoRound(t);
  }
}

// What [nb] has in flight but a change that waits for the autosave timer, unless that
// one ends within a few rounds ([settleNotebooks] takes the same delay for a short one).
String? _workOf(Notebook nb) {
  final work = nb.inFlightForTest;
  if (work == null || nb.saveDelay <= const Duration(milliseconds: 100)) return work;
  final waits = work.split('; ').every((w) => w.endsWith(' waiting for the autosave timer') || w == 'autosave timer running');
  return waits ? null : work;
}
