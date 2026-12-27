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
    );
  });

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
    'the late answer: whenAnswered completes and the next question is a new one',
    (tester) async {
      bool? late;
      unawaited(gate.whenAnswered('/a').then((v) => late = v));
      await tester.pump(const Duration(seconds: 60));
      expect(late, isNull);
      open['/a']!.complete(null);
      await tester.pump();
      expect(late, isTrue);
      expect(gate.isSilent('/a'), isFalse);
      unawaited(gate.answers('/a'));
      expect(asked, ['/a', '/a']);
      open['/a']!.complete(null);
      await tester.pump();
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
        ..keep('/a', 'page', () => ran.add('low'))
        ..keep('/a', 'page', () => ran.add('high'), rank: 2)
        ..keep('/a', 'page', () => ran.add('low again'))
        ..keep('/a', 'fails', () => throw StateError('no'))
        ..keep('/a', 'other', () => ran.add('other'))
        ..keep('/b', 'b', () => ran.add('b'));
      await tester.pump(const Duration(seconds: 10));
      expect(ran, isEmpty);
      open['/a']!.complete(null);
      await tester.pump();
      expect(ran, ['high', 'other']);
      expect(asked, ['/a', '/b']);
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
        ..keep('/a', 'tick', () => ran.add('tick'), untilLeft: true)
        ..keep('/a', 'page', () => ran.add('page'));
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
      gate.keep('/a', 'page', () => ran.add('page'));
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
