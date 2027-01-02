// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('noted_cas_id'));
  tearDown(() async => dir.delete(recursive: true));

  String p(String n) => '${dir.path}${Platform.pathSeparator}$n';
  List<String> names() =>
      dir.listSync().map((f) => f.path.split(RegExp(r'[\\/]')).last).toList()..sort();

  group('replaceIfUnchanged with an identity', () {
    test('a matching file is replaced, no leftovers', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7, 8]);
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        null,
        identity: ContentIdentity.ofBytes([1, 2, 3]),
      );
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(File(p('a.bin')).readAsBytesSync(), [7, 8]);
      expect(names(), ['a.bin']);
    });

    test('same length, different bytes (the hash): changed, target untouched', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 4]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        null,
        identity: ContentIdentity.ofBytes([1, 2, 3]),
      );
      expect(r.outcome, ReplaceOutcome.changed);
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 4]);
      expect(names(), ['a.bin', 'a.tmp']);
    });

    test('a different length: changed, target untouched', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3, 4]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        null,
        identity: ContentIdentity.ofBytes([1, 2, 3]),
      );
      expect(r.outcome, ReplaceOutcome.changed);
      expect(File(p('a.bin')).readAsBytesSync(), [1, 2, 3, 4]);
    });

    test('an absent file is changed', () async {
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        null,
        identity: ContentIdentity.ofBytes([1]),
      );
      expect(r.outcome, ReplaceOutcome.changed);
      expect(names(), ['a.tmp']);
    });

    test('both expected and identity throw ArgumentError', () async {
      File(p('a.bin')).writeAsBytesSync([1]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      await expectLater(
        replaceIfUnchanged(tmp, p('a.bin'), [1], identity: ContentIdentity.ofBytes([1])),
        throwsArgumentError,
      );
      expect(File(p('a.bin')).readAsBytesSync(), [1]);
    });

    test('the file swapped before the move-aside: the aside compare puts it back', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        null,
        identity: ContentIdentity.ofBytes([1, 2, 3]),
        beforeMoveAside: () => File(p('a.bin')).writeAsBytesSync([9, 9, 9]),
      );
      expect(r.outcome, ReplaceOutcome.changed);
      expect(File(p('a.bin')).readAsBytesSync(), [9, 9, 9]);
      expect(names(), ['a.bin', 'a.tmp']);
    });

    test('a newer file at publish: supersededKept', () async {
      File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      final r = await replaceIfUnchanged(
        tmp,
        p('a.bin'),
        null,
        identity: ContentIdentity.ofBytes([1, 2, 3]),
        beforePublish: () => File(p('a.bin')).writeAsBytesSync([9, 9]),
      );
      expect(r.outcome, ReplaceOutcome.supersededKept);
      expect(File(p('a.bin')).readAsBytesSync(), [9, 9]);
      expect(File(r.keptPath!).readAsBytesSync(), [1, 2, 3]);
    });

    group('read in turns', () {
      Future<ReplaceResult> replace({
        void Function()? beforePublish,
        Future<void> Function(String)? beforeFinalCheck,
        Future<void> Function(String)? afterFinalRead,
      }) {
        File(p('a.bin')).writeAsBytesSync([1, 2, 3]);
        return replaceIfUnchanged(
          File(p('a.tmp'))..writeAsBytesSync([7, 8]),
          p('a.bin'),
          null,
          identity: ContentIdentity.ofBytes([1, 2, 3]),
          readInTurns: true,
          beforePublish: beforePublish,
          beforeFinalCheck: beforeFinalCheck,
          afterFinalRead: afterFinalRead,
        );
      }

      test('replaced, no leftovers, also where files have no identity', () async {
        expect((await replace()).outcome, ReplaceOutcome.replaced);
        expect(names(), ['a.bin']);
        addTearDown(() => noFileStampsForTest = false);
        noFileStampsForTest = true;
        expect((await replace()).outcome, ReplaceOutcome.replaced);
        expect(names(), ['a.bin']);
      });

      for (final late in [false, true]) {
        test('the target replaced ${late ? 'after' : 'before'} it was read: unconfirmed, both kept', () async {
          Future<void> swap(String _) async => File(p('a.bin')).writeAsBytesSync([9, 9]);
          final r = await replace(beforeFinalCheck: late ? null : swap, afterFinalRead: late ? swap : null);
          expect(r.outcome, ReplaceOutcome.publishedUnconfirmed);
          expect(File(p('a.bin')).readAsBytesSync(), [9, 9]);
          expect(File(r.keptPath!).readAsBytesSync(), [1, 2, 3]);
        });

        test('the set-aside file written ${late ? 'after' : 'before'} it was read: kept', () async {
          Future<void> write(String path) async => File(path).writeAsBytesSync([4, 5, 6]);
          final r = await replace(beforeFinalCheck: late ? null : write, afterFinalRead: late ? write : null);
          expect(r.outcome, ReplaceOutcome.replaced);
          expect(File(r.keptPath!).readAsBytesSync(), [4, 5, 6]);
        });
      }

      test('a large file never holds the isolate for as long as reading it takes', () async {
        final old = Uint8List(24 << 20);
        File(p('big')).writeAsBytesSync(old);
        final tmp = File(p('big.tmp'))..writeAsBytesSync(Uint8List(24 << 20)..[0] = 1);
        final sw = Stopwatch()..start();
        final identity = ContentIdentity.ofFileSync(p('big'));
        final whole = sw.elapsedMilliseconds;
        sw.reset();
        var last = 0, longest = 0;
        final timer = Timer.periodic(const Duration(milliseconds: 1), (_) {
          longest = max(longest, sw.elapsedMilliseconds - last);
          last = sw.elapsedMilliseconds;
        });
        final r = await replaceIfUnchanged(tmp, p('big'), null, identity: identity, readInTurns: true);
        await Future(() {}); // the timer, late when the end held the isolate
        timer.cancel();
        expect(r.outcome, ReplaceOutcome.replaced);
        expect(longest, lessThan(whole ~/ 2));
      });

      test('without an identity: ArgumentError', () {
        expect(replaceIfUnchanged(File(p('a.tmp')), p('a.bin'), [1], readInTurns: true), throwsArgumentError);
      });
    });

    test('no expectation at all still publishes exclusively', () async {
      final tmp = File(p('a.tmp'))..writeAsBytesSync([7]);
      final r = await replaceIfUnchanged(tmp, p('a.bin'), null);
      expect(r.outcome, ReplaceOutcome.replaced);
      expect(File(p('a.bin')).readAsBytesSync(), [7]);
    });
  });
}
