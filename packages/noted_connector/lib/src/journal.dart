// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'data_folder.dart';
import 'tokens.dart';

/// The store is damaged beyond what [Journal.open] may repair, or it can't be
/// read or written now. Nothing is served from it.
final class StoreUnavailable implements Exception {
  const StoreUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// One recorded change.
typedef JournalRow = ({int seq, String event, Map<String, Object?> data});

// A change as its line has it.
typedef _Row = ({int version, int seq, String prev, String hash, JournalRow row});

/// The connector's changes, one JSON line each, in two files of the data folder:
/// [stateName] holds the rows, each with the hash of the row before it, and
/// [headsName] the number and hash of every row that was confirmed. A row is
/// written and flushed, then its head, and only then is the change answered.
///
/// Every write is synchronous, so a change is one uninterrupted step.
final class Journal {
  Journal._(this._files, this._seq, this._hash, this._stateTail, this._headsTail);

  static const String stateName = DataFolder.storeName;
  static const String headsName = DataFolder.storeStartName;
  static const String previousState = 'state.v1.previous.jsonl';
  static const String previousHeads = 'heads.v1.previous.jsonl';

  /// The event of a compacted journal's first row: the whole state.
  static const String snapshot = 'snapshot';

  // 1 had one folder for all permissions in a binder, which says too little to go on
  // with: whose it was isn't in it.
  static const int _version = 2, _older = 1;
  static final String _zero = '0' * 64;

  final StoreFiles _files;
  int _seq;
  String _hash;
  // The length of each file and its last line, checked before every write.
  _Tail _stateTail, _headsTail;
  bool _broken = false;

  /// The number of the last row.
  int get sequence => _seq;

  /// Whether a write failed. Nothing more is written until a restart, which
  /// finds out what the failed one left.
  bool get isBroken => _broken;

  /// Whether [files] hold a journal, or a part of one.
  static bool isThere(StoreFiles files) => files.exists(stateName) || (files.exists(headsName) && files.tail(headsName, 1).$1 > 0);

  /// A new journal with its first row.
  static Journal create(StoreFiles files, String event, Map<String, Object?> data) {
    if (isThere(files)) throw const StoreUnavailable('There is a store already.');
    if (!files.exists(headsName)) files.create(headsName, const []);
    files.create(stateName, const []);
    return Journal._(files, 0, _zero, _Tail.of(const []), _Tail.of(const []))..append(event, data);
  }

  /// Reads the journal, repairing only what comes after the last confirmed head:
  /// complete rows that continue the chain are accepted, and one torn last line
  /// of either file, which was never confirmed, is left out of a new file while
  /// the damaged one is kept. Anything else throws [StoreUnavailable] and leaves every
  /// file as it is; so does [validate], which gets every row before anything is
  /// repaired and throws for one it can't take.
  static (Journal, List<JournalRow>) open(StoreFiles files, void Function(List<JournalRow> rows) validate) {
    List<int>? read(String name) => files.exists(name) ? files.read(name) : null;
    final (:stateBytes, :headBytes, :stateLines, :headLines, :stateTorn, :headsTorn, :rows, :confirmed) = _checked(read, validate);
    if (stateTorn) _rewrite(files, stateName, stateBytes, _join(stateLines));
    final confirmedHeads = [...headLines];
    for (final r in rows) {
      if (r.seq > confirmed) confirmedHeads.add(_head(r.seq, r.hash));
    }
    if (headsTorn) {
      _rewrite(files, headsName, headBytes, _join(confirmedHeads));
    } else if (confirmedHeads.length > headLines.length) {
      files.append(headsName, _join(confirmedHeads.sublist(headLines.length)));
    }
    final last = rows.last;
    return (
      Journal._(files, last.seq, last.hash, _Tail.of(_join(stateLines)), _Tail.of(_join(confirmedHeads))),
      [for (final r in rows) r.row],
    );
  }

  /// Throws what [open] would for the files [read] gives, null for one that is
  /// missing. It writes nothing.
  static void check(List<int>? Function(String name) read, void Function(List<JournalRow> rows) validate) => _checked(read, validate);

