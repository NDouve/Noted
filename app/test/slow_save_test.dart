// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_core/noted_core.dart';

import 'support/real_io.dart';
import 'support/test_clock.dart';
import 'support/trouble_world.dart';

/// Where a save stops.
enum Stop { read, write, publish, check }

/// A page folder in which a save stops at [at], until [returns] completes.
class _StopStore extends FailStore {
  _StopStore(super.directory);
  Stop? at;
  Completer<void> returns = Completer<void>();

  /// How long each save takes.
  Duration slow = Duration.zero;

  Future<void> pause(Stop s) async {
    if (at == s) await returns.future;
  }

  @override
  Future<ReplaceResult> saveIfUnchanged(
    NotedPage page,
    String? expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore,
    void Function(FileStamp?)? onPublishStamp,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    bool Function()? stillAllowed,
    bool Function()? stillRedundant,
    CoordinationCheck? expect,
  }) async {
    await pause(Stop.write);
    if (slow > Duration.zero) await Future<void>.delayed(slow);
    return super.saveIfUnchanged(
      page,
      expectedText,
      beforeMoveAside: beforeMoveAside,
      afterRead: afterRead,
      beforePublish: beforePublish,
      beforeRestore: beforeRestore,
      onPublishStamp: onPublishStamp,
      beforeAsideDelete: beforeAsideDelete,
      beforeFinalCheck: (path) async {
        await beforeFinalCheck?.call(path);
        await pause(Stop.check);
      },
      afterFinalRead: afterFinalRead,
      stillAllowed: stillAllowed,
      stillRedundant: stillRedundant,
      expect: expect,
    );
  }
}

