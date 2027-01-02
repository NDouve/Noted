// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The question put to a folder before it is touched (0316), by itself: a fake
// clock (`testWidgets`, which also fails a test that leaves a timer) and
// questions the test answers.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/drive_gate.dart';

void main() {
  late List<String> asked;
  late Map<String, Completer<Object?>> open;
  late DriveGate gate;
  final ran = <String>[]; // the looks that ran
  var wallAhead = Duration.zero;

  setUp(() {
    asked = [];
    ran.clear();
    wallAhead = Duration.zero;
    open = {};
    gate = DriveGate(
      question: (f) {
        asked.add(f);
        return (open[f] = Completer()).future;
      },
      clock: () => TestWidgetsFlutterBinding.instance.clock.now().difference(
        DateTime(2000),
      ),
      wall: () => TestWidgetsFlutterBinding.instance.clock.now().add(wallAhead),
    );
  });

  // A look under [key]: what ran, in order, is in [ran]. The caller of a look
  // that answers in time runs it, as the notebook does.
  Future<void> look(
    String key,
    List<String> Function() folders, {
    String? as,
    int rank = 0,
    bool once = false,
  }) async {
    Future<void> run(DriveLook l) async {
      if (gate.turn(l)) ran.add(as ?? key);
    }

    final now = await gate.look(key, folders, run, rank: rank, once: once);
    if (now != null) await run(now);
  }

  void reply(String folder) => open[folder]!.complete(null);
  int times(String folder) => asked.where((f) => f == folder).length;

  testWidgets('a folder that answers in time: true, and no timer is left', (
    tester,
  ) async {
    bool? answer;
    unawaited(gate.answers('/a').then((v) => answer = v));
    await tester.pump(const Duration(milliseconds: 2900));
    expect(answer, isNull);
    open['/a']!.complete(FileSystemEntityType.directory);
    await tester.pump();
    expect(answer, isTrue);
    expect(gate.isSilent('/a'), isFalse);
    expect(gate.heardFrom('/a'), isTrue);
  });

  testWidgets(
    'no answer in 3 s: false, then false at once, with one question in all',
    (tester) async {
      final answers = <bool>[];
      for (var i = 0; i < 5; i++) {
        unawaited(gate.answers('/a').then(answers.add));
      }
      await tester.pump(const Duration(milliseconds: 2999));
      expect(answers, isEmpty);
      expect(gate.isSilent('/a'), isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      expect(answers, List.filled(5, false));
      expect(gate.isSilent('/a'), isTrue);
      expect(gate.heardFrom('/a'), isFalse);
      unawaited(gate.answers('/a').then(answers.add));
      await tester.pump();
      expect(answers, hasLength(6), reason: 'at once while it is silent');
      expect(asked, ['/a']);
    },
  );

  group('a save that hangs in a folder', () {
    testWidgets('puts looks off until it is back; answers go on', (
      tester,
    ) async {
      final work = Completer<void>();
      unawaited(gate.during('/a', () => work.future));
      await tester.pump(const Duration(milliseconds: 2999));
      expect(gate.isSilent('/a'), isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      expect(gate.isSilent('/a'), isTrue);

      unawaited(look('tick', () => ['/a', '/b']));
      bool? answers;
      unawaited(gate.answers('/a').then((v) => answers = v));
      reply('/a');
      reply('/b');
      await tester.pump();
      expect(ran, isEmpty);
      expect(answers, isTrue, reason: "the user's own action goes on");
      reply('/a'); // asked again when the look was put off
      await tester.pump(const Duration(minutes: 1));
      expect(ran, isEmpty);

      work.complete();
      await tester.pump();
      expect(gate.isSilent('/a'), isFalse);
      expect(times('/a'), 3, reason: 'asked again once it is back');
      reply('/a');
      await tester.pump();
      expect(ran, ['tick']);
    });

    testWidgets('leaves a look at one file alone', (tester) async {
      unawaited(gate.during('/a', () => Completer<void>().future));
      await tester.pump(const Duration(seconds: 3));
      unawaited(
        gate
            .look('file', () => ['/a'], (l) async {}, pastHung: true)
            .then((l) => ran.add('${gate.turn(l!)}')),
      );
      reply('/a');
      await tester.pump();
      expect(ran, ['true']);
      gate.dispose();
    });

    testWidgets('puts off a look whose folders had answered', (tester) async {
      final work = Completer<void>();
      DriveLook? got;
      unawaited(
        gate
            .look('tick', () => ['/a'], (l) async {
              if (gate.turn(l)) ran.add('tick');
            })
            .then((l) => got = l),
      );
      reply('/a');
      await tester.pump();
      unawaited(gate.during('/a', () => work.future));
      await tester.pump(const Duration(seconds: 3));
      expect(gate.turn(got!), isFalse);
      work.complete();
      await tester.pump();
      reply('/a');
      await tester.pump();
      expect(ran, ['tick']);
    });

    testWidgets(
      'two of them: until both are back; a short one changes nothing',
      (tester) async {
        final work = Completer<void>();
        final second = Completer<void>();
        unawaited(gate.during('/a', () => work.future));
        unawaited(
          gate.during('/a', () => second.future).catchError((Object _) {}),
        );
        expect(await gate.during('/a', () async => 1), 1);
        await tester.pump(const Duration(seconds: 3));
        work.complete();
        await tester.pump();
        expect(gate.isSilent('/a'), isTrue);
        second.completeError(StateError('failed'));
        await tester.pump();
        expect(gate.isSilent('/a'), isFalse);
      },
    );

    testWidgets(
      'left behind: the looks go on once the folder answers, and more work can hang',
      (tester) async {
        unawaited(gate.during('/a', () => Completer<void>().future));
        await tester.pump(const Duration(seconds: 3));
        unawaited(look('tick', () => ['/a']));
        reply('/a'); // of the look: it stays put off
        await tester.pump();
        gate.leftBehind('/a');
        await tester.pump(const Duration(minutes: 1));
        expect(gate.isSilent('/a'), isTrue, reason: 'no answer yet');
        expect(ran, isEmpty);
        reply('/a');
        await tester.pump();
        expect(gate.isSilent('/a'), isFalse);
        reply('/a');
        await tester.pump();
        expect(ran, ['tick']);

        unawaited(gate.during('/a', () => Completer<void>().future));
        await tester.pump(const Duration(seconds: 3));
        expect(gate.isSilent('/a'), isTrue);
        gate.dispose();
      },
    );

    testWidgets('disposed meanwhile: no timer is left', (tester) async {
      unawaited(gate.during('/a', () => Completer<void>().future));
      gate.dispose();
      await tester.pump();
    });
  });

  testWidgets(
    'the late answer: whenAnswered completes, and the next question is a new one',
    (tester) async {
      bool? late;
      unawaited(gate.whenAnswered('/a').then((v) => late = v));
      await tester.pump(const Duration(seconds: 60));
      expect(late, isNull);
      reply('/a');
      await tester.pump();
      expect(late, isTrue);
      expect(gate.isSilent('/a'), isFalse);
      // The folder hangs again from here on.
      bool? next;
      unawaited(gate.answers('/a').then((v) => next = v));
      expect(asked, ['/a', '/a']);
      await tester.pump(const Duration(seconds: 3));
      expect(next, isFalse, reason: 'the hang is noticed');
      expect(gate.isSilent('/a'), isTrue);
      gate.dispose();
    },
  );

  testWidgets(
    'a look runs at the last answer it waits for, asks nothing twice, and the next look asks anew',
    (tester) async {
      unawaited(look('tick', () => ['/a', '/b', '/c']));
      reply('/a');
      await tester.pump(const Duration(seconds: 50));
      reply('/b');
      await tester.pump(const Duration(seconds: 50));
      expect(ran, isEmpty);
      reply('/c');
      await tester.pump();
      expect(ran, ['tick']);
      expect(asked, ['/a', '/b', '/c']);
      unawaited(look('tick', () => ['/a', '/b', '/c']));
      expect(asked, hasLength(6), reason: 'an answer counts for one look');
      gate.dispose();
    },
  );

  testWidgets(
    'an answer older than 2 minutes: that folder alone is asked again',
    (tester) async {
      unawaited(look('tick', () => ['/a', '/b', '/c']));
      await tester.pump(const Duration(seconds: 10));
      reply('/a');
      await tester.pump(const Duration(seconds: 1));
      reply('/b');
      await tester.pump(const Duration(minutes: 2));
      reply('/c');
      await tester.pump();
      expect(ran, isEmpty);
      expect(asked, [
        '/a',
        '/b',
        '/c',
        '/a',
      ], reason: '/b answered just 2 minutes ago');
      reply('/a');
      await tester.pump();
      expect(ran, ['tick']);
    },
  );

  testWidgets(
    'answers that take turns at being too old: all are asked again, together',
    (tester) async {
      // Each answers within 2 minutes; asked at these times, always one is older.
      const takes = {'/a': 100, '/b': 119, '/c': 119};
      unawaited(look('tick', () => ['/a', '/b', '/c', '/x']));
      await tester.pump(const Duration(seconds: 200));
      reply('/a');
      reply('/c');
      await tester.pump(const Duration(seconds: 115));
      reply('/b');
      gate.question = (f) {
        asked.add(f);
        return Future<void>.delayed(Duration(seconds: takes[f] ?? 1));
      };
      await tester.pump(const Duration(seconds: 6));
      reply('/x');
      await tester.pump();
      for (var s = 0; s < 3 * 119 && ran.isEmpty; s++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(ran, ['tick']);
      gate.dispose();
      await tester.pump(
        const Duration(minutes: 2),
      ); // questions that were out end
    },
  );

  testWidgets(
    'silent at its turn: the look waits for that folder alone and keeps the rest',
    (tester) async {
      DriveLook? mine;
      var again = 0;
      unawaited(
        gate
            .look('tick', () => ['/a', '/b'], (_) async => again++)
            .then((l) => mine = l),
      );
      reply('/a');
      reply('/b');
      await tester.pump();
      unawaited(gate.answers('/a')); // while the look waits for its turn
      await tester.pump(const Duration(seconds: 3));
      expect(gate.turn(mine!), isFalse);
      await tester.pump(const Duration(seconds: 10));
      expect(again, 0);
      reply('/a');
      await tester.pump();
      expect(again, 1);
      expect(asked, ['/a', '/b', '/a']);
      gate.dispose();
    },
  );

  testWidgets(
    'a look that was put off: questions of others wait until it had its turn',
    (tester) async {
      DriveLook? mine;
      unawaited(
        gate
            .look('tick', () => ['/a'], (l) => Completer<void>().future)
            .then((l) => mine = l),
      );
      reply('/a');
      await tester.pump();
      unawaited(gate.answers('/a'));
      await tester.pump(const Duration(seconds: 3));
      expect(gate.turn(mine!), isFalse);
      reply('/a');
      await tester.pump(); // it runs, and its turn is yet to come
      bool? other;
      unawaited(gate.answers('/a').then((v) => other = v));
      unawaited(gate.answers('/b'));
      await tester.pump(const Duration(seconds: 3));
      expect(other, isFalse, reason: 'not asked, so not known to answer');
      expect(asked, ['/a', '/a', '/b']);
      expect(gate.turn(mine!), isTrue);
      expect(asked, ['/a', '/a', '/b', '/a'], reason: 'sent now');
      expect(gate.isSilent('/a'), isFalse);
      await tester.pump(const Duration(seconds: 3));
      expect(gate.isSilent('/a'), isTrue);
      gate.dispose();
    },
  );

  testWidgets('a question a save waits for is sent at once', (tester) async {
    DriveLook? mine;
    unawaited(
      gate
          .look('tick', () => ['/a'], (l) => Completer<void>().future)
          .then((l) => mine = l),
    );
    reply('/a');
    await tester.pump();
    unawaited(gate.answers('/a'));
    await tester.pump(const Duration(seconds: 3));
    gate.turn(mine!);
    reply('/a');
    await tester.pump();
    unawaited(gate.answers('/a'));
    expect(times('/a'), 2);
    unawaited(gate.whenAnswered('/a'));
    expect(times('/a'), 3);
    gate.dispose();
  });

  testWidgets('so is one for work under way', (tester) async {
    DriveLook? mine;
    unawaited(
      gate
          .look('tick', () => ['/a'], (l) => Completer<void>().future)
          .then((l) => mine = l),
    );
    reply('/a');
    await tester.pump();
    unawaited(gate.answers('/a'));
    await tester.pump(const Duration(seconds: 3));
    gate.turn(mine!);
    reply('/a');
    await tester.pump();
    unawaited(gate.answers('/a'));
    expect(times('/a'), 2);
    unawaited(gate.answers('/a', hold: false));
    expect(times('/a'), 3);
    gate.dispose();
  });

  testWidgets(
    'a look that still waits after 2 minutes holds nobody back any more',
    (tester) async {
      DriveLook? mine;
      unawaited(
        gate
            .look('tick', () => ['/a', '/b'], (_) async {})
            .then((l) => mine = l),
      );
      reply('/a');
      reply('/b');
      await tester.pump();
      unawaited(gate.answers('/a'));
      await tester.pump(const Duration(seconds: 3));
      gate.turn(mine!);
      unawaited(gate.answers('/b')); // it hangs, and is out when /a answers
      reply('/a');
      await tester.pump();
      unawaited(gate.answers('/a'));
      await tester.pump(const Duration(seconds: 119));
      expect(times('/a'), 2);
      await tester.pump(const Duration(seconds: 1));
      expect(times('/a'), 3);
      gate.dispose();
    },
  );

  testWidgets(
    'while a look is kept, or runs and waits for its turn, asking again does nothing',
    (tester) async {
      final turn = Completer<void>();
      var runs = 0;
      Future<DriveLook?> tick() => gate.look('tick', () => ['/a'], (l) {
        runs++;
        return turn.future.then((_) => gate.turn(l));
      }, once: true);
      unawaited(tick());
      unawaited(tick()); // it asks already
      await tester.pump(const Duration(seconds: 3));
      for (var i = 0; i < 10; i++) {
        unawaited(tick());
      }
      reply('/a');
      await tester.pump();
      expect(runs, 1);
      unawaited(tick());
      await tester.pump();
      expect(runs, 1);
      expect(asked, ['/a']);
      turn.complete();
      await tester.pump();
      unawaited(tick());
      expect(asked, ['/a', '/a']);
      gate.dispose();
    },
  );

  testWidgets(
    'a run that ends after its look was put off leaves the next run alone',
    (tester) async {
      final ends = <Completer<void>>[];
      final turn = Completer<void>();
      bool? mayGo;
      Future<DriveLook?> tick() => gate.look('tick', () => ['/a'], (l) async {
        ends.add(Completer());
        final end = ends.last.future;
        if (ends.length == 1) {
          await turn.future;
          mayGo = gate.turn(l);
        }
        await end;
      });
      unawaited(tick());
      await tester.pump(const Duration(seconds: 3));
      reply('/a');
      await tester.pump();
      unawaited(gate.answers('/a'));
      await tester.pump(const Duration(seconds: 3));
      turn.complete();
      await tester.pump();
      expect(mayGo, isFalse);
      reply('/a');
      await tester.pump();
      expect(ends, hasLength(2));
      ends.first.complete();
      await tester.pump();
      unawaited(tick()); // the second run waits for its turn
      await tester.pump(const Duration(seconds: 3));
      expect(ends, hasLength(2));
      expect(asked, ['/a', '/a']);
      gate.dispose();
    },
  );

  // The time of day gained [gained] beside the clock while a look waited, with
  // the answer of '/a' in hand; then '/b' answers.
  Future<void> gains(WidgetTester tester, Duration gained) async {
    unawaited(look('tick', () => ['/a', '/b']));
    reply('/a');
    await tester.pump(const Duration(seconds: 5));
    wallAhead += gained;
    reply('/b');
    await tester.pump();
  }

  testWidgets('the machine slept: what was collected before is asked again', (
    tester,
  ) async {
    DriveLook? queued;
    unawaited(
      gate.look('q', () => ['/q'], (_) async {}).then((l) => queued = l),
    );
    reply('/q');
    await gains(tester, const Duration(seconds: 31));
    expect(ran, isEmpty);
    expect(asked, ['/q', '/a', '/b', '/a']);
    expect(gate.turn(queued!), isFalse, reason: 'at its turn too');
    reply('/a');
    await tester.pump();
    expect(ran, ['tick'], reason: 'one more round');
    gate.dispose();
  });

  testWidgets(
    'the time of day runs a little ahead, or is set back: nothing is asked again',
    (tester) async {
      await gains(tester, const Duration(seconds: 30));
      expect(ran, ['tick']);
      await gains(tester, const Duration(hours: -3));
      expect(ran, ['tick', 'tick']);
      expect(asked, ['/a', '/b', '/a', '/b']);
    },
  );

  testWidgets(
    'a turn that comes 4 minutes after an answer: it is asked again',
    (tester) async {
      final turns = <bool>[];
      late DriveLook mine;
      unawaited(
        gate
            .look('tick', () => ['/a'], (l) async => turns.add(gate.turn(l)))
            .then((l) => mine = l!),
      );
      reply('/a');
      await tester.pump(const Duration(minutes: 4));
      expect(gate.turn(mine, more: true), isTrue);
      await tester.pump(const Duration(milliseconds: 1));
      expect(gate.turn(mine), isFalse);
      expect(asked, ['/a', '/a']);
      reply('/a');
      await tester.pump();
      expect(turns, [true]);
    },
  );

  testWidgets(
    'while a look waits for its turn, newer answers count for it, and between its turns its folders stay held',
    (tester) async {
      late DriveLook mine;
      unawaited(
        gate.look('move', () => ['/a'], (l) {
          mine = l;
          return Completer<void>().future;
        }),
      );
      await tester.pump(const Duration(seconds: 3));
      reply('/a');
      await tester.pump();
      await tester.pump(const Duration(minutes: 4));
      unawaited(gate.answers('/a'));
      reply('/a');
      await tester.pump(const Duration(minutes: 1));
      expect(gate.turn(mine, more: true), isTrue);
      // Put off at the next turn, it holds the folder until its last one.
      unawaited(gate.answers('/a'));
      await tester.pump(const Duration(seconds: 3));
      expect(gate.turn(mine, more: true), isFalse);
      reply('/a');
      await tester.pump();
      expect(gate.turn(mine, more: true), isTrue);
      unawaited(gate.answers('/a'));
      expect(times('/a'), 3);
      expect(gate.turn(mine), isTrue);
      expect(times('/a'), 4);
      gate.dispose();
    },
  );

  testWidgets(
    'from its first turn on, asking again is a new look, unless it was asked for once',
    (tester) async {
      final ends = <Completer<void>>[];
      Future<void> ask(String key, {bool once = false}) =>
          gate.look(key, () => ['/a'], (l) {
            gate.turn(l, more: true);
            ends.add(Completer());
            return ends.last.future;
          }, once: once);
      unawaited(ask('page'));
      unawaited(ask('tick', once: true));
      await tester.pump(const Duration(seconds: 3));
      reply('/a');
      await tester.pump();
      expect(ends, hasLength(2));
      unawaited(ask('tick', once: true));
      expect(times('/a'), 1);
      unawaited(ask('page'));
      expect(times('/a'), 2);
      for (final e in ends) {
        e.complete();
      }
      await tester.pump(const Duration(seconds: 3));
      unawaited(ask('tick', once: true));
      reply('/a');
      await tester.pump();
      expect(ends, hasLength(4), reason: 'both ran');
      gate.dispose();
    },
  );

  testWidgets(
    'a look that was put off holds nobody back from a folder that answers in time',
    (tester) async {
      DriveLook? mine;
      unawaited(
        gate
            .look('tick', () => ['/a', '/b'], (_) => Completer<void>().future)
            .then((l) => mine = l),
      );
      reply('/a');
      reply('/b');
      await tester.pump();
      unawaited(gate.answers('/a'));
      await tester.pump(const Duration(seconds: 3));
      expect(gate.turn(mine!), isFalse);
      reply('/a');
      await tester.pump(); // it waits for its turn
      unawaited(gate.answers('/a'));
      unawaited(gate.answers('/b'));
      expect(times('/a'), 2);
      expect(times('/b'), 2);
      gate.dispose();
    },
  );

  testWidgets('an error is an answer, thrown or completed', (tester) async {
    final answers = <bool>[];
    unawaited(gate.answers('/a').then(answers.add));
    open['/a']!.completeError(const FileSystemException('gone'));
    await tester.pump();
    gate.question = (_) => throw const FileSystemException('at once');
    unawaited(gate.answers('/b').then(answers.add));
    await tester.pump();
    expect(answers, [true, true]);
  });

  testWidgets('a question of the caller is the one question of its folder', (
    tester,
  ) async {
    final mine = Completer<void>();
    var times = 0;
    Future<void> ask() {
      times++;
      return mine.future;
    }

    var ends = 0;
    for (var i = 0; i < 3; i++) {
      unawaited(gate.whenAnswered('/a', ask).then((_) => ends++));
    }
    unawaited(gate.answers('/a').then((_) => ends++));
    expect(times, 1);
    expect(asked, isEmpty);
    mine.complete();
    await tester.pump();
    expect(ends, 4);
  });

  testWidgets('a question that was held back has the whole limit once it is sent: who joins it is not refused at once', (tester) async {
    // Two folders that take turns at being late, so that the look holds questions back.
    var a = const Duration(seconds: 4), b = a;
    gate.question = (f) {
      asked.add(f);
      return Future<Object?>.delayed(f == '/a' ? a : b);
    };
    var turns = 0;
    unawaited(
      gate.look('tick', () => ['/a', '/b'], (l) async {
        if (++turns == 1) unawaited(gate.answers('/b'));
        await Future<void>.delayed(const Duration(seconds: 6)); // the queue is busy
        gate.turn(l);
      }),
    );
    await tester.pump(const Duration(seconds: 3));
    a = const Duration(milliseconds: 5); // answers at once from here on
    b = const Duration(seconds: 8);
    await tester.pump(const Duration(milliseconds: 1001));
    await tester.pump(const Duration(milliseconds: 6001));
    await tester.pump(const Duration(seconds: 3));
    expect(turns, 2, reason: 'set-up');
    unawaited(gate.look('other', () => ['/a'], (l) async => gate.turn(l)));
    final sent = times('/a');
    await tester.pump(const Duration(milliseconds: 3100));
    expect(times('/a'), sent, reason: 'held back');
    bool? answer;
    unawaited(gate.answers('/a', hold: false).then((v) => answer = v));
    await tester.pump(Duration.zero);
    expect(answer, isNull);
    expect(times('/a'), sent + 1);
    await tester.pump(const Duration(milliseconds: 20));
    expect(answer, isTrue);
    gate.dispose();
    await tester.pump(const Duration(minutes: 3));
  });

  testWidgets('a silent folder does not hold another one', (tester) async {
    unawaited(gate.answers('/a'));
    await tester.pump(const Duration(seconds: 4));
    bool? other;
    unawaited(gate.answers('/b').then((v) => other = v));
    open['/b']!.complete(null);
    await tester.pump();
    expect(other, isTrue);
    gate.dispose();
  });

  testWidgets('one folder under two spellings is asked once', (tester) async {
    unawaited(gate.answers('/a/b'));
    unawaited(gate.answers('/a/b/'));
    if (Platform.isWindows) unawaited(gate.answers(r'\A\b'));
    expect(asked, ['/a/b']);
    gate.dispose();
  });

  testWidgets(
    'a kept look runs once when its folder answers; the higher rank stays',
    (tester) async {
      List<String> a() => ['/a'];
      unawaited(look('page', a, as: 'low'));
      unawaited(gate.look('fails', a, (_) => throw StateError('no')));
      unawaited(look('other', a));
      unawaited(look('b', () => ['/b']));
      await tester.pump(const Duration(seconds: 3));
      unawaited(look('page', a, as: 'high', rank: 2));
      unawaited(look('page', a, as: 'low again'));
      await tester.pump(const Duration(seconds: 10));
      expect(ran, isEmpty);
      reply('/a');
      await tester.pump();
      expect(ran, ['high', 'other']);
      expect(asked, ['/a', '/b']);
      unawaited(gate.answers('/a'));
      reply('/a');
      await tester.pump();
      expect(ran, hasLength(2), reason: 'once');
      gate.dispose();
    },
  );

  testWidgets(
    'a folder that leaves the list is not waited for; one that joins is asked',
    (tester) async {
      var list = ['/a', '/b'];
      unawaited(look('tick', () => list));
      unawaited(look('page', () => ['/a']));
      reply('/b');
      await tester.pump(const Duration(seconds: 3));
      list = ['/b', '/c'];
      gate.listed();
      await tester.pump();
      expect(ran, isEmpty);
      expect(asked, ['/a', '/b', '/c']);
      reply('/c');
      await tester.pump();
      expect(ran, ['tick']);
      unawaited(look('tick', () => ['/a', ...list]));
      reply('/b');
      reply('/c');
      await tester.pump(const Duration(seconds: 3));
      expect(ran, ['tick']);
      list = [];
      gate.listed();
      await tester.pump();
      expect(ran, ['tick'], reason: '/a is on that list for good');
      gate.dispose();
    },
  );

  testWidgets('the last folder a look waits for leaves the list: it runs', (
    tester,
  ) async {
    var list = ['/a', '/b'];
    unawaited(look('tick', () => list));
    reply('/b');
    await tester.pump(const Duration(seconds: 3));
    list = ['/b'];
    gate.listed();
    await tester.pump();
    expect(ran, ['tick']);
    expect(asked, ['/a', '/b']);
    gate.dispose();
  });

  testWidgets(
    'disposed: every wait ends with false, nothing kept runs, no timer is left',
    (tester) async {
      final ended = <bool>[];
      unawaited(gate.answers('/a').then(ended.add));
      unawaited(gate.whenAnswered('/b').then(ended.add));
      unawaited(look('asking', () => ['/a']));
      gate.dispose();
      await tester.pump();
      expect(ended, [false, false]);
      open['/a']!.complete(null);
      await tester.pump();
      expect(ran, isEmpty);
      expect(await gate.answers('/a'), isFalse);
      expect(await gate.look('x', () => ['/a'], (_) async {}), isNull);
      expect(asked, ['/a', '/b'], reason: 'nothing is asked after it');
      // But for a save that was left behind and starts now: it waits for the drive.
      open.clear();
      bool? late;
      unawaited(gate.whenAnswered('/a').then((v) => late = v));
      await tester.pump(const Duration(minutes: 1));
      expect(late, isNull);
      reply('/a');
      await tester.pump();
      expect(late, isTrue);
    },
  );

  testWidgets('what a folder is, and how fresh that is, by its own question alone', (
    tester,
  ) async {
    void reply(FileSystemEntityType? type) => open['/a']!.complete(type);
    expect(gate.isFolder('/a'), isNull);
    unawaited(gate.answers('/a'));
    reply(FileSystemEntityType.directory);
    await tester.pump();
    expect([gate.isFolder('/a'), gate.isFolderNow('/a')], [true, true]);
    await tester.pump(const Duration(seconds: 4));
    expect([gate.isFolder('/a'), gate.isFolderNow('/a')], [true, false]);
    // A file in it says nothing of the folder.
    for (final type in [
      FileSystemEntityType.notFound,
      FileSystemEntityType.file,
    ]) {
      unawaited(gate.whenAnswered('/a', () async => type));
      await tester.pump();
      expect([gate.isFolder('/a'), gate.isFolderNow('/a')], [true, false]);
    }
    // Silent: what it was last stays, and isn't fresh.
    unawaited(gate.answers('/a'));
    await tester.pump(const Duration(seconds: 4));
    expect([gate.isFolder('/a'), gate.isFolderNow('/a')], [true, false]);
    reply(FileSystemEntityType.notFound);
    await tester.pump();
    expect([gate.isFolder('/a'), gate.isFolderNow('/a')], [false, false]);
    // An answer that says neither.
    unawaited(gate.answers('/a'));
    reply(null);
    await tester.pump();
    expect([gate.isFolder('/a'), gate.isFolderNow('/a')], [null, false]);
    gate.dispose();
  });

  testWidgets('a look that wants to know what the folder is asks once more after '
      'a question about a file', (tester) async {
    for (final late in [false, true]) {
      ran.clear();
      asked.clear();
      final file = Completer<Object?>();
      unawaited(gate.whenAnswered('/a', () => file.future));
      Future<void> run(DriveLook l) async {
        if (gate.turn(l)) ran.add('${gate.isFolderNow('/a')}');
      }

      unawaited(
        gate.look('k', () => ['/a'], run, ofFolder: true).then((l) async {
          if (l != null) await run(l);
        }),
      );
      await tester.pump(Duration(seconds: late ? 5 : 1));
      expect(asked, isEmpty);
      file.complete(FileSystemEntityType.file);
      await tester.pump();
      expect(asked, ['/a']);
      expect(ran, isEmpty);
      open['/a']!.complete(FileSystemEntityType.directory);
      await tester.pump();
      expect(ran, ['true']);
      expect(asked, ['/a']);
    }
    gate.dispose();
  });

  test('the question itself: a folder that is not there answers', () async {
    final dir = await Directory.systemTemp.createTemp('noted_gate');
    addTearDown(() => dir.delete(recursive: true));
    final real = DriveGate();
    addTearDown(real.dispose);
    expect(await real.answers(dir.path), isTrue);
    expect(await real.answers('${dir.path}/gone/deeper'), isTrue);
  });
}
