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

/// A fault put into [FakeDevice].
enum FakeFault {
  dropsLosingVersion,
  takesOlderFile,
  forgetsOnRestart,
  losesSecondDelivery,
  dropsSealedVersion,
  losesWordsOfMovedBox,
  settlesNestedUnseen,
}

/// Numbers for the ids made in a run.
final class FakeIds {
  int _next = 0;
  String get next => 'v${(_next++).toString().padLeft(5, '0')}';
}

final class _Version {
  const _Version(this.id, this.box, this.type, this.words, this.place, {this.isSealed = false});

  factory _Version.read(Map<String, Object?> m) => _Version(
    m['v']! as String,
    m['b']! as String,
    m['t']! as String,
    [for (final w in m['w']! as List<Object?>) '$w'],
    m['p']! as int,
    isSealed: m['s'] == true,
  );

  final String id;
  final String box;
  final String type;
  final List<String> words;
  final int place;
  final bool isSealed;

  Map<String, Object?> get raw => {'v': id, 'b': box, 't': type, 'w': words, 'p': place, if (isSealed) 's': true};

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
  _Page(this.all, this.ended);

  factory _Page.read(String text) {
    final fake = (jsonDecode(text) as Map<String, Object?>)['fake']! as Map<String, Object?>;
    final list = [for (final v in fake['all']! as List<Object?>) _Version.read(v! as Map<String, Object?>)];
    return _Page({for (final v in list) v.id: v}, {for (final e in fake['ended']! as List<Object?>) '$e'});
  }

  final Map<String, _Version> all;
  final Set<String> ended;

  _Page copy() => _Page(Map.of(all), Set.of(ended));

  void add(_Page o) {
    all.addAll(o.all);
    ended.addAll(o.ended);
  }

  /// The versions left of each box, the shown one first.
  Map<String, List<_Version>> get boxes {
    final out = <String, List<_Version>>{};
    for (final id in all.keys.toList()..sort()) {
      if (!ended.contains(id)) (out[all[id]!.box] ??= []).add(all[id]!);
    }
    return out;
  }

  String text() => jsonEncode({
    'nodes': [for (final v in boxes.values) v.first.node(v.sublist(1))],
    'fake': {
      'all': [for (final id in all.keys.toList()..sort()) all[id]!.raw],
      'ended': ended.toList()..sort(),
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
      _Version(_ids.next, box ?? v.box, v.type, words ?? v.words, place ?? v.place, isSealed: v.isSealed && box == null);

  bool _edit(String box, _Version? Function(_Version shown) next) {
    final v = _page.boxes[box]?.first;
    final n = v == null || v.isSealed ? null : next(v);
    if (n == null) return false;
    _do([v!], [n]);
    return true;
  }

  @override
  bool typeAtEnd(String box, String word, int how) => _edit(box, (v) => _like(v, words: [...v.words, word]));

  @override
  bool typeOver(String box, String word, int how) => _edit(box, (v) {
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
    _do(v, [_Version(_ids.next, newBox, 'encrypted', v.first.words, v.first.place)]);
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
    return true;
  }

  // Takes back [from]'s last change and puts it in [to].
  bool _back(List<_Change> from, List<_Change> to) {
    if (from.isEmpty) return false;
    final last = from.removeLast();
    final gone = [
      for (final id in last.made)
        if (!_page.ended.contains(id)) _page.all[id]!,
    ];
    final again = [
      for (final v in last.ended) _Version(_ids.next, v.box, v.type, v.words, v.place, isSealed: v.isSealed),
    ];
    _page.ended.addAll(gone.map((v) => v.id));
    for (final v in again) {
      _page.all[v.id] = v;
    }
    to.add((ended: gone, made: [for (final v in again) v.id]));
    return true;
  }

  @override
  bool undo() => _back(_undo, _redo);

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
  void put(String path, String? text) => text == null ? _files.remove(path) : _files[path] = text;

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
        had.add(file);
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
  static String file(FakeIds ids, List<({String id, String type, List<String> words, bool isSealed})> boxes) => _Page({
    for (final b in boxes)
      if (_Version(ids.next, b.id, b.type, b.words, 0, isSealed: b.isSealed) case final v) v.id: v,
  }, {}).text();
}
