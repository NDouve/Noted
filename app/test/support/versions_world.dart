// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The simulated world of the versions model: two or three devices, a drive that
// carries page files between them, people who act on the devices, and the judge
// (versions_judge.dart) who is told what they did and what can be seen.
//
// The drive knows files as text only. It delivers a file as it is now, late,
// twice, or an earlier one of the same page ([Delivery]). Where a device and the
// drive both changed a file since they last agreed, it does what a real one does:
// the drive's file stays and the device's becomes a conflict copy beside it. With
// [Plan.overwrites] the last upload wins instead.
//
// A run ends when the drive has delivered everything and each device has opened
// the pages, saved, restarted and opened them again, twice over with nothing
// changing ([VersionsWorld.finish]).

import 'versions_device.dart';
import 'versions_judge.dart';
import 'versions_page.dart';
import 'versions_steps.dart';
import 'versions_taken.dart';

/// A box a page starts with.
/// [other]: the words of a version it already asks about; none: it doesn't.
typedef StartBox = ({String id, String type, List<String> words, bool isSealed, List<String> other});

/// Makes the devices of a run, whose folders hold [pages] (by path) and are
/// started later.
typedef MakeDevices = Future<List<VersionsDevice>> Function(Plan plan, Map<String, List<StartBox>> pages);

/// One thing that happened in a run.
final class Happened {
  Happened(this.device, this.what, {this.delivery, this.isOpen = false, this.detail = ''});

  final int device;
  final String what;
  final Delivery? delivery;

  /// Whether a shared page was on screen there.
  final bool isOpen;
  String detail;

  /// Whether the older file that came was one this device never had.
  bool isForeign = false;

  @override
  String toString() =>
      '${'ABC'[device]} $what${delivery == null ? '' : ' [${delivery!.name}]'}${detail.isEmpty ? '' : ': $detail'}';
}

/// Where a word was on one device.
final class _Trace {
  _Trace(this.first);

  final int first;
  int last = 0;
  String box = '';
  String type = '';
}

// What one step for Undo put into and took out of each box, and the box it made or
// deleted.
typedef _Step = ({Map<String, Set<String>> added, Map<String, Set<String>> took, String? made, String? deleted});

/// A finding with where it began.
final class Attributed {
  const Attributed(this.finding, this.step, this.group, {this.isContested = false});

  final Finding finding;

  /// The first step after which the word was nowhere on its device, or null.
  final int? step;
  final String group;

  /// Whether the word is owed only because somebody chose it while somebody
  /// else took it away.
  final bool isContested;
}

final class RunResult {
  const RunResult(this.findings, this.log, {this.acts = const {}});

  final List<Attributed> findings;
  final List<Happened> log;

  /// How often a step of each kind did something, and how often one was planned.
  final Map<StepKind, (int, int)> acts;

  /// How often each thing was done, for what the runs cover.
  Map<String, int> get did {
    final out = <String, int>{};
    for (final h in log) {
      if (h.detail == 'nothing') continue;
      final what = h.delivery == null ? h.what : '${h.what} ${h.delivery!.name}';
      out[what] = (out[what] ?? 0) + 1;
    }
    return out;
  }

  bool has(Kind kind) => findings.any((f) => f.finding.kind == kind);
  bool get breaksRule => findings.any((f) => f.finding.kind.breaksRule);
  bool get fails => findings.any((f) => f.finding.kind.failsRun);

  /// Whether every loss is of a word one person chose and another took away.
  bool get isContested => breaksRule && !findings.any((f) => f.finding.kind.breaksRule && !f.isContested);
  Set<Kind> get kinds => {for (final f in findings) f.finding.kind};

  /// The kind and the group of the first loss, by step.
  Attributed? get firstLoss {
    final all = [for (final f in findings) if (f.finding.kind.breaksRule) f]
      ..sort((a, b) => (a.step ?? 1 << 30).compareTo(b.step ?? 1 << 30));
    return all.firstOrNull;
  }

  /// The first loss, or else the first thing a run fails for.
  Attributed? get firstFault => firstLoss ?? findings.where((f) => f.finding.kind.failsRun).firstOrNull;

  String describe() => [
    for (final (i, h) in log.indexed) '  $i $h',
    for (final f in findings) '  => ${f.finding}${f.step == null ? '' : ' at ${f.step}'} | ${f.group}${f.isContested ? ' (chosen, and taken away elsewhere)' : ''}',
  ].join('\n');
}

final class VersionsWorld {
  VersionsWorld._(this.plan, this.devices, this._open);

  final Plan plan;
  final List<VersionsDevice> devices;
  final OpenSealed? _open;

  final Map<String, VersionsJudge> judges = {};
  final List<Happened> log = [];
  final List<Attributed> _faults = [];

  // The drive: its files, every text it had of a page, and by device what the two
  // last agreed on and what is on its way.
  final Map<String, String> drive = {};
  final Map<String, List<String>> _history = {};
  late final List<Map<String, String?>> _agreed = [for (final _ in devices) {}];
  late final List<Map<String, String>?> _onItsWay = [for (final _ in devices) null];
  // What each file's writer knew.
  final Map<String, Map<String, int>> _vectors = {};

  // The time each file was written, by its writer's clock.
  final Map<String, DateTime> _times = {};

  // By page, what files that came out of turn took.
  late final Map<String, TakenWords> _taken = {for (final page in judges.keys) page: TakenWords()};

  // What came to each device since it last had nothing left to do, and the files
  // that Noted hasn't read into the page yet.
  late final List<List<({PageView file, String page, bool wasHere, DateTime? time})>> _came = [for (final _ in devices) []];
  late final List<Map<String, String>> _unread = [for (final _ in devices) {}];

  // The files each device had at some time.
  late final List<Set<String>> _had = [for (final _ in devices) {}];

  // The steps Undo and Redo have on the open page of each device, as its person
  // knows them.
  late final List<List<_Step>> _undoable = [for (final _ in devices) []];
  late final List<List<_Step>> _redoable = [for (final _ in devices) []];

  // What the person typed in each encrypted box there, which is no such step.
  late final List<Map<String, Set<String>>> _unstepped = [for (final _ in devices) {}];

  // The titles a person gave on each device.
  late final List<Set<String>> _titles = [for (final _ in devices) {}];

