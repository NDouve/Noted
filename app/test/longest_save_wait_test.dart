// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Someone types on without a pause long enough for the autosave: what they typed is
// saved all the same, or kept in recovery, a few seconds after it was typed.

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';

import 'support/ended_app.dart';
import 'support/hung_save_model.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';
import 'support/stop_store.dart';
import 'support/trouble_world.dart';

/// Puts [before] back, as one step of Undo.
class _Back implements BoxEdit {
  const _Back(this.before);
  final Object? before;

  @override
  (Object?, BoxEdit) apply(Object? data) => (before, _Back(data));
}

void main() {
  useHungModel();
  late String id;
  late BoxRecord note;
  // When each text was typed: the text is its place in the list.
  final typed = <Duration>[];
  // The longest that anything typed was on no disk so far.
  var longest = Duration.zero;

  setUp(() {
    typed.clear();
    longest = Duration.zero;
  });

  String nameIn(NotedPage p) => nameOf(p.node(note.id)! as BoxRecord);
  int numberIn(NotedPage p) => int.parse(nameIn(p).split(' ').last);
  NotedPage inFile([String? page]) =>
      readPage(w.pageFile(page ?? id).readAsStringSync());

  // The newest text that is on disk, in the page's file or in recovery.
  int newestOnDisk(Notebook nb) {
    var newest = -1;
    try {
      newest = numberIn(inFile());
    } on FileSystemException {
      // A save has it aside for this moment.
    }
    for (final e in nb.recoveryStoreForTest!.entriesOfPage(id)) {
      newest = max(newest, numberIn(e.page));
    }
    return newest;
  }

  void look(Notebook nb) {
    final next = newestOnDisk(nb) + 1;
    if (next >= typed.length) return;
    final waited = clock.now - typed[next];
    if (waited > longest) longest = waited;
  }

  void type(Notebook nb) {
    final name = 'text ${typed.length}';
    typed.add(clock.now);
    final c = nb.current!;
    expect(
      c.editBox(note.id, fileOf(name), undo: _Back(fileOf(nameIn(c.page)))),
      isNotNull,
    );
  }

  // The saves of the page that wait or run, as the notebook lists them.
  int savesUnderWay(Notebook nb) =>
      'save of page'.allMatches(nb.unsavedDescription ?? '').length;

  // Whether [nb] does nothing but wait for the autosave.
  bool isQuiet(Notebook nb) => (nb.inFlightForTest ?? '')
      .split('; ')
      .every((w) => w.isEmpty || w.contains('autosave timer'));

  // For [time] a change each 100 to 400 ms, as a note makes at each key. The clock
  // stands still for file work that nothing holds up ([held]: the test does), so a
  // slow disk changes nothing.
  Future<void> typeOn(
    Notebook nb,
    Duration time, {
    int seed = 1,
    bool held = false,
    Future<void> Function()? after,
  }) async {
    final random = Random(seed);
    for (final end = clock.now + time; clock.now < end;) {
      type(nb);
      await forward(nb, Duration(milliseconds: 100 + random.nextInt(300)));
      if (!held) {
        await realIoUntil(
          () => store.waiting > 0 || isQuiet(nb),
          'the file work',
          outstanding: () => '${nb.inFlightForTest}',
        );
      }
      look(nb);
      await after?.call();
    }
  }

  Future<Notebook> opened() async {
    final nb = await start();
    id = nb.currentId!;
    note = box('text -1');
    nb.current!.insertBox(note);
    await over(nb.flush());
    return nb;
  }

  for (final seed in [1, 2, 3]) {
    test(
      'typing for a minute without a pause: at most a few seconds of it are lost, whenever Noted ends ($seed)',
      () => clock.run(() async {
        final nb = await opened();
        final before = store.attempts;
        final ends = <int, ({Map<String, List<int>> disk, int newest})>{};
        await typeOn(nb, const Duration(minutes: 1), seed: seed, after: () async {
          final newest = newestOnDisk(nb);
          ends[newest] ??= (disk: diskNow(w.root), newest: newest);
        });
        expect(longest, lessThan(const Duration(milliseconds: 3500)));
        // One each three seconds, not one for each change.
        expect(store.attempts - before, inInclusiveRange(15, 20));
        expect(ends, hasLength(greaterThan(15)));

        var last = nb;
        w.crash(nb);
        for (final end in ends.values) {
          await putDiskBack(end.disk, [w.root], nb: last);
          last = await over(start(id, true));
          await settle(last, const Duration(seconds: 5));
          expect(numberIn(last.current!.page), greaterThanOrEqualTo(end.newest));
          expect(inFile().nodes, hasLength(1));
          w.crash(last);
        }
      }),
    );
  }

  for (final refused in [false, true]) {
    test(
      'typing without a pause${refused ? ', saves refused for a while' : ''}: Noted ends at any step of a save',
      () => clock.run(() async {
        final nb = await opened();
        final ends = <String, ({Map<String, List<int>> disk, int typed})>{};
        void see(String step) {
          // What was typed longer ago than this is there: the wait, and a save that
          // is refused and then kept.
          final due = clock.now - const Duration(milliseconds: 4500);
          final n = typed.where((t) => t <= due).length - 1;
          ends['$step ${store.attempts}'] ??= (disk: diskNow(w.root), typed: n);
        }

        nb.syncHook = (point, _) async => see(point);
        store.onAttempt = () => see('write');
        debugAfterMoveAside = (_) async => see('aside');
        nb.recoveryStoreForTest!.hook = (point) async => see('rec $point');
        await typeOn(nb, const Duration(seconds: 7));
        if (refused) {
          store.failWith = accessDenied();
          await typeOn(nb, const Duration(seconds: 8), seed: 2);
          store.failWith = null;
          await typeOn(nb, const Duration(seconds: 5), seed: 3);
        }
        expect(ends.keys, contains(startsWith('aside')), reason: 'set-up');
        if (refused) {
          expect(
            ends.keys,
            containsAll([startsWith('rec write'), startsWith('rec delete')]),
            reason: 'set-up',
          );
        }

        nb.syncHook = null;
        nb.recoveryStoreForTest!.hook = null;
        debugAfterMoveAside = null;
        store.onAttempt = null;
        var last = nb;
        w.crash(nb);
        for (final MapEntry(key: step, value: end) in ends.entries) {
          await putDiskBack(end.disk, [w.root], nb: last);
          last = await over(start(id, true));
          await settle(last, const Duration(seconds: 40));
          expect(
            numberIn(last.current!.page),
            greaterThanOrEqualTo(end.typed),
            reason: step,
          );
          expect(writePage(inFile()), writePage(last.current!.page));
          w.crash(last);
        }
      }),
    );
  }

  test(
    'a pause saves after half a second as before, and the wait begins again with the next change',
    () => clock.run(() async {
      final nb = await opened();
      await typeOn(nb, const Duration(milliseconds: 2500));
      type(nb);
      await forward(nb, const Duration(milliseconds: 600));
      expect(numberIn(inFile()), typed.length - 1);
      final saved = store.attempts, from = clock.now;
      while (store.attempts == saved) {
        expect(clock.now - from, lessThan(const Duration(seconds: 4)));
        await typeOn(nb, const Duration(milliseconds: 100));
      }
      expect(
        clock.now - from,
        greaterThanOrEqualTo(const Duration(seconds: 3)),
      );
    }),
  );

  test(
    'a slow save: none is queued behind it, and one follows it with all that was typed',
    () => clock.run(() async {
      final nb = await opened();
      store.slow = const Duration(seconds: 8);
      var most = 0;
      final writes = <Duration>[];
      store.onAttempt = () => writes.add(clock.now);
      await typeOn(nb, const Duration(seconds: 40), after: () async {
        most = max(most, savesUnderWay(nb));
      });
      expect(most, lessThanOrEqualTo(2), reason: 'it, and the try of the backoff');
      expect(writes, hasLength(4), reason: 'at 11, 19, 27 and 35 s');
      for (var i = 1; i < writes.length; i++) {
        expect(
          writes[i] - writes[i - 1],
          lessThan(const Duration(milliseconds: 8500)),
        );
      }
      // Three seconds to the save, three more until recovery takes it, and a change.
      expect(longest, lessThan(const Duration(milliseconds: 6500)));
      // Quick again: one each three seconds, not one behind the other.
      store.slow = const Duration(milliseconds: 300);
      await typeOn(nb, const Duration(seconds: 10));
      final quick = writes.length;
      await typeOn(nb, const Duration(seconds: 12));
      expect(writes.length - quick, inInclusiveRange(3, 4));
      store.slow = Duration.zero;
      await settle(nb, const Duration(seconds: 30));
      expect(numberIn(inFile()), typed.length - 1);
      expect(w.recFiles(), isEmpty);
      expect(nb.trouble.kind, TroubleKind.saved);
    }),
  );

  for (final stop in [Stop.queue, Stop.read, Stop.write, Stop.publish, Stop.check]) {
    test(
      'a save that hangs (${stop.name}): what is typed on is kept in recovery, and saved once it returns',
      () => clock.run(() async {
        final nb = await opened();
        debugAfterMoveAside = store.pauseAtPublish;
        nb.syncHook = (point, path) =>
            point == 'check-start' && samePath(path, w.pageFile(id).path)
            ? store.pause(Stop.read)
            : Future.value();
        store.stopAt(nb, stop);
        var most = 0;
        await typeOn(nb, const Duration(seconds: 40), after: () async {
          most = max(most, savesUnderWay(nb));
        });
        expect(store.stopped, 1, reason: 'set-up');
        expect(
          most,
          lessThanOrEqualTo(2),
          reason: 'it, and the try of the backoff',
        );
        expect(longest, lessThan(const Duration(milliseconds: 6500)));
        expect((nb.trouble.kind, nb.trouble.kept), (TroubleKind.failing, true));

        store.at = null;
        store.returns.complete();
        await settle(nb, const Duration(minutes: 1));
        expect(numberIn(inFile()), typed.length - 1);
        expect(w.recFiles(), isEmpty);
        expect(nb.trouble.kind, TroubleKind.saved);
      }),
    );
  }

  test(
    'saves are refused: what is typed on is kept in recovery, and one save lands it later',
    () => clock.run(() async {
      final nb = await opened();
      store.failWith = accessDenied();
      await typeOn(nb, const Duration(seconds: 40));
      expect(longest, lessThan(const Duration(milliseconds: 3500)));
      expect((nb.trouble.kind, nb.trouble.kept), (TroubleKind.failing, true));
      // No change since the last one that failed: only the backoff tries again.
      await forward(nb, const Duration(seconds: 1));
      final tried = store.attempts;
      nb.cancelBackoffForTest();
      await forward(nb, const Duration(seconds: 20));
      expect(store.attempts, tried);

      store.failWith = null;
      await nb.retrySave();
      await settle(nb, const Duration(seconds: 30));
      expect(numberIn(inFile()), typed.length - 1);
      expect(w.recFiles(), isEmpty);
    }),
  );

  // Each ends the wait of what was typed before it. The next change begins one of its
  // own: with that of the first change it would be saved too soon.
  for (final (how, end) in <(String, Future<void> Function(Notebook nb))>[
    ('the page is left for another', (nb) async => nb.createPage()),
    ('the page is saved at once', (nb) => nb.flush()),
    ('another device\'s change is merged', (nb) async {
      final path = w.pageFile(id).path;
      final theirs = inFile().insertNode(box('theirs', 700));
      await File(path).writeAsString(writePage(theirs));
      await nb.checkFile(path);
      await nb.flush();
    }),
    ('the page is deleted', (nb) async => nb.delete(id)),
    ('the changes are discarded', (nb) async {
      store.failWith = accessDenied();
      await nb.flush();
      nb.cancelBackoffForTest();
      type(nb);
      await nb.discardChanges();
      store.failWith = null;
    }),
  ]) {
    test(
      'the wait ends when $how',
      () => clock.run(() async {
        final nb = await opened();
        await typeOn(nb, const Duration(milliseconds: 1500));
        nb.questioner = (_, _) async => true;
        await over(end(nb));
        final c = nb.current!;
        final next = box('next', 300);
        c.insertBox(next);
        final from = clock.now, before = store.attempts;
        for (var i = 0; store.attempts == before; i++) {
          expect(i, lessThan(50), reason: 'set-up');
          await forward(nb, const Duration(milliseconds: 200));
          if (store.attempts == before) {
            c.editBox(next.id, fileOf('next $i'));
          }
        }
        final waited = clock.now - from;
        expect(waited, greaterThanOrEqualTo(const Duration(seconds: 3)));
        expect(waited, lessThan(const Duration(milliseconds: 3500)));
        store.failWith = null;
        await settle(nb, const Duration(seconds: 5));
        expect(
          writePage(inFile(c.page.id)),
          writePage(c.page),
          reason: 'all of it is in the file',
        );
      }),
    );
  }

  test(
    'a save while someone types changes nothing on screen, and one step undoes one change',
    () => clock.run(() async {
      final nb = await opened();
      final c = nb.current!;
      final before = store.attempts;
      NotedPage? shown;
      var told = 0;
      void heard() => told++;
      nb.addListener(heard);
      final kinds = <TroubleKind>{};
      while (store.attempts < before + 3) {
        expect(typed, hasLength(lessThan(40)));
        type(nb);
        shown = c.page;
        final n = told;
        await forward(nb, const Duration(milliseconds: 300));
        await realIoUntil(() => isQuiet(nb), 'the save');
        kinds.add(nb.trouble.kind);
        expect(nb.current, same(c));
        expect(c.page, same(shown), reason: 'the save puts nothing in the page');
        expect(told, n, reason: 'nothing is drawn again');
      }
      nb.removeListener(heard);
      expect(kinds, {TroubleKind.saved});
      final n = typed.length - 1;
      c.undo();
      expect(numberIn(c.page), n - 1);
      c.undo();
      expect(numberIn(c.page), n - 2);
      await settle(nb, const Duration(seconds: 2));
      expect(numberIn(inFile()), n - 2);
    }),
  );

  test(
    'another device changes the page meanwhile: the save takes it in, and no version is made',
    () => clock.run(() async {
      final nb = await opened();
      final c = nb.current!;
      await typeOn(nb, const Duration(seconds: 2));
      final theirs = inFile().insertNode(box('theirs', 700));
      w.pageFile(id).writeAsStringSync(writePage(theirs));
      await typeOn(nb, const Duration(seconds: 5));
      expect(nb.current, same(c));
      expect(live(inFile()), contains('theirs'));
      expect(live(c.page), contains('theirs'));
      await settle(nb, const Duration(seconds: 2));
      expect(numberIn(inFile()), typed.length - 1);
      expect(live(inFile()), {'theirs', 'text ${typed.length - 1}'});
      expect(w.pageFile(id).readAsStringSync(), isNot(contains('"conflicts"')));
    }),
  );

  test(
    'the first change is made by a job of the save chain: the wait goes on outside it',
    () => clock.run(() async {
      final nb = await opened();
      final typedThere = Completer<void>(), goes = Completer<void>();
      unawaited(
        nb.runOnChainForTest(() async {
          type(nb);
          typedThere.complete();
          await goes.future;
        }),
      );
      await typedThere.future;
      await typeOn(nb, const Duration(seconds: 5), held: true);
      expect(numberIn(inFile()), -1, reason: 'the job still runs');
      goes.complete();
      // No pause: the save that the wait asked for has only waited for the job.
      await typeOn(nb, const Duration(milliseconds: 800));
      expect(numberIn(inFile()), greaterThan(0));
    }),
  );

  test(
    'a pause longer than the wait is the wait',
    () => clock.run(() async {
      final nb = w.make();
      await over(nb.load());
      id = nb.currentId!;
      note = box('text -1');
      nb.current!.insertBox(note);
      await over(nb.flush());
      final before = store.attempts;
      await typeOn(nb, const Duration(seconds: 10));
      expect(store.attempts, before);
    }),
  );
}
