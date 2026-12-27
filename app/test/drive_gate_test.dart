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

  setUp(() {
    asked = [];
    open = {};
    gate = DriveGate(
      question: (f) {
        asked.add(f);
        return (open[f] = Completer()).future;
      },
      clock: () => TestWidgetsFlutterBinding.instance.clock.now().difference(
        DateTime(2000),
      ),
    );
  });

  // What [answer] has come to by now; null while it is still out.
  Future<bool?> soon(WidgetTester tester, Future<bool> answer) async {
    bool? v;
    unawaited(answer.then((a) => v = a));
    await tester.pump();
    return v;
  }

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

  testWidgets(
    'the late answer: whenAnswered completes; it is good for as long as it took, then the next question is a new one',
    (tester) async {
      bool? late;
      unawaited(gate.whenAnswered('/a').then((v) => late = v));
      await tester.pump(const Duration(seconds: 60));
      expect(late, isNull);
      open['/a']!.complete(null);
      await tester.pump();
      expect(late, isTrue);
      expect(gate.isSilent('/a'), isFalse);
      // The folder hangs again from here on.
      await tester.pump(const Duration(seconds: 60));
      expect(await soon(tester, gate.answers('/a')), isTrue);
      expect(await soon(tester, gate.whenAnswered('/a')), isTrue);
      expect(gate.isSilent('/a'), isFalse);
      expect(asked, ['/a']);
      await tester.pump(const Duration(milliseconds: 1));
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
    'an answer after an hour is trusted for 2 minutes and no longer, beside a slower folder too',
    (tester) async {
      unawaited(gate.silentOf(['/a', '/b']));
      await tester.pump(const Duration(hours: 1));
      open['/a']!.complete(null);
      await tester.pump(const Duration(minutes: 2));
      expect(await soon(tester, gate.answers('/a')), isTrue);
      open['/b']!.complete(null); // it took longer than /a did
      await tester.pump(const Duration(milliseconds: 1));
      List<String>? silent;
      unawaited(gate.silentOf(['/a', '/b']).then((v) => silent = v));
      expect(asked, ['/a', '/b', '/a']);
      await tester.pump(const Duration(seconds: 3));
      expect(silent, ['/a'], reason: 'the hang is noticed');
      gate.dispose();
    },
  );

  testWidgets('a barely late answer is good for the limit', (tester) async {
    unawaited(gate.answers('/a'));
    await tester.pump(const Duration(seconds: 3));
    open['/a']!.complete(null);
    await tester.pump(const Duration(seconds: 3));
    expect(await soon(tester, gate.answers('/a')), isTrue);
    expect(asked, ['/a']);
    await tester.pump(const Duration(milliseconds: 1));
    unawaited(gate.answers('/a'));
    expect(asked, ['/a', '/a']);
    gate.dispose();
  });

  testWidgets(
    'an answer in time is not reused: a hang right after it is noticed',
    (tester) async {
      unawaited(gate.answers('/a'));
      open['/a']!.complete(null);
      await tester.pump();
      bool? next;
      unawaited(gate.answers('/a').then((v) => next = v));
      expect(asked, ['/a', '/a']);
      await tester.pump(const Duration(seconds: 3));
      expect(next, isFalse);
      gate.dispose();
    },
  );

  testWidgets(
    'an old answer does not count once a newer question went unanswered',
    (tester) async {
      Future<List<String>> both() => gate.silentOf(['/a', '/b']);
      unawaited(both());
      await tester.pump(const Duration(seconds: 5));
      open['/a']!.complete(null); // good until 10 by itself, until 45 beside /b
      await tester.pump(const Duration(seconds: 20));
      open['/b']!.complete(null);
      await tester.pump();
      List<String>? silent;
      unawaited(both().then((v) => silent = v));
      await tester.pump();
      expect(silent, isEmpty);
      expect(asked, ['/a', '/b']);
      unawaited(
        gate.answers('/a'),
      ); // by itself: a new question, and the folder hangs
      await tester.pump(const Duration(seconds: 3));
      unawaited(both().then((v) => silent = v));
      await tester.pump();
      expect(silent, ['/a']);
      gate.dispose();
    },
  );

  // Folders that answer after so many seconds, always: a look at all of them, put
  // off as the folder check is, runs after one question to each.
  for (final speeds in [
    [5],
    [5, 20],
    [20, 5],
    [10, 10],
    [10, 29, 30],
    [30, 10, 29],
    [29, 30, 10],
    [1, 5, 20, 0],
    [100, 110, 119],
  ]) {
    testWidgets(
      'slow folders ($speeds s) that always answer: the look at all of them runs',
      (tester) async {
        final folders = [for (final (i, _) in speeds.indexed) '/$i'];
        gate.question = (f) {
          asked.add(f);
          return Future<void>.delayed(
            Duration(seconds: speeds[folders.indexOf(f)]),
          );
        };
        var runs = 0;
        Future<void> look() async {
          final silent = await gate.silentOf(folders);
          if (silent.isEmpty) {
            runs++;
          } else {
            gate.keep(silent, 'tick', () => unawaited(look()), untilLeft: true);
          }
        }

        unawaited(look());
        for (var s = 0; s < 200 && runs == 0; s++) {
          await tester.pump(const Duration(seconds: 1));
        }
        expect(runs, 1);
        // One that answers in time is asked again when the look comes back.
        for (final (i, f) in folders.indexed) {
          expect(
            asked.where((a) => a == f).length,
            speeds[i] < 3 ? 2 : 1,
            reason: f,
          );
        }
        gate.dispose();
        await tester.pump(
          const Duration(seconds: 30),
        ); // the questions that were out end
        expect(runs, 1);
      },
    );
  }

  testWidgets('a look kept for folders that have answered meanwhile runs', (
    tester,
  ) async {
    unawaited(gate.answers('/a'));
    await tester.pump(const Duration(seconds: 3));
    open['/a']!.complete(null);
    await tester.pump();
    var ran = 0;
    gate.keep(['/a'], 'page', () => ran++);
    await tester.pump();
    expect(ran, 1);
    expect(asked, ['/a']);
  });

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
    expect(asked, ['/a/b']);
    gate.dispose();
  });

  testWidgets(
    'a kept look runs once when its folder answers; the higher rank stays',
    (tester) async {
      final ran = <String>[];
      unawaited(gate.answers('/a'));
      await tester.pump(const Duration(seconds: 3));
      gate
        ..keep(['/a'], 'page', () => ran.add('low'))
        ..keep(['/a'], 'page', () => ran.add('high'), rank: 2)
        ..keep(['/a'], 'page', () => ran.add('low again'))
        ..keep(['/a'], 'fails', () => throw StateError('no'))
        ..keep(['/a'], 'other', () => ran.add('other'))
        ..keep(['/b'], 'b', () => ran.add('b'));
      await tester.pump(const Duration(seconds: 10));
      expect(ran, isEmpty);
      open['/a']!.complete(null);
      await tester.pump();
      expect(ran, ['high', 'other']);
      expect(asked, ['/a', '/b']);
      await tester.pump(
        const Duration(seconds: 14),
      ); // past the late answer's time
      unawaited(gate.answers('/a'));
      open['/a']!.complete(null);
      await tester.pump();
      expect(ran, hasLength(2), reason: 'once');
      gate.dispose();
    },
  );

  testWidgets(
    'a look kept until its folder leaves the list runs when it does',
    (tester) async {
      final ran = <String>[];
      gate
        ..keep(['/a'], 'tick', () => ran.add('tick'), untilLeft: true)
        ..keep(['/a'], 'page', () => ran.add('page'));
      gate.listed(['/a', '/b']);
      expect(ran, isEmpty);
      expect(gate.waitsForList, isTrue);
      gate.listed(['/b']);
      expect(ran, ['tick']);
      expect(gate.waitsForList, isFalse);
      gate.dispose();
    },
  );

  testWidgets(
    'disposed: every wait ends with false, nothing kept runs, no timer is left',
    (tester) async {
      final ended = <bool>[];
      final ran = <String>[];
      unawaited(gate.answers('/a').then(ended.add));
      unawaited(gate.whenAnswered('/b').then(ended.add));
      gate.keep(['/a'], 'page', () => ran.add('page'));
      gate.dispose();
      await tester.pump();
      expect(ended, [false, false]);
      open['/a']!.complete(null);
      await tester.pump();
      expect(ran, isEmpty);
      expect(await gate.answers('/a'), isFalse);
      expect(await gate.whenAnswered('/a'), isFalse);
      expect(asked, ['/a', '/b'], reason: 'nothing is asked after it');
    },
  );

  test('the question itself: a folder that is not there answers', () async {
    final dir = await Directory.systemTemp.createTemp('noted_gate');
    addTearDown(() => dir.delete(recursive: true));
    final real = DriveGate();
    addTearDown(real.dispose);
    expect(await real.answers(dir.path), isTrue);
    expect(await real.answers('${dir.path}/gone/deeper'), isTrue);
  });
}