  // With one person: who used a device last, and the questions there were at the
  // start and that nobody answered, by device.
  int _at = 0;
  late final List<Set<String>> _unanswered = [for (final _ in devices) {}];
  final Set<String> _atStart = {};
  final Set<String> _asked = {};
  late final List<bool> _blocked = [for (final _ in devices) false];
  late final List<Map<String, _Trace>> _traces = [for (final _ in devices) {}];
  late final List<List<int>> _restarts = [for (final _ in devices) []];
  // The last thing a person did to a box, by step.
  final Map<String, List<(int, String)>> _touched = {};
  final Map<StepKind, (int, int)> _acts = {};
  int _wordCount = 0;
  int _boxCount = 0;

  static const noteBox = 'aa00000000000001';
  static const codeBox = 'aa00000000000002';
  static const encryptedBox = 'aa00000000000003';
  static const sealedBox = 'aa00000000000004';

  /// A world where every device has the same pages and has just started.
  static Future<VersionsWorld> start(Plan plan, MakeDevices make, {OpenSealed? open}) async {
    var n = 0;
    String w() => 'wA${n++}x';
    List<StartBox> boxes(String suffix) => [
      (id: noteBox.replaceRange(2, 3, suffix), type: 'note', words: [w(), w()], isSealed: false, other: const []),
      (
        id: codeBox.replaceRange(2, 3, suffix),
        type: 'code',
        words: [w(), w()],
        isSealed: false,
        other: [if (plan.hasQuestion) w()],
      ),
      if (plan.boxes & 1 != 0) (id: encryptedBox.replaceRange(2, 3, suffix), type: 'encrypted', words: [w()], isSealed: false, other: const []),
      if (plan.boxes & 2 != 0) (id: sealedBox.replaceRange(2, 3, suffix), type: 'note', words: [w()], isSealed: true, other: const []),
    ];
    final pages = {
      'p/$firstPage.canvas': boxes('0'),
      if (plan.hasSecondPage) 'p/$secondPage.canvas': boxes('1'),
    };
    final world = VersionsWorld._(plan, await make(plan, pages), open).._wordCount = n;
    for (final MapEntry(key: path, value: list) in pages.entries) {
      final judge = world.judges[pageOfPath(path)] = VersionsJudge();
      judge
        ..act('A', typed: [for (final b in list) ...b.words, for (final b in list) ...b.other])
        ..quiet('A');
      final text = world.devices.first.read(path)!;
      world._atStart.addAll(world._questions(world._read(text)));
      world.drive[path] = text;
      world._history[pageOfPath(path)] = [text];
      world._vectors[text] = judge.vectorOf('A');
      for (final (i, d) in world.devices.indexed) {
        world._agreed[i][path] = text;
        world._unanswered[i].addAll(world._atStart);
        judge.received(d.name, judge.vectorOf('A'));
      }
    }
    for (final (i, d) in world.devices.indexed) {
      await world._happens(i, 'start', () async {
        await d.start();
        await d.open(firstPage);
      });
    }
    return world;
  }

  // What can be seen ----------------------------------------------------------

  // A text is looked at many times.
  final Map<String, PageView> _views = {};
  PageView _read(String text) => _views[text] ??= PageView.read(text, open: _open);

  /// The page on screen of device [d], or an empty one.
  PageView screen(int d) => switch (devices[d].screen()) {
    final text? => _read(text),
    _ => PageView.empty,
  };

  VersionsJudge? _judgeOn(int d) => judges[devices[d].openPage];

  Iterable<String> _pathsOf(int d, String page) => devices[d].paths.where((p) => pageOfPath(p) == page);

  // What device [d] shows of [page]: the screen when it is open there, else its files.
  List<PageView> _viewsOf(int d, String page) => devices[d].openPage == page && devices[d].screen() != null
      ? [screen(d)]
      : [for (final p in _pathsOf(d, page)) _read(devices[d].read(p)!)];

  // Each version the page offers, by its box and its own words.
  Iterable<String> _questions(PageView v) => [
    for (final b in v.boxes)
      for (final o in PageView([b]).versions) '${b.id} ${(o.own.toList()..sort()).join(' ')}${o.isDeletion ? 'deleted' : ''}',
  ];

  // Each question on device [d] that wasn't there at the start, or was answered.
  void _lookForQuestions(int d) {
    for (final page in judges.keys) {
      for (final q in _viewsOf(d, page).expand(_questions)) {
        if (_unanswered[d].contains(q) || !_asked.add(q)) continue;
        log.last.detail += ' ASKED $q';
        final last = _touched[q.split(' ').first]?.last.$2 ?? 'none';
        final [box, ...what] = q.split(' ');
        final kind = kindOfQuestion(
          isDeletion: what.join() == 'deleted',
          boxTime: _viewsOf(d, page).map((v) => v.box(box)?.time).nonNulls.firstOrNull,
          without: [for (final f in _came[d]) if (f.page == page && f.file.box(box) == null) (wasHere: f.wasHere, time: f.time)],
        );
        _faults.add(
          Attributed(
            Finding(kind, place: devices[d].name, note: q),
            log.length - 1,
            'asked | ${log.last.what} | last act $last',
          ),
        );
      }
    }
  }

  // What a box on screen doesn't ask any more is answered.
  void _forget(int d) {
    final v = screen(d);
    final shown = _questions(v).toSet();
    _unanswered[d].removeWhere((q) => !shown.contains(q) && v.box(q.split(' ').first) != null);
  }

  // Steps ---------------------------------------------------------------------

  String _word(int d) => 'w${devices[d].name}${_wordCount++}x';
  String _box(int d) => 'bb${'abc'[d]}${(_boxCount++).toString().padLeft(13, '0')}';

  // Runs [body] as one thing that happens on device [d], then looks at the device.
  Future<void> _happens(
    int d,
    String what,
    Future<void> Function() body, {
    Delivery? delivery,
    bool isQuiet = true,
  }) async {
    log.add(Happened(d, what, delivery: delivery, isOpen: judges.containsKey(devices[d].openPage)));
    try {
      await body();
    } on Object catch (e, s) {
      _refused('$what threw $e\n${'$s'.split('\n').take(6).join('\n')}', d);
    }
    if (isQuiet) await quietly(d);
    await _look(d, isIdle: isQuiet && !_blocked[d]);
  }

  void _refused(String why, int d) {
    log.last.detail += ' REFUSED ${why.split('\n').first}';
    _faults.add(Attributed(Finding(Kind.refused, place: devices[d].name, note: why), log.length - 1, log.last.what));
  }

