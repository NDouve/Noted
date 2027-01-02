// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_core/noted_core.dart';

import 'support/ended_app.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';
import 'support/stop_store.dart';
import 'support/test_clock.dart';
import 'support/trouble_world.dart';
import 'support/user_move.dart';

// The user types while the save of the open page does not return, or is slow.
// Recovery holds the edits before long, and a killed app loses only the last ones.
// The drive of the file at [path] does not answer until [answer]: a question that
// returns a future waits, any other would freeze the window and is noted.
base class _HungFile extends IOOverrides {
  _HungFile(this.path);
  final String path;
  final Completer<void> _back = Completer<void>();
  final List<String> froze = [];
  int asked = 0;

  void answer() => _back.complete();

  @override
  Future<FileSystemEntityType> fseGetType(String path, bool followLinks) async {
    if (samePath(path, this.path)) {
      asked++;
      await _back.future;
    }
    return super.fseGetType(path, followLinks);
  }

  @override
  FileSystemEntityType fseGetTypeSync(String path, bool followLinks) {
    if (samePath(path, this.path) && !_back.isCompleted) froze.add('${StackTrace.current}');
    return super.fseGetTypeSync(path, followLinks);
  }
}

void main() {
  late TroubleWorld w;
  late TestClock clock;
  late StopStore store;
  late String id;
  late int writes;

  setUp(() async {
    w = TroubleWorld();
    await w.init();
    clock = TestClock();
    store = StopStore(w.pages);
    w.stores[w.pages.path] = store;
    writes = 0;
  });

  tearDown(() async {
    debugAfterMoveAside = null;
    store.at = null;
    if (!store.returns.isCompleted) store.returns.complete();
    await clock.run(w.dispose);
  });

  FileData fileOf(int n) => FileData(ref: AttachmentRef(name: 'word $n.', size: 1, hash: contentHash([1])).inFolder('x.txt'));
  BoxRecord word(int n) {
    const codec = FileCodec();
    return commitBox(createBox(codec, Bounds(0, 100.0 * n, 100, 50)), codec, fileOf(n));
  }

  Future<Notebook> start() async {
    final nb = w.make(saveDelay: const Duration(milliseconds: 500), leaveLimit: const Duration(seconds: 5), backoffFirst: const Duration(seconds: 2), backoffMax: const Duration(seconds: 30));
    await nb.load();
    nb.recoveryStoreForTest!.uptime = () => clock.now;
    return nb;
  }

  // The next start, with the page open. The clock goes on, as an open can wait to try
  // again, but no faster than real time: the list of what is kept has a limit in it.
  Future<Notebook> reopen() async {
    Notebook? next;
    unawaited(start().then((nb) async {
      await nb.open(id);
      next = nb;
    }));
    final inTime = inRealTime();
    while (next == null || next!.inFlightForTest != null) {
      if (!inTime()) fail('timed out waiting for the next start');
      await realIoPause(10);
      await clock.forward(Duration(milliseconds: 10 * realIoScale), () async {});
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
    store.stopAt(nb, at);
    debugAfterMoveAside = store.pauseAtPublish;
    nb.syncHook = (point, path) => point == 'check-start' && samePath(path, w.pageFile(id).path) ? store.pause(Stop.read) : Future.value();
    return nb;
  }

  // The page file now: it is briefly absent while it is replaced.
  String pageNow() {
    try {
      return w.pageFile(id).readAsStringSync();
    } on PathNotFoundException {
      return '';
    }
  }

  bool kept(int n) => w.keptTexts().any((t) => t.contains('word $n.'));
  // The file work has ended, up to where a save stops, or waits for the clock. That
  // is seen, not timed, so a slow machine changes nothing.
  // Recovery does not hang where this is used, so the clock waits for a slow step of it too:
  // its limit of 10 s would pass at once in the time of [clock].
  Future<void> Function() ioOf(Notebook nb) => () async {
    // A poll, for longer than a step that is only slow takes.
    final inTime = inRealTime(const Duration(seconds: 8));
    for (var i = 0; inTime(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 8));
      if (!await recoveryEnds(nb.recoveryStoreForTest!)) continue;
      final unsaved = nb.unsavedDescription; // its autosave waits for the clock
      final busy = nb.inFlightForTest;
      if (i >= 2 && (busy == null || busy == unsaved)) return;
      if (i >= 2 && store.waiting > 0 && !busy!.contains('keep while saving')) return;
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

  // The app is killed now, [then] changes the files, and Noted starts again.
  Future<Notebook> killed(Notebook nb, [void Function()? then]) async {
    final files = {for (final f in w.root.listSync(recursive: true).whereType<File>()) f.path: f.readAsBytesSync()};
    w.crash(nb);
    // What still runs here ends, and what it did is undone: a killed app does nothing.
    store.at = null;
    debugAfterMoveAside = null;
    store.returns.future.ignore(); // when no save has got there
    store.returns.completeError(const FileSystemException('killed'));
    await putDiskBack(files, [w.root], nb: nb);
    then?.call();
    return reopen();
  }

  // The app is killed now: the words that the next start does not have.
  Future<List<int>> lostIfKilled(Notebook nb, int typed) async {
    final next = await killed(nb);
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

  void expectOnce(String page, int words) {
    for (var n = 0; n < words; n++) {
      expect(page.split('"name":"word $n."').length - 1, 1, reason: 'word $n is there once');
    }
    expect(page, isNot(contains('conflicts')));
  }

  // The page holds each word once, nothing is kept and there is no copy of it.
  Future<void> expectLandedOnce(Notebook nb, int words) async {
    await realIoUntil(() => w.recFiles().isEmpty && nb.inFlightForTest == null, 'the edits to land and the entries to go');
    expectOnce(w.pageFile(id).readAsStringSync(), words);
    expect(w.pages.listSync().where((f) => f.path.contains(id)), hasLength(1), reason: 'no copy');
  }

  for (final stop in Stop.values) {
    test('a save that returns late from the ${stop.name}: the edits land once, and nothing stays kept', () => clock.run(() async {
      final nb = await begin(stop);
      await type(nb, const Duration(seconds: 8));
      expect(w.recFiles(), isNotEmpty, reason: 'set-up');
      expect((nb.trouble.kind, nb.trouble.pageId, nb.trouble.reason), (TroubleKind.failing, id, "the drive isn't responding"), reason: 'the page file lacks the words');
      store.at = null;
      store.returns.complete();
      await clock.forward(const Duration(seconds: 1), ioOf(nb));
      await expectLandedOnce(nb, 8);
      expect(nb.trouble.isTrouble, isFalse);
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

  void goOn() {
    store.at = null;
    if (!store.returns.isCompleted) store.returns.complete();
  }

  // [work] has ended, one way or the other: null, or what it threw. The drive
  // answers again [returnsAfter] from now; until then [meanwhile] is asked.
  Future<Object?> ended(Notebook nb, Future<void> work, {Duration? returnsAfter, void Function()? meanwhile}) async {
    var over = false;
    Object? error;
    unawaited(work.then<void>((_) => over = true, onError: (Object e) {
      error = e;
      over = true;
    }));
    final start = clock.now;
    while (!over && clock.now < start + const Duration(minutes: 3)) {
      if (returnsAfter != null && clock.now >= start + returnsAfter) {
        goOn();
      } else {
        meanwhile?.call();
      }
      await clock.forward(const Duration(milliseconds: 500), ioOf(nb));
      await ioOf(nb)(); // the files too, when no timer was due
    }
    expect(over, isTrue, reason: 'it does not wait for the drive without an end');
    if (returnsAfter != null) goOn();
    return error;
  }

  // A save that has published the page and does not return from its check, and what
  // was typed since: a box of that save is deleted, and one that it changed is
  // changed again. The files before and after the publish.
  Future<({Notebook nb, String before, String published})> publishedAndTyped() async {
    final nb = await begin(null);
    final old = word(98);
    nb.current!.insertBox(old);
    await nb.flush();
    final before = w.pageFile(id).readAsStringSync();
    store.at = Stop.check;
    final c = nb.current!;
    final edited = c.page.nodes.firstWhere((n) => n.toRaw().text.contains('word 99.')).id;
    final added = word(0);
    c.insertBox(added);
    c.replaceBoxData({edited: fileOf(90)});
    await clock.forward(const Duration(seconds: 1), ioOf(nb));
    await realIoUntil(() => store.stopped > 0, 'the save to stop');
    final published = w.pageFile(id).readAsStringSync();
    expect(published, allOf(contains('word 0.'), contains('word 90.')), reason: 'set-up');
    c.delete(added.id);
    c.delete(old.id);
    c.replaceBoxData({edited: fileOf(91)});
    c.insertBox(word(1));
    await clock.forward(const Duration(seconds: 5), ioOf(nb));
    expect(kept(1), isTrue, reason: 'set-up');
    return (nb: nb, before: before, published: published);
  }

  // Another device's page: [text] with a box more.
  String withBox(String text, int n) {
    final page = readPage(text);
    return writePage(page.insertNode(word(n)));
  }

  void expectAsTyped(String page, {bool other = false}) {
    expect(page, allOf(contains('word 1.'), contains('word 91.')));
    expect(page, isNot(contains('word 0.')), reason: 'deleted');
    expect(page, isNot(contains('word 98.')), reason: 'deleted');
    expect(page, isNot(contains('word 90.')), reason: 'no version of what was typed over');
    expect(page, isNot(contains('conflicts')));
    expect(page.contains('word 50.'), other);
  }

  for (final (what, other, file) in <(String, bool, String Function(String before, String published))>[
    ('is there', false, (_, published) => published),
    ('did not reach the drive', false, (before, _) => before),
    ('was replaced by another device that had not seen it', true, (before, _) => withBox(before, 50)),
    ('was changed by another device', true, (_, published) => withBox(published, 50)),
  ]) {
    test('killed while a published save does not return, and the published page $what', () => clock.run(() async {
      final s = await publishedAndTyped();
      expect(writes, lessThanOrEqualTo(3));
      final next = await killed(s.nb, () {
        w.pageFile(id).writeAsStringSync(file(s.before, s.published));
      });
      // A step that took too long is tried again when the clock has moved on.
      final inTime = inRealTime();
      do {
        if (!inTime()) fail('timed out waiting for the edits to land');
        await clock.forward(const Duration(minutes: 1), ioOf(next));
      } while (next.inFlightForTest != null || next.recoveryStoreForTest!.indexEntries.any(next.isKeptEdit));
      expectAsTyped(w.pageFile(id).readAsStringSync(), other: other);
      expectAsTyped(writePage(next.current!.page), other: other);
    }));
  }

  test('killed when a published save has just returned, while what was typed since is being kept', () => clock.run(() async {
    final nb = await begin(null);
    store.at = Stop.check;
    final c = nb.current!, added = word(0);
    c.insertBox(added);
    await clock.forward(const Duration(seconds: 1), ioOf(nb));
    await realIoUntil(() => store.stopped > 0, 'the save to stop');
    expect(pageNow(), contains('word 0.'), reason: 'set-up');
    // The keep waits for its turn in recovery until the save has landed.
    final turn = Completer<void>();
    final other = nb.recoveryStoreForTest!.transaction((tx) => turn.future);
    c.delete(added.id);
    c.insertBox(word(1));
    await clock.forward(const Duration(milliseconds: 2800), () => realIoPause(20));
    expect(w.recFiles(), isEmpty, reason: 'set-up');
    final first = store.returns;
    store.returns = Completer();
    store.at = Stop.write; // the next save
    store.stopped = 0;
    first.complete();
    await realIoUntil(() => w.pages.listSync().length == 1, 'the save to end');
    await realIoPause(40);
    turn.complete();
    await other;
    await realIoUntil(() => kept(1) && store.stopped == 1, 'the keep, and the next save');
    final next = await killed(nb);
    await clock.forward(const Duration(minutes: 1), ioOf(next));
    final page = w.pageFile(id).readAsStringSync();
    expect(page, allOf(contains('word 1.'), isNot(contains('word 0.')), isNot(contains('conflicts'))));
  }));

  test('the kept edits of a published save are tried from the page: the older first', () => clock.run(() async {
    final s = await publishedAndTyped();
    final next = await killed(s.nb, () {
      w.pageFile(id).writeAsStringSync(s.before);
      store.failWith = accessDenied();
    });
    expect(next.trouble.kind, TroubleKind.preview, reason: 'set-up');
    expectAsTyped(writePage(next.current!.page));
    store.failWith = null;
    expect(await ended(next, next.retryPreview()), isNull);
    await realIoUntil(() => next.trouble.kind == TroubleKind.saved, 'the page to be editable');
    expectAsTyped(w.pageFile(id).readAsStringSync());
  }));

  test('a published save returns late, and another device replaced the page meanwhile: the edits land', () => clock.run(() async {
    final s = await publishedAndTyped();
    w.pageFile(id).writeAsStringSync(withBox(s.published, 50));
    store.at = null;
    store.returns.complete();
    await clock.forward(const Duration(minutes: 1), ioOf(s.nb));
    await realIoUntil(() => s.nb.inFlightForTest == null && !s.nb.trouble.isTrouble, 'the edits to land');
    // The save can't tell that the page it replaced is anywhere else, so that one
    // is merged in as a conflict copy, versions and all (0128).
    final page = w.pageFile(id).readAsStringSync();
    expect(page, allOf(contains('word 1.'), contains('word 91.'), contains('word 50.')));
    expect(s.nb.recoveryStoreForTest!.indexEntries.where(s.nb.isKeptEdit), isEmpty);
  }));

  test('a published save returns late: the edits typed since land', () => clock.run(() async {
    final s = await publishedAndTyped();
    store.at = null;
    store.returns.complete();
    await clock.forward(const Duration(minutes: 1), ioOf(s.nb));
    await realIoUntil(() => w.recFiles().isEmpty && s.nb.inFlightForTest == null, 'the edits to land');
    expectAsTyped(w.pageFile(id).readAsStringSync());
  }));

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
    await realIoUntil(() => pageNow().contains('word 0.'), 'the save to land');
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

  for (final stop in Stop.values) {
    test('another page is opened, and this one again, while its save does not return from the ${stop.name}', () => clock.run(() async {
      final nb = await begin(null);
      final other = await nb.createPage();
      await nb.open(id);
      store.stopAt(nb, stop);
      await type(nb, const Duration(seconds: 2));
      expect(await ended(nb, nb.open(other)), isNull);
      expect(nb.currentId, other);
      expect([kept(0), kept(1)], everyElement(isTrue));
      expect(await ended(nb, nb.open(id)), isNull);
      expect(writePage(nb.current!.page), allOf(contains('word 0.'), contains('word 1.')));
      expect(await ended(nb, nb.open(other)), isNull);
      goOn();
      await clock.forward(const Duration(minutes: 1), ioOf(nb));
      await expectLandedOnce(nb, 2);
    }));

    // A delete, a move and a look at the folders may wait for the drive: until it
    // answers the edits are kept, and after that each is done or refused, whole.
    test('the page is deleted while its save does not return from the ${stop.name}: it goes with what the user agreed to, or stays whole', () => clock.run(() async {
      final nb = await begin(null);
      await nb.createPage();
      await nb.open(id);
      final asked = <UserQuestion>[];
      nb.questioner = (q, t) async {
        asked.add(q);
        expect([for (var n = 0; n < 4; n++) kept(n)], everyElement(isTrue), reason: 'not before the yes');
        return true;
      };
      store.stopAt(nb, stop);
      await type(nb, const Duration(seconds: 4));
      DeletedPages? deleted;
      final error = await ended(nb, nb.delete(id).then((d) => deleted = d), returnsAfter: const Duration(minutes: 1));
      printTable('delete at the ${stop.name}: ${error ?? 'done'}; asked $asked, file ${w.pageFile(id).existsSync()}, kept ${w.recFiles().length}');
      // A refusal says so, and the page is on screen again.
      expect(error, anyOf(isNull, isA<NotebookException>()));
      if (error is NotebookException) {
        expect(error.message, allOf(isNot(contains(w.root.path)), isNot(contains(id)), contains("couldn't be deleted now")));
        expect(nb.currentId, id);
      }
      await clock.forward(const Duration(minutes: 1), ioOf(nb));
      await realIoUntil(() => nb.inFlightForTest == null, 'the work to end');
      if (deleted == null || w.pageFile(id).existsSync()) {
        // Refused, or the late save landed first and the page stays as it is then:
        // nothing has gone, and all of it lands.
        if (nb.currentId != id) expect(await ended(nb, nb.open(id)), isNull);
        await clock.forward(const Duration(minutes: 1), ioOf(nb));
        return expectLandedOnce(nb, 4);
      }
      expect(asked, isNotEmpty, reason: 'the edits are not saved: they go only with a yes');
      expect(w.pageFile(id).existsSync(), isFalse, reason: 'a deleted page does not come back by itself');
      expect(w.recFiles(), isEmpty);
      expect(await ended(nb, nb.undoDelete(deleted!)), isNull);
      expect(w.pageFile(id).readAsStringSync(), contains('word 99.'));
    }));

    test('the page is moved while its save does not return from the ${stop.name}: its edits are in one place', () => clock.run(() async {
      final nb = await begin(null);
      final to = Directory('${w.root.path}/binder')..createSync();
      await nb.addBinder(to.path);
      if (nb.currentId != id) await nb.open(id);
      store.stopAt(nb, stop);
      await type(nb, const Duration(seconds: 4));
      final error = await ended(
        nb,
        nb.moveToLocation(id, binderPath: to.path),
        returnsAfter: const Duration(minutes: 1),
        meanwhile: () => expect([for (var n = 0; n < 4; n++) kept(n)], everyElement(isTrue), reason: 'nothing is lost by a kill now'),
      );
      await clock.forward(const Duration(minutes: 1), ioOf(nb));
      await realIoUntil(() => nb.inFlightForTest == null, 'the work to end');
      await clock.forward(const Duration(minutes: 1), ioOf(nb));
      final there = [for (final d in [w.pages, to]) if (w.pageFile(id, d).existsSync()) d];
      printTable('move at the ${stop.name}: ${error ?? 'done'}; the page is in ${there.map((d) => d.path.split(RegExp(r'[\\/]')).last)}');
      expect(there, hasLength(1), reason: 'one page');
      await realIoUntil(() => w.recFiles().isEmpty && nb.inFlightForTest == null, 'the edits to land');
      expectOnce(w.pageFile(id, there.single).readAsStringSync(), 4);
    }));

    test('the folder goes away while a save does not return from the ${stop.name}: the edits stay kept, and land when it is back', () => clock.run(() async {
      final nb = await begin(stop);
      await type(nb, const Duration(seconds: 4));
      await userMove(w.pages, '${w.pages.path}-away');
      bool all() => [for (var n = 0; n < 4; n++) kept(n)].every((k) => k);
      expect(await ended(nb, nb.checkFolders(), returnsAfter: const Duration(minutes: 1), meanwhile: () => expect(all(), isTrue)), isNull);
      await clock.forward(const Duration(minutes: 1), ioOf(nb));
      expect(all(), isTrue);
      expect(w.pages.existsSync(), isFalse, reason: 'the late save does not make the folder again');
      await userMove(Directory('${w.pages.path}-away'), w.pages.path);
      expect(await ended(nb, nb.checkFolders()), isNull);
      await clock.forward(const Duration(minutes: 2), ioOf(nb));
      await realIoUntil(() => nb.inFlightForTest == null && !nb.recoveryStoreForTest!.indexEntries.any(nb.isKeptEdit), 'the edits to land');
      expectOnce(w.pageFile(id).readAsStringSync(), 4); // a copy of the page before can lie beside it
    }));
  }

  test('a page that is being deleted takes no typing, and does again when the delete is refused', () => clock.run(() async {
    final nb = await begin(null);
    await nb.createPage();
    await nb.open(id);
    final deleting = nb.delete(id); // looks at files before it closes the page
    nb.current!.insertBox(word(1));
    expect(writePage(nb.current!.page), isNot(contains('word 1.')));
    expect(nb.readOnlyReason, 'Noted is deleting this page.');
    expect(await ended(nb, deleting), isNull);
    expect(w.pageFile(id).existsSync(), isFalse);

    // Refused: the page is on screen, and takes typing again.
    id = nb.currentId!;
    nb.current!.insertBox(word(2));
    await ended(nb, nb.flush());
    nb.syncHook = (point, path) async {
      if (point == 'delete-before-unlink') throw accessDenied(path);
    };
    expect(await ended(nb, nb.delete(id)), isA<NotebookException>());
    nb.syncHook = null;
    expect(nb.currentId, id);
    expect(nb.current!.readOnly, isFalse);

    // Given up: the last edits are safe nowhere, and the user stays.
    nb.questioner = (q, t) async => q != UserQuestion.leaveAndLose;
    store.failWith = accessDenied();
    nb.recoveryStoreForTest!.hook = (point) async {
      if (point == 'write') throw accessDenied();
    };
    nb.current!.insertBox(word(3));
    expect(await ended(nb, nb.delete(id)), isA<LeaveCancelled>());
    expect(nb.currentId, id);
    expect(nb.current!.readOnly, isFalse);
  }));

  test('a save that returns after its page was deleted: the page does not come back', () => clock.run(() async {
    final nb = await begin(null);
    await nb.createPage();
    await nb.open(id);
    nb.questioner = (q, t) async => q != UserQuestion.leaveAndLose;
    store.at = Stop.read;
    nb.recoveryStoreForTest!.hook = (point) async {
      if (point == 'write') throw accessDenied();
    };
    await type(nb, const Duration(seconds: 4));
    final deleting = nb.delete(id);
    unawaited(deleting.then<void>((_) {}, onError: (Object _) {}));
    await realIoUntil(() => !w.pageFile(id).existsSync(), 'the page to go');
    nb.recoveryStoreForTest!.hook = null; // it could keep the edits now
    goOn();
    expect(await ended(nb, deleting), isNull);
    await clock.forward(const Duration(minutes: 1), ioOf(nb));
    await realIoUntil(() => nb.inFlightForTest == null, 'the work to end');
    expect(w.recFiles(), isEmpty);
    w.crash(nb);
    final next = await start();
    await clock.forward(const Duration(minutes: 1), ioOf(next));
    expect(w.pageFile(id).existsSync(), isFalse);
    expect(next.pageTitleOf(id), isNull);
  }));

  test('a save that can not confirm what it put in place: an undo made meanwhile stays', () => clock.run(() async {
    final nb = await begin(Stop.check);
    store.unconfirmed = true;
    nb.current!.insertBox(word(0));
    await clock.forward(const Duration(seconds: 6), ioOf(nb));
    expect(pageNow(), contains('word 0.'), reason: 'set-up');
    nb.current!.undo();
    await clock.forward(const Duration(seconds: 1), ioOf(nb));
    goOn();
    await clock.forward(const Duration(minutes: 1), ioOf(nb));
    await realIoUntil(() => w.recFiles().isEmpty && nb.inFlightForTest == null, 'the entries to go');
    expect(store.unconfirmed, isFalse, reason: 'set-up');
    expect(pageNow(), allOf(contains('word 99.'), isNot(contains('word 0.')), isNot(contains('conflicts'))));
    expect(writePage(nb.current!.page), isNot(contains('word 0.')));
  }));

  test('a page left while its save hangs is saved as it was left, once that returns', () => clock.run(() async {
    final nb = await begin(null);
    final other = await nb.createPage();
    await nb.open(id);
    store.at = Stop.write;
    nb.current!.insertBox(word(0));
    await clock.forward(const Duration(seconds: 2), ioOf(nb));
    nb.current!.insertBox(word(1));
    expect(await ended(nb, nb.open(other)), isNull);
    goOn();
    // By the saves themselves: nothing that waits for the clock tries it again.
    await realIoUntil(() => pageNow().contains('word 1.'), 'what was last on screen');
    await clock.forward(const Duration(minutes: 1), ioOf(nb));
    await expectLandedOnce(nb, 2);
  }));

  // Two entries are kept once a save may have put the page in place: that page, and
  // what was typed or undone since, over it. The older one can not be deleted.
  test('of the two entries of a hung save, the newer does not go before the older', () => clock.run(() async {
    final nb = await begin(Stop.write);
    nb.current!.insertBox(word(0));
    await clock.forward(const Duration(seconds: 6), ioOf(nb));
    nb.current!.undo();
    await clock.forward(const Duration(seconds: 2), ioOf(nb));
    final entries = [...nb.recoveryStoreForTest!.indexEntries]..sort((a, b) => a.time.compareTo(b.time));
    expect([for (final e in entries) e.pageText.contains('word 0.')], [true, false], reason: 'set-up');
    final older = entries.first.file.path, newer = entries.last.file.path;
    var refusals = 0, alone = false;
    w.onMake = (n) => n.recoveryStoreForTest!.hook = (point) async {
      if (File(older).existsSync() && !File(newer).existsSync()) alone = true;
      if (point != 'delete' && point != 'mark-landed' || refusals >= 6) return;
      refusals++;
      throw accessDenied();
    };
    final next = await killed(nb);
    await clock.forward(const Duration(minutes: 2), ioOf(next));
    w.onMake = null;
    expect(refusals, 6, reason: 'set-up');
    expect(alone, isFalse, reason: 'a start now would bring back what was undone');
    w.crash(next);
    final last = await reopen();
    await clock.forward(const Duration(minutes: 2), ioOf(last));
    await realIoUntil(() => w.recFiles().isEmpty && last.inFlightForTest == null, 'the entries to go');
    expect(w.pageFile(id).readAsStringSync(), isNot(contains('word 0.')));
  }));

  // Its replace is the same as the page's: on a slow disk it still marks the entries of
  // the save before when the next one stops.
  test('recovery marks an entry while a save stands still with the old file aside', () => clock.run(() async {
    final nb = await begin(Stop.publish);
    nb.current!.insertBox(word(0));
    await clock.forward(const Duration(seconds: 6), ioOf(nb));
    expect(store.waiting, 1, reason: 'set-up');
    final rec = nb.recoveryStoreForTest!;
    LandedMarkOutcome? marked;
    unawaited(rec.writeLandedMark(rec.indexEntries.single, const RecoveryLanded.settle(out: 'page')).then((o) => marked = o));
    await realIoUntil(() => marked != null, 'the mark');
    expect(marked, LandedMarkOutcome.published);
    expect((store.waiting, rec.hasAbandonedJob), (1, false));
  }));

  test('thirty pages whose saves do not return at once: the edits of each are kept, and land', () => clock.run(() async {
    final nb = await begin(null);
    final pages = [id, for (var n = 1; n < 30; n++) await nb.createPage()];
    await nb.flush();
    store.at = Stop.write;
    writes = 0;
    for (var n = 0; n < pages.length; n++) {
      if (nb.currentId != pages[n]) expect(await ended(nb, nb.open(pages[n])), isNull);
      nb.current!.insertBox(word(n));
      await clock.forward(const Duration(seconds: 1), ioOf(nb));
    }
    await clock.forward(const Duration(seconds: 4), ioOf(nb));
    printTable('30 pages: $writes writes, ${w.recFiles().length} entries, ${clock.now.inSeconds} s');
    expect([for (var n = 0; n < 30; n++) kept(n)], everyElement(isTrue));
    expect(writes, 30, reason: 'one for each page');
    goOn();
    await clock.forward(const Duration(minutes: 3), ioOf(nb));
    await realIoUntil(() => w.recFiles().isEmpty && nb.inFlightForTest == null, 'the edits to land');
    for (var n = 0; n < 30; n++) {
      expect(w.pageFile(pages[n]).readAsStringSync().split('"name":"word $n."').length - 1, 1, reason: 'page $n');
    }
  }), timeout: const Timeout(Duration(minutes: 5)));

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

  // In real time: the page folder is healthy but slow, and recovery never answers.
  test('recovery that never answers holds up no save, page switch or quit', () async {
    final nb = w.make(saveDelay: const Duration(milliseconds: 200), leaveLimit: const Duration(seconds: 5), backoffFirst: const Duration(seconds: 1), backoffMax: const Duration(seconds: 2));
    await nb.load();
    final other = nb.currentId!;
    id = await nb.createPage();
    await nb.flush();
    final answers = Completer<void>(), asked = <UserQuestion>[];
    nb.questioner = (q, t) async {
      asked.add(q);
      return false;
    };
    nb.recoveryStoreForTest!.hook = (point) => answers.future;
    store.slow = const Duration(milliseconds: 3400);
    final since = Stopwatch()..start();
    final typed = <int, int>{}, there = <int, int>{};
    for (var n = 0; there.length < 7 && since.elapsed < const Duration(seconds: 60);) {
      if (n < 7 && since.elapsedMilliseconds >= n * 1000) {
        nb.current!.insertBox(word(n));
        typed[n++] = since.elapsedMilliseconds;
      }
      await realIoPause(20);
      final page = pageNow();
      for (final k in typed.keys) {
        if (!there.containsKey(k) && page.contains('word $k.')) there[k] = since.elapsedMilliseconds - typed[k]!;
      }
    }
    printTable('recovery never answers, saves of 3.4 s: in the file after ${there.values.map((t) => t / 1000).join(' ')}');
    expect(there, hasLength(7));
    // Two saves, the delay and the short wait for recovery at most.
    for (final MapEntry(:key, :value) in there.entries) {
      expect(value, lessThan(9000 * realIoScale), reason: 'word $key');
    }
    expect(nb.trouble.isTrouble, isFalse, reason: 'all of it is saved');

    await realIoUntil(() => nb.unsavedDescription == null, 'the last save to return', limit: const Duration(seconds: 40));
    nb.current!.insertBox(word(7));
    final leave = Stopwatch()..start();
    await nb.open(other);
    expect(leave.elapsed, lessThan(const Duration(seconds: 8) * realIoScale));
    expect(pageNow(), contains('word 7.'));
    await nb.open(id);
    nb.current!.insertBox(word(8));
    leave.reset();
    expect(await nb.prepareToExit(), isTrue);
    printTable('quit after ${leave.elapsedMilliseconds} ms');
    expect(leave.elapsed, lessThan(const Duration(seconds: 16) * realIoScale));
    expect(pageNow(), contains('word 8.'));

    expect(asked, isEmpty, reason: 'all of it was saved in time');

    // It answers: what it held is not merged over the page, now or after a start.
    store.slow = Duration.zero;
    answers.complete();
    final before = pageNow();
    await realIoUntil(() => w.recFiles().isEmpty && nb.inFlightForTest == null, 'the entries to go', limit: const Duration(seconds: 30));
    expect(pageNow(), before);
    w.crash(nb);
    final next = w.make();
    await next.load();
    await next.open(id);
    await realIoUntil(() => next.inFlightForTest == null, 'the next start');
    expect(pageNow(), before);
    expectOnce(before, 9);
  }, timeout: const Timeout(Duration(minutes: 3)));

  for (final stop in Stop.values) {
    for (final minutes in [2, 30]) {
      test('recovery refuses for $minutes minutes while a save does not return from the ${stop.name}: the edits are kept once it answers', () => clock.run(() async {
        final nb = await begin(stop);
        // Once a save may have put the page in place, its edits have an entry of their own.
        final entries = const {Stop.queue, Stop.read, Stop.folder}.contains(stop) ? 1 : 2;
        var refuses = true, tries = 0;
        nb.recoveryStoreForTest!.hook = (point) async {
          if (point != 'write') return;
          tries++;
          if (refuses) throw accessDenied();
          writes++;
        };
        await type(nb, const Duration(seconds: 3));
        await clock.forward(Duration(minutes: minutes), ioOf(nb));
        printTable('${stop.name}: recovery refuses for $minutes min: $tries tries');
        expect(nb.trouble.kind, TroubleKind.recoveryFailing, reason: 'the page says that nothing is kept');
        expect(tries, inInclusiveRange((minutes * 2 - 1) * entries, (minutes * 2 + 10) * entries), reason: 'one for each wait, up to 30 s');
        refuses = false;
        await clock.forward(const Duration(seconds: 36), ioOf(nb));
        expect([for (var n = 0; n < 3; n++) kept(n)], everyElement(isTrue));
        expect(nb.trouble.kind, TroubleKind.failing, reason: 'the edits are safe again, but not in the page file');
        await clock.forward(const Duration(minutes: 5), ioOf(nb));
        expect(writes, entries, reason: 'the same edits are written once');
        final held = await type(nb, const Duration(seconds: 2), from: 3);
        expect(held.keys, containsAll([3, 4]));
        store.at = null;
        store.returns.complete();
        await clock.forward(const Duration(seconds: 31), ioOf(nb));
        await expectLandedOnce(nb, 5);
        expect(nb.trouble.isTrouble, isFalse);
      }));
    }
  }

  for (final stop in Stop.values) {
    test('quit while a save does not return from the ${stop.name}: Noted closes, and the next start has the edits', () => clock.run(() async {
      final nb = await begin(stop);
      await type(nb, const Duration(seconds: 2));
      bool? exits;
      final from = clock.now;
      expect(await ended(nb, nb.prepareToExit().then((e) => exits = e)), isNull);
      expect(exits, isTrue);
      expect(clock.now - from, lessThan(const Duration(seconds: 20)));
      expect([kept(0), kept(1)], everyElement(isTrue));
      final next = await killed(nb);
      expect(writePage(next.current!.page), allOf(contains('word 0.'), contains('word 1.')));
    }));
  }

  test('one save lands late, and the next does not return either: the page still says that it is not saved', () => clock.run(() async {
    final nb = await begin(Stop.write);
    nb.current!.insertBox(word(0));
    await clock.forward(const Duration(seconds: 1), ioOf(nb));
    nb.current!.insertBox(word(1));
    await clock.forward(const Duration(seconds: 5), ioOf(nb));
    expect(nb.trouble.kind, TroubleKind.failing, reason: 'set-up');
    final first = store.returns;
    store
      ..returns = Completer<void>()
      ..at = Stop.read;
    first.complete();
    await realIoUntil(() => pageNow().contains('word 0.') && store.waiting > 0, 'the first save to land and the next to stop');
    await clock.forward(const Duration(milliseconds: 1500), ioOf(nb));
    expect(pageNow(), isNot(contains('word 1.')), reason: 'set-up');
    expect(kept(1), isTrue);
    expect(nb.trouble.kind, TroubleKind.failing);
    goOn();
    await clock.forward(const Duration(minutes: 1), ioOf(nb));
    await expectLandedOnce(nb, 2);
    expect(nb.trouble.isTrouble, isFalse);
  }));

  // A save that hangs, and then gives no answer or lands late, with what the user
  // did meanwhile.
  String titled(String text, String title, {int? box}) {
    final page = readPage(text);
    final p = page.withMeta(page.meta.withTitle(title));
    return writePage(box == null ? p : p.insertNode(word(box)));
  }

  Future<String> titleAndWord(Notebook nb) async {
    final before = pageNow();
    nb.current!.updateMeta(nb.current!.page.meta.withTitle('Mine'));
    nb.current!.insertBox(word(0));
    await clock.forward(const Duration(seconds: 1), ioOf(nb));
    await realIoUntil(() => store.waiting > 0, 'the save to stop');
    return before;
  }

  Future<void> expectBoth(Notebook nb, String title) async {
    await clock.forward(const Duration(minutes: 2), ioOf(nb));
    await realIoUntil(() => nb.inFlightForTest == null && !nb.recoveryStoreForTest!.indexEntries.any(nb.isKeptEdit), 'the edits to land');
    final page = pageNow();
    expect(readPage(page).meta.title, title);
    for (final n in [0, 50]) {
      expect(page.split('"name":"word $n."').length - 1, n == 50 && title == 'Mine' ? 0 : 1, reason: 'word $n');
    }
    expect(page, isNot(contains('conflicts')));
  }

  for (final leaves in ['stays', 'leaves', 'leaves after the answer']) {
    for (final theirs in [true, false]) {
      test('a save hangs and gives no answer, the file holds ${theirs ? 'a newer version' : 'what it sent'}, and the user $leaves: ${theirs ? "the newer title stays, with both texts" : 'nothing is merged twice'}', () => clock.run(() async {
        final nb = await begin(null);
        final other = await nb.createPage();
        await nb.open(id);
        store.at = Stop.check;
        final before = await titleAndWord(nb);
        if (theirs) {
          w.pageFile(id).writeAsStringSync(titled(before, 'Theirs', box: 50));
        } else {
          store.unconfirmed = true;
        }
        if (leaves == 'leaves') expect(await ended(nb, nb.open(other)), isNull);
        if (leaves == 'leaves after the answer') {
          // The answer comes, and the look at the file after it hangs.
          final first = store.returns;
          store
            ..returns = Completer<void>()
            ..at = Stop.read;
          first.complete();
          await realIoUntil(() => store.stopped > 1, 'the look at the file');
          expect(await ended(nb, nb.open(other)), isNull);
          expect(kept(0), isTrue);
        }
        goOn();
        await expectBoth(nb, theirs ? 'Theirs' : 'Mine');
        if (nb.currentId != id) await nb.open(id);
        expect(nb.current!.page.meta.title, theirs ? 'Theirs' : 'Mine');
      }));
    }
  }

  for (final deletes in [true, false]) {
    test('a save hangs and gives no answer, and the ${deletes ? 'delete' : 'change'} of a box in it is undone meanwhile: it stays undone', () => clock.run(() async {
      final nb = await begin(Stop.check);
      store.unconfirmed = true;
      final c = nb.current!;
      final box = c.page.nodes.firstWhere((n) => n.toRaw().text.contains('word 99.')).id;
      deletes ? c.delete(box) : c.replaceBoxData({box: fileOf(98)});
      await clock.forward(const Duration(seconds: 2), ioOf(nb));
      expect(pageNow(), isNot(contains('word 99.')), reason: 'set-up');
      c.undo();
      expect(writePage(c.page), contains('word 99.'), reason: 'set-up');
      goOn();
      await clock.forward(const Duration(minutes: 1), ioOf(nb));
      await realIoUntil(() => w.recFiles().isEmpty && nb.inFlightForTest == null, 'the entries to go');
      expect(store.unconfirmed, isFalse, reason: 'set-up');
      expect(pageNow(), allOf(contains('word 99.'), isNot(contains('word 98.')), isNot(contains('conflicts'))));
    }));
  }

  for (final stop in [Stop.write, Stop.publish, Stop.check]) {
    for (final answers in [true, false]) {
      final how = answers ? 'lands late' : 'gives no answer';
      for (final leaves in [false, true]) {
        test('a save that hangs at the ${stop.name} and $how, after an undo${leaves ? ' and a page switch' : ''}: the word stays undone', () => clock.run(() async {
          final nb = await begin(null);
          final other = await nb.createPage();
          await nb.open(id);
          store.at = stop;
          store.unconfirmed = !answers;
          nb.current!.insertBox(word(0));
          await clock.forward(const Duration(seconds: 2), ioOf(nb));
          nb.current!.undo();
          if (leaves) expect(await ended(nb, nb.open(other)), isNull);
          goOn();
          await clock.forward(const Duration(minutes: 2), ioOf(nb));
          await realIoUntil(() => w.recFiles().isEmpty && nb.inFlightForTest == null, 'the entries to go');
          expect(pageNow(), allOf(contains('word 99.'), isNot(contains('word 0.')), isNot(contains('conflicts'))));
        }));
      }

      test('a save that hangs at the ${stop.name} and $how, after its page was deleted: the page does not come back', () => clock.run(() async {
        final nb = await begin(null);
        await nb.createPage();
        await nb.open(id);
        nb.questioner = (q, t) async => q != UserQuestion.leaveAndLose;
        store.at = stop;
        store.unconfirmed = !answers;
        nb.current!.insertBox(word(0));
        await clock.forward(const Duration(seconds: 4), ioOf(nb));
        DeletedPages? deleted;
        final deleting = nb.delete(id).then((d) => deleted = d);
        final error = await ended(nb, deleting, returnsAfter: const Duration(seconds: 30));
        await clock.forward(const Duration(minutes: 2), ioOf(nb));
        await realIoUntil(() => nb.inFlightForTest == null, 'the work to end');
        printTable('delete, ${stop.name}, $how: ${error ?? 'done'}, file ${w.pageFile(id).existsSync()}');
        expect(w.recFiles(), isEmpty);
        if (w.pageFile(id).existsSync()) {
          // Refused, or the late save landed before the delete got to the page.
          expect(error ?? deleted?.keptNote, isNotNull, reason: 'the user is told');
          expect(pageNow().split('"name":"word 0."').length - 1, 1, reason: 'the page is whole');
        } else {
          expect(deleted, isNotNull);
          expect(nb.pageTitleOf(id), isNull);
        }
      }));
    }
  }

  // The clock goes on, in steps, until [done], for 20 seconds at most.
  Future<void> timeUntil(bool Function() done) async {
    for (final end = clock.now + const Duration(seconds: 20); !done() && clock.now < end;) {
      await clock.forward(const Duration(milliseconds: 250), () => realIoPause(20));
    }
  }

  test('a drive that does not answer is not asked in a way that freezes the window, by a save or by an open', () => clock.run(() async {
    final nb = await begin(null);
    final drive = _HungFile(w.pageFile(id).path);
    IOOverrides.global = drive;
    addTearDown(() => IOOverrides.global = null);
    nb.current!.insertBox(word(0));
    await timeUntil(() => nb.trouble.isTrouble || drive.froze.isNotEmpty);
    expect(drive.froze, isEmpty);
    expect(drive.asked, greaterThan(0), reason: 'set-up: the save has got there');
    await realIoUntil(() => nb.trouble.kept == true, 'the bar to say that the edits are kept');
    expect(nb.trouble.kind, TroubleKind.failing);
    drive.answer();
    await clock.forward(const Duration(minutes: 1), ioOf(nb));
    await expectLandedOnce(nb, 1);

    await nb.open(await nb.createPage());
    final again = _HungFile(w.pageFile(id).path);
    IOOverrides.global = again;
    final opening = nb.open(id);
    await realIoUntil(() => again.asked > 0 || again.froze.isNotEmpty, 'the open to get there');
    await timeUntil(() => nb.slowOpening != null || again.froze.isNotEmpty);
    expect(again.froze, isEmpty);
    expect(nb.slowOpening, isNotNull);
    again.answer();
    expect(await ended(nb, opening), isNull);
    expect(nb.currentId, id);
  }));

  // Recovery's folder hangs too, from its next write until the completer ends.
  Completer<void> recoveryHangs(Notebook nb) {
    final back = Completer<void>();
    nb.recoveryStoreForTest!.hook = (point) async {
      if (point == 'write') await back.future;
    };
    return back;
  }

  test('neither the page folder nor recovery answers: after 3 seconds the bar says that the edits are in this window only, and that they are kept once they are', () => clock.run(() async {
    final nb = await begin(Stop.write);
    final back = recoveryHangs(nb);
    nb.current!.insertBox(word(0));
    final typed = clock.now;
    await timeUntil(() => nb.trouble.isTrouble);
    expect(clock.now - typed, lessThanOrEqualTo(const Duration(seconds: 4)));
    expect((nb.trouble.kind, nb.trouble.kept), (TroubleKind.failing, false));
    expect(kept(0), isFalse, reason: 'set-up: it is nowhere');
    back.complete();
    await realIoUntil(() => nb.trouble.kept == true, 'the bar to say that they are kept');
    expect(kept(0), isTrue);
    goOn();
    await clock.forward(const Duration(minutes: 1), ioOf(nb));
    await expectLandedOnce(nb, 1);
    expect(nb.trouble.isTrouble, isFalse);
  }));

  test('recovery stops answering after the first edits were kept: the bar no longer says that all are', () => clock.run(() async {
    final nb = await begin(Stop.write);
    await type(nb, const Duration(seconds: 5));
    expect((nb.trouble.kind, nb.trouble.kept), (TroubleKind.failing, true), reason: 'set-up');
    final back = recoveryHangs(nb);
    nb.current!.insertBox(word(5));
    final typed = clock.now;
    await timeUntil(() => nb.trouble.kept == false);
    expect(clock.now - typed, lessThanOrEqualTo(const Duration(milliseconds: 2500)));
    expect(kept(5), isFalse, reason: 'set-up');
    expect((nb.trouble.kind, nb.trouble.kept), (TroubleKind.failing, false));
    back.complete();
    await realIoUntil(() => nb.trouble.kept == true, 'the bar to say that they are kept');
    expect(kept(5), isTrue);
    goOn();
    await clock.forward(const Duration(minutes: 1), ioOf(nb));
    await expectLandedOnce(nb, 6);
  }));

  test('the page lands while recovery still does not answer: the bar goes', () => clock.run(() async {
    final nb = await begin(Stop.write);
    final back = recoveryHangs(nb);
    nb.current!.insertBox(word(0));
    await timeUntil(() => nb.trouble.kept == false);
    expect(nb.trouble.kept, isFalse, reason: 'set-up');
    goOn();
    await realIoUntil(() => pageNow().contains('word 0.') && !nb.trouble.isTrouble, 'the page to land and the bar to go');
    back.complete();
    await clock.forward(const Duration(minutes: 1), ioOf(nb));
    await expectLandedOnce(nb, 1);
    expect(nb.trouble.isTrouble, isFalse);
  }));

  test('a page whose folder does not answer: after 3 seconds Noted says that it is loading, with no page to type into, until it opens', () => clock.run(() async {
    final nb = await begin(null);
    final other = await nb.createPage();
    await nb.open(other);
    final back = Completer<void>();
    nb.syncHook = (point, path) => point == 'open-read' ? back.future : Future.value();
    final opening = nb.open(id);
    await realIoUntil(() => nb.current == null, 'the other page to close');
    expect(nb.slowOpening, isNull);
    var told = 0;
    nb.addListener(() => told++);
    final asked = clock.now;
    await timeUntil(() => nb.slowOpening != null);
    expect(nb.slowOpening, isNotNull);
    expect(clock.now - asked, lessThanOrEqualTo(const Duration(seconds: 4)));
    expect(told, greaterThan(0));
    expect(nb.current, isNull);
    back.complete();
    expect(await ended(nb, opening), isNull);
    expect(nb.slowOpening, isNull);
    expect((nb.currentId, nb.current!.readOnly), (id, false));
    expect(writePage(nb.current!.page), contains('word 99.'));
  }));

  final refusal = isA<NotebookException>().having((e) => e.message, 'message', 'Noted is still trying to save this page, so nothing was discarded. Try again later.');

  for (final stop in Stop.values) {
    test('Discard changes while a save does not return from the ${stop.name}: refused at once, and nothing is discarded; once the save has failed it discards', () => clock.run(() async {
      final nb = await begin(stop);
      await type(nb, const Duration(seconds: 5));
      expect(nb.trouble.kind, TroubleKind.failing, reason: 'set-up');
      final page = nb.current, at = clock.now;
      Object? said;
      unawaited(nb.discardChanges().then((_) => said = 'discarded', onError: (Object e) => said = e));
      await realIoUntil(() => said != null, 'an answer without the drive');
      expect(said, refusal);
      expect(clock.now, at, reason: 'at once');
      expect((nb.current, nb.current!.readOnly), (page, false));
      expect(writePage(nb.current!.page), contains('word 4.'));
      nb.current!.insertBox(word(5));
      await clock.forward(const Duration(seconds: 1), ioOf(nb));
      expect([for (var n = 0; n < 6; n++) kept(n)], everyElement(isTrue));

      // The drive answers, but takes no save.
      store.failWith = accessDenied();
      store.at = null;
      debugAfterMoveAside = null;
      nb.questioner = (q, t) async => q == UserQuestion.discardUnsure;
      store.returns.completeError(const FileSystemException('gone'));
      await clock.forward(const Duration(seconds: 1), ioOf(nb));
      await realIoUntil(() => nb.unsavedDescription == null, 'the saves to end');
      final inFile = pageNow();
      expect(nb.trouble.kind, TroubleKind.failing, reason: 'set-up');
      expect(await ended(nb, nb.discardChanges()), isNull);
      expect(writePage(nb.current!.page), inFile, reason: 'as the file is');
      expect(inFile, isNot(contains('word 5.')));
      expect(w.recFiles(), isEmpty);
      expect((nb.current!.readOnly, nb.trouble.isTrouble), (false, false));
    }));
  }

  for (final entries in [1, 2]) {
    test('Discard changes, and recovery stops answering at ${entries == 1 ? 'the kept edits' : 'the newer of two entries'}: what is in the window only is said to be, until it is kept', () => clock.run(() async {
      final nb = await begin(entries == 1 ? null : Stop.write);
      store.failWith = accessDenied();
      nb.current!.insertBox(word(0));
      await clock.forward(const Duration(seconds: 6), ioOf(nb));
      if (entries == 2) {
        nb.current!.insertBox(word(1));
        await clock.forward(const Duration(seconds: 2), ioOf(nb));
        goOn();
        await clock.forward(const Duration(seconds: 1), ioOf(nb));
        nb.questioner = (q, t) async => true;
      } else {
        nb.current!.insertBox(word(1)); // not kept yet
      }
      expect(w.recFiles(), hasLength(entries), reason: 'set-up');
      expect((nb.trouble.kind, nb.trouble.kept), (TroubleKind.failing, true), reason: 'set-up');
      final gate = Completer<void>();
      var deletes = 0;
      nb.recoveryStoreForTest!.hook = (point) => point == 'delete' && ++deletes == entries ? gate.future : Future.value();
      Object? said;
      unawaited(nb.discardChanges().then((_) => said = 'discarded', onError: (Object e) => said = e));
      for (var i = 0; said == null; i++) {
        if (i == 200) fail('timed out waiting for Discard');
        // no-fixed-wait: a step of the poll until [said] is set
        await clock.forward(const Duration(milliseconds: 200), () => realIoPause(10));
        // no-fixed-wait: a step of the poll until [said] is set
        await realIoPause(10);
      }
      expect(said, isA<NotebookException>().having((e) => e.message, 'message', allOf(contains("isn't responding"), endsWith(latestOnlyHere))));
      expect((nb.trouble.kind, nb.trouble.kept), (TroubleKind.failing, false));
      expect(writePage(nb.current!.page), allOf(contains('word 0.'), contains('word 1.')));
      gate.complete();
      nb.recoveryStoreForTest!.hook = null;
      // At each timer the file work ends first: a try that fails after the clock has gone by
      // leaves the next one to a clock that nobody moves.
      await ioOf(nb)();
      await clock.forward(const Duration(seconds: 40), ioOf(nb));
      await realIoUntil(() => nb.trouble.kept == true, 'the edits to be kept');
      expect((kept(0), kept(1)), (true, true));
    }));
  }

  test('Discard changes while a save that just began does not return: refused after 3 seconds, and the edits land', () => clock.run(() async {
    final nb = await begin(null);
    store.failWith = accessDenied();
    nb.current!.insertBox(word(0));
    await clock.forward(const Duration(seconds: 1), ioOf(nb));
    expect(nb.trouble.kind, TroubleKind.failing, reason: 'set-up');
    store
      ..failWith = null
      ..at = Stop.write;
    unawaited(nb.retrySave());
    await realIoUntil(() => store.waiting > 0, 'the save to stop');
    final discarding = nb.discardChanges();
    Object? said;
    unawaited(discarding.then((_) => said = 'discarded', onError: (Object e) => said = e));
    await clock.forward(const Duration(milliseconds: 3200), ioOf(nb));
    await realIoUntil(() => said != null, 'an answer without the drive');
    expect(said, refusal);
    expect(nb.current!.readOnly, isFalse);
    expect(writePage(nb.current!.page), contains('word 0.'));
    expect(kept(0), isTrue);
    goOn();
    await clock.forward(const Duration(minutes: 1), ioOf(nb));
    await expectLandedOnce(nb, 1);
  }));

  // What Discard says when a save that ran while it waited gave no answer: [then] is
  // done to the file meanwhile.
  for (final (what, then, says) in [
    ('its text is in the file', null, 'finished before Discard'),
    ('another version came over it', (String t) => t.replaceFirst('"title":"', '"title":"Other '), 'gave no answer'),
  ]) {
    test('Discard changes, and the save it waited for gives no answer; $what: said, and nothing is written', () => clock.run(() async {
      final nb = await begin(null);
      store.failWith = accessDenied();
      nb.current!.insertBox(word(0));
      await clock.forward(const Duration(seconds: 1), ioOf(nb));
      expect(nb.trouble.kind, TroubleKind.failing, reason: 'set-up');
      final said = <String>[];
      nb.attachmentNotices.listen(said.add);
      store
        ..failWith = null
        ..unconfirmed = true
        ..at = Stop.check;
      unawaited(nb.retrySave());
      await realIoUntil(() => store.waiting > 0, 'the save to stop');
      final discarding = nb.discardChanges();
      if (then != null) w.pageFile(id).writeAsStringSync(then(pageNow()));
      final file = pageNow();
      expect(file, contains('word 0.'), reason: 'set-up');
      goOn();
      expect(await ended(nb, discarding), isNull);
      expect(said, [contains(says)]);
      expect(pageNow(), file);
      expect(writePage(nb.current!.page), contains('word 0.'), reason: 'the user sees it, and can delete it');
      expect(nb.trouble.isTrouble, isFalse);
    }));
  }

  for (final slow in [true, false]) {
    test('a page whose folder does not answer is opening${slow ? ', and Noted says so' : ''}: another opens at once, and the late answer is dropped', () => clock.run(() async {
      final nb = await begin(null);
      final other = await nb.createPage(), third = await nb.createPage();
      await nb.open(third);
      final back = Completer<void>();
      final hung = w.pageFile(id).path;
      nb.syncHook = (point, path) => point == 'open-read' && samePath(path, hung) ? back.future : Future.value();
      final opening = nb.open(id);
      await realIoUntil(() => nb.current == null, 'the third page to close');
      if (slow) await timeUntil(() => nb.slowOpening != null);
      expect(nb.slowOpening != null, slow, reason: 'set-up');
      var open = false;
      final next = nb.open(other).whenComplete(() => open = true);
      final told = <String?>[];
      nb.addListener(() => told.add(nb.slowOpening));
      // At once when the first is known to hang, else after a second.
      if (!slow) await timeUntil(() => open);
      await realIoUntil(() => open, 'the other page to open');
      expect(told.last, isNull, reason: 'the page that opens now is not the one that hangs');
      await next;
      expect((nb.currentId, nb.current!.readOnly), (other, false));
      nb.current!.insertBox(word(1));
      await clock.forward(const Duration(seconds: 1), ioOf(nb));
      expect(w.pageFile(other).readAsStringSync(), contains('word 1.'), reason: 'it is saved, too');
      back.complete();
      await ended(nb, opening);
      expect(nb.currentId, other);
      await nb.open(id);
      expect((nb.currentId, nb.current!.readOnly), (id, false));
    }));
  }

  for (final yes in [true, false]) {
    test('Discard changes after a save that gave no answer: Noted says that some may be in the file, and ${yes ? 'shows the file' : 'a no discards nothing'}', () => clock.run(() async {
      final nb = await begin(Stop.check);
      nb.current!.insertBox(word(0));
      await clock.forward(const Duration(seconds: 1), ioOf(nb));
      final asked = <UserQuestion>[];
      nb.questioner = (q, t) async {
        asked.add(q);
        return yes;
      };
      await realIoUntil(() => store.waiting > 0, 'the save to stop');
      // The save's own look at the file, after no answer, fails.
      nb.syncHook = (point, path) async {
        if (point == 'check-start' && samePath(path, w.pageFile(id).path)) throw accessDenied();
      };
      store.unconfirmed = true;
      store.at = null;
      store.returns.complete();
      await clock.forward(const Duration(seconds: 1), ioOf(nb));
      await realIoUntil(() => nb.trouble.isTrouble && nb.unsavedDescription == null, 'the saves to fail');
      nb.syncHook = null;
      nb.current!.insertBox(word(1));
      final file = pageNow();
      expect(file, allOf(contains('word 0.'), isNot(contains('word 1.'))), reason: 'set-up');
      expect(await ended(nb, nb.discardChanges()), isNull);
      expect(asked, [UserQuestion.discardUnsure]);
      if (yes) expect(pageNow(), file, reason: 'nothing is taken out of the file');
      expect(writePage(nb.current!.page).contains('word 1.'), !yes);
      expect(writePage(nb.current!.page), contains('word 0.'));
      if (yes) expect(w.recFiles(), isEmpty);
      if (!yes) expect(pageNow().contains('word 1.') || kept(1), isTrue, reason: 'saved as usual, or kept');
    }));
  }
}

// For the numbers in a report.
void printTable(String line) {
  // ignore: avoid_print
  if (const bool.fromEnvironment('SAVE_TABLE')) print('[table] $line');
}
