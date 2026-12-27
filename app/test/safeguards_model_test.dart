// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Older versions (0315), a drive that falls silent (0316) and recovery together: two
// devices with one page, a sync client that carries its file in any order, as itself
// or as a conflict copy, also while Noted is stopped, and older versions of it. The
// user types, undoes, settles conflicts, renames, deletes; a drive falls silent, a
// save hangs, Noted is closed or killed. Whatever the order: once every drive answers
// and the devices have each other's file, no text is gone without a trace, both show
// the same page, recovery is empty, and nothing is written any more.
//
// A run is a list of steps, '<device> <what> <number>'. More seeds:
// --dart-define=MODEL_SEEDS=200 --dart-define=MODEL_FIRST=1000. One run, step by
// step: --dart-define=MODEL_STEPS="a type 0,a save 0". The least steps that still fail:
// --dart-define=MODEL_SHRINK=true.

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/counting_io.dart';
import 'support/ended_app.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';
import 'support/stop_store.dart';
import 'support/test_clock.dart';
import 'support/versions_world.dart';

const _seeds = int.fromEnvironment('MODEL_SEEDS', defaultValue: 30);
const _first = int.fromEnvironment('MODEL_FIRST');
const _script = String.fromEnvironment('MODEL_STEPS');
const _shrink = bool.fromEnvironment('MODEL_SHRINK');

// The most times the page's file may change on one device after the last step.
const _mostWrites = 40;

void main() {
  tearDown(() => debugAfterMoveAside = null);
  tearDownAll(() {
    if (const bool.fromEnvironment('MODEL_CALLS')) _blockedCalls.forEach(debugPrint);
  });

  if (_script.isNotEmpty) {
    test('the steps given', () async => _tell(await _play(_script.split(','))));
    return;
  }
  for (var from = _first; from < _first + _seeds; from += 10) {
    final to = min(from + 10, _first + _seeds);
    test('whatever the order of the steps: seeds $from to ${to - 1}', () async {
      final wrong = <String>[];
      for (var seed = from; seed < to; seed++) {
        final steps = _draw(Random(seed));
        final bad = await _play(steps);
        if (bad != null) wrong.add('seed $seed: ${_shrink ? await _least(steps, bad) : '$bad\nsteps: ${steps.join(',')}'}');
      }
      if (wrong.isNotEmpty) fail(wrong.join('\n\n'));
    }, timeout: const Timeout(Duration(minutes: _shrink ? 30 : 5)));
  }
}

void _tell(String? bad) {
  if (bad != null) fail(bad);
}

const _what = {
  'type': 9, 'new': 3, 'undo': 4, 'redo': 2, 'settle': 5, 'remove': 1, 'save': 4, 'rename': 1, //
  'leave': 2, 'open': 2, 'upload': 6, 'get': 6, 'older': 4, 'copy': 2, 'stopped': 1, 'restart': 1, 'kill': 2, //
  'silent': 2, 'hang': 2, 'answer': 4, 'delete': 1, 'back': 3, 'time': 5, 'passes': 4, 'away': 3,
};

List<String> _draw(Random r) {
  final bag = [for (final MapEntry(:key, :value) in _what.entries) ...List.filled(value, key)];
  return [for (var n = 10 + r.nextInt(20); n > 0; n--) '${r.nextBool() ? 'a' : 'b'} ${bag[r.nextInt(bag.length)]} ${r.nextInt(60)}'];
}

// The first line says what is wrong; a shorter run counts when that starts the same.
Future<String> _least(List<String> steps, String bad) async {
  String kind(String s) => s.split(':').first;
  var now = steps, why = bad;
  for (var size = now.length ~/ 2; size > 0; size ~/= 2) {
    for (var at = 0; at < now.length;) {
      final less = [...now.take(at), ...now.skip(at + size)];
      final b = await _play(less).catchError((Object e) => '$e');
      if (b != null && kind(b) == kind(bad)) {
        now = less;
        why = b;
      } else {
        at += size;
      }
    }
  }
  return '$why\nleast: ${now.join(',')}';
}

