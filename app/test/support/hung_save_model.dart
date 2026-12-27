// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_core/noted_core.dart';

import 'ended_app.dart';
import 'real_io.dart';
import 'same_path.dart';
import 'stop_store.dart';
import 'test_clock.dart';
import 'trouble_world.dart';
import 'user_move.dart';

/// How the stopped save ends.
enum End { returns, fails, killed, changedElsewhere }

// Which deletes or marks are refused: after so many that work, so many in a row.
// The rest of them: --dart-define=HUNG_ALL=true (about half an hour).
const hungAll = bool.fromEnvironment('HUNG_ALL');
const refusalsTried = hungAll
    ? [(0, 1), (0, 2), (0, 3), (0, 6), (1, 1), (1, 2), (1, 4), (2, 1), (2, 2), (2, 4), (3, 1), (3, 2), (3, 4), (4, 1), (4, 3), (5, 2), (6, 2)]
    : [(0, 6), (1, 4)];

// The maintainer decides: entries with different bases are combined at a re-key.
const untilAmended = 'fails until 0227 is amended';

typedef Script = ({Stop stop, End end, List<String> steps});

// A page whose saves stop, while the user edits, undoes, leaves, moves or deletes
// it, its folder goes away and recovery stops answering. Whatever the order: once
// all of it answers again (or after a restart) the page's file holds what was last
// on screen, exactly, and nothing is left in recovery; a page whose delete is done is
// gone, whatever that save does after it.
//
// One group is weaker: a save that is cut off at its last look, after it put the
// page in place. The version it replaced is then kept beside the page (0128:
// anything in doubt is kept) and merged as a copy, so what was deleted since can
// come back. Nothing may be lost there either.
//
// Shared by the hung_*_test.dart files that call [useHungModel]: split so that none is slow for CI.

late TroubleWorld w;
late TestClock clock;
late StopStore store;

/// Whether the test keeps recovery from answering now.
bool recoveryStopped = false;

/// Sets the model up for each test of the file.
void useHungModel() {
  setUp(() async {
    w = TroubleWorld();
    await w.init();
    clock = TestClock();
    recoveryStopped = false;
    store = StopStore(w.pages);
    w.stores[w.pages.path] = store;
  });

  tearDown(() async {
    debugAfterMoveAside = null;
    store.at = null;
    if (!store.returns.isCompleted) store.returns.complete();
    await clock.run(w.dispose);
  });
}

const codec = FileCodec();
FileData fileOf(String name) => FileData(ref: AttachmentRef(name: name, size: 1, hash: contentHash([1])).inFolder('x.txt'));
BoxRecord box(String name, [double y = 0]) => commitBox(createBox(codec, Bounds(0, y, 100, 50)), codec, fileOf(name));
String nameOf(BoxRecord b) => codec.decode(b.data!.decode(), 1)!.ref.name;
// The boxes on the page, not the versions recorded in them.
Set<String> live(NotedPage p) => {for (final b in p.nodes.whereType<BoxRecord>()) nameOf(b)};

Future<Notebook> start([String? id]) async {
  final nb = w.make(saveDelay: const Duration(milliseconds: 500), leaveLimit: const Duration(seconds: 5), backoffFirst: const Duration(seconds: 2), backoffMax: const Duration(seconds: 30));
  nb.questioner = (q, title) async => q != UserQuestion.leaveAndLose; // a delete is meant, a loss is not
  final rec = nb.recoveryStoreForTest!;
  rec
    ..uptime = (() => clock.now)
    ..timerFactory = (d, f) => d < rec.transactionLimit ? Timer(d, f) : _RecoveryLimit(d, f);
  await nb.load();
  if (id != null) await nb.open(id).then<void>((_) {}, onError: (Object _) {});
  return nb;
}

