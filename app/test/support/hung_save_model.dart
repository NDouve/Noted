// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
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

/// Whether the test keeps recovery from answering now. Its limits run only then.
bool get recoveryStopped => _stoppedAt != null;
set recoveryStopped(bool on) {
  if (_stoppedAt case final at? when !on) _stoppedFor += clock.now - at;
  _stoppedAt = on ? _stoppedAt ?? clock.now : null;
}

Duration? _stoppedAt;
Duration _stoppedFor = Duration.zero;

/// How long the recovery disk takes for each step of its work, in real time. Then the first
/// save is slow as well, by the clock: recovery keeps it, and lets go of it behind the rest.
Duration recoverySlow = Duration.zero;
Future<void> _recoveryDisk() => recoverySlow == Duration.zero ? Future.value() : realIoPause(recoverySlow.inMilliseconds);

// The first save of a run, with nothing left of it in recovery.
Future<void> _firstSave(Notebook nb) async {
  if (recoverySlow > Duration.zero) store.slow = const Duration(seconds: 4);
  await over(nb.flush());
  store.slow = Duration.zero;
}

// Recovery has let go of all it kept: what is kept from now on is of the save that stops.
Future<void> _recoveryEmpty(Notebook nb) async {
  for (var i = 0; nb.recoveryStoreForTest!.indexEntries.isNotEmpty || nb.inFlightForTest != null; i++) {
    if (i == 100) fail('timed out waiting for recovery to let go: ${nb.inFlightForTest}');
    await forward(nb, const Duration(seconds: 1));
  }
}