  /// Device [d] finishes what it has to do; what was done there is then safe,
  /// unless its folders can't be written and the page wasn't left.
  Future<void> quietly(int d, {bool isLeft = false}) async {
    if (!devices[d].isRunning) return;
    final left = await devices[d].quiet();
    if (left != null) _refused('never idle: $left', d);
    if (_blocked[d] && !isLeft) return;
    _credit(d, isIdle: true);
    for (final MapEntry(key: page, value: judge) in judges.entries) {
      judge.quiet(devices[d].name);
      for (final v in _viewsOf(d, page)) {
        judge.shown(devices[d].name, v.all);
      }
    }
  }

  // What Noted on device [d] read into the page is known there. A file of the page
  // in the other folder may be one it only lists: that shows once it is idle.
  void _credit(int d, {required bool isIdle}) {
    final device = devices[d];
    if (!device.isRunning || _unread[d].isEmpty) return;
    final listed = device.listed.toSet();
    _unread[d].removeWhere((path, text) {
      final isSecond = device.read(path.startsWith('p/') ? 'b/${path.substring(2)}' : 'p/${path.substring(2)}') != null;
      if (listed.contains(path) || (!isIdle && isSecond)) return false;
      if (_vectors[text] case final vector?) judges[pageOfPath(path)]!.received(device.name, vector);
      return true;
    });
  }

  // What device [d] has of each page now: on screen, in its files and its lists.
  Future<void> _observe(int d, {required bool isIdle}) async {
    _credit(d, isIdle: isIdle);
    final kept = [for (final t in await devices[d].kept()) _read(t)];
    for (final MapEntry(key: page, value: taken) in _taken.entries) {
      taken.sees(devices[d].name, isIdle: isIdle, shows: _viewsOf(d, page), {
        for (final v in [..._viewsOf(d, page), for (final p in _pathsOf(d, page)) _read(devices[d].read(p)!), ...kept]) ...v.all,
      });
    }
  }

  // Notes who knew what when the files of device [d] were written.
  void _noteFiles(int d) {
    _credit(d, isIdle: false);
    for (final path in devices[d].paths) {
      final judge = judges[pageOfPath(path)];
      if (judge == null) continue;
      final text = devices[d].read(path)!;
      _had[d].add(text);
      _taken[pageOfPath(path)]!.has(devices[d].name, text, _read(text));
      if (devices[d].timeOf(path) case final time?) _times[text] ??= time;
      _vectors[text] ??= judge.vectorOf(devices[d].name);
    }
  }

  // Notes what device [d] has now, and each word's last step there.
  Future<void> _look(int d, {required bool isIdle}) async {
    final device = devices[d];
    for (final e in device.takeErrors()) {
      _refused(e, d);
    }
    await _observe(d, isIdle: isIdle);
    _noteFiles(d);
    final now = log.length - 1;
    void saw(PageView v) {
      for (final w in v.title) {
        (_traces[d][w] ??= _Trace(now))
          ..last = now
          ..type = titleBox;
      }
      for (final b in v.boxes) {
        for (final w in b.all) {
          (_traces[d][w] ??= _Trace(now))
            ..last = now
            ..box = b.id
            ..type = b.isSealed ? 'sealed' : b.type;
        }
      }
    }

    for (final page in judges.keys) {
      for (final p in _pathsOf(d, page)) {
        saw(_read(device.read(p)!));
      }
      if (device.openPage == page) saw(screen(d));
    }
    for (final t in await device.kept()) {
      saw(_read(t));
    }
    if (plan.isAlone) _lookForQuestions(d);
    if (isIdle) _came[d].clear();
  }

  // A step Undo can take back: what it did to each box.
  void _did(
    int d, {
    Map<String, Set<String>> added = const {},
    Map<String, Set<String>> took = const {},
    String? made,
    String? deleted,
  }) {
    _undoable[d].add((added: added, took: took, made: made, deleted: deleted));
    _redoable[d].clear();
  }

  // The person typed [word] in [was], over [over].
  void _typed(int d, BoxView was, String word, [Set<String> over = const {}]) {
    if (was.type == 'noted.encrypted') {
      (_unstepped[d][was.id] ??= {}).add(word);
    } else {
      _did(d, added: {was.id: {word}}, took: {was.id: over});
    }
  }

  void _touch(String box, String what) => (_touched[box] ??= []).add((log.length - 1, what));

  // Runs [change] on box [box] of the open page as a person's act. [tell] tells
  // the judge, with the box before and after.
  Future<bool> _person(
    int d,
    String what,
    String box,
    bool Function() change,
    void Function(VersionsJudge judge, BoxView? before, PageView after) tell, {
    required bool isQuiet,
  }) async {
    var done = false;
    await _happens(d, what, isQuiet: isQuiet, () async {
      final before = screen(d).box(box);
      done = change();
      log.last.detail = done ? _short(box) : 'nothing';
      if (!done) return;
      _touch(box, what);
      tell(_judgeOn(d)!, before, screen(d));
      _forget(d);
    });
    return done;
  }

  static String _short(String box) => 'box ${box.replaceFirst(RegExp('0{4,}'), '..')}';

  /// Types a new word at the end of [box]; the word, or null when it couldn't.
  /// [commits]: in how many changes, all within one editing session.
  Future<String?> type(int d, String box, {int how = 0, int commits = 1, bool isQuiet = true}) async {
    final word = _word(d);
    final ok = await _person(d, 'type', box, () => devices[d].typeAtEnd(box, word, how, commits: commits), isQuiet: isQuiet, (
      j,
      was,
      _,
    ) {
      j.act(devices[d].name, typed: [word], box: box);
      _typed(d, was!, word);
      log.last.detail += ' +$word';
    });
    return ok ? word : null;
  }

  /// Types a new word over old ones in [box] ([how] 0: over all of it).
  Future<String?> typeOver(int d, String box, {int how = 0, int commits = 1, bool isQuiet = true}) async {
    final word = _word(d);
    final ok = await _person(d, 'typeOver', box, () => devices[d].typeOver(box, word, how, commits: commits), isQuiet: isQuiet, (
      j,
      was,
      now,
    ) {
      final over = was!.words.toSet().difference({...?now.box(box)?.words});
      j.act(devices[d].name, typed: [word], removed: over, box: box);
      _typed(d, was, word, over);
      log.last.detail += ' +$word -${over.join(' -')}';
    });
    return ok ? word : null;
  }