// The clock of the versions, on the one all timers go by.
class _Time extends FakeTime {
  _Time(this.clock);
  final TestClock clock;
  @override
  int get ms => 100 * Duration.millisecondsPerDay + clock.now.inMilliseconds;
  @override
  Timer timer(Duration after, void Function() run) => Timer(after, run);
}

class _Device {
  _Device(this.name, Directory top, _Time time, this.model) {
    d = VersionsDevice(
      top,
      name: name,
      time: time,
      saveDelay: const Duration(milliseconds: 500),
      storeFactory: (f) => _store = StopStore(f),
    );
  }

  final String name;
  final _Model model;
  late final VersionsDevice d;
  StopStore? _store;
  StopStore get store => _store!;
  bool silent = false, hangs = false;
  Completer<Object?> _drive = Completer();
  DeletedPages? deleted;
  bool asked = false; // to delete the page
  int copies = 0;

  // Every text that was the page's file here, as Noted could see it.
  final Set<String> files = {};
  // The texts of the file while the page was open here. What only came to the closed
  // page is recorded, and guarded by the device that typed it.
  final Set<String> own = {};
  // The texts of [own] an older file took off the page here: a repair puts them back.
  final Set<String> owed = {};
  // The texts that were in the page's file here while its versions were kept: each
  // is on the page or in the record of this device.
  final Set<String> seen = {};

  // What was typed, or put back by Undo, since the last save that ended.
  final Set<String> unsaved = {};

  // Counts down at each point where Noted can be stopped.
  int? _killAt;
  Map<String, List<int>>? _disk;
  bool get dead => _store == null || _disk != null;

  Notebook get nb => d.nb;
  String get page => d.page;

  // The page when it is open and can be edited.
  CanvasController? get c {
    final c = dead ? null : nb.current;
    return c != null && c.page.id == page && !c.readOnly ? c : null;
  }

  void watch() {
    final n = nb;
    n.recoveryStoreForTest!.uptime = () => model.clock.now;
    n.driveGateForTest.question = (f) => silent && samePath(f, d.pages.path) ? _drive.future : Future.value();
    n.questioner = (q, title) async => true;
    n.syncHook = (point, path) async => _point(n);
  }

  void _point(Notebook n) {
    if (_killAt == null || dead || !identical(n, nb) || n.disposedForTest) return;
    _killAt = _killAt! - 1;
    if (_killAt! > 0) return;
    kill();
  }

  bool owns(String path) => pathKey(path).startsWith('${pathKey(d.pages.path)}/') || pathKey(path).startsWith('${pathKey(d.home.path)}/');
  void onMoveAside() => _point(nb);

  void killAfter(int points) => _killAt = points;

  // Nothing of this process happens after it: what it writes later is put back.
  void kill() {
    _killAt = null;
    _disk = {
      for (final top in [d.pages, d.home])
        for (final f in top.listSync(recursive: true).whereType<File>()) f.path: f.readAsBytesSync(),
    };
    nb.dispose();
  }

  void answer() {
    silent = hangs = false;
    _drive.complete(null);
    _drive = Completer();
    store.at = null;
    if (!store.returns.isCompleted) store.returns.complete();
    store.returns = Completer();
  }

  // The start after a [kill].
  Future<void> restartDead() async {
    final disk = _disk!;
    answer();
    await model.clock.forward(const Duration(seconds: 10), () => realIoPause(4));
    await putDiskBack(disk, [d.pages, d.home], nb: nb);
    _disk = null;
    deleted = null;
    asked = false;
    final saved = _textOf(disk.values);
    for (final t in unsaved) {
      if (!saved.contains(t)) model.lostUnsaved.add(t);
    }
    unsaved.clear();
    await begin();
  }

  Future<void> begin() async {
    await d.start();
    watch();
  }