// The limit of a job on the recovery folder. The clock here runs many times faster than real
// time, so on a slow machine a job of 20 ms would be over it: Noted would then act as if recovery
// didn't answer, and rightly leave a copy unmerged, a binder unmade or an entry unlisted. By
// the clock it ends only a job that the test stops; any other has the limit in real time.
class _RecoveryLimit implements Timer {
  _RecoveryLimit(this._limit, this._over) {
    _timer = Timer(_limit, _due);
  }
  final Duration _limit;
  final void Function() _over;
  final Stopwatch _real = Stopwatch()..start();
  late Timer _timer;

  void _due() => recoveryStopped || _real.elapsed >= _limit ? _over() : _timer = Timer(const Duration(seconds: 1), _due);

  @override
  void cancel() => _timer.cancel();
  @override
  bool get isActive => _timer.isActive;
  @override
  int get tick => 0;
}

// Lets [d] pass. The file work ends between two timers, up to where a save or
// recovery stops: that is seen, not timed, so a slow machine changes nothing.
Future<void> forward(Notebook nb, Duration d) => clock.forward(d, () async {
  final rec = nb.recoveryStoreForTest;
  if (rec == null) return;
  for (var i = 0; i < 100; i++) {
    await realIoPause(4);
    if (rec.hook != null || rec.hasAbandonedJob) {
      if (i >= 4) return;
      continue;
    }
    if (!await recoveryEnds(rec)) return;
    final busy = nb.inFlightForTest;
    if (i < 2) continue;
    if (busy == null || busy == nb.unsavedDescription) return;
    if (store.waiting > 0 && !busy.contains('keep while saving')) return;
  }
});

// [work] is over; the clock goes on for it.
Future<T> over<T>(Future<T> work) async {
  var done = false;
  unawaited(work.then<void>((_) => done = true, onError: (Object _) => done = true));
  for (var i = 0; !done; i++) {
    if (i == 1000) fail('timed out waiting for the work to end');
    await clock.forward(const Duration(milliseconds: 200), () => realIoPause(5));
    await realIoPause(5);
  }
  return work;
}

Future<void> settle(Notebook nb, Duration d) async {
  for (final end = clock.now + d; clock.now < end;) {
    await forward(nb, const Duration(seconds: 2));
    await realIoPause(5);
  }
  for (var i = 0; nb.inFlightForTest != null; i++) {
    if (i == 1000) fail('timed out waiting for the work to end: ${nb.inFlightForTest}');
    await clock.forward(const Duration(milliseconds: 100), () => realIoPause(5));
    await realIoPause(5);
  }
}