  static ({
    List<int> stateBytes,
    List<int> headBytes,
    List<String> stateLines,
    List<String> headLines,
    bool stateTorn,
    bool headsTorn,
    List<_Row> rows,
    int confirmed,
  })
  _checked(List<int>? Function(String name) read, void Function(List<JournalRow> rows) validate) {
    final stateBytes = read(stateName), headBytes = read(headsName);
    if (stateBytes == null || headBytes == null) {
      throw const StoreUnavailable('A file of the store is missing. Restore the whole data folder, or start with a new one.');
    }
    final (stateLines, stateTorn) = _lines(stateBytes);
    final (headLines, headsTorn) = _lines(headBytes);
    final rows = <_Row>[];
    for (final line in stateLines) {
      final r = _parseRow(line);
      if (rows.isNotEmpty && r.version != rows.first.version) throw _damaged;
      final last = rows.lastOrNull;
      final follows = last == null
          ? (r.seq == 1 && r.prev == _zero) || (r.seq > 1 && r.row.event == snapshot)
          : r.seq == last.seq + 1 && r.prev == last.hash && r.row.event != snapshot;
      if (!follows) throw _damaged;
      rows.add(r);
    }
    if (rows.isEmpty) throw _damaged;
    final heads = [for (final l in headLines) _parseHead(l)];
    for (var i = 1; i < heads.length; i++) {
      if (heads[i].seq != heads[i - 1].seq + 1) throw _damaged;
    }
    // Every confirmed row is there, as it was confirmed. After a compaction the
    // rows before the snapshot are not; the snapshot names the last of them.
    final first = rows.first;
    for (final h in heads) {
      if (h.seq < first.seq - 1) continue;
      final hash = h.seq == first.seq - 1 ? first.prev : rows.elementAtOrNull(h.seq - first.seq)?.hash;
      if (hash != h.hash) throw _damaged;
    }
    final confirmed = heads.isEmpty ? 0 : heads.last.seq;
    if (first.seq > confirmed + 1) throw _damaged;
    if (first.version == _older) {
      throw const StoreUnavailable('This connector store uses an older permission format. Start with a new data folder. Nothing was changed.');
    }
    validate([for (final r in rows) r.row]);
    return (
      stateBytes: stateBytes,
      headBytes: headBytes,
      stateLines: stateLines,
      headLines: headLines,
      stateTorn: stateTorn,
      headsTorn: headsTorn,
      rows: rows,
      confirmed: confirmed,
    );
  }

  /// Records a change. When this returns it is on the disk and confirmed; when
  /// it throws [StoreUnavailable] nothing may be answered as if it were.
  void append(String event, Map<String, Object?> data) {
    if (_broken) throw _unwritable;
    final (line, hash) = _row(_seq + 1, _hash, event, data);
    final row = _join([line]), head = _join([_head(_seq + 1, hash)]);
    try {
      _checkTails();
      _files.append(stateName, row);
      _files.append(headsName, head);
    } on Object {
      _broken = true;
      throw _unwritable;
    }
    _seq++;
    _hash = hash;
    _stateTail = _stateTail.plus(row);
    _headsTail = _headsTail.plus(head);
  }

  /// Puts one [snapshot] row with [data], which must hold everything the rows
  /// say, in the place of all of them. The previous files are kept. A stop at
  /// any point leaves a journal that [open] accepts.
  void compact(Map<String, Object?> data) {
    if (_broken) throw _unwritable;
    final (line, hash) = _row(_seq + 1, _hash, snapshot, data);
    final row = _join([line]), head = _join([_head(_seq + 1, hash)]);
    try {
      _checkTails();
      _keep(stateName, previousState);
      _keep(headsName, previousHeads);
      _publish(_files, stateName, row);
      // From here the snapshot continues the chain after the last head.
      _publish(_files, headsName, head);
    } on Object {
      _broken = true;
      throw _unwritable;
    }
    _seq++;
    _hash = hash;
    _stateTail = _Tail.of(row);
    _headsTail = _Tail.of(head);
  }