  Future<String> insert(int d, BoxKind kind, {bool isQuiet = true}) async {
    final (word, box) = (_word(d), _box(d));
    await _person(d, 'insert', box, () => devices[d].insert(box, kind, word), isQuiet: isQuiet, (j, _, _) {
      j.act(devices[d].name, typed: [word], box: box);
      _did(d, added: {box: {word}}, made: box);
      log.last.detail += ' ${kind.name} +$word';
    });
    return box;
  }

  Future<void> delete(int d, String box, {bool isQuiet = true}) =>
      _person(d, 'delete', box, () => devices[d].delete(box), isQuiet: isQuiet, (j, was, _) {
        j.act(devices[d].name, removed: was!.all, box: box);
        _did(d, took: {box: was.all}, deleted: box);
        log.last.detail += ' -${was.all.join(' -')}';
      });

  Future<void> move(int d, String box, {int how = 0, bool isQuiet = true}) =>
      _person(d, 'move', box, () => devices[d].move(box, how), isQuiet: isQuiet, (_, _, _) {});

  Future<void> encrypt(int d, String box, {bool isQuiet = true}) {
    final next = _box(d);
    return _person(d, 'encrypt', box, () => devices[d].encrypt(box, next), isQuiet: isQuiet, (j, was, _) {
      // The words moved to a box of their own; a device that typed meanwhile
      // still has them in the old one. It took two steps.
      j.copied(was!.all, from: box, to: next, by: j.act(devices[d].name), leaves: true);
      _did(d, added: {next: was.all}, made: next);
      _did(d, took: {box: was.all}, deleted: box);
      _touch(next, 'encrypt');
    });
  }

  Future<void> seal(int d, String box, {bool isQuiet = true}) {
    final next = _box(d);
    return _person(d, 'seal', box, () => devices[d].seal(box, next), isQuiet: isQuiet, (j, was, _) {
      j.copied(was!.all, from: box, to: next, by: j.act(devices[d].name), leaves: true);
      _touch(next, 'seal');
    });
  }

  /// Answers the dialog's question about [box]; false when it doesn't ask one,
  /// or doesn't offer [choice].
  Future<bool> settle(int d, String box, Choice choice, {bool isQuiet = true}) async {
    final q = devices[d].questionOf(box);
    if (q == null || !q.choices.contains(choice)) return false;
    final word = choice == Choice.merge ? _word(d) : '';
    final there = {for (final b in screen(d).boxes) b.id};
    return _person(d, 'settle ${choice.name}', box, () => devices[d].settle(box, choice, word), isQuiet: isQuiet, (
      j,
      was,
      now,
    ) {
      final name = devices[d].name;
      final here = was!.words.toSet();
      final other = was.versions[q.version].own;
      switch (choice) {
        case Choice.keepThis:
          j.act(name, chosen: here, removed: other, inDialog: true, box: box);
          _did(d, took: {box: other.difference(here)});
        case Choice.keepOther:
          j.act(name, chosen: other, removed: here, inDialog: true, box: box);
          _did(d, took: {box: here.difference(other)});
        case Choice.placeBoth:
          final by = j.act(name, chosen: here.union(other), box: box);
          j.mayStandTwice(here);
          final moved = other.difference(here);
          final next = now.boxes.where((b) => !there.contains(b.id)).firstOrNull;
          if (next != null) j.copied(moved, from: box, to: next.id, by: by, leaves: true);
          j.mayStandTwice(other);
          _did(d, added: {if (next != null) next.id: next.all}, took: {box: moved}, made: next?.id);
        case Choice.merge:
          j.act(name, chosen: here.union(other), typed: [word], box: box);
          _did(d, added: {box: {word}});
        case Choice.deleteIt:
          j.act(name, removed: here, inDialog: true, box: box);
          _did(d, took: {box: here}, deleted: box);
        case Choice.keepBox:
          j.act(name, chosen: here, box: box);
          _did(d);
      }
      log.last.detail += ' this: ${here.join(' ')} | other: ${other.join(' ')}';
    });
  }

  Future<void> undo(int d, {bool isQuiet = true}) => _back(d, 'undo', devices[d].undo, isQuiet, _undoable[d], _redoable[d]);
  Future<void> redo(int d, {bool isQuiet = true}) => _back(d, 'redo', devices[d].redo, isQuiet, _redoable[d], _undoable[d]);