  void noteFile() {
    final text = fileText;
    if (dead || silent || hangs || text == null) return;
    files.add(text);
    if (c != null) own.addAll(_tokens(text));
    if (d.kept.contains('"id":"$page"')) seen.addAll(_tokens(text));
  }

  String? get fileText => d.file.existsSync() ? d.file.readAsStringSync() : null;
}

String _textOf(Iterable<List<int>> files) => [for (final b in files) String.fromCharCodes(b)].join('\n');

final RegExp _token = RegExp(r'T\d+\.');
Set<String> _tokens(String s) => {for (final m in _token.allMatches(s)) m[0]!};

class _Model {
  _Model(this.top);
  final Directory top;
  final TestClock clock = TestClock();
  final IoLog io = IoLog();
  late final _Device a, b;
  List<_Device> get both => [a, b];

  final List<String> trace = [];
  final List<String> cloud = [];
  final Set<String> typed = {};
  // Whoever removed a text, by text; an Undo that brings it back takes it off.
  final Map<String, Set<String>> removedBy = {};
  final Set<String> settled = {};
  final Set<String> lostUnsaved = {};
  // The texts that a file which came didn't have.
  final Set<String> displaced = {};
  // Boxes deleted by the user, unless something brought the box again.
  final Map<String, String> deletedBoxes = {};
  // The box each text was typed into, and every box a user ever deleted.
  final Map<String, String> boxOf = {};
  final Set<String> everDeleted = {};
  // The boxes a user deleted, or that a file which came lacked: only those may leave
  // the page's file of a device that had them.
  final Map<String, Set<String>> lacked = {'a': {}, 'b': {}};
  final Map<String, Set<String>> had = {'a': {}, 'b': {}};
  final Map<String, Set<String>> missing = {'a': {}, 'b': {}};
  String? get lostBox => [for (final MapEntry(:key, :value) in missing.entries) for (final id in value) '$id on $key, which no user deleted and no file lacked'].firstOrNull;
  final Set<String> blocked = {};
  final List<Future<void>> running = [];
  int titles = 0;

  void attempt(String what, Future<void> work) {
    var over = false;
    running.add(work.then<void>((_) => over = true, onError: (Object e) {
      over = true;
      trace.add('    ($what: ${'$e'.split('\n').first})');
    }));
    unawaited(Future.microtask(() => over));
  }

  // Until nothing runs, or only what waits for a drive or a save that hangs.
  Future<void> quiet() async {
    String state() => [for (final x in both) if (!x.dead) x.nb.inFlightForTest ?? ''].join('|');
    bool idle(_Device x) {
      if (x.dead) return true;
      final parts = x.nb.inFlightForTest?.split('; ').where((p) => !p.contains('autosave timer')) ?? const [];
      return parts.isEmpty;
    }

    var last = '', same = 0;
    final end = Stopwatch()..start();
    while (true) {
      await realIoPause(1);
      final now = state();
      same = now == last ? same + 1 : 0;
      last = now;
      final waits = [for (final x in both) if (x.dead || !idle(x)) x];
      if (same >= 2 && waits.isEmpty) return;
      // Something waits for a timer or for a drive: seen by a state that stays.
      if (same >= 25) return;
      if (end.elapsed > const Duration(seconds: 20) * realIoScale) fail('stuck: $now');
    }
  }

  Future<void> pass(Duration d) async {
    await clock.forward(d, quiet);
    await quiet();
  }