/// Sets the model up for each test of the file.
void useHungModel() {
  setUp(() async {
    w = TroubleWorld();
    await w.init();
    clock = TestClock();
    recoverySlow = Duration.zero;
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

// [healthy]: nothing hangs, so recovery has its own 10 s, in real time. In the time of
// [clock], which goes about twenty times as fast here, a slow disk would be a hung one.
Future<Notebook> start([String? id, bool healthy = false]) async {
  final nb = w.make(saveDelay: const Duration(milliseconds: 500), longestSaveWait: const Duration(seconds: 3), leaveLimit: const Duration(seconds: 5), backoffFirst: const Duration(seconds: 2), backoffMax: const Duration(seconds: 30));
  nb.questioner = (q, title) async => q != UserQuestion.leaveAndLose && q != UserQuestion.leaveAndLoseSettings; // a delete is meant, a loss is not
  // The real disk's answer, held to a limit in the time of [clock], would make a slow one silent.
  nb.driveGateForTest.question = (_) async => null;
  final rec = nb.recoveryStoreForTest!;
  if (healthy) {
    rec.timerFactory = Zone.root.createTimer;
  } else {
    rec
      ..uptime = (() => _stoppedFor + (_stoppedAt == null ? Duration.zero : clock.now - _stoppedAt!))
      ..timerFactory = (d, f) => _isLook(rec, d) ? _Look(d, f) : _RecoveryLimit(f, d);
  }
  if (recoverySlow > Duration.zero) rec.hook = (_) => _recoveryDisk();
  await nb.load();
  if (id != null) await nb.open(id).then<void>((_) {}, onError: (Object _) {});
  return nb;
}

// Whether [d] is how long recovery waits for a look at a page's folder, which the test may
// have stopped: more than it has for kept copies, and less than for a whole job.
bool _isLook(RecoveryStore rec, Duration d) => d > rec.transactionLimit ~/ 5 && d < rec.transactionLimit;

// A look at a page's folder ends by the clock. While one runs, recovery waits for the clock.
class _Look implements Timer {
  _Look(Duration d, void Function() over) {
    running++;
    _timer = Timer(d, () {
      _ended();
      over();
    });
  }
  static int running = 0;
  late final Timer _timer;
  bool _over = false;

  void _ended() {
    if (!_over) running--;
    _over = true;
  }

  @override
  void cancel() {
    _ended();
    _timer.cancel();
  }

  @override
  bool get isActive => _timer.isActive;
  @override
  int get tick => 0;
}

// The limit of a job on the recovery folder, or of its kept copies. The clock here runs many
// times faster than real time, so on a slow machine a job of 20 ms would be over it: Noted
// would then act as if recovery didn't answer, and rightly leave a copy unmerged, a binder
// unmade or an entry unlisted. It ends only a job that the test stops.
class _RecoveryLimit implements Timer {
  _RecoveryLimit(this._over, Duration limit) {
    _timer = Timer(limit, _due);
  }
  final void Function() _over;
  late Timer _timer;

  void _due() => recoveryStopped ? _over() : _timer = Timer(const Duration(seconds: 1), _due);

  @override
  void cancel() => _timer.cancel();
  @override
  bool get isActive => _timer.isActive;
  @override
  int get tick => 0;
}

// Whether the jobs on the recovery folder end by themselves now, as [recoveryEnds] says, with
// the time a slow disk needs: only one that the test stops, or that waits for a page's folder
// or for the clock, does not.
Future<bool> _jobsEnd(RecoveryStore rec) async {
  for (var i = 0; i < 15; i++) {
    if (await recoveryEnds(rec)) return true;
    if (recoveryStopped || _Look.running > 0) return false;
  }
  return false;
}

// A hook of recovery that never hangs: [forward] waits for recovery all the same.
Future<void> refuseDeletes(String point) async {
  if (point == 'delete') throw accessDenied();
}

final _neverHang = Expando<bool>()..[refuseDeletes] = true;

/// [hook] of recovery, which may refuse or count but always goes on. [forward] can't
/// know that of a hook: it waits a moment only, and on a slow disk the test's clock
/// then goes on while a step is under way, as if the folder hung.
Future<void> Function(String point) neverHangs(Future<void> Function(String point) hook) {
  _neverHang[hook] = true;
  return hook;
}

// Lets [d] pass. The file work ends between two timers, up to where a save or
// recovery stops: that is seen, not timed, so a slow machine changes nothing.
Future<void> forward(Notebook nb, Duration d) => clock.forward(d, () async {
  final rec = nb.recoveryStoreForTest;
  if (rec == null) return;
  final inTime = inRealTime(const Duration(seconds: 8));
  for (var i = 0; inTime(); i++) {
    await realIoPause(4);
    if (rec.hook != null && recoverySlow == Duration.zero && _neverHang[rec.hook!] != true || recoveryStopped || rec.hasAbandonedJob) {
      if (i >= 4) return;
      continue;
    }
    if (!await _jobsEnd(rec)) return;
    final busy = nb.inFlightForTest;
    if (i < 2) continue;
    if (busy == null || busy == nb.unsavedDescription) return;
    if (store.waiting > 0 && !busy.contains('keep while saving')) return;
  }
});

// How long work may take, in real time: a recovery disk can take that ([recoverySlow]).
final Duration _workLimit = const Duration(seconds: 60) * realIoScale;

// [work] is over; the clock goes on for it, and waits for the recovery of [on] if given:
// its limits are in the clock's time. [paced]: no faster than real time, for a start
// that must not reach those limits because the disk is slow.
Future<T> over<T>(Future<T> work, {Notebook? on, bool paced = false}) async {
  var done = false;
  unawaited(work.then<void>((_) => done = true, onError: (Object _) => done = true));
  final end = DateTime.now().add(_workLimit);
  while (!done) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting for the work to end');
    final step = Duration(milliseconds: paced ? 10 * realIoScale : 200);
    await (on == null ? clock.forward(step, () => realIoPause(5)) : forward(on, step));
    await realIoPause(5);
  }
  return work;
}

Future<void> settle(Notebook nb, Duration d) async {
  for (final end = clock.now + d; clock.now < end;) {
    await forward(nb, const Duration(seconds: 2));
    await realIoPause(5);
  }
  final end = DateTime.now().add(_workLimit);
  while (nb.inFlightForTest != null) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting for the work to end: ${nb.inFlightForTest}');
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
  await _firstSave(nb);
  final other = await over(nb.createPage());
  final to = Directory('${w.root.path}/binder')..createSync();
  await over(nb.addBinder(to.path));
  await over(nb.open(id));
  final note = box('note 0.', -100);
  nb.current!.insertBox(note);
  await over(nb.flush());
  await _recoveryEmpty(nb);
  store.stopAt(nb, stop);
  debugAfterMoveAside = store.pauseAtPublish;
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
    nb.recoveryStoreForTest!.hook = recoverySlow > Duration.zero ? (_) => _recoveryDisk() : null;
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
        nb.recoveryStoreForTest!.hook = (p) => p == 'write' ? gate.future : _recoveryDisk();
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
  await realIoUntil(() => !nb.recoveryStoreForTest!.hasAbandonedJob, 'recovery to answer', outstanding: () => '${store.waiting} at the stop, in flight: ${nb.inFlightForTest}');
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
    app = await over(start(id, true)); // nothing hangs any more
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
  final next = await over(start(id, true));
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

/// The files in [root] but the locks, by path. One that is moved after it was listed
/// (Noted's own work goes on) makes it look again: a hook that threw this would tell
/// Noted that its own file was gone.
Map<String, List<int>> diskNow(Directory root, {List<int> Function(File f)? read}) {
  for (var look = 1; ; look++) {
    try {
      return {
        for (final f in root.listSync(recursive: true).whereType<File>())
          if (!f.path.endsWith('.lock')) f.path: read?.call(f) ?? f.readAsBytesSync(),
      };
    } on FileSystemException {
      if (look == 100) rethrow;
    }
  }
}

// The entries of page [id], the oldest first: the words of each and of its base, and its
// mark.
List<String> kept(Notebook nb, String id) {
  final rec = nb.recoveryStoreForTest!;
  return [
    for (final e in rec.entriesOfPage(id)..sort((a, b) => a.time.compareTo(b.time)))
      '${live(e.page)} over ${e.baseText == null ? 'none' : live(readPage(e.baseText!))}'
          '${e.landed != null ? ', marked' : ''}${rec.isLanded(e.name, e.ai) ? ', landed' : ''}${e.consumed != null ? ', a merged copy' : ''}',
  ];
}

// Two entries are kept: the page that a save may have put in place, and over it what
// was done since. While they are let go, some of their deletes, their marks or both are
// refused ([refusals]), and Noted can end between any two steps. Each state of the
// disk on the way is started from: what is wrong then. [onRestart] hears each of those.
// [third]: an entry of the save before is still there, which could not be deleted.
Future<({List<String> bad, int states})> killedAnywhere(Stop stop, List<String> since, String then, String refused, (int, int) refusals, {void Function(Notebook nb)? onRestart, bool third = false}) async {
  var nb = await start();
  final id = nb.currentId!, page = w.pageFile(id);
  nb.current!.insertBox(box('word 99.', 9900));
  if (third) {
    store.stopAt(nb, Stop.write);
    await forward(nb, const Duration(seconds: 6));
    nb.recoveryStoreForTest!.hook = refuseDeletes;
    store.at = null;
    store.returns.complete();
    store.returns = Completer();
  }
  await _firstSave(nb);
  final other = await over(nb.createPage());
  final to = Directory('${w.root.path}/binder');
  if (then.startsWith('move')) await over(nb.addBinder((to..createSync()).path));
  await over(nb.open(id));
  // On a slow machine the save of 'word 99.' takes over 3 s of [clock] and was kept as
  // well. That entry goes in the background, and stays when the page changes first.
  await settle(nb, Duration.zero);
  final saved = live(nb.current!.page);
  if (!third) await _recoveryEmpty(nb);
  final before = [if (third) '$saved over {}, marked'];
  expect(kept(nb, id), before, reason: 'set-up: what is kept before the save that stops');
  store.stopAt(nb, stop);
  debugAfterMoveAside = store.pauseAtPublish;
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
  // What that save may have put in place, and over it what was done since.
  final two = [...before, '$older over $saved', '${wants.last} over $older'];
  expect(kept(nb, id), two, reason: 'set-up');

  if (third) nb.recoveryStoreForTest!.hook = null;

  String keyOf(Map<String, List<int>> d) => ([for (final e in d.entries) '${e.key} ${contentHash(e.value)}']..sort()).join('\n');
  // A state that a kill can leave: the same when it is read twice, so nothing was in motion.
  Map<String, List<int>> disk() {
    for (var d = diskNow(w.root), tries = 0; ; tries++) {
      final again = diskNow(w.root);
      if (keyOf(again) == keyOf(d)) return d;
      if (tries == 50) fail('the disk does not stand still');
      d = again;
    }
  }


  // Not what is kept for its files alone, as of an undone box: that has no base.
  int edits(Notebook nb) => nb.recoveryStoreForTest!.indexEntries.where((e) => e.baseText != null).length;
  Future<void> gone(Notebook nb) async {
    for (var i = 0; i < 60; i++) {
      await clock.forward(const Duration(seconds: 2), () => realIoPause(4));
      final end = DateTime.now().add(_workLimit);
      while (nb.inFlightForTest != null) {
        if (DateTime.now().isAfter(end)) fail('timed out waiting for the work to end: ${nb.inFlightForTest}');
        await clock.forward(const Duration(milliseconds: 100), () => realIoPause(4));
        await realIoPause(4);
      }
      if (edits(nb) == 0) return;
    }
  }

  // What was wrong is looked into from this: each file of the page and of recovery, with
  // its words, and of an entry its base, its time and its marks.
  String words(Object? page) {
    if (page == null) return 'none';
    try {
      return '${live(readPage(page is String ? page : jsonEncode(page)))}';
    } on PageFormatException catch (e) {
      return '(${e.message})';
    }
  }

  String fileTold(String path, List<int> bytes) {
    final text = utf8.decode(bytes, allowMalformed: true);
    if (path.contains('.canvas')) return '${bytes.length} bytes, ${words(text)}${text.contains('"conflicts"') ? ' with a version' : ''}';
    try {
      final e = jsonDecode(text) as Map<String, Object?>;
      return '${words(e['page'])} over ${words(e['base'])}, kept at ${e['time']}${e['landed'] != null ? ', landed' : ''}${e['consumed'] != null ? ', a merged copy' : ''}';
    } on Object {
      return '${bytes.length} bytes';
    }
  }

  String diskTold(Map<String, List<int>> d, [Map<String, DateTime> changed = const {}]) => [
    for (final MapEntry(key: path, value: bytes) in d.entries)
      if (path.contains(id)) '\n    ${path.split(RegExp(r'[\\/]')).last}: ${fileTold(path, bytes)}${changed[path] == null ? '' : ', changed at ${changed[path]!.toUtc().toIso8601String()}'}',
  ].join();
  Map<String, DateTime> changes(Map<String, List<int>> d) => {for (final path in d.keys) path: File(path).statSync().modified};

  final states = <String, (String, Map<String, List<int>>)>{};
  final changed = <String, Map<String, DateTime>>{};
  var (work, left) = refusals;
  // What the user has been told of a Discard: nothing yet, that it was done or refused.
  var told = '';
  void see(String at) {
    final d = disk(), key = keyOf(d);
    if (told.isNotEmpty) states.remove(key);
    states.putIfAbsent(key, () {
      changed[key] = changes(d);
      return ('$told$at', d);
    });
  }

  void watch(Notebook nb) {
    nb.recoveryStoreForTest!.hook = (point) async {
      see(point);
      await _recoveryDisk();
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
    expect(kept(nb, id), two, reason: 'set-up');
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
  recoverySlow = Duration.zero; // the states are started from on a disk as fast as it is

  final bad = <String>[];
  var last = nb;
  for (final MapEntry(key: key, value: (at, d)) in states.entries) {
    await putDiskBack(d, [w.root], nb: last);
    w.onMake = onRestart;
    final next = last = await over(start(id, true));
    w.onMake = null;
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
    // Beside a copy, the page: a folder lists them in any order.
    final text = files.firstWhere((f) => f.path.endsWith('$id.canvas'), orElse: () => files.first).readAsStringSync(), got = live(readPage(text));
    String found() {
      final now = disk();
      return '\n  the disk then:${diskTold(d, changed[key]!)}\n  after the restart:${diskTold(now, changes(now))}\n  not merged: ${next.pendingReconcileForTest.map((p) => '${p.kind.name}, ${p.reason}').join('; ')}';
    }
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
      if (why.isNotEmpty) bad.add('killed at $at with ${d.keys.where((p) => p.endsWith('.entry')).length} kept: ${why.join(', ')}${found()}');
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
    if (why.isNotEmpty) bad.add('killed at $at with ${d.keys.where((p) => p.endsWith('.entry')).length} kept: ${why.join(', ')}${found()}');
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

/// As [endedTests], with an entry of an earlier save that could not be deleted: after an
/// undo its page is the same as that of the newest.
void thirdEntryTest() {
  test('two entries and one of the save before, then returns, delete refused, and an end at any step', () => clock.run(() async {
    final wrong = <String>[];
    for (final stop in [Stop.publish, Stop.check]) {
      final r = await killedAnywhere(stop, ['undo'], 'returns', 'delete', (0, 6), third: true);
      expect(r.states, greaterThan(5), reason: 'set-up');
      wrong.addAll([for (final b in r.bad) '${stop.name}: $b']);
      await clock.run(w.dispose);
      w = TroubleWorld();
      await w.init();
      store = StopStore(w.pages);
      w.stores[w.pages.path] = store;
    }
    expect(wrong, isEmpty);
  }), timeout: const Timeout(Duration(minutes: 9)));
}

/// The disk is slow at a restart, and answers: that is not a folder that hangs, so
/// recovery is not given up. Its list is slow while the last words are only there; the
/// keep of a copy that is merged, while the page has them and what a save had set aside
/// is still beside it.
void slowRestartTest() {
  for (final slow in ['list', 'keep']) {
    test('two entries, and a restart on a disk that is slow at the $slow, and answers', () => clock.run(() async {
      var restarts = 0, paused = 0;
      final r = await killedAnywhere(Stop.write, ['undo', 'delete', 'word 1.'], 'typed, returns', 'both', (1, 4), onRestart: (nb) {
        final done = [
          for (final f in w.pages.listSync().whereType<File>())
            if (f.path.endsWith('.canvas') && live(readPage(f.readAsStringSync())).length == 3) f,
        ].firstOrNull;
        // An older version set aside brings its words back when it is merged late (0128).
        final aside = w.pages.listSync().any((f) => f.path.contains('.cas-'));
        if ((done == null) != (slow == 'list') || done != null && aside || restarts == 3) return;
        restarts++;
        done?.copySync('${done.path}.1-2-3.cas-verified');
        var waits = true;
        nb.recoveryStoreForTest!.hook = (point) async {
          final keeps = point == 'tmp-written' && w.rec.listSync().whereType<File>().any((f) => f.path.endsWith('.tmp') && f.readAsStringSync().contains('"consumed"'));
          if (!waits || (keeps ? 'keep' : point) != slow) return;
          waits = false;
          paused++;
          // Of real time, and not longer on CI: far from recovery's 10 s. The 10 s of the
          // test clock last about 0.5 s; with CI=true four times that, so there this
          // would not show that the clock is the wrong one.
          await realIoPause(900 ~/ realIoScale);
        };
      });
      expect(restarts, greaterThan(0), reason: 'set-up');
      expect(paused, restarts, reason: 'set-up: a pause at each');
      expect(r.bad, isEmpty);
    }), timeout: const Timeout(Duration(minutes: 9)));
  }
}

/// A file that is moved while the model looks at the disk is found where it is then.
void movedWhileLookedAtTest() {
  test('a file moved while the model reads the disk is looked for again', () {
    final from = File('${w.root.path}/a.canvas')..writeAsStringSync('words');
    final to = '${w.root.path}/a.canvas.1-2.cas-old';
    final seen = diskNow(w.root, read: (f) {
      if (File(from.path).existsSync()) from.renameSync(to);
      return f.readAsBytesSync();
    });
    expect([for (final p in seen.keys) if (p.contains('a.canvas')) pathKey(p)], [pathKey(to)]);
  });
}

/// Two entries, and the user discards the changes or moves the page, or another device has moved it.
void discardOrMoveTests(List<String> thens) {
  for (final then in thens) {
    for (final refused in ['both', 'delete', 'mark-landed']) {
      if (then.startsWith('discard') && refused == 'mark-landed') continue; // it marks nothing
      void run(String name, List<List<String>> edits) => test('two entries$name, then $then, $refused refused, and an end at any step', () => clock.run(() async {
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
      }), timeout: const Timeout(Duration(minutes: 9)));

      // The two are combined into one over the page of the older, which no file holds.
      final apart = then.startsWith('moved elsewhere');
      run('', [['undo'], if (!apart) ['delete'], if (hungAll || apart) ['undo', 'delete', 'word 1.'], if (!apart) ['word 1.']]);
      if (apart) run(' of which the older has an edit that stays', [['delete'], ['word 1.']]);
    }
  }
}