// The user types while the save of the open page does not return, or is slow.
// Recovery holds the edits before long, and a killed app loses only the last ones.
void main() {
  late TroubleWorld w;
  late TestClock clock;
  late _StopStore store;
  late String id;
  late int writes;

  setUp(() async {
    w = TroubleWorld();
    await w.init();
    clock = TestClock();
    store = _StopStore(w.pages);
    w.stores[w.pages.path] = store;
    writes = 0;
  });

  tearDown(() async {
    debugAfterMoveAside = null;
    store.at = null;
    if (!store.returns.isCompleted) store.returns.complete();
    await clock.run(w.dispose);
  });

  BoxRecord word(int n) {
    const codec = FileCodec();
    final ref = AttachmentRef(name: 'word $n.', size: 1, hash: contentHash([1])).inFolder('x.txt');
    return commitBox(createBox(codec, Bounds(0, 100.0 * n, 100, 50)), codec, FileData(ref: ref));
  }

  Future<Notebook> start() async {
    final nb = w.make(saveDelay: const Duration(milliseconds: 500), leaveLimit: const Duration(seconds: 5), backoffFirst: const Duration(seconds: 2), backoffMax: const Duration(seconds: 30));
    await nb.load();
    nb.recoveryStoreForTest!.uptime = () => clock.now;
    return nb;
  }

  // The next start, with the page open. The clock goes on: an open can wait to try again.
  Future<Notebook> reopen() async {
    Notebook? next;
    unawaited(start().then((nb) async {
      await nb.open(id);
      next = nb;
    }));
    for (var i = 0; next == null || next!.inFlightForTest != null; i++) {
      if (i == 1000) fail('timed out waiting for the next start');
      await realIoPause(10);
      await clock.forward(const Duration(milliseconds: 100), () => realIoPause(10));
    }
    return next!;
  }

  // The open page, saved once. From now on its saves stop at [at].
  Future<Notebook> begin(Stop? at) async {
    final nb = await start();
    id = nb.currentId!;
    nb.current!.insertBox(word(99));
    await nb.flush();
    expect(w.pageFile(id).readAsStringSync(), contains('word 99.'), reason: 'set-up');
    nb.recoveryStoreForTest!.hook = (point) async {
      if (point == 'write') writes++;
    };
    store.at = at;
    debugAfterMoveAside = (_) => store.pause(Stop.publish);
    nb.syncHook = (point, path) => point == 'check-start' && path == w.pageFile(id).path ? store.pause(Stop.read) : Future.value();
    return nb;
  }

  bool kept(int n) => w.recFiles().any((f) => f.readAsStringSync().contains('word $n.'));
  // The file work has ended, up to where the save stops.
  Future<void> Function() ioOf(Notebook nb) => () async {
    for (var i = 0; i < 3; i++) {
      await realIoPause(8);
      await nb.recoveryStoreForTest!.transaction((tx) async {});
    }
  };

  // The user types a word each second, from now, for [d]: when recovery had each
  // word, counted from its key.
  Future<Map<int, Duration>> type(Notebook nb, Duration d, {int from = 0}) async {
    final typed = <int, Duration>{}, held = <int, Duration>{};
    final end = clock.now + d;
    const step = Duration(milliseconds: 250);
    for (var n = from, at = 0; clock.now < end; at++) {
      if (at % 4 == 0) {
        nb.current!.insertBox(word(n));
        typed[n++] = clock.now;
      }
      await clock.forward(step, ioOf(nb));
      for (final k in typed.keys) {
        if (!held.containsKey(k) && kept(k)) held[k] = clock.now - typed[k]!;
      }
    }
    return held;
  }

  // The app is killed now: the words that the next start does not have.
  Future<List<int>> lostIfKilled(Notebook nb, int typed) async {
    final files = {for (final f in w.root.listSync(recursive: true).whereType<File>()) f.path: f.readAsBytesSync()};
    w.crash(nb);
    // What still runs here ends, and what it did is undone: a killed app does nothing.
    store.at = null;
    debugAfterMoveAside = null;
    store.returns.completeError(const FileSystemException('killed'));
    await realIoUntil(() => nb.inFlightForTest == null, 'the killed app to stop');
    for (final f in w.root.listSync(recursive: true).whereType<File>()) {
      if (!files.containsKey(f.path)) f.deleteSync();
    }
    files.forEach((path, bytes) => File(path).writeAsBytesSync(bytes));
    final next = await reopen();
    final page = writePage(next.current!.page);
    expect(page, contains('word 99.'));
    for (var n = 0; n < typed; n++) {
      expect('word $n.'.allMatches(page).length, lessThanOrEqualTo(2), reason: 'never twice: name and text of one box');
    }
    return [for (var n = 0; n < typed; n++) if (!page.contains('word $n.')) n];
  }

  for (final stop in Stop.values) {
    group('a save that does not return from the ${stop.name}', () {
      test('its edits are kept after 3 seconds, and later ones as they would be saved', () => clock.run(() async {
        final nb = await begin(stop);
        final held = await type(nb, const Duration(seconds: 30));
        printTable('${stop.name}: held after ${[for (var n = 0; n < 30; n++) held[n] == null ? 'never' : held[n]!.inMilliseconds / 1000].join(' ')}; $writes writes');
        for (var n = 0; n < 30; n++) {
          expect(held[n], isNotNull, reason: 'word $n');
          expect(held[n], lessThanOrEqualTo(Duration(milliseconds: n < 3 ? 3750 : 750)), reason: 'word $n');
        }
      }));

      for (final (seconds, most) in [(1, 1), (3, 3), (5, 0), (10, 0), (30, 0)]) {
        test('killed after $seconds s', () => clock.run(() async {
          final nb = await begin(stop);
          await type(nb, Duration(seconds: seconds));
          final lost = await lostIfKilled(nb, seconds);
          printTable('${stop.name}: killed at $seconds s: lost ${lost.isEmpty ? 'nothing' : lost.map((n) => 'word $n').join(', ')}');
          expect(lost.length, lessThanOrEqualTo(most));
        }));
      }
    });
  }

  // The page holds each word once, nothing is kept and there is no copy of it.
  Future<void> expectLandedOnce(Notebook nb, int words) async {
    await realIoUntil(() => w.recFiles().isEmpty && nb.inFlightForTest == null, 'the edits to land and the entries to go');
    final page = w.pageFile(id).readAsStringSync();
    for (var n = 0; n < words; n++) {
      expect(page.split('"name":"word $n."').length - 1, 1, reason: 'word $n is there once');
    }
    expect(page, isNot(contains('conflicts')));
    expect(w.pages.listSync().where((f) => f.path.contains(id)), hasLength(1), reason: 'no copy');
  }

  for (final stop in Stop.values) {
    test('a save that returns late from the ${stop.name}: the edits land once, and nothing stays kept', () => clock.run(() async {
      final nb = await begin(stop);
      await type(nb, const Duration(seconds: 8));
      expect(w.recFiles(), isNotEmpty, reason: 'set-up');
      expect(nb.trouble.isTrouble, isFalse, reason: 'the edits are safe, and the save may still land');
      store.at = null;
      store.returns.complete();
      await clock.forward(const Duration(seconds: 1), ioOf(nb));
      await expectLandedOnce(nb, 8);
      // Later tries of recovery and the next start bring nothing back.
      await clock.forward(const Duration(minutes: 2), ioOf(nb));
      await expectLandedOnce(nb, 8);
      final before = w.pageFile(id).readAsStringSync();
      w.crash(nb);
      final next = await reopen();
      await expectLandedOnce(next, 8);
      expect(w.pageFile(id).readAsStringSync(), before);
    }));
  }

  test('a word typed long after a save stopped is kept as it would be saved, and none once the save has returned', () => clock.run(() async {
    final nb = await begin(Stop.write);
    await type(nb, const Duration(seconds: 1));
    await clock.forward(const Duration(seconds: 20), ioOf(nb));
    expect(writes, 1, reason: 'nothing new was typed');
    final held = await type(nb, const Duration(seconds: 1), from: 1);
    expect(held[1], lessThanOrEqualTo(const Duration(milliseconds: 750)));
    store.at = null;
    store.returns.complete();
    await clock.forward(const Duration(seconds: 1), ioOf(nb));
    await expectLandedOnce(nb, 2);
    writes = 0;
    await type(nb, const Duration(seconds: 5), from: 2);
    await clock.forward(const Duration(seconds: 1), ioOf(nb));
    await expectLandedOnce(nb, 7);
    expect(writes, 0);
  }));

  test('slow saves that queue up make no recovery file: a later one has landed the edits', () => clock.run(() async {
    final nb = await begin(null);
    store.slow = const Duration(milliseconds: 1200);
    for (var n = 0; n < 20; n++) {
      nb.current!.insertBox(word(n));
      for (var i = 0; i < 3; i++) {
        await clock.forward(const Duration(milliseconds: 200), ioOf(nb));
        await ioOf(nb)();
      }
    }
    await clock.forward(const Duration(seconds: 40), ioOf(nb));
    await expectLandedOnce(nb, 20);
    expect(writes, 0);
  }));

  test('a save that lands while its edits are being kept: they do not stay kept', () => clock.run(() async {
    final nb = await begin(Stop.write);
    final writing = Completer<void>(), goOn = Completer<void>();
    nb.recoveryStoreForTest!.hook = (point) async {
      if (point != 'write') return;
      if (!writing.isCompleted) writing.complete();
      await goOn.future;
    };
    nb.current!.insertBox(word(0));
    await clock.forward(const Duration(milliseconds: 3500), () => realIoPause(20));
    await writing.future.timeout(const Duration(milliseconds: 90));
    store.at = null;
    store.returns.complete();
    await realIoUntil(() => w.pageFile(id).readAsStringSync().contains('word 0.'), 'the save to land');
    await realIoPause(40);
    goOn.complete();
    await expectLandedOnce(nb, 1);
  }));

  test('the page is left while its save does not return: the edits land once', () => clock.run(() async {
    final nb = await begin(null);
    final other = await nb.createPage();
    await nb.open(id);
    store.at = Stop.write;
    await type(nb, const Duration(seconds: 5));
    var left = false;
    unawaited(nb.open(other).then((_) => left = true));
    await clock.forward(const Duration(seconds: 6), ioOf(nb));
    await realIoUntil(() => left, 'the other page to open');
    expect([for (var n = 0; n < 5; n++) kept(n)], everyElement(isTrue));
    store.at = null;
    store.returns.complete();
    await clock.forward(const Duration(minutes: 1), ioOf(nb));
    await expectLandedOnce(nb, 5);
  }));

  // How many recovery files typing makes while each save takes [each].
  Future<int> writesWith(Duration each) async {
    final nb = await begin(null);
    // Ten keys a second, a pause of a second after every two.
    store.slow = each;
    for (var n = 0; n < 60; n++) {
      nb.current!.insertBox(word(n));
      await clock.forward(const Duration(milliseconds: 101), ioOf(nb));
      await ioOf(nb)(); // the clock does not run ahead of the files
      if (n % 20 == 19) await clock.forward(const Duration(seconds: 1), ioOf(nb));
    }
    await clock.forward(const Duration(seconds: 30), ioOf(nb));
    await expectLandedOnce(nb, 60);
    return writes;
  }

  test('saves that take 2 seconds make no recovery file', () => clock.run(() async {
    expect(await writesWith(const Duration(seconds: 2)), 0);
  }));

  test('saves that take 5 seconds make one for a save, not for a key', () => clock.run(() async {
    final n = await writesWith(const Duration(seconds: 5));
    printTable('saves of 5 s, 60 keys in 9 s: $n writes');
    expect(n, inInclusiveRange(1, 4));
  }));

  test('the edits can not be kept either: the page says so, until the save lands', () => clock.run(() async {
    final nb = await begin(Stop.write);
    nb.recoveryStoreForTest!.hook = (point) async {
      if (point == 'write') throw accessDenied();
    };
    nb.current!.insertBox(word(0));
    await clock.forward(const Duration(seconds: 4), ioOf(nb));
    await realIoUntil(() => nb.trouble.kind == TroubleKind.recoveryFailing, 'the warning');
    store.at = null;
    store.returns.complete();
    await clock.forward(const Duration(seconds: 31), ioOf(nb));
    await realIoUntil(() => !nb.trouble.isTrouble, 'the warning to end');
    await expectLandedOnce(nb, 1);
  }));
}

// For the numbers in a report.
void printTable(String line) {
  // ignore: avoid_print
  if (const bool.fromEnvironment('SAVE_TABLE')) print('[table] $line');
}