  // What the user did on [x] ran between [before] and now.
  void did(_Device x, String before, {bool settles = false}) {
    final now = writePage(x.c!.page);
    final was = _tokens(before), are = _tokens(now);
    final saved = '${everything(screens: false)}${record()}';
    for (final t in was.difference(are)) {
      // What was never in a file is gone as what is typed over: only Undo has it.
      final choice = settles && saved.contains(t);
      (choice ? settled : (removedBy[t] ??= {})).add(choice ? t : x.name);
      x.unsaved.add(t);
    }
    for (final t in are.difference(was)) {
      removedBy[t]?.remove(x.name);
      x.unsaved.add(t);
    }
    final boxesNow = {for (final n in x.c!.page.nodes) n.id};
    for (final n in readPage(before).nodes) {
      if (boxesNow.contains(n.id)) continue;
      deletedBoxes[n.id] = x.name;
      everDeleted.add(n.id);
      for (final ids in lacked.values) {
        ids.add(n.id);
      }
    }
    deletedBoxes.removeWhere((id, _) => boxesNow.contains(id));
  }

  // After every step: a box that was in the page's file of a device and is in it no more.
  void looksForBoxes() {
    for (final x in both) {
      final text = x.fileText;
      if (text == null) continue; // the page is deleted, or being replaced
      final now = {for (final n in readPage(text).nodes) n.id};
      for (final id in had[x.name]!.difference(now)) {
        // It may only wait for a repair.
        if (!lacked[x.name]!.contains(id)) missing[x.name]!.add(id);
      }
      missing[x.name]!.removeWhere((id) => now.contains(id) || lacked[x.name]!.contains(id));
      had[x.name] = now;
    }
  }

  // [text] arrives anywhere: a box in it that was deleted may be back.
  void _brings(String text) => deletedBoxes.removeWhere((id, _) => text.contains('"$id"'));

