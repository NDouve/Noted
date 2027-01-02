// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Recovery can't be listed when Noted starts, once or for a while: what was kept
// before (A) is offered in that session all the same, and what is typed meanwhile (B)
// is kept beside it. Nothing of the two is lost, doubled or brought back.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_lock.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/ended_app.dart';
import 'support/hung_save_model.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';
import 'support/trouble_world.dart';
import 'support/user_move.dart';

/// How the first list goes.
enum First { works, hangs, fails }

typedef Edit = void Function(CanvasController c);

// As the box type writes it: opaque, and never merged or decoded here.
const _cipher = {
  'v': 1,
  'mode': 'device',
  'keyId': 'k',
  'nonce': 'AAAAAAAAAAAAAAAA',
  'body': 'b3BhcXVlLWJ5dGVz',
};
BoxRecord _sealed(String id, {String body = 'b3BhcXVlLWJ5dGVz'}) =>
    BoxRecord.create(
      id: id,
      typeId: 'noted.encrypted',
      dataVersion: 1,
      bounds: const Bounds(300, 300, 100, 40),
      data: RawJson.encode({..._cipher, 'body': body}),
      snapshotText: 'Encrypted',
      rev: 'r-$id',
    );

void main() {
  useHungModel();
  late String id, other;
  late int lists;
  late BoxRecord note;

  BoxRecord named(CanvasController c, String name) =>
      c.page.nodes.whereType<BoxRecord>().firstWhere((b) => nameOf(b) == name);
  // What a user does. A read-only page would refuse it without a word.
  Edit typed(Edit e) => (c) {
    expect(c.readOnly, isFalse, reason: 'set-up: the page takes no edits');
    e(c);
  };
  Edit add(String name, [double y = 500]) =>
      typed((c) => c.insertBox(box(name, y)));
  Edit remove(String name) => typed((c) => c.delete(named(c, name).id));
  Edit rename(String to) => typed(
    (c) => expect(c.editBox(note.id, fileOf(to)), isNotNull, reason: 'set-up'),
  );

  NotedPage inFile() => readPage(w.pageFile(id).readAsStringSync());
  // The words on [p], without the boxes of other types.
  List<String> words(NotedPage p) => [
    for (final b in p.nodes.whereType<BoxRecord>())
      if (b.typeId != 'noted.encrypted') nameOf(b),
  ]..sort();
  Map<String, Object?> entry(File f) =>
      jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
  List<String> entryTexts() => [
    for (final f in w.recFiles()) f.readAsStringSync(),
  ];

  // Noted ends here: the disk stays as it is now, and can be written again. What
  // stopped at [gate] ends with it.
  Future<void> kill(Notebook nb, [Completer<void>? gate]) async {
    final now = diskNow(w.root);
    w.crash(nb);
    gate?.complete();
    store.failWith = null;
    await settle(nb, const Duration(seconds: 6));
    await putDiskBack(now, [w.root], nb: nb);
  }

  // The page with 'word 99.' and a note, and [a] in recovery only; Noted has ended.
  // On a slow disk the first save was kept as well: that entry goes first, or the
  // edits are kept beside it.
  Future<String> killedWith(List<Edit> a) async {
    final nb = await start();
    id = nb.currentId!;
    nb.current!.insertBox(box('word 99.', 9900));
    nb.current!.insertBox(note = box('note 0.', -100));
    await over(nb.flush());
    other = await over(nb.createPage());
    await over(nb.open(id));
    await settle(nb, Duration.zero);
    expect(w.recFiles(), isEmpty, reason: 'set-up');
    store.failWith = accessDenied();
    for (final e in a) {
      e(nb.current!);
    }
    await forward(nb, const Duration(seconds: 6));
    expect(w.recFiles(), hasLength(1), reason: 'set-up');
    await kill(nb);
    return entryTexts().single;
  }

  // Both clocks go on until [done].
  Future<void> until(Notebook nb, bool Function() done, String what) async {
    final inTime = inRealTime();
    final asked = Polled(done);
    while (!asked.holds()) {
      if (!inTime()) {
        fail(
          'timed out waiting for $what${asked.lastError} '
          '(${nb.readOnlyReason}, ${nb.trouble.kind.name})',
        );
      }
      await forward(nb, const Duration(milliseconds: 100));
      await realIoPause(5);
    }
  }

  // A minute, and what recovery holds for the page is in it, but for [stays]. On a slow
  // disk the replay can still be under way then: what waits for it goes at the next try.
  Future<void> untilLanded(Notebook nb, [List<String> stays = const []]) async {
    await settle(nb, const Duration(minutes: 1));
    await until(
      nb,
      () => w.recFiles().length <= stays.length && nb.trouble.kind == TroubleKind.saved,
      'the kept edits to land',
    );
  }

  bool takesEdits(Notebook nb) =>
      nb.current?.page.id == id && !nb.current!.readOnly;

  // Until a user can type in the page: on a slow disk its replay takes longer than
  // the start waits, and the page is a read-only preview until that is done.
  Future<void> untilItTakesEdits(Notebook nb) =>
      until(nb, () => takesEdits(nb), 'the page to take edits');

  // The next start, whose first list goes as [first], up to where a user can type.
  Future<Notebook> begin(First first) async {
    final gate = Completer<void>();
    lists = 0;
    Future<void> hook(String p) async {
      if (p != 'list' || ++lists > 1) return;
      if (first == First.fails) throw accessDenied();
      if (first == First.hangs) await gate.future;
    }

    w.onMake = (n) => n.recoveryStoreForTest!.hook = first == First.hangs ? hook : neverHangs(hook);
    recoveryStopped = first == First.hangs;
    final at = clock.now;
    final nb = await over(start(id), paced: first != First.hangs);
    w.onMake = null;
    if (first == First.hangs) {
      expect(
        clock.now - at,
        greaterThanOrEqualTo(const Duration(seconds: 10)),
        reason: 'set-up',
      );
    }
    recoveryStopped = false;
    gate.complete();
    await realIoUntil(
      () => !nb.recoveryStoreForTest!.hasAbandonedJob,
      'the list to end',
    );
    neverHangs(hook); // from here on
    expect(
      nb.recoveryStoreForTest!.indexed,
      first == First.works,
      reason: 'set-up',
    );
    // Gone, so that [forward] waits for recovery: on a slow disk its limit would
    // pass, in the time of [clock]. After the others it still counts the lists.
    if (first == First.works) nb.recoveryStoreForTest!.hook = null;
    await untilItTakesEdits(nb);
    return nb;
  }

  Future<void> leaveAndReturn(Notebook nb, [List<String> stays = const []]) async {
    await over(nb.open(other));
    await settle(nb, const Duration(minutes: 1));
    await over(nb.open(id));
    await untilLanded(nb, stays);
  }

  void expectNothingKept(Notebook nb) {
    expect(w.recFiles(), isEmpty);
    expect(nb.trouble.kind, TroubleKind.saved);
  }

  for (final first in First.values) {
    group('the first list ${first.name}', () {
      test(
        'nothing is typed: what was kept is there once the page is opened again',
        () => clock.run(() async {
          await killedWith([add('word 0.')]);
          final nb = await begin(first);
          await settle(nb, const Duration(minutes: 2));
          await leaveAndReturn(nb);
          expect(words(nb.current!.page), ['note 0.', 'word 0.', 'word 99.']);
          expect(words(inFile()), ['note 0.', 'word 0.', 'word 99.']);
          expectNothingKept(nb);
        }),
      );

      test(
        'typed and saved: both are there',
        () => clock.run(() async {
          await killedWith([add('word 0.')]);
          final nb = await begin(first);
          add('word 5.', 700)(nb.current!);
          await settle(nb, const Duration(minutes: 2));
          expect(words(inFile()), containsAll(['word 5.', 'word 99.']));
          await leaveAndReturn(nb);
          expect(words(nb.current!.page), [
            'note 0.',
            'word 0.',
            'word 5.',
            'word 99.',
          ]);
          expectNothingKept(nb);
        }),
      );

      for (final stays in [false, true]) {
        test(
          'typed and not saved, ${stays ? 'the page stays open' : 'then killed'}: both are kept',
          () => clock.run(() async {
            final a = await killedWith([add('word 0.')]);
            final nb = await begin(first);
            store.failWith = accessDenied();
            add('word 5.', 700)(nb.current!);
            await forward(nb, const Duration(seconds: 10));
            expect(entryTexts().join(), contains('word 5.'));
            expect(
              (nb.trouble.kind, nb.trouble.kept),
              (TroubleKind.failing, true),
            );
            if (first != First.works) {
              expect(entryTexts(), contains(a), reason: 'as it was');
            }
            if (!stays) {
              await kill(nb);
              final next = await over(start(id, true));
              await untilLanded(next);
              expect(words(inFile()), [
                'note 0.',
                'word 0.',
                'word 5.',
                'word 99.',
              ]);
              expectNothingKept(next);
              return;
            }
            store.failWith = null;
            await settle(nb, const Duration(minutes: 2));
            expect(words(inFile()), containsAll(['word 5.', 'word 99.']));
            expect(nb.trouble.kind, TroubleKind.saved);
            if (first != First.works) {
              expect(entryTexts(), [
                a,
              ], reason: 'only what this window wrote has gone');
            }
            await leaveAndReturn(nb);
            expect(words(nb.current!.page), [
              'note 0.',
              'word 0.',
              'word 5.',
              'word 99.',
            ]);
            expectNothingKept(nb);
          }),
        );
      }
    });
  }

  // The replay at the start stops at a step for longer than the start waits for it.
  group('the replay is late at the start,', () {
    for (final step in [
      'recover-before-publish',
      'recover-published',
      'rec delete',
    ]) {
      for (final killed in [false, true]) {
        test(
          'at $step: the page is read-only with what was kept, until it ends${killed ? '; killed before that' : ''}',
          () => clock.run(() async {
            await killedWith([add('word 0.')]);
            final gate = Completer<void>();
            addTearDown(() {
              if (!gate.isCompleted) gate.complete();
            });
            var stopped = false;
            Future<void> at(String p) async {
              if (p != step || stopped) return;
              stopped = true;
              await gate.future;
            }

            w.onMake = (n) {
              n.syncHook = (p, _) => at(p);
              n.recoveryStoreForTest!.hook = (p) => at('rec $p');
            };
            // Not at a stop inside recovery: that has 10 s of the clock in all.
            final nb = await over(start(id), paced: !step.startsWith('rec '));
            w.onMake = null;
            await until(nb, () => stopped, 'the replay to stop there');

            void expectPreview() {
              expect(words(nb.current!.page), ['note 0.', 'word 0.', 'word 99.']);
              expect(nb.current!.readOnly, isTrue);
              expect(nb.readOnlyReason, contains('kept in recovery'));
              expect(nb.trouble.kind, TroubleKind.preview);
              nb.current!.insertBox(box('word 5.', 700));
              expect(words(nb.current!.page), isNot(contains('word 5.')));
            }

            expectPreview();
            // Another page can be typed in meanwhile, and is saved.
            // Its save has ended as well: one under way would be kept on leaving, and
            // recovery stands still.
            await over(nb.open(other));
            add('word 7.')(nb.current!);
            await until(
              nb,
              () =>
                  w.pageFile(other).readAsStringSync().contains('word 7.') &&
                  !(nb.inFlightForTest ?? '').contains('save of page'),
              'the other page to be saved',
            );
            await over(nb.open(id));
            expectPreview();

            if (killed) {
              await kill(nb, gate);
              final next = await over(start(id, true));
              await settle(next, const Duration(minutes: 2));
              expect(words(inFile()), ['note 0.', 'word 0.', 'word 99.']);
              expect(words(next.current!.page), words(inFile()));
              expect(next.current!.readOnly, isFalse);
              return;
            }
            // The end of the replay brings the page back, not the next try.
            nb.cancelBackoffForTest();
            gate.complete();
            nb.recoveryStoreForTest!.hook = null; // as in [begin]
            await untilItTakesEdits(nb);
            expect(words(nb.current!.page), ['note 0.', 'word 0.', 'word 99.']);
            expect(nb.readOnlyReason, isNull);
            final page = nb.current;
            add('word 5.', 700)(page!);
            await untilLanded(nb);
            expect(nb.current, same(page), reason: 'not replaced under the user');
            expect(words(inFile()), [
              'note 0.',
              'word 0.',
              'word 5.',
              'word 99.',
            ]);
            expectNothingKept(nb);
          }),
        );
      }
    }
  });

  test(
    'it can not be listed for ten minutes: tried again at the pace of the backoff, until it can',
    () => clock.run(() async {
      await killedWith([add('word 0.')]);
      final nb = await begin(First.fails);
      var fails = true;
      nb.recoveryStoreForTest!.hook = neverHangs((p) async {
        if (p != 'list') return;
        lists++;
        if (fails) throw accessDenied();
      });
      lists = 0;
      await forward(nb, const Duration(minutes: 10));
      // After 2, 4, 8 and 16 s, and then each 30.
      expect(lists, inInclusiveRange(20, 24));
      fails = false;
      await over(nb.open(other));
      await settle(nb, const Duration(minutes: 2));
      expect(words(inFile()), contains('word 0.'));
      lists = 0;
      expect(nb.backoffScheduledForTest, isFalse);
      expect(nb.recoveryListScheduledForTest, isFalse);
      await forward(nb, const Duration(minutes: 10));
      expect(lists, 0, reason: 'nothing is left to try');
    }),
  );

  group('it can not be listed for over a minute:', () {
    late bool fails;
    // Up to right after a try; the next is 30 s away.
    Future<Notebook> longFailing() async {
      final nb = await begin(First.fails);
      fails = true;
      nb.recoveryStoreForTest!.hook = neverHangs((p) async {
        if (p != 'list') return;
        lists++;
        if (fails) throw accessDenied();
      });
      await forward(nb, const Duration(seconds: 70));
      final tried = lists;
      for (var i = 0; lists == tried; i++) {
        expect(i, lessThan(31), reason: 'set-up');
        await forward(nb, const Duration(seconds: 1));
      }
      return nb;
    }

    // Right after the first save that fails.
    Future<void> failingSave(Notebook nb) async {
      store.failWith = accessDenied();
      add('word 5.', 700)(nb.current!);
      for (var i = 0; nb.trouble.kind != TroubleKind.failing; i++) {
        expect(i, lessThan(30), reason: 'set-up');
        await forward(nb, const Duration(milliseconds: 100));
      }
    }

    test(
      'a save that fails then is tried again after 2 s',
      () => clock.run(() async {
        await killedWith([add('word 0.')]);
        final nb = await longFailing();
        await failingSave(nb);
        store.failWith = null;
        await forward(nb, const Duration(seconds: 1));
        expect(nb.trouble.kind, TroubleKind.failing, reason: 'not yet');
        await forward(nb, const Duration(seconds: 2));
        expect(nb.trouble.kind, TroubleKind.saved);
        expect(words(inFile()), contains('word 5.'));
      }),
    );

    test(
      'a replay that fails once then is not taken for one that can not land',
      () => clock.run(() async {
        await killedWith([add('word 0.')]);
        final nb = await longFailing();
        await failingSave(nb);
        fails = false;
        await over(nb.open(other));
        await over(nb.open(id));
        expect(nb.trouble.kind, TroubleKind.preview, reason: 'set-up');
        final tried = lists;
        for (var i = 0; lists == tried; i++) {
          expect(i, lessThan(35), reason: 'set-up');
          await forward(nb, const Duration(seconds: 1));
        }
        expect(nb.trouble.kind, TroubleKind.preview, reason: 'set-up');
        expect(nb.trouble.canDiscardKept, isFalse);
        store.failWith = null;
        await untilLanded(nb);
        expect(words(inFile()), ['note 0.', 'word 0.', 'word 5.', 'word 99.']);
        expectNothingKept(nb);
      }),
    );

    test(
      'saves that land change nothing in its pace',
      () => clock.run(() async {
        await killedWith([add('word 0.')]);
        final nb = await longFailing();
        final tried = lists;
        for (var i = 0; i < 12; i++) {
          add('word 1$i.', 1000.0 + i)(nb.current!);
          await forward(nb, const Duration(seconds: 10));
          await realIoUntil(() => words(inFile()).contains('word 1$i.'), 'the save to land');
        }
        expect(lists - tried, inInclusiveRange(3, 4), reason: 'in two minutes');
      }),
    );
  });

  for (final saves in [true, false]) {
    test(
      'the list hangs, ${saves ? 'and a save is tried again' : 'asked for by something else'}: no other list waits behind it',
      () => clock.run(() async {
        await killedWith([add('word 0.')]);
        final nb = await begin(First.fails);
        nb.recoveryStoreForTest!.hook = neverHangs((p) async {
          if (p == 'list') throw accessDenied();
        });
        if (saves) {
          // Kept before a list hangs: the retry of a save comes only after that.
          store.failWith = accessDenied();
          add('word 5.', 700)(nb.current!);
          await forward(nb, const Duration(milliseconds: 500));
          await realIoUntil(() => nb.backoffScheduledForTest, 'the save to fail');
        }
        String running() => nb.inFlightForTest ?? '';
        await realIoUntil(() => !running().contains('recoverPending'), 'the last list to end');
        // Neither retry is the list that hangs. Both come within the 10 s that recovery
        // gives it: that of the save after 2 s, that of the list after 4 at most, as
        // [begin] ends within 2 s of the first failure.
        expect(
          (nb.recoveryListScheduledForTest, nb.backoffScheduledForTest),
          (true, saves),
          reason: 'set-up',
        );
        final gate = Completer<void>();
        addTearDown(() {
          if (!gate.isCompleted) gate.complete();
        });
        var begun = 0, failed = 0;
        nb.recoveryStoreForTest!.hook = (p) async {
          if (p != 'list') return;
          begun++;
          await gate.future;
        };
        final print = debugPrint;
        debugPrint = (m, {wrapWidth}) {
          if (m!.startsWith('Listing recovery failed')) failed++;
          print(m, wrapWidth: wrapWidth);
        };
        addTearDown(() => debugPrint = print);
        recoveryStopped = true;
        unawaited(nb.recoverNowForTest());
        await realIoUntil(() => begun == 1, 'the list to hang');
        var retried = false;
        for (var i = 0; i < 400; i++) {
          await forward(nb, const Duration(milliseconds: 100));
          // The save of a retry comes before its list, and takes real time.
          await realIoUntil(() => !running().contains('save of page'), 'the save to end');
          // The passes that list recovery now, those that wait for their turn too.
          final now = running();
          expect(now, isNot(contains('recoverPending x')));
          expect(begun, 1);
          retried |= now.contains('recoverPending') && now.contains('trying what waits again');
        }
        expect(retried, saves, reason: 'set-up');
        // Each retry waits 2, 4, 8, 16 and then 30 s: at most four of those waits end
        // within 40 s, wherever they begin. And the list that hung.
        expect(failed, inInclusiveRange(2, saves ? 9 : 5));
      }),
    );
  }

  test(
    'listed by something else, or Noted has ended: it is not tried again',
    () => clock.run(() async {
      await killedWith([add('word 0.')]);
      final nb = await begin(First.fails);
      expect(nb.recoveryListScheduledForTest, isTrue, reason: 'set-up');
      await over(nb.recoverNowForTest());
      expect(nb.recoveryListScheduledForTest, isFalse);
      await kill(nb);
      final ended = await begin(First.fails);
      expect(ended.recoveryListScheduledForTest, isTrue, reason: 'set-up');
      w.crash(ended);
      expect(ended.recoveryListScheduledForTest, isFalse);
    }),
  );

  test(
    'with nothing kept it is listed until it can be, and not after',
    () => clock.run(() async {
      final made = await start();
      id = made.currentId!;
      await over(made.flush());
      await kill(made);
      final nb = await begin(First.fails);
      await forward(nb, const Duration(minutes: 10));
      expect(
        (
          lists,
          nb.recoveryStoreForTest!.indexed,
          nb.recoveryListScheduledForTest,
        ),
        (2, true, false),
      );
    }),
  );

  group('another window has the lock on recovery', () {
    late _HeldElsewhere lock;
    Future<Notebook> second({
      bool elsewhere = true,
      bool lost = false,
    }) async {
      lock = _HeldElsewhere(File('${w.root.path}/app/recovery.lock'))
        ..elsewhere = elsewhere;
      addTearDown(lock.releaseForTest);
      final nb = w.make(
        lock: lock,
        saveDelay: const Duration(milliseconds: 500),
        backoffFirst: const Duration(seconds: 2),
        backoffMax: const Duration(seconds: 30),
      );
      nb.recoveryStoreForTest!.hook = neverHangs((p) async {
        if (p != 'list') return;
        if (lost) lock.elsewhere = true;
        throw accessDenied();
      });
      await over(nb.load());
      nb.recoveryStoreForTest!.uptime = () => clock.now;
      await over(nb.open(id));
      return nb;
    }

    test(
      'the lock is lost before recovery could be listed: not listed until it is back',
      () => clock.run(() async {
        await killedWith([add('word 0.')]);
        final nb = await second(elsewhere: false);
        final rec = nb.recoveryStoreForTest!;
        expect(rec.indexed, isFalse, reason: 'set-up');
        expect(nb.recoveryListScheduledForTest, isTrue, reason: 'set-up');
        var tried = 0;
        rec.hook = neverHangs((p) async {
          if (p == 'list') tried++;
        });
        lock.elsewhere = true;
        await forward(nb, const Duration(minutes: 2));
        expect((tried, rec.indexed), (0, false));
        lock.elsewhere = false;
        await forward(nb, const Duration(seconds: 31));
        expect((tried, rec.indexed), (1, true));
        expect(nb.recoveryListScheduledForTest, isFalse);
      }),
    );

    test(
      'the lock is lost during the first list, which fails: no retry starts',
      () => clock.run(() async {
        await killedWith([add('word 0.')]);
        final nb = await second(elsewhere: false, lost: true);
        expect(nb.recoveryStoreForTest!.indexed, isFalse, reason: 'set-up');
        expect(nb.recoveryListScheduledForTest, isFalse);
      }),
    );

    test(
      'the lock is taken late: what the other window kept stays as it is, beside the own',
      () => clock.run(() async {
        await killedWith([add('word 0.')]);
        final mine = w.recFiles().single, others = entryTexts();
        final name = mine.path;
        await userDelete(mine);
        final nb = await second();
        nb.recoveryStoreForTest!.hook = null;
        store.failWith = accessDenied();
        add('word 5.', 700)(nb.current!);
        await forward(nb, const Duration(seconds: 6));
        File(name)
            .writeAsStringSync(others.single); // the other window keeps it now
        expect(nb.trouble.kind, TroubleKind.recoveryFailing, reason: 'set-up');
        lock.elsewhere = false;
        add('word 6.', 800)(nb.current!);
        await forward(nb, const Duration(seconds: 40));
        expect(entryTexts(), allOf(hasLength(2), contains(others.single)));
        expect((nb.trouble.kind, nb.trouble.kept), (TroubleKind.failing, true));
        store.failWith = null;
        await settle(nb, const Duration(minutes: 1));
        expect(entryTexts(), others);
        await leaveAndReturn(nb);
        expect(words(inFile()), [
          'note 0.',
          'word 0.',
          'word 5.',
          'word 6.',
          'word 99.',
        ]);
        expectNothingKept(nb);
      }),
    );
  });

  test(
    'a page that is not open is kept beside what could not be listed',
    () => clock.run(() async {
      final a = await killedWith([add('word 0.')]);
      final nb = await begin(First.fails);
      nb.recoveryStoreForTest!.hook = neverHangs((p) async {
        if (p == 'list') throw accessDenied();
      });
      await over(nb.open(other));
      final base = inFile();
      final out = await over(
        nb.keepClosedForTest(
          base.insertNode(box('word 5.', 700)),
          base,
          w.pages.path,
        ),
        on: nb,
      );
      expect(out.kind, KeepKind.kept, reason: out.why);
      expect(nb.recoveryStoreForTest!.indexed, isFalse, reason: 'set-up');
      expect(entryTexts(), allOf(hasLength(2), contains(a)));
      nb.recoveryStoreForTest!.hook = null;
      await untilLanded(nb);
      expect(words(inFile()), ['note 0.', 'word 0.', 'word 5.', 'word 99.']);
      expectNothingKept(nb);
    }),
  );

  // What is on the disk at each step of a replay, and what a start from there gives.
  // [stays]: the entries that no start lands. Returns the last of those starts.
  Future<Notebook> expectAtAnyStep(
    void Function(String at) expectIt, {
    List<String> stays = const [],
  }) async {
    final states = <String, (String, Map<String, List<int>>)>{};
    void see(String at) {
      final d = diskNow(w.root);
      states.putIfAbsent(
        ([
          for (final e in d.entries) '${e.key} ${contentHash(e.value)}',
        ]..sort()).join('\n'),
        () => (at, d),
      );
    }

    see('the start');
    w.onMake = (n) {
      n.recoveryStoreForTest!.hook = neverHangs((p) async => see(p));
      n.syncHook = (p, _) async => see(p);
    };
    var nb = await over(start(id, true));
    await untilLanded(nb, stays);
    w.onMake = null;
    see('the end');
    expectIt('the end');
    expect(states.length, greaterThan(3), reason: 'set-up');
    for (final (at, disk) in [...states.values]) {
      await kill(nb);
      await putDiskBack(disk, [w.root], nb: nb);
      nb = await over(start(id, true));
      await untilLanded(nb, stays);
      expectIt('killed at $at');
      expect(entryTexts(), stays, reason: at);
      // The page, and the temp of a save under way then: this process takes that for
      // a running one of its own, and leaves it as it is.
      final temps = {
        for (final f in disk.entries)
          if (f.key.contains('$id.canvas.') && f.key.endsWith('.tmp')) f.key: f.value,
      };
      expect(
        [for (final f in w.pages.listSync()) if (f.path.contains(id)) pathKey(f.path)],
        unorderedEquals([pathKey(w.pageFile(id).path), ...temps.keys.map(pathKey)]),
        reason: at,
      );
      for (final f in temps.entries) {
        expect(File(f.key).readAsBytesSync(), f.value, reason: at);
      }
    }
    return nb;
  }

  // An AI write to the page that waits for its code; its entry.
  Future<String> keepAiWrite() async {
    final before = entryTexts();
    final base = inFile();
    await RecoveryStore(w.rec).write(
      folder: w.pages.path,
      page: base.insertNode(box('from AI.', 900)),
      baseText: writePage(base),
      time: DateTime.now().toUtc(),
      freshSlot: true,
      ai: const RecoveryAiOrigin(
        code: 'c',
        hash: 'h',
        box: 'ba',
        mode: 'append',
      ),
    );
    return entryTexts().singleWhere((t) => !before.contains(t));
  }

  // A was kept, then B by a window that could not list A; both over the same page.
  Future<Notebook> keptBeside(
    List<Edit> a,
    List<Edit> b, {
    String? landed,
  }) async {
    final was = await killedWith(a);
    final nb = await begin(First.fails);
    if (landed != null) {
      add(landed, 300)(nb.current!);
      await forward(nb, const Duration(seconds: 1));
      expect(words(inFile()), contains(landed), reason: 'set-up');
    }
    store.failWith = accessDenied();
    for (final e in b) {
      e(nb.current!);
      await forward(nb, const Duration(seconds: 5));
      final onScreen = writePage(nb.current!.page);
      await until(
        nb,
        () => w.recFiles().any((f) => entry(f)['page'] == onScreen) && nb.trouble.kept == true,
        'set-up: the entry of B to hold the edit',
      );
    }
    expect(entryTexts(), hasLength(2), reason: 'set-up: one of each');
    expect(entryTexts(), contains(was), reason: 'as it was');
    return nb;
  }

  group('at the next start', () {
    for (final (what, a, b, want)
        in <
          (String, List<Edit> Function(), List<Edit> Function(), List<String>)
        >[
          (
            'both add a box',
            () => [add('word 0.')],
            () => [add('word 5.', 700)],
            ['note 0.', 'word 0.', 'word 5.', 'word 99.'],
          ),
          (
            'A adds and removes, B adds twice',
            () => [add('word 0.'), remove('word 99.')],
            () => [add('word 5.', 700), add('word 6.', 800)],
            ['note 0.', 'word 0.', 'word 5.', 'word 6.'],
          ),
          (
            'both remove the same box',
            () => [remove('word 99.')],
            () => [remove('word 99.')],
            ['note 0.'],
          ),
          (
            'each removes another box',
            () => [remove('word 99.')],
            () => [remove('note 0.')],
            [],
          ),
        ]) {
      test(
        '$what: killed at any step, all of it is there once',
        () => clock.run(() async {
          await kill(await keptBeside(a(), b()));
          await expectAtAnyStep((at) {
            expect(words(inFile()), want, reason: at);
            expect(
              w.pageFile(id).readAsStringSync(),
              isNot(contains('"conflicts"')),
              reason: at,
            );
          });
        }),
      );
    }

    test(
      'both edit the same box: both texts are there',
      () => clock.run(() async {
        await kill(await keptBeside([rename('from A.')], [rename('from B.')]));
        await expectAtAnyStep((at) {
          final text = w.pageFile(id).readAsStringSync();
          expect(
            text,
            allOf(contains('from A.'), contains('from B.')),
            reason: at,
          );
          expect(
            inFile().nodes.whereType<BoxRecord>().where((b) => b.id == note.id),
            hasLength(1),
            reason: at,
          );
        });
      }),
    );

    for (final removes in ['A', 'B']) {
      test(
        '$removes removes the box that the other edits: the edit is there',
        () => clock.run(() async {
          final edits = [rename('edited.')], gone = [remove('note 0.')];
          await kill(
            await keptBeside(
              removes == 'A' ? gone : edits,
              removes == 'A' ? edits : gone,
            ),
          );
          await expectAtAnyStep((at) {
            expect(
              w.pageFile(id).readAsStringSync(),
              contains('edited.'),
              reason: at,
            );
            expect(words(inFile()), contains('word 99.'), reason: at);
          });
        }),
      );
    }

    test(
      'B is over a page that this window had saved meanwhile',
      () => clock.run(() async {
        await kill(
          await keptBeside(
            [add('word 0.')],
            [add('word 6.', 800), remove('word 99.')],
            landed: 'word 5.',
          ),
        );
        await expectAtAnyStep(
          (at) => expect(words(inFile()), [
            'note 0.',
            'word 0.',
            'word 5.',
            'word 6.',
          ], reason: at),
        );
      }),
    );

    test(
      'A is in the page already, and B removes what it added: it stays removed',
      () => clock.run(() async {
        final a = await killedWith([add('word 0.')]);
        // Killed after the page was written, and before the entry went.
        final page = readPage(entry(w.recFiles().single)['page'] as String);
        w.pageFile(id).writeAsStringSync(writePage(page));
        final nb = await begin(First.fails);
        expect(words(nb.current!.page), contains('word 0.'), reason: 'set-up');
        store.failWith = accessDenied();
        remove('word 0.')(nb.current!);
        await forward(nb, const Duration(seconds: 5));
        expect(entryTexts(), hasLength(2), reason: 'set-up');
        expect(entryTexts(), contains(a));
        await kill(nb);
        await expectAtAnyStep(
          (at) => expect(words(inFile()), ['note 0.', 'word 99.'], reason: at),
        );
      }),
    );

    test(
      'an encrypted box of each is carried as it is',
      () => clock.run(() async {
        final mine = _sealed('sealed-a', body: 'QUFBQQ=='),
            theirs = _sealed('sealed-b', body: 'QkJCQg==');
        await kill(
          await keptBeside(
            [(c) => c.insertBox(mine)],
            [(c) => c.insertBox(theirs)],
          ),
        );
        final kept = [
          for (final f in w.recFiles())
            ...readPage(entry(f)['page'] as String).nodes
                .whereType<BoxRecord>()
                .where((b) => b.typeId == 'noted.encrypted'),
        ];
        final before = {
          for (final b in kept) b.id: jsonEncode(b.data!.decode()),
        };
        expect(before, hasLength(2), reason: 'set-up');
        await expectAtAnyStep((at) {
          final now = {
            for (final b in inFile().nodes.whereType<BoxRecord>())
              if (b.typeId == 'noted.encrypted')
                b.id: jsonEncode(b.data!.decode()),
          };
          expect(now, before, reason: at);
        });
      }),
    );
  });

  group('at the next start, with', () {
    test(
      'B in the page already and A waiting: killed at any step, all of it is there once',
      () => clock.run(() async {
        final nb = await keptBeside(
          [add('word 0.'), remove('word 99.')],
          [add('word 5.', 700)],
        );
        store.failWith = null;
        await settle(nb, const Duration(minutes: 1));
        expect(words(inFile()), ['note 0.', 'word 5.', 'word 99.']);
        expect(entryTexts(), hasLength(1), reason: 'set-up');
        await kill(nb);
        await expectAtAnyStep(
          (at) => expect(words(inFile()), [
            'note 0.',
            'word 0.',
            'word 5.',
          ], reason: at),
        );
      }),
    );

    test(
      'an AI write kept as well: A and B are there once, and it stays as it is',
      () => clock.run(() async {
        final nb = await keptBeside([add('word 0.')], [add('word 5.', 700)]);
        final ai = await keepAiWrite();
        await kill(nb);
        await expectAtAnyStep(
          (at) => expect(words(inFile()), [
            'note 0.',
            'word 0.',
            'word 5.',
            'word 99.',
          ], reason: at),
          stays: [ai],
        );
      }),
    );
  });

  group('while the page is open', () {
    test(
      'A lands once it is left, after what this window has saved',
      () => clock.run(() async {
        final nb = await keptBeside(
          [add('word 0.'), remove('word 99.')],
          [add('word 5.', 700)],
        );
        store.failWith = null;
        await settle(nb, const Duration(minutes: 1));
        expect(words(inFile()), ['note 0.', 'word 5.', 'word 99.']);
        expect(w.recFiles(), hasLength(1), reason: 'A waits');
        await leaveAndReturn(nb);
        expect(words(inFile()), ['note 0.', 'word 0.', 'word 5.']);
        expectNothingKept(nb);
      }),
    );

    test(
      'Discard changes takes only what this window wrote',
      () => clock.run(() async {
        final nb = await keptBeside([add('word 0.')], [add('word 5.', 700)]);
        store.failWith = null;
        final was = entryTexts();
        nb.cancelBackoffForTest();
        await over(nb.discardChanges());
        expect(
          entryTexts().join(),
          isNot(contains('word 5.')),
          reason: '${was.length} before',
        );
        await settle(nb, const Duration(minutes: 1));
        await leaveAndReturn(nb);
        expect(words(inFile()), ['note 0.', 'word 0.', 'word 99.']);
        expectNothingKept(nb);
      }),
    );

    test(
      'the page can not be saved and is left: no question, and both are kept',
      () => clock.run(() async {
        final nb = await keptBeside([add('word 0.')], [add('word 5.', 700)]);
        final asked = <UserQuestion>[];
        nb.questioner = (q, _) async {
          asked.add(q);
          return false;
        };
        await over(nb.open(other));
        expect(nb.currentId, other);
        expect(asked, isEmpty);
        final kept = entryTexts().join();
        expect(kept, allOf(contains('word 0.'), contains('word 5.')));
        store.failWith = null;
        await settle(nb, const Duration(minutes: 2));
        expect(words(inFile()), ['note 0.', 'word 0.', 'word 5.', 'word 99.']);
      }),
    );

    test(
      'the page can not be saved and Noted quits: no question, and both are there next time',
      () => clock.run(() async {
        final nb = await keptBeside([add('word 0.')], [add('word 5.', 700)]);
        final asked = <UserQuestion>[];
        nb.questioner = (q, _) async {
          asked.add(q);
          return false;
        };
        expect(await over(nb.prepareToExit()), isTrue);
        expect(asked, isEmpty);
        await kill(nb);
        final next = await over(start(id, true));
        await untilLanded(next);
        expect(words(inFile()), ['note 0.', 'word 0.', 'word 5.', 'word 99.']);
        expectNothingKept(next);
      }),
    );

    for (final yes in [true, false]) {
      test(
        'the page is deleted: Noted asks, and ${yes ? 'both go with it' : 'at no all stays'}',
        () => clock.run(() async {
          final nb = await keptBeside([add('word 0.')], [add('word 5.', 700)]);
          store.failWith = null;
          final asked = <UserQuestion>[];
          nb.questioner = (q, _) async {
            asked.add(q);
            return yes;
          };
          nb.cancelBackoffForTest();
          Object? why;
          await over(
            nb.delete(id).then<void>((_) {}, onError: (Object e) => why = e),
          );
          expect(asked, [UserQuestion.deleteKept], reason: '$why');
          await settle(nb, const Duration(minutes: 1));
          if (yes) {
            expect(w.pageFile(id).existsSync(), isFalse);
            expect(w.recFiles(), isEmpty);
          } else {
            await leaveAndReturn(nb);
            expect(words(inFile()), [
              'note 0.',
              'word 0.',
              'word 5.',
              'word 99.',
            ]);
          }
        }),
      );
    }

    test(
      'the page is moved to a binder: both go with it',
      () => clock.run(() async {
        final nb = await keptBeside([add('word 0.')], [add('word 5.', 700)]);
        store.failWith = null;
        final to = Directory('${w.root.path}/binder')..createSync();
        await over(nb.addBinder(to.path));
        await over(nb.moveToLocation(id, binderPath: to.path));
        await settle(nb, const Duration(minutes: 1));
        for (final p in [other, id]) {
          await over(nb.open(p));
          await untilLanded(nb);
        }
        expect(w.pageFile(id).existsSync(), isFalse);
        expect(
          words(readPage(File('${to.path}/$id.canvas').readAsStringSync())),
          ['note 0.', 'word 0.', 'word 5.', 'word 99.'],
        );
        expectNothingKept(nb);
      }),
    );

    test(
      'an AI write that is kept as well stays as it is',
      () => clock.run(() async {
        await killedWith([add('word 0.')]);
        final ai = await keepAiWrite();
        final before = entryTexts();
        final nb = await begin(First.fails);
        store.failWith = accessDenied();
        add('word 5.', 700)(nb.current!);
        await forward(nb, const Duration(seconds: 5));
        expect(entryTexts(), allOf(hasLength(3), containsAll(before)));
        store.failWith = null;
        await settle(nb, const Duration(minutes: 1));
        await leaveAndReturn(nb, [ai]);
        expect(words(inFile()), [
          'note 0.',
          'word 0.',
          'word 5.',
          'word 99.',
        ], reason: 'no code allows the AI write');
        expect(entryTexts().single, contains('from AI.'));
      }),
    );
  });

  // A limit of 0226: recovery stops answering before what it kept of a slow save is
  // marked or gone, and later edits are saved. The next start merges the older page
  // again. Which text it shows is left open here; what was typed later is never lost.
  group('a slow save is kept, recovery hangs, later edits are saved and Noted is killed:', () {
    for (final step in ['tmp-written', 'mark-landed', 'delete']) {
      test(
        'at $step: the next start has every later edit, shown or as another version',
        () => clock.run(() async {
          final nb = await start();
          id = nb.currentId!;
          final gate = Completer<void>();
          addTearDown(() {
            if (!gate.isCompleted) gate.complete();
          });
          nb.recoveryStoreForTest!.hook = (p) async {
            if (p != step || gate.isCompleted) return;
            recoveryStopped = true;
            await gate.future;
          };
          nb.current!.insertBox(box('word 99.', 9900));
          nb.current!.insertBox(note = box('note 0.', -100));
          store.slow = const Duration(seconds: 4);
          await over(nb.flush());
          store.slow = Duration.zero;
          other = await over(nb.createPage());
          await over(nb.open(id));
          expect(recoveryStopped, isTrue, reason: 'set-up: recovery hangs');
          for (final e in [add('word 0.'), remove('word 99.'), rename('note 1.')]) {
            e(nb.current!);
          }
          await forward(nb, const Duration(seconds: 6));
          await realIoUntil(() => words(inFile()).contains('word 0.'), 'the save');
          expect(words(inFile()), ['note 1.', 'word 0.'], reason: 'set-up');
          expect(nb.trouble.kind, TroubleKind.saved, reason: 'set-up');
          final old = [
            for (final f in w.rec.listSync(recursive: true).whereType<File>())
              if (f.readAsStringSync().contains('note 0.')) f.path,
          ];
          expect(old, isNotEmpty, reason: 'set-up: the older page is still kept');
          await kill(nb, gate);
          recoveryStopped = false;

          BoxConflict? typedLater(BoxRecord b) => b.conflicts
              .where((c) => c.node?.text.contains('note 1.') ?? false)
              .firstOrNull;
          final next = await expectAtAnyStep((at) {
            final page = inFile();
            expect(
              words(page).where((n) => n != 'word 99.'),
              [anyOf('note 0.', 'note 1.'), 'word 0.'],
              reason: '$at: only the deleted box may come back',
            );
            for (final b in page.nodes.whereType<BoxRecord>()) {
              expect(conflictsAllReadable(b), isTrue, reason: at);
              if (b.id == note.id && nameOf(b) != 'note 1.') {
                expect(typedLater(b), isNotNull, reason: '$at: the later text');
              }
            }
          });
          // The user can take the later text, and it is saved.
          final shown = next.current!.page.node(note.id)! as BoxRecord;
          if (nameOf(shown) == 'note 1.') return;
          expect(next.current!.readOnly, isFalse);
          next.current!.resolveKeepTheirs(note.id, conflict: typedLater(shown));
          await untilLanded(next);
          expect(words(inFile()), containsAll(['note 1.', 'word 0.']));
          expect(words(inFile()), isNot(contains('note 0.')));
        }),
      );
    }
  });
}

/// A lock that another window holds, until it lets go.
class _HeldElsewhere extends RecoveryLock {
  _HeldElsewhere(super.file);

  late bool elsewhere;

  @override
  bool check() => !elsewhere && super.check();

  @override
  RecoveryLockResult tryOnce() =>
      elsewhere ? RecoveryLockResult.heldByOther : super.tryOnce();
}