  void _checkTails() {
    for (final (name, tail) in [(stateName, _stateTail), (headsName, _headsTail)]) {
      final (length, bytes) = _files.tail(name, tail.last.length);
      if (length != tail.length || !_same(bytes, tail.last)) throw _damaged;
    }
  }

  void _keep(String name, String previous) => _publish(_files, previous, _files.read(name));

  static void _publish(StoreFiles files, String name, List<int> bytes) {
    final made = '$name.new';
    files.dropTemporary(made);
    files.create(made, bytes);
    if (!_same(files.read(made), bytes)) throw _damaged;
    files.replace(made, name);
  }

  // Keeps [damaged] under a new name, then puts [good] in its place.
  static void _rewrite(StoreFiles files, String name, List<int> damaged, List<int> good) {
    var n = 1;
    String kept() => '${name.substring(0, name.length - '.jsonl'.length)}.damaged-$n.jsonl';
    while (files.exists(kept())) {
      n++;
    }
    files.create(kept(), damaged);
    if (!_same(files.read(name), damaged) || !_same(files.read(kept()), damaged)) throw _damaged;
    _publish(files, name, good);
  }

  static const StoreUnavailable _damaged = StoreUnavailable(
    'The store is damaged or was changed by something else. Nothing was changed. Restore the whole data folder, or start with a new one.',
  );
  static const StoreUnavailable _unwritable = StoreUnavailable('The store can\'t be written. Check the disk and restart noted_connector.');

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // The complete lines, and whether an unfinished one follows them.
  static (List<String>, bool) _lines(List<int> bytes) {
    final end = bytes.lastIndexOf(0x0a) + 1;
    try {
      final text = utf8.decode(bytes.sublist(0, end));
      return (text.isEmpty ? [] : text.substring(0, text.length - 1).split('\n'), end < bytes.length);
    } on FormatException {
      throw _damaged;
    }
  }

  static Uint8List _join(List<String> lines) => utf8.encode([for (final l in lines) '$l\n'].join());

  // The hash is over the row's text without the hash itself, as written.
  static (String, String) _row(int seq, String prev, String event, Map<String, Object?> data) {
    final body = jsonEncode({'v': _version, 'seq': seq, 'prev': prev, 'event': event, 'data': data});
    final hash = hashOf(body);
    return ('${body.substring(0, body.length - 1)},"hash":"$hash"}', hash);
  }

  static final RegExp _hashEnd = RegExp(r',"hash":"([0-9a-f]{64})"\}$');

  static _Row _parseRow(String line) {
    final end = _hashEnd.firstMatch(line);
    if (end == null) throw _damaged;
    final body = '${line.substring(0, end.start)}}';
    if (hashOf(body) != end.group(1)) throw _damaged;
    try {
      final json = jsonDecode(body);
      if (json case {
        'v': final int version && (_version || _older),
        'seq': final int seq,
        'prev': final String prev,
        'event': final String event,
        'data': final Map<String, Object?> data,
      }) {
        return (version: version, seq: seq, prev: prev, hash: end.group(1)!, row: (seq: seq, event: event, data: data));
      }
    } on FormatException {
      // Damaged, below.
    }
    throw _damaged;
  }

  static String _head(int seq, String hash) => jsonEncode({'seq': seq, 'hash': hash});

  static ({int seq, String hash}) _parseHead(String line) {
    try {
      if (jsonDecode(line) case {'seq': final int seq, 'hash': final String hash} when seq > 0) return (seq: seq, hash: hash);
    } on FormatException {
      // Damaged, below.
    }
    throw _damaged;
  }
}

final class _Tail {
  const _Tail(this.length, this.last);

  factory _Tail.of(List<int> bytes) => const _Tail(0, []).plus(bytes);

  final int length;
  final List<int> last;

  // The last line only: enough to see that something else wrote.
  _Tail plus(List<int> bytes) {
    if (bytes.isEmpty) return this;
    final before = bytes.lastIndexOf(0x0a, bytes.length - 2);
    return _Tail(length + bytes.length, bytes.sublist(before + 1));
  }
}
