// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Kept edits whose page can't be written when Noted starts: they are tried
// again by themselves, and land once, when the folder takes writes again.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';

import 'support/trouble_world.dart';

void main() {
  late TroubleWorld w;
  late String id;

  setUp(() async {
    w = TroubleWorld();
    await w.init();
    final first = w.make();
    id = await w.editedPage(first);
    w.storeFor(w.pages).failWith = accessDenied();
    await first.flush();
    expect(w.recFiles(), isNotEmpty, reason: 'control: kept in recovery');
    w.crash(first);
  });

  tearDown(() => w.dispose());

  // The next start, the folder still refusing writes.
  Future<Notebook> restart() async {
    final nb = w.make(backoffFirst: const Duration(milliseconds: 100), backoffMax: const Duration(milliseconds: 400));
    await nb.load();
    expect(w.pageFile(id).readAsStringSync(), isNot(contains('noted.note')), reason: 'control: not landed');
    return nb;
  }

  // The whole end of a retry that lands: the entry goes some steps after the
  // page is written, and the try is over later still.
  Future<void> settled(Notebook nb) async {
    String missing() {
      final left = [
        if (w.recFiles().isNotEmpty) '${w.recFiles().length} recovery file(s) still there',
        if (nb.backoffScheduledForTest) 'a retry still scheduled',
        if (nb.inFlightForTest case final busy?) 'still running: $busy',
      ];
      // Read only when nothing is left that could be replacing the file.
      if (left.isEmpty && readPage(w.pageFile(id).readAsStringSync()).nodes.isEmpty) left.add('no box in the page file');
      return left.join(', ');
    }

    try {
      await until(() => missing().isEmpty, within: const Duration(seconds: 20));
    } on StateError {
      fail('not landed after 20 s: ${missing()}');
    }
  }

  test('they land once the folder can be written to, once, and nothing is tried after', () async {
    final nb = await restart();
    w.storeFor(w.pages).failWith = null;
    await settled(nb);
    final text = w.pageFile(id).readAsStringSync();
    expect(readPage(text).nodes, hasLength(1), reason: 'landed');
    expect((readPage(text).nodes.single as BoxRecord).isConflicted, isFalse);
    expect(w.recFiles(), isEmpty);
    expect(nb.backoffScheduledForTest, isFalse);
    final at = w.pageFile(id).lastModifiedSync();
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(w.pageFile(id).lastModifiedSync(), at, reason: 'written again');
    expect(w.pageFile(id).readAsStringSync(), text);
  });

  test('they land once the page file no longer changes at every try', () async {
    final store = w.storeFor(w.pages);
    store.failWith = null;
    var changes = 0;
    store.onAttempt = () {
      final f = w.pageFile(id);
      final now = readPage(f.readAsStringSync());
      f.writeAsStringSync(writePage(now.withMeta(now.meta.withTitle('changed ${++changes}'))));
    };
    final nb = await restart();
    expect(changes, greaterThanOrEqualTo(5), reason: 'control: every try');
    expect(nb.recoveryProblems.single, contains('keeps changing'));
    store.onAttempt = null;
    await settled(nb);
    final page = readPage(w.pageFile(id).readAsStringSync());
    expect(page.nodes, hasLength(1), reason: 'landed');
    expect(page.meta.title, 'changed $changes');
    expect(w.recFiles(), isEmpty);
    expect(nb.recoveryProblems, isEmpty);
  });

  // 0319, on a clock of the test's own: the waits are the app's real ones, and
  // nothing but their passing happens after the start.
  test('after a start in a read-only folder, Discard kept changes is offered once a minute has passed', () async {
    final clock = _Waits();
    await clock.run(() async {
      final nb = w.make(backoffFirst: const Duration(seconds: 2), backoffMax: const Duration(seconds: 30));
      await nb.load();
      expect(nb.currentId, id, reason: 'control: the start shows the page');
      expect(nb.trouble.kind, TroubleKind.preview);
      expect(nb.trouble.canDiscardKept, isFalse);
      while (!nb.trouble.canDiscardKept && clock.passed < const Duration(minutes: 2)) {
        await until(() => clock.waiting || nb.trouble.canDiscardKept, what: 'a retry by itself');
        if (!nb.trouble.canDiscardKept) clock.pass();
      }
      expect(nb.trouble.canDiscardKept, isTrue);
      expect(clock.passed, const Duration(seconds: 60));
      expect(w.recFiles(), hasLength(1), reason: 'the edits are kept until the user says so');
    });
  });

  // Discard kept changes throws text away: it is offered only once the page's own
  // write has failed for all the waits up to the longest (0137).
  group('Discard kept changes', () {
    // The tries of page [id], each with whether the offer was there before it.
    Future<Notebook> opened(List<bool> offered) async {
      final nb = await restart();
      final store = w.storeFor(w.pages);
      final onAttempt = store.onAttempt;
      store.onAttempt = () {
        onAttempt?.call();
        offered.add(nb.trouble.canDiscardKept);
      };
      await nb.createPage(folderPath: w.other.path);
      await nb.open(id);
      expect(nb.trouble.kind, TroubleKind.preview);
      return nb;
    }

    test('a write that keeps failing: offered after waits of 100, 200 and 400 ms, not sooner', () async {
      final time = Stopwatch()..start();
      final nb = await opened([]);
      await until(() => nb.trouble.canDiscardKept, what: 'the offer');
      expect(time.elapsedMilliseconds, greaterThanOrEqualTo(700));
    });

    test('a page file that keeps changing: never offered, however long', () async {
      final store = w.storeFor(w.pages);
      store.failWith = null;
      var changes = 0;
      store.onAttempt = () {
        final f = w.pageFile(id);
        final now = readPage(f.readAsStringSync());
        f.writeAsStringSync(writePage(now.withMeta(now.meta.withTitle('changed ${++changes}'))));
      };
      final offered = <bool>[];
      final nb = await opened(offered);
      expect(nb.trouble.canDiscardKept, isFalse);
      await until(() => offered.length >= 40, what: 'eight more replays');
      expect(offered, everyElement(isFalse));
      expect(nb.trouble.canDiscardKept, isFalse);
    });

    test('a write that starts to fail when the waits are at their longest already: not at the next try', () async {
      final store = w.storeFor(w.pages);
      store.failWith = null;
      store.onAttempt = () {
        final f = w.pageFile(id);
        final now = readPage(f.readAsStringSync());
        f.writeAsStringSync(writePage(now.withMeta(now.meta.withTitle('${now.meta.title}x'))));
      };
      final offered = <bool>[];
      final nb = await opened(offered);
      await until(() => offered.length >= 30, what: 'the longest wait');
      final tries = <bool>[];
      store
        ..failWith = accessDenied()
        ..onAttempt = () => tries.add(nb.trouble.canDiscardKept);
      await until(() => nb.trouble.canDiscardKept, what: 'the offer');
      // The first failure, then two waits of 400 ms (700 ms are asked for).
      expect(tries, hasLength(3));
    });
  });

  test('while the folder stays read-only the waits grow to the longest', () async {
    final nb = await restart();
    final store = w.storeFor(w.pages);
    final before = store.attempts;
    final time = Stopwatch()..start();
    final during = <bool>{};
    store.onAttempt = () => during.add(nb.backoffScheduledForTest);
    await Future<void>.delayed(const Duration(seconds: 3));
    // Waits of 100, 200, 400, 400 ... ms: at most nine tries in three seconds.
    final tries = store.attempts - before;
    expect(tries, greaterThan(1), reason: 'still tried');
    expect(tries, lessThanOrEqualTo(2 + time.elapsedMilliseconds ~/ 400));
    // The next wait starts when a try is over, not while it runs.
    expect(during, {false});
    await until(() => nb.backoffScheduledForTest, what: 'the next wait');
    expect(w.recFiles(), hasLength(1), reason: 'the edits are kept');
  });
}

/// Holds the save backoff's waits (by their lengths) until [pass] ends them.
class _Waits {
  static const _lengths = [2, 4, 8, 16, 30];

  final List<_Wait> _held = [];
  Duration passed = Duration.zero;

  bool get waiting => _held.any((t) => t.isActive);

  void pass() {
    final t = _held.firstWhere((t) => t.isActive);
    passed += t.length;
    t.fire();
  }

  Future<void> run(Future<void> Function() body) => runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, length, f) {
        if (!_lengths.any((s) => length == Duration(seconds: s))) return parent.createTimer(zone, length, f);
        final t = _Wait(length, zone.bindCallback(f));
        _held.add(t);
        return t;
      },
    ),
  );
}

class _Wait implements Timer {
  _Wait(this.length, this._onEnd);

  final Duration length;
  final void Function() _onEnd;
  bool _active = true;

  void fire() {
    _active = false;
    _onEnd();
  }

  @override
  void cancel() => _active = false;

  @override
  bool get isActive => _active;

  @override
  int get tick => _active ? 0 : 1;
}