  Future<bool> step(String s) async {
    final [who, what, number] = s.split(' ');
    final n = int.parse(number);
    final x = who == 'a' ? a : b;
    if (x.dead) return false;
    final c = x.c;
    final boxes = c == null ? const <BoxRecord>[] : [for (final n in c.page.nodes) if (n is BoxRecord) n];
    final before = c == null ? '' : writePage(c.page);
    switch (what) {
      case 'type' when boxes.isNotEmpty:
        final box = boxes[n % boxes.length];
        _type(x, box.id, before);
      case 'new' when c != null && boxes.length < 6:
        _type(x, c.createBoxAt(Bounds(10, 100.0 * boxes.length, 0, 0)).id, before);
      case 'undo' when c != null && c.canUndo:
        c.undo();
        did(x, before);
      case 'redo' when c != null && c.canRedo:
        c.redo();
        did(x, before);
      case 'remove' when boxes.length > 1:
        c!.delete(boxes[n % boxes.length].id);
        did(x, before);
      case 'settle' when c != null:
        final issues = [for (final i in c.issues()) if (i.conflict != null) i];
        if (issues.isEmpty) return false;
        final i = issues[n % issues.length];
        switch (n ~/ 7 % 4) {
          case 0:
            c.resolveKeepMine(i.boxId, conflict: i.conflict);
          case 1:
            i.conflict!.node == null ? c.resolveDelete(i.boxId, conflict: i.conflict) : c.resolveKeepTheirs(i.boxId, conflict: i.conflict);
          default:
            i.conflict!.node == null
                ? c.resolveKeepMine(i.boxId, conflict: i.conflict)
                : c.resolveKeepBoth(i.boxId, conflict: i.conflict);
        }
        did(x, before, settles: true);
      case 'rename' when !x.asked:
        attempt('rename', x.nb.rename(x.page, 'Title ${titles++}'));
      case 'save':
        final kept = {...x.unsaved};
        attempt('save', x.nb.flush().then((_) => x.unsaved.removeAll(kept)));
      case 'leave' when x.nb.currentId == x.page:
        final other = x.nb.tree.roots.where((p) => p.id != x.page).firstOrNull?.id;
        attempt('leave', other == null ? x.nb.createPage() : x.nb.open(other));
      case 'open' when x.nb.currentId != x.page && !x.asked:
        attempt('open', x.nb.open(x.page));
      case 'upload':
        final text = x.fileText;
        if (text == null || cloud.last == text) return false;
        cloud.add(text);
      case 'get' || 'older':
        final text = what == 'get' ? cloud.last : cloud[n % cloud.length];
        if (x.fileText == text) return false;
        _put(x, text);
        attempt('see', x.nb.filesChanged([x.d.file.path]));
      case 'copy' when x.fileText != null && x.fileText != cloud.last:
        final at = File('${x.d.pages.path}/${x.page}-DESKTOP-${++x.copies}.canvas')..writeAsStringSync(cloud.last);
        _brings(cloud.last);
        attempt('see the copy', x.nb.filesChanged([at.path]));
      case 'stopped' || 'restart' when !x.asked:
        x.answer();
        await _over(x.nb.prepareToExit());
        x.nb.dispose();
        await endedWork(x.nb);
        x.unsaved.clear();
        if (what == 'stopped') _put(x, cloud[n % cloud.length]);
        await x.begin();
      case 'kill' when !x.asked && x._killAt == null:
        if (n % 4 == 0) {
          x.kill();
        } else {
          x.killAfter(1 + n % 23);
        }
      case 'silent' when !x.silent:
        x.silent = true;
      case 'hang' when !x.hangs:
        x.hangs = true;
        x.store.at = n.isEven ? Stop.write : Stop.check;
      case 'answer' when x.silent || x.hangs:
        x.answer();
      // On the closed page a file comes, and an older one right after it.
      case 'passes' when !x.asked && !x.silent && !x.hangs && x.fileText != null:
        await _worksAndLeaves(x, n);
        for (final pick in [0, n]) {
          final text = _another(x, pick);
          if (x.dead || x.fileText == null || text == null) continue;
          _put(x, text);
          attempt('see', x.nb.filesChanged([x.d.file.path]));
          await quiet();
          if (!x.dead) x.noteFile();
        }
      // A file comes while the drive is silent, which answers later.
      case 'away' when !x.asked && !x.silent && !x.hangs && _another(x, n) != null:
        if (n % 3 > 0) await _worksAndLeaves(x, n);
        final text = _another(x, n);
        if (x.dead || text == null) return true;
        x.silent = true;
        _put(x, text);
        attempt('see', x.nb.filesChanged([x.d.file.path]));
        await pass(const Duration(seconds: 12));
        x.answer();
      case 'delete' when !x.asked && x._killAt == null:
        x.asked = true;
        // A page that is brought back starts a new record.
        for (final texts in [x.files, x.own, x.seen]) {
          texts.clear();
        }
        x.owed.clear();
        attempt('delete', x.nb.delete(x.page).then<void>((d) => x.deleted = d, onError: (Object e) {
          x.asked = false;
          throw e;
        }));
      case 'back' when x.deleted != null:
        final d = x.deleted!;
        x.deleted = null;
        attempt('undo the delete', x.nb.undoDelete(d).whenComplete(() => x.asked = false));
      case 'time':
        await pass(Duration(seconds: const [1, 4, 12, 35, 70][n % 5]));
      default:
        return false;
    }
    return true;
  }

  // The user types, or adds a box, and opens another page, which saves this one.
  Future<void> _worksAndLeaves(_Device x, int n) async {
    if (x.nb.currentId != x.page) return;
    if (x.c case final c?) {
      final boxes = [for (final b in c.page.nodes) if (b is BoxRecord) b];
      final before = writePage(c.page);
      if (n % 4 == 1 && boxes.length < 6) {
        _type(x, c.createBoxAt(Bounds(10, 100.0 * boxes.length, 0, 0)).id, before);
      } else if (n % 4 > 1 && boxes.isNotEmpty) {
        _type(x, boxes[n % boxes.length].id, before);
      }
      await _over(x.nb.flush());
      await quiet();
      if (x.dead) return;
      x.noteFile();
    }
    final other = x.nb.tree.roots.where((p) => p.id != x.page).firstOrNull?.id;
    await _over(other == null ? x.nb.createPage() : x.nb.open(other));
  }