// Plays [script], or draws one from [random]. What is wrong at the end.
Future<({List<String> bad, Set<String> missing, bool cutOff, String told})> play(Script? script, [Random? random]) async {
  final stop = script?.stop ?? Stop.values[random!.nextInt(Stop.values.length)];
  final end = script?.end ?? End.values[random!.nextInt(End.values.length)];
  final nb = await start();
  final id = nb.currentId!;
  final page = w.pageFile(id);
  nb.current!.insertBox(box('word 99.', 9900));
  await over(nb.flush());
  final other = await over(nb.createPage());
  final to = Directory('${w.root.path}/binder')..createSync();
  await over(nb.addBinder(to.path));
  await over(nb.open(id));
  final note = box('note 0.', -100);
  nb.current!.insertBox(note);
  await over(nb.flush());
  store.stopAt(nb, stop);
  debugAfterMoveAside = (_) => store.pause(Stop.publish);
  nb.syncHook = (point, path) => point == 'check-start' && samePath(path, page.path) ? store.pause(Stop.read) : Future.value();

  final told = <String>['${stop.name} ${end.name}'];
  var want = live(nb.current!.page);
  var words = 0, notes = 0;
  var deleted = false, asked = false;
  DeletedPages? taken;
  Completer<void>? recovery;
  final away = Directory('${w.pages.path}-away');
  void attempt(String what, Future<void> work) =>
      unawaited(work.then<void>((_) => told.add('($what done)'), onError: (Object e) => told.add('($what: $e)')));
  void answer() {
    nb.recoveryStoreForTest!.hook = null;
    recoveryStopped = false;
    recovery?.complete();
    recovery = null;
  }

  Future<void> back() async {
    if (away.existsSync() && !w.pages.existsSync()) await userMove(away, w.pages.path);
    attempt('back', nb.checkFolders());
  }

  // One step; false when it can't be done now.
  Future<bool> step(String s) async {
    final c = nb.current;
    final open = c != null && c.page.id == id && !c.readOnly;
    switch (s.split(' ')) {
      case ['word'] when open:
        c.insertBox(box('word $words.', 100.0 * words++));
      case ['note'] when open:
        if (c.editBox(note.id, fileOf('note ${notes + 1}.')) == null) return false;
        notes++;
      case ['delete', 'word', final n] when open:
        final b = c.page.nodes.whereType<BoxRecord>().where((b) => nameOf(b) == 'word $n').firstOrNull;
        if (b == null) return false;
        c.delete(b.id);
      case ['undo'] when open && c.canUndo:
        c.undo();
      case ['redo'] when open && c.canRedo:
        c.redo();
      case ['switch'] when !asked:
        attempt('switch', nb.open(nb.currentId == id ? other : id));
      case ['move'] when !asked:
        attempt('move', nb.moveToLocation(id, binderPath: to.path));
      case ['delete', 'page'] when !asked:
        asked = true;
        attempt('delete', nb.delete(id).then((d) {
          taken = d;
          deleted = true;
        }, onError: (Object e) {
          asked = false;
          throw e;
        }));
      case ['recovery', 'hangs'] when recovery == null:
        final gate = recovery = Completer<void>();
        recoveryStopped = true;
        nb.recoveryStoreForTest!.hook = (p) => p == 'write' ? gate.future : Future.value();
      case ['recovery', 'answers'] when recovery != null:
        answer();
      case ['folder', 'away'] when w.pages.existsSync() && !away.existsSync():
        await userMove(w.pages, away.path);
        attempt('away', nb.checkFolders());
      case ['folder', 'back'] when away.existsSync() && !w.pages.existsSync():
        await back();
      default:
        return false;
    }
    return true;
  }

  void look() {
    final c = nb.current;
    if (c != null && c.page.id == id && !c.readOnly && !deleted) want = live(c.page);
  }

  Future<void> act(String s) async {
    if (s.startsWith('+')) {
      told.add(s);
      await forward(nb, Duration(milliseconds: int.parse(s.substring(1))));
      await realIoPause(10); // the user does nothing in the middle of a step of the app
      return;
    }
    look();
    if (await step(s)) told.add(s);
    look();
  }

  if (script != null) {
    for (final s in script.steps) {
      await act(s);
    }
  } else {
    final r = random!;
    for (var n = 3 + r.nextInt(9); n > 0; n--) {
      final words = [for (final n in want) if (n.startsWith('word ')) n];
      await act(switch (r.nextInt(20)) {
        < 4 => 'word',
        < 6 => 'note',
        < 8 when words.isNotEmpty => 'delete ${words[r.nextInt(words.length)]}',
        < 11 => 'undo',
        < 13 => 'redo',
        < 15 => 'switch',
        15 => 'move',
        16 => 'delete page',
        17 => recovery == null ? 'recovery hangs' : 'recovery answers',
        18 => away.existsSync() ? 'folder back' : 'folder away',
        _ => 'nothing',
      });
      await act('+${const [100, 600, 1500, 3500, 6000][r.nextInt(5)]}');
    }
  }

  // Long enough for the last edits to be kept, also by a recovery that comes back.
  answer();
  if (away.existsSync()) await back();
  await realIoUntil(() => !nb.recoveryStoreForTest!.hasAbandonedJob, 'recovery to answer');
  await forward(nb, const Duration(seconds: 70));
  look();
  String? elsewhere;
  if (end == End.changedElsewhere && (stop == Stop.read || stop == Stop.write) && page.existsSync() && !asked) {
    page.writeAsStringSync(writePage(readPage(page.readAsStringSync()).insertNode(box(elsewhere = 'elsewhere.', -300))));
  }
  final going = asked;
  var app = nb;
  if (end == End.killed) {
    final files = {for (final f in w.root.listSync(recursive: true).whereType<File>()) f.path: f.readAsBytesSync()};
    w.crash(nb);
    store.at = null;
    debugAfterMoveAside = null;
    store.returns.future.ignore();
    store.returns.completeError(const FileSystemException('killed'));
    await settle(nb, const Duration(seconds: 6));
    await putDiskBack(files, [w.root], nb: nb);
    app = await over(start(id));
  } else {
    store.at = null;
    debugAfterMoveAside = null;
    store.returns.future.ignore();
    end == End.fails ? store.returns.completeError(const FileSystemException('the drive is gone')) : store.returns.complete();
  }
  await settle(app, const Duration(seconds: 80));
  if (!deleted) {
    for (final p in [other, id, other]) {
      await over(app.open(p).then<void>((_) {}, onError: (Object _) {}));
      await settle(app, const Duration(seconds: 20));
    }
  }
  w.crash(app);
  final next = await over(start(id));
  await settle(next, const Duration(seconds: 80));

  final bad = <String>[];
  var missing = <String>{};
  final files = [
    for (final d in [w.pages, to])
      for (final f in d.listSync().whereType<File>())
        if (f.path.endsWith('.canvas') && readPage(f.readAsStringSync()).id == id) f,
  ];
  // The user said that the page goes, with what is not saved.
  final cutOff = stop == Stop.check && (end == End.fails || end == End.killed);
  if (deleted && end != End.killed && !cutOff && files.isNotEmpty) {
    bad.add('there after its delete (${taken?.keptNote})');
  } else if (going && (files.isEmpty || end == End.killed || cutOff)) {
    // Gone, or cut off in the middle. A save that landed first keeps it, whole.
  } else if (files.length != 1) {
    bad.add('${files.length} files of the page');
    if (files.isEmpty) missing = want;
  } else {
    final text = files.single.readAsStringSync(), got = live(readPage(text)), all = {...want, ?elsewhere};
    missing = all.difference(got);
    if (missing.isNotEmpty) bad.add('missing $missing${missing.every(text.contains) ? ' (in a version)' : ''}');
    if (got.difference(all).isNotEmpty) bad.add('came back ${got.difference(all)}');
    if (text.contains('"conflicts"')) bad.add('a version nobody made');
  }
  if (next.recoveryStoreForTest!.indexEntries.any(next.isKeptEdit)) bad.add('edits still kept');
  return (bad: bad, missing: missing, cutOff: cutOff, told: told.join('; '));
}
// What a page file or an entry holds, for a message.
String _holds(String text) {
  try {
    if (jsonDecode(text) case {'page': final String page, 'base': final base}) {
      return '${live(readPage(page))} over ${base == null ? 'nothing' : live(readPage(base as String))}';
    }
    return '${live(readPage(text))}';
  } on Object {
    return '${text.length} characters';
  }
}