  Future<void> _back(int d, String what, bool Function() press, bool isQuiet, List<_Step> from, List<_Step> to) =>
      _happens(d, what, isQuiet: isQuiet, () async {
        final was = screen(d);
        if (_judgeOn(d) == null || !press()) {
          log.last.detail = 'nothing';
          return;
        }
        final now = screen(d);
        Set<String> live(PageView v, String box) => {...?v.box(box)?.words};
        final (before, after) = (was.byBox, now.byBox);
        final boxes = {...before.keys, ...after.keys};
        final went = {for (final b in boxes) b: {...?before[b]}.difference({...?after[b]})};
        final came = {for (final b in boxes) b: {...?after[b]}.difference({...?before[b]})};
        // The step that was taken back (or done again): the last one that explains
        // some of what changed. Those above it have no step in the app.
        bool explains(_Step s) => boxes.any(
          (b) => s.added[b]?.any((what == 'undo' ? went : came)[b]!.contains) == true ||
              s.took[b]?.any((what == 'undo' ? came : went)[b]!.contains) == true,
        );
        // Where a whole box went, the one that made it, or for Redo deleted it.
        String? boxOf(_Step s) => what == 'undo' ? s.made : s.deleted;
        final whole = from.lastIndexWhere((s) => before.containsKey(boxOf(s)) && !after.containsKey(boxOf(s)));
        // Where one came back, maybe with none of the words the step knows.
        String? backOf(_Step s) => what == 'undo' ? s.deleted : s.made;
        final cameBack = from.lastIndexWhere((s) => !before.containsKey(backOf(s)) && after.containsKey(backOf(s)));
        final at = whole >= 0
            ? whole
            : cameBack >= 0
            ? cameBack
            : from.lastIndexWhere(explains);
        final step = at < 0 ? null : from[at];
        if (step != null) {
          from.removeRange(at, from.length);
          to.add(step);
        }
        // Only what that step put there (or takes away): an Undo that takes
        // anything else with it lost it.
        final its = (what == 'undo' ? step?.added : step?.took) ?? const {};
        // What was typed in an encrypted box since it was made, or since Undo brought
        // it back, goes with the box, when the opposite brings it back.
        final box = whole >= 0 ? was.box(boxOf(step!)!) : null;
        var withBox = <String>{};
        if (box != null && box.type == 'noted.encrypted') {
          withBox = went[box.id]!.difference({...?its[box.id]}).intersection({...?_unstepped[d][box.id]});
          if (withBox.isNotEmpty) {
            final (back, again) = what == 'undo' ? (devices[d].redo, devices[d].undo) : (devices[d].undo, devices[d].redo);
            back();
            withBox = withBox.intersection({...?screen(d).box(box.id)?.all});
            again();
            if (screen(d).box(box.id) != null) _refused('the box stays after $what, its opposite and $what', d);
          }
        }
        for (final b in boxes) {
          _judgeOn(d)!.undid(
            devices[d].name,
            box: b,
            away: live(was, b).difference(live(now, b)),
            back: const {},
            gone: {
              for (final w in went[b]!.intersection({...?its[b]}))
                // What was moved into a box that goes must be back where it was.
                if (what == 'redo' || b != step?.made || now.all.contains(w) || !_judgeOn(d)!.isStillMovedTo(w, b)) w,
            },
            withBox: b == box?.id ? withBox : const {},
          );
        }
        for (final b in boxes) {
          _judgeOn(d)!.undid(
            devices[d].name,
            box: b,
            away: const {},
            // What the page showed all along wasn't brought back.
            back: came[b]!.difference(was.all),
            moved: came[b]!.intersection(was.all),
            gone: const {},
          );
          if (went[b]!.isNotEmpty || came[b]!.isNotEmpty) _touch(b, what);
        }
        final shown = _questions(now).toSet();
        _forget(d);
        for (final u in _unanswered) {
          u.addAll(_atStart.intersection(shown));
        }
        log.last.detail = '+${now.all.difference(was.all).join(' +')} -${was.all.difference(now.all).join(' -')}';
      });

  Future<void> open(int d, String page, {bool isQuiet = true}) => _happens(
    d,
    page == homePage ? 'leave' : 'open',
    isQuiet: isQuiet,
    () async {
      if (devices[d].openPage == page) {
        log.last.detail = 'nothing';
        return;
      }
      await devices[d].open(page);
      _undoable[d].clear();
      _redoable[d].clear();
      await quietly(d, isLeft: true);
    },
  );

  Future<void> leave(int d, {bool isQuiet = true}) => open(d, homePage, isQuiet: isQuiet);

  /// Moves [page] to the other folder; whether it is there now.
  Future<bool> movePage(int d, String page, {bool isQuiet = true}) async {
    var done = false;
    await _happens(d, 'movePage', isQuiet: isQuiet, () async {
    final was = _pathsOf(d, page).toList();
    final said = await devices[d].moveAcross(page);
    done = said && was.isNotEmpty && _pathsOf(d, page).any((p) => p[0] != was.first[0]);
    // What Noted says it moved is in the other folder.
    if (said && !done) _refused('the page did not move', d);
    log.last.detail += done ? page.substring(14) : 'nothing';
    for (final v in _viewsOf(d, page)) {
      for (final b in v.boxes) {
        _touch(b.id, 'movePage');
      }
    }
    });
    return done;
  }

  /// Gives [page] a title that is a new word.
  Future<void> rename(int d, String page, {bool isQuiet = true}) => _happens(d, 'rename', isQuiet: isQuiet, () async {
    final word = _word(d);
    // The new title is for every one this device showed, or was given.
    final was = {for (final w in judges[page]!.words) if (_traces[d][w]?.type == titleBox || _titles[d].contains(w)) w};
    if (!await devices[d].rename(page, 'Shared $word')) {
      log.last.detail = 'nothing';
      return;
    }
    judges[page]!.act(devices[d].name, typed: [word], removed: was, box: titleBox, isTitle: true);
    _titles[d].add(word);
    log.last.detail = '${page.substring(14)} +$word -${was.join(' -')}';
  });

  /// Another program on device [d] adds a text of its own to the file of [page].
  Future<void> outside(int d, String page, {bool isQuiet = true}) => _happens(d, 'outside', isQuiet: isQuiet, () async {
    final path = _pathsOf(d, page).firstOrNull;
    if (path == null) {
      log.last.detail = 'nothing';
      return;
    }
    _noteFiles(d);
    final (word, box) = (_word(d), _box(d));
    judges[page]!.act(devices[d].name, typed: [word], box: box);
    devices[d].put(path, devices[d].withOutsideText(devices[d].read(path)!, box, word));
    _touch(box, 'outside');
    log.last.detail = '$path +$word';
    _noteFiles(d);
    await devices[d].arrived([path]);
  });

  Future<void> save(int d) => _happens(d, 'save', () async {});

  Future<void> wait(int d, Duration time) => _happens(d, 'wait', () => devices[d].pass(time));

  /// The page folders of device [d] can't be written, or can again.
  Future<void> block(int d, {required bool isBlocked}) => _happens(d, isBlocked ? 'block' : 'unblock', () async {
    _blocked[d] = isBlocked;
    devices[d].isBlocked = isBlocked;
    if (!isBlocked) await devices[d].pass(const Duration(minutes: 2));
  });

  /// Quits device [d] in order and starts it again; [whileOff] comes meanwhile.
  Future<void> restart(int d, {Delivery? whileOff, int pick = 0, bool keepsTime = false, bool opens = true}) =>
      _happens(d, 'restart', delivery: whileOff, () async {
        final page = devices[d].openPage;
        await quietly(d);
        await devices[d].stop();
        for (final MapEntry(key: id, value: judge) in judges.entries) {
          judge.quiet(devices[d].name);
          for (final v in _viewsOf(d, id)) {
            judge.shown(devices[d].name, v.all);
          }
        }
        await _comeBack(d, page, whileOff, pick, keepsTime, opens);
      });

