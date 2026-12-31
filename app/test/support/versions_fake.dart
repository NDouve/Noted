// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A stand-in for a device that keeps every version always, for testing the
// versions model itself: against it the model must find nothing, and with a
// fault put into it the model must find that.
//
// A box is a set of versions, each with an id of its own. A change ends the
// versions it was made from and makes a new one; two devices' files are put
// together by keeping every version and every ending either has. More than one
// version left of a box is a conflict. The device also remembers all it has
// seen, so an older file takes nothing away.

import 'dart:convert';

import 'versions_device.dart';
import 'versions_world.dart' show StartBox;

/// A fault put into [FakeDevice].
enum FakeFault {
  dropsLosingVersion,
  takesOlderFile,
  forgetsOnRestart,
  losesSecondDelivery,
  dropsSealedVersion,
  losesWordsOfMovedBox,
  settlesNestedUnseen,
  asksForNothing,
  losesTitle,
  undoTakesMore,
}

/// Numbers for the ids made in a run.
final class FakeIds {
  int _next = 0;
  String get next => 'v${(_next++).toString().padLeft(5, '0')}';
}

final class _Version {
  const _Version(this.id, this.box, this.type, this.words, this.place, {this.isSealed = false, String? rank}) : rank = rank ?? id;

  factory _Version.read(Map<String, Object?> m) => _Version(
    m['v']! as String,
    m['b']! as String,
    m['t']! as String,
    [for (final w in m['w']! as List<Object?>) '$w'],
    m['p']! as int,
    isSealed: m['s'] == true,
    rank: m['r']! as String,
  );

  final String id;

  /// Which of a box's versions is shown: the lowest. What a version is changed
  /// into comes in its place.
  final String rank;
  final String box;
  final String type;
  final List<String> words;
  final int place;
  final bool isSealed;

  Map<String, Object?> get raw => {'v': id, 'r': rank, 'b': box, 't': type, 'w': words, 'p': place, if (isSealed) 's': true};

  Map<String, Object?> node(List<_Version> others) => {
    'id': box,
    'type': 'text',
    'text': words.join(' '),
    'x': place,
    'noted': {
      'type': type,
      'data': {'text': words.join(' ')},
      if (isSealed) 'seal': {'box': box},
      if (others.isNotEmpty)
        'conflicts': [
          for (final o in others) {'node': o.node(const [])},
        ],
    },
  };
}

/// What one page is: every version seen, and those that ended.
final class _Page {
  _Page(this.all, this.ended, this.titles);

  factory _Page.read(String text) {
    final fake = (jsonDecode(text) as Map<String, Object?>)['fake']! as Map<String, Object?>;
    final list = [for (final v in fake['all']! as List<Object?>) _Version.read(v! as Map<String, Object?>)];
    return _Page({for (final v in list) v.id: v}, {for (final e in fake['ended']! as List<Object?>) '$e'}, {
      for (final t in fake['titles']! as List<Object?>) '$t',
    });
  }

  final Map<String, _Version> all;
  final Set<String> ended;

  /// Every title given at once, for want of a question about titles.
  final Set<String> titles;

  _Page copy() => _Page(Map.of(all), Set.of(ended), Set.of(titles))
    .._text = _text
    .._textOf = _textOf;

  void add(_Page o) {
    all.addAll(o.all);
    ended.addAll(o.ended);
    titles.addAll(o.titles);
  }

  /// The versions left of each box, the shown one first.
  Map<String, List<_Version>> get boxes {
    final out = <String, List<_Version>>{};
    for (final id in all.keys.toList()..sort((a, b) => '${all[a]!.rank} $a'.compareTo('${all[b]!.rank} $b'))) {
      if (!ended.contains(id)) (out[all[id]!.box] ??= []).add(all[id]!);
    }
    return out;
  }

  // Versions and endings are only added, but for some faults: their number says
  // whether the text is still the same.
  String? _text;
  (int, int, String)? _textOf;

  String text() {
    final now = (all.length, ended.length, titles.join(' '));
    if (_text case final text? when now == _textOf) return text;
    _textOf = now;
    return _text = _write();
  }

  String _write() => jsonEncode({
    'noted': {'title': (titles.toList()..sort()).join(' ')},
    'nodes': [for (final v in boxes.values) v.first.node(v.sublist(1))],
    'fake': {
      'all': [for (final id in all.keys.toList()..sort()) all[id]!.raw],
      'ended': ended.toList()..sort(),
      'titles': titles.toList()..sort(),
    },
  });
}

typedef _Change = ({List<_Version> ended, List<String> made});

final class FakeDevice implements VersionsDevice {
  FakeDevice(this.name, this._ids, Map<String, String> files, {this.fault}) {
    _files.addAll(files);
  }

  @override
  final String name;
  final FakeIds _ids;
  final FakeFault? fault;

  final Map<String, String> _files = {};
  // What the disk remembers of each page, and what is in memory.
  final Map<String, _Page> _disk = {};
  final Map<String, _Page> _now = {};
  final List<_Change> _undo = [], _redo = [];
  int _deliveries = 0;