// Two entries are kept: the page that a save may have put in place, and over it what
// was done since. While they are let go, some of their deletes, their marks or both are
// refused ([refusals]), and Noted can end between any two steps. Each state of the
// disk on the way is started from: what is wrong then.
Future<({List<String> bad, int states})> killedAnywhere(Stop stop, List<String> since, String then, String refused, (int, int) refusals) async {
  var nb = await start();
  final id = nb.currentId!, page = w.pageFile(id);
  nb.current!.insertBox(box('word 99.', 9900));
  await over(nb.flush());
  final other = await over(nb.createPage());
  final to = Directory('${w.root.path}/binder');
  if (then.startsWith('move')) await over(nb.addBinder((to..createSync()).path));
  await over(nb.open(id));
  final saved = live(nb.current!.page);
  store.stopAt(nb, stop);
  debugAfterMoveAside = (_) => store.pause(Stop.publish);
  nb.syncHook = (point, path) => point == 'check-start' && samePath(path, page.path) ? store.pause(Stop.read) : Future.value();
  nb.current!.insertBox(box('word 0.'));
  final older = live(nb.current!.page);
  await forward(nb, const Duration(seconds: 6));
  for (final s in since) {
    switch (s) {
      case 'undo':
        nb.current!.undo();
      case 'delete':
        nb.current!.delete(nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((b) => nameOf(b) == 'word 99.').id);
      case _:
        nb.current!.insertBox(box(s, 500));
    }
    await forward(nb, const Duration(seconds: 2));
  }
  final wants = [live(nb.current!.page)];
  expect(nb.recoveryStoreForTest!.entriesOfPage(id), hasLength(2), reason: 'set-up');

  String keyOf(Map<String, List<int>> d) => ([for (final e in d.entries) '${e.key} ${contentHash(e.value)}']..sort()).join('\n');
  // A state that a kill can leave: the same when it is read twice, so nothing was in motion.
  Map<String, List<int>> disk() {
    for (var d = w.diskNow(), tries = 0; ; tries++) {
      final again = w.diskNow();
      if (keyOf(again) == keyOf(d)) return d;
      if (tries == 50) fail('the disk does not stand still');
      d = again;
    }
  }

  // The files of [d], and what those of the page hold.
  String filesIn(Map<String, List<int>> d) => [
    for (final MapEntry(key: path, value: bytes) in d.entries)
      if (path.contains(id)) '\n    ${path.substring(w.root.path.length)}: ${_holds(utf8.decode(bytes, allowMalformed: true))}',
  ].join();
  // Not what is kept for its files alone, as of an undone box: that has no base.
  int edits(Notebook nb) => nb.recoveryStoreForTest!.indexEntries.where((e) => e.baseText != null).length;
  Future<void> gone(Notebook nb) async {
    for (var i = 0; i < 60; i++) {
      await clock.forward(const Duration(seconds: 2), () => realIoPause(4));
      for (var n = 0; nb.inFlightForTest != null; n++) {
        if (n == 1000) fail('timed out waiting for the work to end: ${nb.inFlightForTest}');
        await clock.forward(const Duration(milliseconds: 100), () => realIoPause(4));
        await realIoPause(4);
      }
      if (edits(nb) == 0) return;
    }
  }

  final states = <String, (String, Map<String, List<int>>)>{};
  var (work, left) = refusals;
  // What the user has been told of a Discard: nothing yet, that it was done or refused.
  var told = '';
  void see(String at) {
    final d = disk(), key = keyOf(d);
    if (told.isNotEmpty) states.remove(key);
    states.putIfAbsent(key, () => ('$told$at', d));
  }

  void watch(Notebook nb) {
    nb.recoveryStoreForTest!.hook = (point) async {
      see(point);
      if (left == 0 || refused != 'both' && point != refused || point != 'delete' && point != 'mark-landed') return;
      if (work-- > 0) return;
      left--;
      throw accessDenied();
    };
    nb.syncHook = (point, _) async => see(point);
  }

  // A Discard, and what the user hears.
  Future<void> discard(Future<void> Function() work) async {
    try {
      await over(work());
      told = 'done, ';
    } on NotebookException {
      told = 'refused, ';
    }
    store.failWith = null;
    see('then');
  }

  if (then == 'killed' || then.startsWith('move') || then.startsWith('discard kept')) {
    final now = disk();
    w.crash(nb);
    store.at = null;
    debugAfterMoveAside = null;
    store.returns.future.ignore();
    store.returns.completeError(const FileSystemException('killed'));
    await settle(nb, const Duration(seconds: 6));
    await putDiskBack(now, [w.root], nb: nb);
    if (then.endsWith('swapped')) {
      // The older one in the later slot: its place was free again when the newer was kept.
      final [a, b] = [for (final f in w.recFiles()) f.path]..sort();
      final bytes = File(a).readAsBytesSync();
      File(a).writeAsBytesSync(File(b).readAsBytesSync());
      File(b).writeAsBytesSync(bytes);
    }
    if (then.startsWith('moved elsewhere')) {
      await userMove(page, '${to.path}/$id.canvas');
      w.onMake = watch;
    } else if (then != 'killed') {
      store.failWith = accessDenied();
    } else {
      w.onMake = watch;
    }
    nb = await over(start(then.startsWith('move') ? other : id));
    w.onMake = null;
    if (then.startsWith('move, ') || then == 'move') {
      await forward(nb, const Duration(seconds: 5));
      watch(nb);
      store.failWith = null;
      await over(nb.moveToLocation(id, binderPath: to.path));
    } else if (then.startsWith('discard')) {
      for (var i = 0; !nb.trouble.canDiscardKept; i++) {
        if (i == 60) fail('timed out waiting for Discard');
        await forward(nb, const Duration(seconds: 5));
      }
      nb.cancelBackoffForTest();
      watch(nb);
      await discard(nb.discardKept);
    }
  } else if (then == 'discard') {
    store.failWith = accessDenied();
    store.at = null;
    debugAfterMoveAside = null;
    store.returns.future.ignore();
    store.returns.completeError(const FileSystemException('the drive is gone'));
    await forward(nb, const Duration(seconds: 1));
    expect(nb.recoveryStoreForTest!.entriesOfPage(id), hasLength(2), reason: 'set-up');
    watch(nb);
    await discard(nb.discardChanges);
  } else {
    watch(nb);
    if (then.startsWith('typed')) {
      // What is kept of these takes the place of what was kept before.
      for (final n in [2, 3]) {
        nb.current!.insertBox(box('word $n.', 100.0 * n));
        wants.add(live(nb.current!.page));
        await clock.forward(const Duration(seconds: 2), () => realIoPause(20));
      }
    }
    if (then.startsWith('left')) await over(nb.open(other).then<void>((_) {}, onError: (Object _) {}));
    store.at = null;
    debugAfterMoveAside = null;
    store.returns.future.ignore();
    then.endsWith('fails') ? store.returns.completeError(const FileSystemException('the drive is gone')) : store.returns.complete();
  }
  await gone(nb);
  see('the end');
  w.crash(nb);

  final bad = <String>[];
  var last = nb;
  for (final (at, d) in states.values) {
    await putDiskBack(d, [w.root], nb: last);
    final next = last = await over(start(id));
    await gone(next);
    if (edits(next) > 0) {
      // Landed, and let go of once the page is left.
      await over(next.open(other).then<void>((_) {}, onError: (Object _) {}));
      await gone(next);
    }
    final files = [
      for (final d in [w.pages, if (to.existsSync()) to])
        for (final f in d.listSync().whereType<File>())
          if (f.path.contains(id) && f.path.endsWith('.canvas')) f,
    ];
    // The page's own file, not a copy beside it, which Windows lists first.
    final file = files.firstWhere((f) => f.path.endsWith('$id.canvas') && !f.path.contains('-conflict-'), orElse: () => files.first);
    final text = file.readAsStringSync(), got = live(readPage(text));
    if (then.startsWith('discard') && !(at.startsWith('refused') && then == 'discard')) {
      // Not over yet: what is still kept can be there. Never the older one alone,
      // which has what the user undid.
      final some = at.startsWith('done') ? [saved] : [saved, wants.last, if (since case ['word 1.']) {...saved, 'word 1.'} else if (since case ['delete']) <String>{}];
      final why = [
        if (!some.any((x) => x.length == got.length && x.containsAll(got))) got.containsAll(older) && older.containsAll(got) ? 'the older alone' : 'is $got',
        if (text.contains('"conflicts"')) 'a version nobody made',
        if (edits(next) > 0) '${edits(next)} still kept',
        if (files.length != 1) 'a copy',
      ];
      if (why.isNotEmpty) bad.add('killed at $at with ${d.keys.where((p) => p.endsWith('.entry')).length} kept: ${why.join(', ')}\n  from${filesIn(d)}\n  to${filesIn(w.diskNow())}');
      w.crash(next);
      continue;
    }
    // Killed while more is typed: what had been kept by then.
    final want = at == 'the end' ? wants.last : wants.firstWhere((x) => x.length == got.length && x.containsAll(got), orElse: () => wants.last);
    final why = [
      if (want.difference(got).isNotEmpty) 'missing ${want.difference(got)}',
      if (got.difference(want).isNotEmpty) 'came back ${got.difference(want)}',
      if (text.contains('"conflicts"')) 'a version nobody made',
      if (edits(next) > 0) '${edits(next)} still kept',
      if (files.length != 1) 'a copy',
    ];
    if (why.isNotEmpty) bad.add('killed at $at with ${d.keys.where((p) => p.endsWith('.entry')).length} kept: ${why.join(', ')}\n  from${filesIn(d)}\n  to${filesIn(w.diskNow())}');
    w.crash(next);
  }
  return (bad: bad, states: states.length);
}
/// Two entries, and the save that hangs ends in each way of [thens].
void endedTests(List<String> thens) {
  for (final then in thens) {
    for (final refused in ['both', 'delete', 'mark-landed']) {
      test('two entries, then $then, $refused refused, and an end at any step', () => clock.run(() async {
        final wrong = <String>[];
        var states = 0;
        for (final stop in [Stop.write, Stop.publish, Stop.check]) {
          if (stop == Stop.check && (then == 'killed' || then.endsWith('fails'))) continue; // the weaker group
          for (final since in [['undo'], if (hungAll) ['delete'], ['undo', 'delete', 'word 1.']]) {
            for (final refusals in refusalsTried) {
              final r = await killedAnywhere(stop, since, then, refused, refusals);
              states += r.states;
              for (final b in r.bad) {
                wrong.add('${stop.name}, $since, refused $refusals: $b');
              }
              await clock.run(w.dispose);
              w = TroubleWorld();
              await w.init();
              store = StopStore(w.pages);
              w.stores[w.pages.path] = store;
            }
          }
        }
        expect(states, greaterThan(20), reason: 'set-up');
        expect(wrong, isEmpty);
      }), timeout: const Timeout(Duration(minutes: 9)));
    }
  }
}

