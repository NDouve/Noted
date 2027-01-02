// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_core/noted_core.dart';

import 'support/hung_save_model.dart';
import 'support/real_io.dart';
import 'support/stop_store.dart';

// The model of support/hung_save_model.dart: runs that went wrong once, and random ones.
//
// More seeds: --dart-define=HUNG_FROM=1000 --dart-define=HUNG_TO=1400.
void main() {
  useHungModel();

  // The model itself, on a slow machine.
  test('a job on the recovery folder is over its limit by the clock only while the test stops recovery', () => clock.run(() async {
    final nb = await start();
    final rec = nb.recoveryStoreForTest!;
    rec.hook = (_) => Future.value(); // the clock does not wait for recovery then
    Future<String> slow() => over(rec.transaction((tx) async {
      await realIoPause(800);
      return 'done';
    }));
    expect(await slow(), 'done');
    recoveryStopped = true;
    await expectLater(slow(), throwsA(isA<RecoveryTimeout>()));
  }));

  test('a job on the recovery folder that waits for the clock ends as the clock goes on', () => clock.run(() async {
    final nb = await start();
    var began = false, ended = false;
    unawaited(nb.recoveryStoreForTest!.transaction((tx) {
      began = true;
      return Future<void>.delayed(const Duration(milliseconds: 400));
    }).then((_) => ended = true));
    Timer(const Duration(milliseconds: 200), () {}); // due before it
    await realIoUntil(() => began, 'the job to start');
    await forward(nb, const Duration(seconds: 1));
    expect(ended, isTrue);
  }), timeout: const Timeout(Duration(seconds: 30)));

  test('nor is it out of time for its kept copies, or for the rest, before that', () => clock.run(() async {
    final nb = await start();
    final rec = nb.recoveryStoreForTest!;
    rec.hook = (_) => Future.value();
    final late = await over(rec.transaction((tx) async {
      await tx.copying((stillWanted) async {
        await realIoPause(800);
        expect(stillWanted(), isTrue);
      });
      return tx.outOfTime;
    }));
    expect(late, isFalse);
  }), timeout: const Timeout(Duration(seconds: 60)));

  test('a save that stops at its publish does not stop the mark that recovery is writing', () => clock.run(() async {
    final nb = await start();
    final rec = nb.recoveryStoreForTest!;
    final marking = Completer<void>(), stopped = Completer<void>();
    rec.hook = (point) async {
      if (point != 'mark-landed' || marking.isCompleted) return;
      marking.complete();
      await stopped.future;
    };
    nb.current!.insertBox(box('word 0.'));
    store.slow = const Duration(seconds: 4); // so recovery keeps it, and marks it once it has landed
    await over(nb.flush());
    store.slow = Duration.zero;
    await over(marking.future);
    store.stopAt(nb, Stop.publish);
    debugAfterMoveAside = store.pauseAtPublish;
    stopped.complete();
    await realIoUntil(() => rec.indexEntries.every((e) => e.landed != null), 'the mark to be written');
    expect(store.stopped, 0);
    store.at = null;
    await settle(nb, const Duration(seconds: 4));
  }), timeout: const Timeout(Duration(seconds: 60)));

  // Recovery is only slow, not stopped, however far the clock goes meanwhile.
  for (final then in ['killed', 'typed, returns', 'typed, fails', 'left, returns', 'move', 'moved elsewhere', 'discard', 'discard kept']) {
    for (final stop in [Stop.write, Stop.publish]) {
      if (stop != Stop.write && (then.startsWith('move') || then.startsWith('discard'))) continue;
      test('two entries, ${stop.name}, then $then, on a recovery disk that takes 200 ms for each step', () => clock.run(() async {
        recoverySlow = const Duration(milliseconds: 200);
        final r = await killedAnywhere(stop, ['undo', 'delete', 'word 1.'], then, 'delete', (0, 1));
        expect(r.bad, isEmpty);
      }), timeout: const Timeout(Duration(minutes: 3)));
    }
  }
  for (final stop in [Stop.write, Stop.publish, Stop.read]) {
    test('a run, ${stop.name}, on a recovery disk that takes 200 ms for each step', () => clock.run(() async {
      recoverySlow = const Duration(milliseconds: 200);
      final r = await play((stop: stop, end: End.returns, steps: ['word', '+6000', 'delete word 99.', '+3500', 'switch', '+6000', 'recovery hangs', '+1500', 'recovery answers', '+100']));
      expect(r.bad, isEmpty, reason: r.told);
    }), timeout: const Timeout(Duration(minutes: 3)));
  }

  // Runs in which something went wrong once.
  final scripts = <String, Script>{
    '1008': (stop: Stop.publish, end: End.returns, steps: ['word', '+6000', 'undo', '+1500', '+3500', '+600', 'word', '+1700', 'switch', '+3500']),
    '1107': (stop: Stop.write, end: End.fails, steps: ['delete page', '+1500', 'note', '+1500', 'switch', '+4200', 'switch', '+600']),
    '1120': (stop: Stop.read, end: End.returns, steps: ['word', '+600', 'undo', '+600', 'switch', '+3500', '+12000']),
    '1157': (stop: Stop.publish, end: End.changedElsewhere, steps: ['delete page', '+6000', 'word', '+18000', '+7000', 'recovery hangs', '+1500', 'recovery answers', '+100']),
    '1192': (stop: Stop.read, end: End.fails, steps: ['delete word 99.', '+600', 'note', '+1500', 'word', '+1500', 'note', '+100', 'move', '+6000', 'switch', '+6000', 'move', '+6600', 'recovery hangs', '+100']),
    '1194': (stop: Stop.publish, end: End.changedElsewhere, steps: ['note', '+1500', 'word', '+3500', 'note', '+3500', 'switch', '+3600', 'switch', '+1500', 'switch', '+3500', 'switch', '+600']),
  };
  scripts['with an undone delete, the folder away and a refused delete'] = (stop: Stop.read, end: End.changedElsewhere, steps: ['delete word 99.', '+6000', 'undo', '+3500', 'folder away', '+6000', 'delete page', '+100', '+600', '+3500', '+6000']);
  scripts['1109'] = (stop: Stop.publish, end: End.fails, steps: ['delete word 99.', '+3500', 'undo', '+6000', 'note', '+1500', 'delete page', '+3500', '+100', '+1500', '+100', '+6000', '+3500', 'folder away', '+3500', '+100']);
  scripts['1516'] = (stop: Stop.write, end: End.fails, steps: ['word', '+3500', 'folder away', '+1500', 'delete word 0.', '+100', 'delete page', '+1500']);
  // What was typed last is still being kept when the page goes.
  scripts['1957'] = (stop: Stop.queue, end: End.changedElsewhere, steps: ['delete word 99.', '+1500', 'undo', '+600', 'note', '+6000', 'note', '+100', 'delete page', '+1500']);
  scripts['1783'] = (stop: Stop.queue, end: End.fails, steps: ['recovery hangs', '+600', 'word', '+3500', 'word', '+100', 'delete page', '+3500', 'recovery answers', '+6000']);
  scripts['1639'] = (stop: Stop.publish, end: End.changedElsewhere, steps: ['note', '+3500', 'undo', '+100', 'delete page', '+3500', '+1500']);
  // The delete is refused: the box that was removed before it stays removed.
  for (final gap in ['+100', '+1500']) {
    scripts['with a refused delete, folder away $gap'] = (stop: Stop.write, end: End.returns, steps: ['word', '+3500', 'folder away', '+1500', 'delete word 0.', gap, 'delete page', '+1500']);
    scripts['with a refused delete, publish $gap'] = (stop: Stop.publish, end: End.returns, steps: ['word', '+3500', 'delete word 0.', gap, 'delete page', '+1500']);
  }
  // The page is deleted while the save hangs: at once, and once the edit is queued.
  for (final end in [End.returns, End.fails]) {
    for (final edit in ['word', 'delete word 0.', 'nothing']) {
      for (final gap in ['+100', '+1500']) {
        scripts['with its page deleted, ${end.name}, $edit $gap'] = (stop: Stop.write, end: end, steps: ['word', '+3500', edit, gap, 'delete page', '+1500']);
      }
    }
  }
  // A saved box is deleted, and that is undone: the page is as its file was, and
  // still not as the save that hangs has it.
  for (final stop in Stop.values) {
    for (final end in [End.returns, End.killed]) {
      if (stop == Stop.check && end == End.killed) continue; // the weaker group
      scripts['with an undone delete, left, ${stop.name} ${end.name}'] = (stop: stop, end: end, steps: ['delete word 99.', '+6000', 'undo', '+1000', 'switch', '+10000']);
      scripts['with a redone delete, left, ${stop.name} ${end.name}'] = (stop: stop, end: end, steps: ['delete word 99.', '+6000', 'undo', '+1000', 'redo', '+100', 'switch', '+10000']);
    }
  }
  scripts.forEach((name, script) {
    test('run $name', () => clock.run(() async {
      final r = await play(script);
      expect(r.bad, isEmpty, reason: r.told);
    }));
  });

  // The weaker group.
  final comesBack = <String, Script>{
    '1002': (stop: Stop.check, end: End.fails, steps: ['undo', '+8100', 'undo', '+6000', 'recovery hangs', '+6000', 'word', '+100', 'undo', '+3500']),
    '1087': (stop: Stop.check, end: End.fails, steps: ['delete word 99.', '+100', 'switch', '+19000']),
    '1095': (stop: Stop.check, end: End.fails, steps: ['recovery hangs', '+1500', 'delete word 99.', '+6800', 'word', '+100', 'word', '+3500', 'word', '+1500']),
  };
  comesBack.forEach((name, script) {
    test('run $name: nothing is lost', () => clock.run(() async {
      final r = await play(script);
      expect(r.missing, isEmpty, reason: r.told);
    }));
    test('run $name: nothing comes back', () => clock.run(() async {
      final r = await play(script);
      expect(r.bad, isEmpty, reason: r.told);
    }), skip: '0128 keeps the replaced version, which is merged back: parked with the maintainer as a question about 0128');
  });
  const from = int.fromEnvironment('HUNG_FROM', defaultValue: 1), to = int.fromEnvironment('HUNG_TO', defaultValue: 41);
  // Always: a delete that is refused behind a hung save brought a removed box back.
  const always = [1516, 1639, 1743];
  for (final seed in {...always, for (var s = from; s < to; s++) s}) {
    test('seed $seed', () => clock.run(() async {
      final r = await play(null, Random(seed));
      if (const bool.fromEnvironment('HUNG_TABLE') && r.bad.isNotEmpty && !r.cutOff) {
        // ignore: avoid_print
        print('SEED $seed ${r.bad} | ${r.told}');
      }
      expect(r.cutOff ? r.missing : r.bad, isEmpty, reason: r.told);
    }), timeout: const Timeout(Duration(minutes: 2)));
  }
}