  @override
  bool isRunning = false;

  @override
  String? openPage;

  @override
  set isBlocked(bool value) {}

  _Page get _page => _now[openPage]!;

  @override
  Future<void> start() async {
    isRunning = true;
    _now.clear();
    if (fault == FakeFault.forgetsOnRestart) _disk.clear();
    for (final MapEntry(key: page, value: p) in _disk.entries) {
      _now[page] = p.copy();
    }
    _undo.clear();
    _redo.clear();
    openPage = homePage;
    _take(paths);
    await quiet();
  }

  @override
  Future<void> stop() async {
    await quiet();
    isRunning = false;
    openPage = null;
  }

  @override
  Future<void> crash(During during, int operations, {required bool doesLast}) async {
    if (during == During.save && operations.isEven) await quiet();
    isRunning = false;
    openPage = null;
  }

  @override
  String? screen() => openPage == null || openPage == homePage ? null : _page.text();

  @override
  Future<void> open(String page) async {
    await quiet();
    openPage = page;
    _undo.clear();
    _redo.clear();
  }

  // Ends [ended] and makes [made] in their place.
  void _do(List<_Version> ended, List<_Version> made) {
    _page.ended.addAll(ended.map((v) => v.id));
    for (final v in made) {
      _page.all[v.id] = v;
    }
    _undo.add((ended: ended, made: [for (final v in made) v.id]));
    _redo.clear();
  }

  _Version _like(_Version v, {List<String>? words, int? place, String? box}) =>
      _Version(_ids.next, box ?? v.box, v.type, words ?? v.words, place ?? v.place,
          isSealed: v.isSealed && box == null, rank: box == null ? '${v.rank} ${v.id}' : null);

  bool _edit(String box, _Version? Function(_Version shown) next) {
    final v = _page.boxes[box]?.first;
    final n = v == null || v.isSealed ? null : next(v);
    if (n == null) return false;
    _do([v!], [n]);
    return true;
  }

  @override
  bool typeAtEnd(String box, String word, int how, {int commits = 1}) => _edit(box, (v) => _like(v, words: [...v.words, word]));

  @override
  bool typeOver(String box, String word, int how, {int commits = 1}) => _edit(box, (v) {
    if (v.words.isEmpty || how % 3 == 0) return _like(v, words: [word]);
    return _like(v, words: [...v.words]..[how % v.words.length] = word);
  });

  @override
  bool insert(String box, BoxKind kind, String word) {
    _do(const [], [_Version(_ids.next, box, kind.name, [word], 0)]);
    return true;
  }

  @override
  bool delete(String box) {
    final v = _page.boxes[box];
    if (v == null) return false;
    _do(v, const []);
    return true;
  }

  @override
  bool move(String box, int how) {
    final v = _page.boxes[box]?.first;
    if (v == null) return false;
    _do([v], [_like(v, place: v.place + how + 1, words: fault == FakeFault.losesWordsOfMovedBox ? const [] : null)]);
    return true;
  }

  @override
  bool encrypt(String box, String newBox) {
    final v = _page.boxes[box];
    if (v == null || v.length > 1 || v.first.type != 'note' || v.first.isSealed) return false;
    // Two steps, as a person does it.
    _do(const [], [_Version(_ids.next, newBox, 'encrypted', v.first.words, v.first.place)]);
    _do(v, const []);
    return true;
  }

  @override
  bool seal(String box, String newBox) {
    final v = _page.boxes[box];
    if (v == null || v.length > 1 || v.first.type != 'note' || v.first.isSealed) return false;
    _do(v, [
      _like(v.first, words: const []),
      _Version(_ids.next, newBox, 'note', v.first.words, v.first.place, isSealed: true),
    ]);
    _undo.removeLast(); // no step of the person's
    return true;
  }

  // Takes back [from]'s last change and puts it in [to].
  bool _back(List<_Change> from, List<_Change> to) {
    if (from.isEmpty) return false;
    final last = from.removeLast();
    // What it made was changed since by somebody else.
    if (last.made.any(_page.ended.contains)) return false;
    final gone = [for (final id in last.made) _page.all[id]!];
    final again = [
      for (final v in last.ended) _Version(_ids.next, v.box, v.type, v.words, v.place, isSealed: v.isSealed, rank: '${v.rank} ${v.id}'),
    ];
    _page.ended.addAll(gone.map((v) => v.id));
    for (final v in again) {
      _page.all[v.id] = v;
    }
    // The steps before it made these.
    final now = {for (final (i, v) in last.ended.indexed) v.id: again[i].id};
    for (final (i, c) in from.indexed) {
      from[i] = (ended: c.ended, made: [for (final id in c.made) now[id] ?? id]);
    }
    to.add((ended: gone, made: [for (final v in again) v.id]));
    return true;
  }

  @override
  bool undo() {
    if (!_back(_undo, _redo)) return false;
    // The word typed before that goes too.
    if (fault == FakeFault.undoTakesMore && _undo.isNotEmpty) _page.ended.addAll(_undo.last.made);
    return true;
  }

