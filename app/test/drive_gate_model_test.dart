// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A model of how the notebook uses the gate (0316), on the real gate and fake
// clocks: folders that always answer, late or not, a tick every 10 s that looks at
// all of them, events of single files and of moves, and one queue in
// which each look has its turn, or its turns. The machine sleeps now and then, the
// time of day is set, and a save blocks the queue. However the questions fall, the
// tick gets its turn within a fixed time, and what the last event of a file
// brought is looked at after it.

import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/drive_gate.dart';

const _slowest = 119; // seconds a question takes at most
const _tick = 10;
const _oldest = Duration(minutes: 4);

// The longest wait for the queue in this model while nothing blocks it.
const _queue = 60;

// The longest from one turn of the tick to the next while nothing blocks the
// queue and the machine doesn't sleep. Measured: 592 s is the worst of 2400 seeds.
// It rests on short waits for the queue, as an answer ages while its look waits.
const _bound = 620;

class _Model {
  _Model(int seed, this.now) : r = Random(seed) {
    n = 1 + seed % 10;
    jitter = seed ~/ 10 % 2 == 1;
    changes = seed ~/ 20 % 2 == 1;
    events = const [0.0, 0.02, 0.1, 0.3][seed ~/ 40 % 4];
    // A third of the folders answer in time.
    delays = [
      for (var i = 0; i < n; i++)
        r.nextInt(3) == 0 ? r.nextDouble() * 2.9 : r.nextDouble() * _slowest,
    ];
    gate = DriveGate(clock: now, wall: _wall, question: _question);
    listed = [for (var i = 0; i < n; i++) '/$i'];
    for (final f in listed) {
      _later(r.nextDouble() * _slowest, () => _event([f], 0));
    }
    timers.add(Timer.periodic(const Duration(seconds: _tick), (_) => _ticks()));
    happens = Timer.periodic(const Duration(seconds: 1), (_) => _second());
    // Some of it in every third model, so that the others show the plain gap.
    if (seed % 3 == 0) {
      _later(300 + r.nextDouble() * 900, _sleep);
      _later(300 + r.nextDouble() * 900, () {
        ahead += Duration(minutes: r.nextInt(240) - 120); // set by hand
        _disturbed();
      });
    }
    if (seed % 3 == 1) _later(300 + r.nextDouble() * 300, () => blocks = true);
  }

  static const blocked = Duration(minutes: 20);

  final Random r;
  final Duration Function() now;
  late final int n;
  late final bool jitter;
  late final bool changes;
  late final double events;
  late final List<double> delays;
  late final DriveGate gate;
  late final Timer happens;
  final timers = <Timer>[];

  late List<String> listed;
  final sent = <String, Duration>{}; // questions that are out
  final last = <String, Duration>{}; // the last answer of each folder
  final questions = <String, int>{};
  final wanted = <String, int>{}; // the most questions the looks may ask
  final brought = <String, int>{}; // the events of each file or move
  final looked = <String, int>{}; // how many of them a look has seen
  final wrong = <String>[];
  var queue = Future<void>.value();
  var waiting = 0;
  var blocks = false; // the next job blocks the queue
  var ahead = Duration.zero; // the time of day before the clock
  var slept = Duration.zero; // when the machine last did
  var ticks = 0, runs = 0, putOff = 0;
  // The last turn of the tick, or the last thing that starts its time anew: the
  // list changed, the machine slept, the queue was blocked until now.
  var from = Duration.zero;
  var gap = Duration.zero, longestQueue = Duration.zero;

  DateTime _wall() => DateTime(2000).add(now() + ahead);

  void _later(double seconds, void Function() f) =>
      timers.add(Timer(Duration(milliseconds: (seconds * 1000).round()), f));

  void _sleep() {
    ahead += const Duration(hours: 5);
    slept = now();
    _disturbed();
  }

  void _disturbed() {
    from = now();
    for (final f in delays.indexed) {
      _may('/${f.$1}', 3);
    }
  }