  // A file for [x] that isn't there now: the other device's, or one that was here.
  String? _another(_Device x, int n) {
    final now = x.fileText;
    if (now == null) return null;
    final all = {?(x == a ? b : a).fileText, ...cloud, ...x.files}.where((t) => t != now).toList();
    return all.isEmpty ? null : all[n % all.length];
  }

  void _type(_Device x, String box, String before) {
    final text = 'T${typed.length}.';
    typed.add(text);
    boxOf[text] = box;
    x.d.box = box;
    x.d.type(text);
    did(x, before);
  }

  void _put(_Device x, String text) {
    _brings(text);
    final now = _tokens('${x.fileText ?? ''}${x.c == null ? '' : writePage(x.c!.page)}'), its = _tokens(text);
    displaced.addAll(now.difference(its));
    // A file that was here before brings nothing. Any other may be made from the
    // texts it lacks.
    if (x.files.contains(text)) {
      x.owed.addAll(_tokens(x.fileText ?? '').difference(its).intersection(x.own));
    } else {
      x.owed.clear();
    }
    // Known: a file that only lacks a box is a deletion, whatever is in the box here.
    for (final page in [?x.fileText, if (x.c != null) writePage(x.c!.page)]) {
      for (final n in readPage(page).nodes) {
        if (text.contains('"${n.id}"')) continue;
        // One that shows an earlier text of a box is an old file, which deletes nothing.
        if (x.files.contains(text) && x.own.containsAll(now) && its.difference(now).any((t) => x.own.contains(t) && page.contains('"${boxOf[t]}"'))) continue;
        everDeleted.add(n.id);
        lacked[x.name]!.add(n.id);
      }
    }
    File('${x.d.pages.path}/t.tmp')
      ..writeAsStringSync(text)
      ..renameSync(x.d.file.path);
  }

  // [work] is over; the clock goes on for it.
  Future<void> _over(Future<void> work) async {
    var done = false;
    Object? error;
    unawaited(work.then<void>((_) => done = true, onError: (Object e) {
      error = e;
      done = true;
    }));
    for (var i = 0; !done; i++) {
      if (i == 400) fail('timed out waiting for the work to end');
      await quiet();
      if (!done) await clock.forward(const Duration(milliseconds: 500), quiet);
    }
    if (error != null) trace.add('    ($error)');
  }

  Future<void> act(String s) async {
    io.blocking.clear();
    final silentThen = [for (final x in both) if (x.silent && !x.dead) x];
    if (await step(s)) {
      trace.add(s);
      await quiet();
      looksForBoxes();
      for (final x in both) {
        x.noteFile();
      }
      for (final x in both) {
        if (!x.dead) continue;
        trace.add('    (${x.name} was killed)');
        await x.restartDead();
      }
      await quiet();
      trace.add('    a ${_shows(a)} b ${_shows(b)}');
    }
    for (final x in silentThen) {
      if (!x.silent) continue;
      for (final call in io.blockingIn(x.d.pages.path)) {
        final frames = '${call.stack}'.split('\n').where((l) => l.contains('package:noted')).toList();
        if (frames.isEmpty) continue;
        blocked.add([for (final f in frames.take(6)) f.replaceFirst(RegExp(r'^#\d+ +'), '').replaceAll('package:noted/src/', '')].join(' < '));
      }
    }
  }

  String _shows(_Device x) {
    String page(String text) => '${[for (final n in readPage(text).nodes) textsOf(readPage(text), n.id)]}';
    final file = x.fileText;
    return '${file == null ? 'no file' : page(file)}${x.c == null ? '' : ' on screen ${page(writePage(x.c!.page))}'}';
  }

  String everything({bool screens = true}) => [
    for (final x in both) ...[
      for (final f in x.d.pages.listSync().whereType<File>()) f.readAsStringSync(),
      if (screens && x.c != null) writePage(x.c!.page),
    ],
  ].join('\n');

  String record() => [for (final x in both) x.d.kept].join('\n');
}