  @override
  bool redo() => _back(_redo, _undo);

  @override
  Question? questionOf(String box) => (_page.boxes[box]?.length ?? 0) < 2
      ? null
      : (version: 0, choices: const [Choice.keepThis, Choice.keepOther, Choice.placeBoth, Choice.merge]);

  @override
  bool settle(String box, Choice choice, String word) {
    final v = _page.boxes[box];
    if (v == null || v.length < 2) return false;
    final [mine, other, ...rest] = v;
    if (choice == Choice.merge && (mine.isSealed || other.isSealed)) return false;
    final ended = fault == FakeFault.settlesNestedUnseen ? [mine, other, ...rest] : [mine, other];
    _do(ended, switch (choice) {
      Choice.keepOther => [_like(other)],
      Choice.placeBoth => [_like(mine), _like(other, box: '$box-${_ids.next}')],
      Choice.merge => [
        _like(mine, words: {...mine.words, ...other.words, word}.toList()),
      ],
      _ => [_like(mine)],
    });
    return true;
  }

  @override
  Future<bool> rename(String page, String title) async {
    final p = _now[page];
    if (p == null) return false;
    p.titles
      ..clear()
      ..add(title);
    return true;
  }

  @override
  String withOutsideText(String text, String box, String word) {
    final p = _Page.read(text);
    final v = _Version(_ids.next, box, 'foreign', [word], 0);
    return (p..all[v.id] = v).text();
  }

  @override
  Future<bool> moveAcross(String page) async {
    await quiet();
    final from = paths.where((p) => pageOfPath(p) == page).firstOrNull;
    if (from == null) return false;
    _files['${from.startsWith('p/') ? 'b' : 'p'}/$page.canvas'] = _files.remove(from)!;
    return true;
  }

  @override
  Future<String?> quiet() async {
    if (!isRunning) return null;
    for (final MapEntry(key: page, value: now) in _now.entries) {
      _disk[page] = now.copy();
      final at = paths.where((p) => pageOfPath(p) == page).toList();
      if (at.isEmpty) continue;
      // One file per page, in the binder when there is one there.
      for (final p in at.skip(1)) {
        _files.remove(p);
      }
      final path = '${at.first.split('/').first}/$page.canvas';
      _files
        ..remove(at.first)
        ..[path] = now.text();
    }
    return null;
  }

  @override
  Future<void> pass(Duration time) async {}

  @override
  List<String> get paths => _files.keys.toList()..sort();

  @override
  String? read(String path) => _files[path];

  @override
  DateTime? timeOf(String path) => null;

  @override
  void put(String path, String? text, {DateTime? time}) => text == null ? _files.remove(path) : _files[path] = text;

  @override
  Future<void> arrived(List<String> paths) async {
    _deliveries++;
    final before = {for (final p in _now.entries) p.key: p.value.all.keys.toSet()};
    _take(paths);
    if (fault != FakeFault.losesSecondDelivery || _deliveries.isOdd) return;
    for (final MapEntry(key: page, value: p) in _now.entries) {
      p.ended.addAll(p.all.keys.toSet().difference(before[page] ?? const {}));
    }
  }

  void _take(List<String> paths) {
    for (final path in paths) {
      final text = _files[path];
      if (text == null) continue;
      final file = _Page.read(text);
      final page = pageOfPath(path);
      final had = _now[page];
      final hadBoxes = had?.boxes ?? const {};
      if (fault == FakeFault.dropsSealedVersion) {
        final sealed = {for (final v in file.all.values) if (v.isSealed && hadBoxes.isNotEmpty) v.id};
        file.all.removeWhere((id, _) => sealed.contains(id) && !had!.all.containsKey(id));
      }
      if (had == null || (fault == FakeFault.takesOlderFile && had.all.length > file.all.length)) {
        _now[page] = file;
      } else {
        final before = {for (final e in had.boxes.entries) e.key: e.value.first.id};
        had.add(file);
        if (fault == FakeFault.losesTitle) had.titles.clear();
        // What a newer version was made from is offered beside it.
        if (fault == FakeFault.asksForNothing) {
          had
            ..ended.removeWhere(before.values.contains)
            .._text = null;
        }
      }
      if (fault == FakeFault.dropsLosingVersion) {
        for (final v in _now[page]!.boxes.values) {
          _now[page]!.ended.addAll(v.skip(1).map((x) => x.id));
        }
      }
    }
  }

  @override
  Future<List<String>> kept() async => const [];

  @override
  List<String> get listed => const [];

  @override
  List<String> takeErrors() => const [];

  @override
  Future<void> end() async {}

  /// A page file as this device writes it, holding [boxes].
  static String file(FakeIds ids, List<StartBox> boxes) => _Page({
    for (final b in boxes)
      for (final words in [b.words, if (b.other.isNotEmpty) b.other])
        if (_Version(ids.next, b.id, b.type, words, 0, isSealed: b.isSealed) case final v) v.id: v,
  }, {}, {'Shared'}).text();
}
