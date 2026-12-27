// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A model of how the notebook uses the gate (0316), on the real gate and a fake
// clock: folders that always answer, late or not, a tick every 10 s that looks at
// all of them, looks at single files, and one queue in which each look has its
// turn. However the questions fall, the tick gets its turn within a fixed time.

import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/drive_gate.dart';

const _slowest = 119; // seconds a question takes at most
const _tick = 10;

// The longest wait for the queue in this model; a run over it fails by itself.
const _queue = 60;

// The longest a tick can take to its turn: the time to the tick; its questions;
// the queue; the folders that put it off there; the questions others still had
// out; the answers that got too old; all of them once more; the queue again.
const _bound = _tick + 5 * _slowest + 2 * _queue;

class _Model {
  _Model(int seed, this.now) : r = Random(seed) {
    n = 1 + seed % 10;
    jitter = seed ~/ 10 % 2 == 1;
    changes = seed ~/ 20 % 2 == 1;
    fileLooks = const [0.0, 0.02, 0.1, 0.3][seed ~/ 40 % 4];
    // A third of the folders answer in time.
    delays = [
      for (var i = 0; i < n; i++)
        r.nextInt(3) == 0 ? r.nextDouble() * 2.9 : r.nextDouble() * _slowest,
    ];
    gate = DriveGate(clock: now, question: _question);
    listed = [for (var i = 0; i < n; i++) '/$i'];
    for (final f in listed) {
      _later(r.nextDouble() * _slowest, () => _file(f, 0));
    }
    timers.add(Timer.periodic(const Duration(seconds: _tick), (_) => _ticks()));
    timers.add(Timer.periodic(const Duration(seconds: 1), (_) => _second()));
  }

  final Random r;
  final Duration Function() now;
  late final int n;
  late final bool jitter;
  late final bool changes;
  late final double fileLooks;
  late final List<double> delays;
  late final DriveGate gate;
  final timers = <Timer>[];

  late List<String> listed;
  final sent = <String, Duration>{}; // questions that are out
  final last = <String, Duration>{}; // the last answer of each folder
  final questions = <String, int>{};
  final wanted = <String, int>{}; // the most questions the looks may ask
  final had = <DriveLook>{}; // looks that had their turn
  final wrong = <String>[];
  var queue = Future<void>.value();
  var waiting = 0;
  var ticks = 0, runs = 0, putOff = 0;
  var from = Duration
      .zero; // the last turn of the tick, or the last change of the list
  var gap = Duration.zero, longestQueue = Duration.zero;

  void _later(double seconds, void Function() f) =>
      timers.add(Timer(Duration(milliseconds: (seconds * 1000).round()), f));

  Future<Object?> _question(String f) {
    if (sent.containsKey(f)) wrong.add('two questions to $f at once');
    questions[f] = (questions[f] ?? 0) + 1;
    sent[f] = now();
    final d = delays[int.parse(f.substring(1))];
    final s = jitter ? min(_slowest, d * (0.5 + r.nextDouble())) : d;
    final done = Completer<Object?>();
    _later(s.toDouble(), () {
      sent.remove(f);
      last[f] = now();
      done.complete(null);
    });
    return done.future;
  }

  void _second() {
    for (var i = 0; i < n; i++) {
      if (r.nextDouble() < fileLooks) _file('/$i', r.nextInt(5));
    }
    if (changes && r.nextInt(600) == 0) {
      listed = [
        for (var i = 0; i < n; i++)
          if (r.nextInt(4) != 0) '/$i',
      ];
      from = now();
      for (final f in listed) {
        wanted[f] = (wanted[f] ?? 0) + 3;
      }
      gate.listed();
    }
  }

  void _ticks() {
    ticks++;
    unawaited(_look('tick', () => listed, once: true));
  }

  void _file(String folder, int file) {
    wanted[folder] = (wanted[folder] ?? 0) + 1;
    unawaited(_look('$folder/$file', () => [folder]));
  }

  Future<void> _look(
    String key,
    List<String> Function() folders, {
    bool once = false,
  }) async {
    final look = await gate.look(
      key,
      folders,
      (l) => _run(l, folders),
      once: once,
    );
    if (look != null) await _run(look, folders);
  }

  // One job in the queue. Its work keeps the queue half busy at most.
  Future<void> _run(DriveLook look, List<String> Function() folders) {
    final since = now();
    waiting++;
    return queue = queue.then((_) async {
      waiting--;
      final waited = now() - since;
      if (waited > longestQueue) longestQueue = waited;
      if (!gate.turn(look)) {
        putOff++;
        return;
      }
      if (!had.add(look)) wrong.add('${look.key} runs twice');
      for (final f in folders()) {
        // The queue's time comes on top of the age of an answer.
        final at = last[f];
        if (at == null || since - at > const Duration(minutes: 2)) {
          wrong.add('${look.key} runs on an old answer of $f');
        }
        final out = sent[f];
        if (out != null && now() - out > gate.limit) {
          wrong.add('${look.key} runs on $f, which is silent');
        }
      }
      if (look.key == 'tick') {
        runs++;
        _turnOfTick();
      }
      if (waiting > 6) return;
      final done = Completer<void>();
      _later(r.nextDouble() * 8, done.complete);
      await done.future;
    });
  }

  void _turnOfTick() {
    if (now() - from > gap) gap = now() - from;
    from = now();
  }

  void end() {
    _turnOfTick();
    for (final t in timers) {
      t.cancel();
    }
    gate.dispose();
  }
}

void main() {
  testWidgets(
    '200 models of folders that always answer: every tick gets its turn in time',
    (tester) async {
      Duration clock() => tester.binding.clock.now().difference(DateTime(2000));
      var putOff = 0;
      for (var seed = 0; seed < 200; seed++) {
        final start = clock();
        final m = _Model(seed, () => clock() - start);
        await tester.pump(const Duration(minutes: 30));
        m.end();
        await tester.pump(); // what the end completed
        final why =
            'seed $seed: ${m.n} folders, jitter ${m.jitter}, list changes ${m.changes}, '
            '${m.fileLooks} file looks a second; ${m.runs} turns of ${m.ticks} ticks, ${m.putOff} looks put off';
        expect(m.wrong, isEmpty, reason: why);
        expect(
          m.longestQueue.inSeconds,
          lessThanOrEqualTo(_queue),
          reason: why,
        );
        expect(m.gap.inSeconds, lessThanOrEqualTo(_bound), reason: why);
        expect(m.runs, lessThanOrEqualTo(m.ticks), reason: why);
        for (final f in m.questions.keys) {
          // A tick asks a folder at most three times: at first, when its answer is
          // too old, and with all the others.
          expect(
            m.questions[f],
            lessThanOrEqualTo((m.wanted[f] ?? 0) + 3 * (m.runs + 1)),
            reason: '$f, $why',
          );
        }
        putOff += m.putOff;
      }
      expect(putOff, greaterThan(500), reason: 'the model meets late turns');
    },
  );
}