  void _may(String folder, int asks) =>
      wanted[folder] = (wanted[folder] ?? 0) + asks;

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
      if (r.nextDouble() < events) _event(['/$i'], r.nextInt(5));
    }
    if (n > 1 && r.nextDouble() < events / 2) {
      final i = r.nextInt(n - 1);
      _event(['/$i', '/${i + 1}'], 0); // a file moved from one to the other
    }
    if (changes && r.nextInt(600) == 0) {
      listed = [
        for (var i = 0; i < n; i++)
          if (r.nextInt(4) != 0) '/$i',
      ];
      from = now();
      for (final f in listed) {
        _may(f, 3);
      }
      gate.listed();
    }
  }

  void _ticks() {
    ticks++;
    unawaited(_look('tick', () => listed, once: true));
  }

  void _event(List<String> folders, int file) {
    final key = '$folders$file';
    brought[key] = (brought[key] ?? 0) + 1;
    for (final f in folders) {
      _may(f, folders.length == 1 ? 1 : 3);
    }
    unawaited(_look(key, () => folders));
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

  // The tick has a turn at once and one in the queue; a look at a move has one in
  // the queue for each file.
  Future<void> _run(DriveLook look, List<String> Function() folders) async {
    if (look.key == 'tick') {
      if (!_turn(look, folders, more: true)) return;
      await _job(look, folders, () {
        runs++;
        _turnOfTick();
      });
      return;
    }
    // Each part sees what was there when it had its turn: the look has seen what
    // the first one could.
    int? seen;
    final parts = folders().length;
    for (var i = 0; i < parts; i++) {
      final went = await _job(
        look,
        folders,
        () => seen ??= brought[look.key],
        more: i < parts - 1,
      );
      if (!went) return;
    }
    looked[look.key] = max(looked[look.key] ?? 0, seen!);
  }

  bool _turn(
    DriveLook look,
    List<String> Function() folders, {
    required bool more,
  }) {
    if (!gate.turn(look, more: more)) {
      putOff++;
      for (final f in folders()) {
        _may(f, 3);
      }
      return false;
    }
    for (final f in folders()) {
      final at = last[f];
      if (at == null || now() - at > _oldest || at < slept) {
        wrong.add('${look.key} runs on an old answer of $f');
      }
      final out = sent[f];
      if (out != null && now() - out > gate.limit) {
        wrong.add('${look.key} runs on $f, which is silent');
      }
    }
    return true;
  }

  // One job in the queue. Its work keeps the queue half busy at most.
  Future<bool> _job(
    DriveLook look,
    List<String> Function() folders,
    void Function() then, {
    bool more = false,
  }) async {
    final since = now();
    var went = false;
    waiting++;
    await (queue = queue.then((_) async {
      waiting--;
      if (blocks) {
        blocks = false;
        final free = Completer<void>();
        _later(blocked.inSeconds.toDouble(), free.complete);
        await free.future;
        from = now();
        unblocked = now();
      }
      final waited = now() - since;
      if (since >= unblocked && waited > longestQueue) longestQueue = waited;
      if (!_turn(look, folders, more: more)) return;
      went = true;
      then();
      if (waiting > 6) return;
      final done = Completer<void>();
      _later(r.nextDouble() * 8, done.complete);
      await done.future;
    }));
    return went;
  }

  var unblocked = Duration.zero;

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
    '200 models of folders that always answer: every tick gets its turn in time, and no event is lost',
    (tester) async {
      Duration clock() => tester.binding.clock.now().difference(DateTime(2000));
      var putOff = 0;
      for (var seed = 0; seed < 200; seed++) {
        final start = clock();
        final m = _Model(seed, () => clock() - start);
        await tester.pump(Duration(minutes: seed % 3 == 1 ? 45 : 25));
        m.happens.cancel();
        await tester.pump(const Duration(seconds: _bound)); // the last looks
        m.end();
        await tester.pump(); // what the end completed
        final why =
            'seed $seed: ${m.n} folders, jitter ${m.jitter}, list changes ${m.changes}, '
            '${m.events} events a second; ${m.runs} turns of ${m.ticks} ticks, ${m.putOff} looks put off';
        expect(m.wrong, isEmpty, reason: why);
        expect(
          m.longestQueue.inSeconds,
          lessThanOrEqualTo(_queue),
          reason: why,
        );
        expect(m.gap.inSeconds, lessThanOrEqualTo(_bound), reason: why);
        for (final key in m.brought.keys) {
          expect(m.looked[key], m.brought[key], reason: 'events of $key, $why');
        }
        for (final f in m.questions.keys) {
          // A tick asks a folder at most three times: at first, when its answer is
          // too old, and with all the others.
          expect(
            m.questions[f],
            lessThanOrEqualTo((m.wanted[f] ?? 0) + 3 * (m.runs + 1)),
            reason: '$f, $why',
          );
        }
        expect(m.runs, lessThanOrEqualTo(m.ticks), reason: why);
        putOff += m.putOff;
      }
      expect(putOff, greaterThan(500), reason: 'the model meets late turns');
    },
  );
}