  /// Ends device [d] without saving, during [during], and starts it again.
  Future<void> crash(
    int d, {
    During during = During.nothing,
    int operations = 0,
    bool doesLast = false,
    Delivery? whileOff,
    int pick = 0,
    bool keepsTime = false,
    bool opens = true,
  }) => _happens(d, 'crash ${during.name}', delivery: whileOff, () async {
    final page = devices[d].openPage;
    await devices[d].crash(during, operations, doesLast: doesLast);
    await _comeBack(d, page, whileOff, pick, keepsTime, opens);
    final left = await devices[d].quiet();
    if (left != null) _refused('never idle: $left', d);
    _credit(d, isIdle: true);
    final kept = await devices[d].kept();
    for (final MapEntry(key: id, value: judge) in judges.entries) {
      final views = _viewsOf(d, id);
      judge.crashed(
        devices[d].name,
        live: {for (final v in views) ...v.live.keys},
        offered: {for (final v in views) ...v.offered},
        boxes: {for (final v in views) ...v.boxes.map((b) => b.id)},
        hasKept: kept.isNotEmpty,
      );
    }
  });

  Future<void> _comeBack(int d, String? page, Delivery? whileOff, int pick, bool keepsTime, bool opens) async {
    if (whileOff != null) await _deliver(d, whileOff, pick, keepsTime);
    _restarts[d].add(log.length - 1);
    _undoable[d].clear();
    _redoable[d].clear();
    await devices[d].start();
    if (opens && page != null) await devices[d].open(page);
  }

  // The drive -----------------------------------------------------------------

  /// The drive and device [d] bring each other up to date, as [delivery] says.
  /// [pick]: which earlier file is put back; [keepsTime]: with the time it had.
  Future<void> deliver(
    int d, {
    Delivery delivery = Delivery.current,
    int pick = 0,
    bool keepsTime = false,
    bool isQuiet = true,
  }) => _happens(d, 'deliver', delivery: delivery, isQuiet: isQuiet, () => _deliver(d, delivery, pick, keepsTime));

  Future<void> _deliver(int d, Delivery delivery, int pick, bool keepsTime) async {
    _noteFiles(d);
    switch (delivery) {
      case Delivery.current:
        await _sync(d);
      case Delivery.late:
        // Taken from the drive now, and here only at the next late delivery.
        if (_onItsWay[d] case final files?) {
          _onItsWay[d] = null;
          await _sync(d, asOf: files);
        } else {
          _onItsWay[d] = Map.of(drive);
          log.last.detail = 'on its way';
        }
      case Delivery.twice:
        final before = Map.of(_agreed[d]);
        final came = await _sync(d);
        await quietly(d);
        await _observe(d, isIdle: !_blocked[d] && devices[d].isRunning);
        _noteFiles(d);
        // The client doesn't remember that it brought these.
        for (final path in came) {
          _agreed[d][path] = before[path];
        }
        await _sync(d);
      case Delivery.older:
        await _older(d, pick, keepsTime);
    }
  }

  // An earlier file of a page is put in place of the one on device [d].
  Future<void> _older(int d, int pick, bool keepsTime) async {
    final all = [
      for (final path in devices[d].paths)
        if (judges.containsKey(pageOfPath(path)))
          for (final text in _history[pageOfPath(path)]!)
            if (text != devices[d].read(path)) (path, text),
    ];
    if (all.isEmpty) {
      log.last.detail = 'nothing';
      return;
    }
    final (path, text) = all[pick % all.length];
    await _putBack(d, path, text, keepsTime);
  }

  /// [text], an earlier file of its page, is put at [path] on device [d].
  Future<void> older(int d, String path, String text, {bool keepsTime = false, bool isQuiet = true}) =>
      _happens(d, 'deliver', delivery: Delivery.older, isQuiet: isQuiet, () => _putBack(d, path, text, keepsTime));

  Future<void> _putBack(int d, String path, String text, bool keepsTime) async {
    if (!_had[d].contains(text)) log.last.isForeign = true;
    log.last.detail += ' older $path${keepsTime ? ', its old time' : ''} (${_read(text).all.join(' ')})';
    _put(d, path, text, keepsTime ? _times[text] : null, Turn.outOfTurn);
    if (devices[d].isRunning) await devices[d].arrived([path]);
  }

  void _put(int d, String path, String? text, DateTime? time, Turn turn) {
    final page = pageOfPath(path);
    final wasHere = text != null && !_had[d].add(text);
    final showed = _viewsOf(d, page);
    devices[d].put(path, text, time: time);
    _unread[d].remove(path);
    if (text == null || !judges.containsKey(page)) return;
    _unread[d][path] = text;
    _taken[page]!.came(devices[d].name, text, _read(text), turn, showed: showed, time: devices[d].timeOf(path));
    _came[d].add((file: _read(text), page: page, wasHere: wasHere, time: devices[d].timeOf(path)));
  }

  void _upload(int d, String path, String? text) {
    log.last.detail += ' up:${path.replaceFirst('00000000000000', '..')}';
    if (text == null) {
      drive.remove(path);
    } else {
      drive[path] = text;
      final history = _history[pageOfPath(path)]!;
      if (!history.contains(text)) history.add(text);
    }
  }

  // Device [d] and the drive ([asOf]: as it was) agree on every file; the paths
  // that came to the device.
  Future<List<String>> _sync(int d, {Map<String, String>? asOf}) async {
    final device = devices[d];
    final agreed = _agreed[d];
    final from = asOf ?? drive;
    final came = <String>[];
    final turn = asOf != null
        ? Turn.outOfTurn
        : plan.overwrites
        ? Turn.overwriting
        : Turn.ordinary;
    void bring(String path, String? text) {
      _put(d, path, text, _times[text], turn);
      agreed[path] = text;
      came.add(path);
    }

    for (final path in ({...device.paths, ...from.keys, ...agreed.keys}.toList()..sort())) {
      if (!judges.containsKey(pageOfPath(path))) continue;
      final (here, there, last) = (device.read(path), from[path], agreed[path]);
      if (here == there) {
        agreed[path] = here;
      } else if (here == null && last != null && !device.isRunning) {
        // A save cut short has the file aside; the drive waits for the app.
      } else if (here == last) {
        bring(path, there);
      } else if (there == last) {
        if (asOf != null) continue;
        _upload(d, path, here);
        agreed[path] = here;
      } else if (here == null) {
        bring(path, there);
      } else if (there == null || plan.overwrites) {
        _upload(d, path, here);
        agreed[path] = here;
      } else {
        final copy = _copyName(d, path);
        _put(d, copy, here, _times[here], Turn.ordinary);
        _upload(d, copy, here);
        agreed[copy] = here;
        came.add(copy);
        bring(path, there);
      }
    }
    if (came.isNotEmpty) {
      log.last.detail += ' ${came.map((p) => p.replaceFirst('00000000000000', '..')).join(' ')}';
      if (device.isRunning) await device.arrived(came);
    }
    return came;
  }