// Null when all is well.
Future<String?> _play(List<String> steps) async {
  final top = Directory.systemTemp.createTempSync('noted_safeguards');
  final m = _Model(top);
  final time = _Time(m.clock);
  m
    ..a = _Device('a', top, time, m)
    ..b = _Device('b', top, time, m);
  try {
    return await m.clock.run(() => countingIo(m.io, () => _run(m, steps)));
  } on Object catch (e, s) {
    return 'broke: $e\n${'$s'.split('\n').take(12).join('\n')}\n${m.trace.join('\n')}';
  } finally {
    debugAfterMoveAside = null;
    await m.clock.run(() async {
      for (final x in m.both) {
        if (x._store == null) continue;
        x.answer();
        if (!x.nb.disposedForTest) x.nb.dispose();
      }
      await m.clock.forward(const Duration(minutes: 1), m.quiet);
      for (final x in m.both) {
        if (x._store != null) await endedWork(x.nb).catchError((Object _) {});
      }
    });
    top.deleteSync(recursive: true);
  }
}

Future<String?> _run(_Model m, List<String> steps) async {
  final a = m.a, b = m.b;
  await a.begin();
  await a.d.newPage();
  m.typed.add('T0.');
  m.boxOf['T0.'] = a.d.box;
  a.d.type('T0.');
  await m._over(a.nb.flush());
  b.d
    ..page = a.d.page
    ..box = a.d.box;
  m.cloud.add(a.fileText!);
  b.d.file.writeAsStringSync(m.cloud.single);
  await b.begin();
  await m._over(b.nb.open(b.page));
  debugAfterMoveAside = (path) async {
    for (final x in m.both) {
      if (x.owns(path)) x.onMoveAside();
    }
  };

  for (final s in steps) {
    await m.act(s);
  }

  // Every drive answers, and what the user began ends.
  for (final x in m.both) {
    x._killAt = null;
    x.answer();
  }
  await m.pass(const Duration(seconds: 80));
  for (final x in m.both) {
    if (x.deleted case final d?) {
      await m._over(x.nb.undoDelete(d));
      x.deleted = null;
      m.trace.add('${x.name} back');
    }
  }
  await m.pass(const Duration(seconds: 80));
  m.trace.add('answered: a ${m._shows(a)} b ${m._shows(b)}');
  await m._over(Future.wait(m.running));

  String bad(String why) => '$why\n${m.trace.join('\n')}';
  String? textsGone() {
    final all = m.everything(), record = m.record();
    for (final t in m.typed) {
      if (all.contains(t) || (m.removedBy[t]?.isNotEmpty ?? false) || m.lostUnsaved.contains(t)) continue;
      // Only what a file or a choice took away may be in the record alone.
      if (record.contains(t) && (m.displaced.contains(t) || m.settled.contains(t))) continue;
      if (m.everDeleted.contains(m.boxOf[t]) && !all.contains('"${m.boxOf[t]}"')) continue;
      return bad('a text is gone: $t${m.settled.contains(t) ? ' (settled)' : ''}');
    }
    return null;
  }

  if (m.lostBox case final box?) return bad('a box is gone: $box');
  m.looksForBoxes();
  // Before anything else comes, and before a folder check: what each device made of
  // the files that came.
  bool goneBox(String t) => m.everDeleted.contains(m.boxOf[t]);
  for (final x in m.both) {
    final file = x.fileText ?? '';
    if (x.c case final c?) {
      final shown = _tokens(writePage(c.page)), there = _tokens(file);
      if (!shown.containsAll(there) || !there.containsAll(shown)) return bad('a file was not looked at: ${x.name}');
    }
    for (final t in x.owed) {
      if (file.contains(t) || goneBox(t) || (m.removedBy[t]?.isNotEmpty ?? false) || m.settled.contains(t)) continue;
      return bad('an older file was not repaired: $t on ${x.name}');
    }
    for (final t in x.seen) {
      if (file.contains(t) || x.d.kept.contains(t) || goneBox(t) || m.lostUnsaved.contains(t)) continue;
      return bad('a text is not in the record: $t on ${x.name}');
    }
  }
  if (textsGone() case final gone?) return gone;

  // Each gets the other's file until nothing changes.
  var writes = 0, agree = false;
  final given = <_Device, String>{};
  Future<void> rest(_Device x) async {
    var was = x.fileText;
    for (final s in const [1, 12, 65, 45]) {
      // A repair that had to wait is made at a folder check.
      if (s == 45) await m._over(x.nb.checkFolders());
      await m.pass(Duration(seconds: s));
      m.looksForBoxes();
      if (x.fileText != was) writes++;
      was = x.fileText;
    }
  }

  for (var i = 0; i < 12 && !agree; i++) {
    for (final (x, y) in [(a, b), (b, a)]) {
      final text = x.fileText;
      if (text == null) return bad('no page file: ${x.name} lost it');
      if (y.fileText != text) {
        final own = y.fileText;
        final files = [y.d.file.path];
        // Both changed: the sync client keeps the other file as a conflict copy.
        if (own != null && !m.cloud.contains(own) && own != given[y]) {
          files.add('${y.d.pages.path}/${y.page}-DESKTOP-${++y.copies}.canvas');
          File(files.last).writeAsStringSync(own);
        }
        m._put(y, text);
        given[y] = text;
        m.attempt('see', y.nb.filesChanged(files));
      }
      await rest(y);
      m.trace.add('synced to ${y.name}: a ${m._shows(a)} b ${m._shows(b)}');
    }
    given
      ..[a] = a.fileText!
      ..[b] = b.fileText!;
    agree = a.fileText == b.fileText;
  }
  if (!agree) return bad('the two never agree: after 12 rounds');
  if (writes > _mostWrites) return bad('too many writes: $writes');

  // The page is closed, so what recovery keeps for it is looked at and goes.
  final before = a.fileText;
  final waited = m.both.any((x) => x.nb.consumedCopiesForTest.isNotEmpty);
  for (final x in m.both) {
    if (x.nb.currentId == x.page) {
      final other = x.nb.tree.roots.where((p) => p.id != x.page).firstOrNull?.id;
      await m._over(other == null ? x.nb.createPage() : x.nb.open(other));
    }
    await m._over(x.nb.checkFolders());
    await m.pass(const Duration(minutes: 3));
  }
  if (a.fileText != before || b.fileText != before) {
    // Known, as before 0315: a merged copy that is looked at again (0183) is merged
    // again, over what was done to its boxes since.
    if (!waited) return bad('it goes on writing: nothing was done since they agreed');
  }
  for (final x in m.both) {
    final pending = await x.nb.pendingRecovery();
    if (pending.entries.isNotEmpty || pending.problems.isNotEmpty) return bad('recovery waits: ${x.name} ${pending.entries.length} ${pending.problems}');
    final left = await x.nb.recoveryStoreForTest!.list();
    if (left.entries.isNotEmpty) return bad('recovery is not empty: ${x.name} ${left.entries.map((e) => '${_tokens(e.pageText)} marked ${e.consumed != null}/${e.landed != null}')}');
    final copies = [for (final f in x.d.pages.listSync()) if (f.path.contains('-DESKTOP')) f.path];
    if (copies.isNotEmpty) return bad('a copy is left: ${x.name} $copies');
  }
  if (textsGone() case final gone?) return gone;
  if (m.lostBox case final box?) return bad('a box is gone: $box');
  final page = readPage(before!);
  for (final id in m.deletedBoxes.keys) {
    if (page.node(id) != null) return bad('a deleted box is back: $id');
  }
  if (m.blocked.isNotEmpty) _blockedCalls.addAll(m.blocked);
  return null;
}

// Every kind of call that blocked on a silent drive, over all runs.
final Set<String> _blockedCalls = {};