/// Two entries, and the user discards the changes or moves the page, or another device has moved it.
void discardOrMoveTests(List<String> thens) {
  for (final then in thens) {
    for (final refused in ['both', 'delete', 'mark-landed']) {
      if (then.startsWith('discard') && refused == 'mark-landed') continue; // it marks nothing
      void run(String name, List<List<String>> edits, {String? skip}) => test('two entries$name, then $then, $refused refused, and an end at any step', () => clock.run(() async {
        final wrong = <String>[];
        for (final since in edits) {
          for (final refusals in [(0, 0), if (hungAll || then.startsWith('discard')) (0, 1), (1, 1), ...refusalsTried]) {
            final r = await killedAnywhere(Stop.write, since, then, refused, refusals);
            for (final b in r.bad) {
              wrong.add('$since, refused $refusals: $b');
            }
            await clock.run(w.dispose);
            w = TroubleWorld();
            await w.init();
            store = StopStore(w.pages);
            w.stores[w.pages.path] = store;
          }
        }
        expect(wrong, isEmpty);
      }), timeout: const Timeout(Duration(minutes: 9)), skip: skip);

      // The two are combined into one over the page of the older, which no file holds.
      final apart = then.startsWith('moved elsewhere');
      run('', [['undo'], if (!apart) ['delete'], if (hungAll || apart) ['undo', 'delete', 'word 1.'], if (!apart) ['word 1.']]);
      if (apart) run(' of which the older has an edit that stays', [['delete'], ['word 1.']], skip: untilAmended);
    }
  }
}