  // As OneDrive names one: a hyphen and the computer's name, then a number.
  String _copyName(int d, String path) {
    final stem = path.substring(0, path.length - '.canvas'.length);
    for (var n = 1; ; n++) {
      final name = '$stem-PC${devices[d].name}${n == 1 ? '' : '-$n'}.canvas';
      if (devices[d].read(name) == null && !drive.containsKey(name)) return name;
    }
  }

  // A run from a plan ---------------------------------------------------------

  // The one person of the run waits until all they did is on device [d].
  Future<void> _goTo(int d) async {
    await save(_at);
    await deliver(_at);
    for (final j in judges.values) {
      j.received(devices[d].name, j.vectorOf(devices[_at].name));
    }
    _at = d;
    await deliver(d);
  }

  /// Does [s], whose numbers pick among what there is now.
  Future<void> step(Step s) async {
    final d = s.device;
    if (plan.isAlone && d != _at) await _goTo(d);
    final from = log.length;
    await _step(s);
    final what = s.kind == StepKind.block ? '' : s.kind.name;
    final isDone = log.skip(from).any((h) => h.what.startsWith(what) && !h.detail.endsWith('nothing'));
    final (done, planned) = _acts[s.kind] ?? (0, 0);
    _acts[s.kind] = (done + (isDone ? 1 : 0), planned + 1);
  }

  Future<void> _step(Step s) async {
    final d = s.device;
    final device = devices[d];
    final isQuiet = s.isQuiet;
    // How many changes an editor hands on for what is typed.
    final commits = const [1, 2, 4, 9][s.c ~/ 2 % 4];
    final page = plan.hasSecondPage && s.c.isOdd ? secondPage : firstPage;
    const edits = {
      StepKind.type, StepKind.typeOver, StepKind.insert, StepKind.delete, StepKind.move, StepKind.settle, //
      StepKind.encrypt, StepKind.seal,
    };
    if (edits.contains(s.kind) && !judges.containsKey(device.openPage)) await open(d, page);
    final boxes = [for (final b in screen(d).boxes) if (b.type != 'foreign') b.id];
    final box = boxes.isEmpty ? '' : boxes[s.a % boxes.length];
    // Encrypting and sealing are for a note with text that asks nothing.
    final notes = [
      for (final b in screen(d).boxes)
        if (b.type.endsWith('note') && !b.isSealed && b.words.isNotEmpty && b.versions.isEmpty) b.id,
    ];
    final note = notes.isEmpty ? box : notes[s.a % notes.length];
    switch (s.kind) {
      case StepKind.type:
        await type(d, box, how: s.b, commits: commits, isQuiet: isQuiet);
      case StepKind.typeOver:
        await typeOver(d, box, how: s.b, commits: commits, isQuiet: isQuiet);
      case StepKind.insert:
        await insert(d, BoxKind.values[s.a % BoxKind.values.length], isQuiet: isQuiet);
      case StepKind.delete:
        await delete(d, box, isQuiet: isQuiet);
      case StepKind.move:
        await move(d, box, how: s.b, isQuiet: isQuiet);
      case StepKind.settle:
        final asked = [for (final b in boxes) if (device.questionOf(b) != null) b];
        if (asked.isEmpty) return;
        final at = asked[s.a % asked.length];
        final choices = device.questionOf(at)!.choices;
        if (choices.isNotEmpty) await settle(d, at, choices[s.b % choices.length], isQuiet: isQuiet);
      case StepKind.undo:
        await undo(d, isQuiet: isQuiet);
      case StepKind.redo:
        await redo(d, isQuiet: isQuiet);
      case StepKind.encrypt:
        await encrypt(d, note, isQuiet: isQuiet);
      case StepKind.seal:
        await seal(d, note, isQuiet: isQuiet);
      case StepKind.open:
        await open(d, page, isQuiet: isQuiet);
      case StepKind.leave:
        await leave(d, isQuiet: isQuiet);
      case StepKind.movePage:
        await movePage(d, page, isQuiet: isQuiet);
      case StepKind.rename:
        await rename(d, page, isQuiet: isQuiet);
      case StepKind.outside:
        await outside(d, page, isQuiet: isQuiet);
      case StepKind.save:
        await save(d);
      case StepKind.wait:
        await wait(d, Duration(seconds: 1 + s.a * 2));
      case StepKind.pause:
        await _happens(d, 'pause', isQuiet: false, () => device.pass(Duration(seconds: 1 + s.a)));
      case StepKind.block:
        await block(d, isBlocked: !_blocked[d]);
      case StepKind.restart:
        await restart(d, whileOff: s.delivery, pick: s.b, keepsTime: s.c.isOdd, opens: s.a % 4 != 0);
      case StepKind.crash:
        await crash(
          d,
          during: During.values[s.a % During.values.length],
          operations: s.b,
          doesLast: s.c.isOdd,
          whileOff: s.delivery,
          pick: s.b,
          keepsTime: s.a.isOdd,
          opens: s.c % 4 != 0,
        );
      case StepKind.deliver:
        await deliver(d, delivery: s.delivery!, pick: s.b, keepsTime: s.a.isOdd, isQuiet: isQuiet);
    }
  }

  // The end -------------------------------------------------------------------

  static const _mostRounds = 12;

  /// The drive delivers everything until nothing changes, and each device opens
  /// the pages, saves, restarts, has them closed for a while and opens them
  /// again, at least twice. False when it never comes to rest.
  Future<bool> finish() async {
    if (plan.isAlone) await _goTo((_at + 1) % devices.length);
    for (var d = 0; d < devices.length; d++) {
      _onItsWay[d] = null;
      if (_blocked[d]) await block(d, isBlocked: false);
    }
    String state() => [
      for (final e in drive.entries) '${e.key} ${e.value}',
      for (final d in devices)
        for (final p in d.paths)
          if (judges.containsKey(pageOfPath(p))) '$p ${d.read(p)}',
    ].join('\n');
    var same = 0;
    for (var round = 0; round < _mostRounds; round++) {
      final before = state();
      for (var d = 0; d < devices.length; d++) {
        await deliver(d);
        for (final page in judges.keys) {
          await open(d, page);
        }
        await wait(d, const Duration(minutes: 2));
        // Noted also gets time with no page open: what it still has to put back
        // on a page waits while that page is open.
        await restart(d, opens: false);
        await wait(d, const Duration(minutes: 5));
        await deliver(d);
      }
      same = state() == before ? same + 1 : 0;
      if (same == 2) return true;
    }
    return false;
  }

  /// What the end shows, with where each loss began.
  Future<RunResult> verdict({required bool cameToRest}) async {
    final out = <Attributed>[];
    if (!cameToRest) out.add(const Attributed(Finding(Kind.neverRests), null, 'never rests'));
    for (final MapEntry(key: page, value: judge) in judges.entries) {
      final places = <String, Seen>{};
      final listed = [for (final _ in devices) <String>{}];
      for (final (d, device) in devices.indexed) {
        await open(d, page);
        var views = _viewsOf(d, page);
        if (device.openPage != page) _refused('the page does not open', d);
        if (views.isEmpty) views = [PageView.empty];
        final kept = [for (final t in await device.kept()) _read(t)];
        listed[d] = {for (final p in device.listed) if (pageOfPath(p) == page) p};
        places[device.name] = _seen(
          views,
          kept,
          [for (final p in listed[d]) _read(device.read(p)!)],
          {for (final e in device.shownThere.entries) if (listed[d].contains(e.key)) ..._read(e.value).all},
          shownEarlier: {
            for (final e in device.shownThere.entries)
              if (pageOfPath(e.key) == page && device.read(e.key) == null) ..._read(e.value).all,
          },
          ever: _traces[d].keys.toSet(),
        );
      }
      final spare = listed.reduce((a, b) => a.intersection(b));
      List<PageView> ofDrive({required bool isListed}) => [
        for (final e in drive.entries)
          if (pageOfPath(e.key) == page && spare.contains(e.key) == isListed) _read(e.value),
      ];
      final there = [for (final device in devices) places[device.name]!.shownThere].reduce((a, b) => a.intersection(b));
      places['drive'] = _seen(ofDrive(isListed: false), const [], ofDrive(isListed: true), there, ever: const {});
      for (final f in judge.verdict(places, unseen: _taken[page]!.wayOf)) {
        out.add(_attribute(f, judge));
      }
    }
    return RunResult([..._faults, ...out], log, acts: _acts);
  }

  static Seen _seen(List<PageView> views, List<PageView> kept, List<PageView> listed, Set<String> shownThere, {
    Set<String> shownEarlier = const {},
    Set<String>? ever,
  }) {
    final live = <String, int>{};
    for (final v in views) {
      v.live.forEach((w, n) => live[w] = n > (live[w] ?? 0) ? n : live[w]!);
    }
    return Seen(
      live: live,
      offered: {for (final v in views) ...v.offered},
      kept: {for (final v in kept) ...v.all},
      listed: {for (final v in listed) ...v.all},
      shownThere: shownThere,
      shownEarlier: shownEarlier,
      ever: ever,
      turnedDown: [
        for (final v in views)
          for (final o in v.versions)
            if (o.own.isNotEmpty) o.own,
      ],
    );
  }

  Attributed _attribute(Finding f, VersionsJudge judge) {
    final word = f.word;
    if (word == null) return Attributed(f, null, f.kind.name);
    var d = devices.indexWhere((x) => x.name == f.place);
    if (d < 0 || _traces[d][word] == null) {
      // The device that had it last.
      final had = [for (var i = 0; i < devices.length; i++) if (_traces[i][word] != null) i];
      if (had.isEmpty) return Attributed(f, null, 'never on a device');
      if (d >= 0 && f.kind == Kind.goneOnOne) return Attributed(f, null, 'never reached this device');
      d = had.reduce((a, b) => _traces[b][word]!.last > _traces[a][word]!.last ? b : a);
    }
    final t = _traces[d][word]!;
    if (f.note == onlyInListed) {
      return Attributed(f, t.first, '$onlyInListed | ${t.type}, ${log[t.first].what}', isContested: judge.isContested(word));
    }
    if (!f.kind.breaksRule) return Attributed(f, t.first, '${t.type}, ${log[t.first].what}');
    // The next thing that happened there; before it, nobody looked.
    final step = log.indexWhere((h) => h.device == d, t.last + 1);
    if (step < 0) return Attributed(f, null, 'still on its device');
    final at = log[step];
    final acts = [...?_touched[t.box]].where((x) => x.$1 <= step);
    return Attributed(
      f,
      step,
      [
        at.what,
        _worstDelivery(d, [for (final x in _traces) ?x[word]?.first].reduce((a, b) => a < b ? a : b), step),
        if (at.isOpen) 'open' else 'closed',
        if (_restarts[d].any((r) => r > t.first && r <= step)) 'after a restart' else 'same run',
        t.type,
        if (acts.isEmpty) 'untouched' else 'last act ${acts.last.$2}',
      ].join(' | '),
      isContested: judge.isContested(word),
    );
  }

  // What the drive did to device [d] between two steps, by the least ordinary
  // delivery there was; an older file on another device travels too.
  String _worstDelivery(int d, int from, int to) {
    var worst = 0;
    const names = [
      'no delivery', 'current files', 'a late file', 'a file twice', //
      'an older file elsewhere', 'an older file it never had', 'an older file of its own',
    ];
    for (final h in log.sublist(from, to + 1)) {
      final n = switch (h.delivery) {
        null => 0,
        Delivery.older => h.device != d ? 4 : (h.isForeign ? 5 : 6),
        final x when h.device == d => 1 + x.index,
        _ => 0,
      };
      if (n > worst) worst = n;
    }
    return names[worst];
  }

  Future<void> end() async {
    for (final d in devices) {
      await d.end();
    }
  }
}

/// Runs [plan] from start to verdict.
Future<RunResult> runPlan(Plan plan, MakeDevices make, {OpenSealed? open}) async {
  final world = await VersionsWorld.start(plan, make, open: open);
  try {
    for (final s in plan.steps) {
      await world.step(s);
    }
    return await world.verdict(cameToRest: await world.finish());
  } on Object catch (e, s) {
    // The run itself broke, not a step of it: say where.
    Error.throwWithStackTrace(StateError('$e\n$plan\n${world.log.join('\n')}'), s);
  } finally {
    await world.end();
  }
}
