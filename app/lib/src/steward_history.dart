// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, listEquals;
import 'package:noted_core/noted_core.dart';

import 'recovery_store.dart' show defaultRecoveryDirectory;

/// The version this Noted writes in a history record, and the only one it reads.
const int stewardHistoryFormat = 1;

/// How long a replaced text is kept.
const Duration stewardHistoryKept = Duration(days: 30);

/// The folder of the records: `steward-history` beside the recovery folder, in
/// the app's own data.
Directory defaultStewardHistoryDirectory(File bindersFile) =>
    Directory('${defaultRecoveryDirectory(bindersFile).parent.path}${Platform.pathSeparator}steward-history');

/// One kept text of a note box, without the text.
class StewardHistoryEntry {
  const StewardHistoryEntry({
    required this.id,
    required this.binderId,
    required this.pageId,
    required this.boxId,
    required this.at,
    required this.beforeRevision,
    required this.afterRevision,
    this.by = '',
  });

  final String id;
  final String binderId;
  final String pageId;
  final String boxId;

  /// When it was replaced.
  final DateTime at;

  /// The box's content revision with this text ([boxContentRevision]).
  final String beforeRevision;

  /// The box's content revision with the text that replaced it.
  final String afterRevision;

  /// The name of the steward that replaced it; empty: the user, by a restore.
  final String by;
}

/// The texts a steward or a restore replaced, on this device only. The app
/// knows only this; what keeps them can be exchanged.
abstract class StewardHistory {
  /// Keeps [document] whole. The record's id once it was read back equal; null
  /// when it couldn't be kept, and then nothing may be replaced.
  Future<String?> keep({
    required String binderId,
    required String pageId,
    required String boxId,
    required String beforeRevision,
    required String afterRevision,
    required Map<String, Object?> document,
    String by = '',
  });

  /// What is kept of box [boxId] on page [pageId], the latest first.
  Future<List<StewardHistoryEntry>> listFor(String pageId, String boxId);

  /// The document of the record [id]; null when it is gone or can't be read.
  Future<Map<String, Object?>?> read(String id);

  /// Deletes what is kept of box [boxId] on page [pageId], or only the record
  /// [id] of it.
  Future<void> forget(String pageId, String boxId, {String? id});

  /// Deletes what is older than [stewardHistoryKept].
  Future<void> expire();
}

/// [StewardHistory] as one JSON file per text in [directory].
///
/// A file that can't be read or has a newer format is left alone and not shown.
class StewardHistoryFiles implements StewardHistory {
  StewardHistoryFiles(this.directory, {this.clock = DateTime.now, this.hook});

  final Directory directory;

  /// The clock (a test moves it).
  final DateTime Function() clock;

  /// Test seam: called with the file at the steps of [keep] (`written`: the
  /// temporary file is flushed; `published`: the record is in place). Null in
  /// production.
  final Future<void> Function(String step, File file)? hook;

  static final RegExp _name = RegExp(r'^[0-9a-f]{16}\.json$');
  static final RegExp _temp = RegExp(r'^[0-9a-f]{16}\.json\.tmp$');

  // The records by id, once the folder was read.
  Map<String, StewardHistoryEntry>? _index;

  // One operation at a time.
  Future<void> _tail = Future.value();

  Future<T> _serial<T>(Future<T> Function() job) {
    final r = _tail.then((_) => job());
    _tail = r.then<void>((_) {}, onError: (_) {});
    return r;
  }

  File _file(String id) => File('${directory.path}${Platform.pathSeparator}$id.json');

  // Nothing was ever kept: no file work at all.
  bool get _nothing => _index?.isEmpty ?? !directory.existsSync();

  bool _expired(StewardHistoryEntry e) => clock().difference(e.at) >= stewardHistoryKept;

  static ({StewardHistoryEntry entry, Map<String, Object?> document})? _parse(String id, List<int> bytes) {
    try {
      final j = jsonDecode(utf8.decode(bytes));
      if (j is! Map<String, Object?> || j['format'] != stewardHistoryFormat) return null;
      final document = j['document'];
      if (document is! Map<String, Object?>) return null;
      return (
        entry: StewardHistoryEntry(
          id: id,
          binderId: j['binderId']! as String,
          pageId: j['pageId']! as String,
          boxId: j['boxId']! as String,
          at: DateTime.parse(j['at']! as String),
          beforeRevision: j['beforeRevision']! as String,
          afterRevision: j['afterRevision']! as String,
          by: j['by'] is String ? j['by']! as String : '',
        ),
        document: document,
      );
    } on Object {
      return null;
    }
  }

  Future<Map<String, StewardHistoryEntry>> _load() async {
    final have = _index;
    if (have != null) return have;
    final out = <String, StewardHistoryEntry>{};
    if (await directory.exists()) {
      // What a stop in the middle of a delete left aside is a record again.
      // A temporary file is dropped below.
      await sweepAsideFiles(directory, extension: '.json');
      await sweepAsideFiles(directory, extension: '.tmp');
      await for (final f in directory.list()) {
        if (f is! File) continue;
        final name = f.uri.pathSegments.last;
        if (_temp.hasMatch(name)) {
          // A whole record that never got its name: nothing was replaced, so
          // the text it holds is still in its box. Nothing says who wrote
          // anything else under such a name, so that stays, and is not shown.
          await _drop(f, (bytes) => _parse(name.substring(0, 16), bytes) != null);
          continue;
        }
        if (!_name.hasMatch(name)) continue;
        final id = name.substring(0, 16);
        try {
          final e = _parse(id, await f.readAsBytes())?.entry;
          if (e != null) out[id] = e;
        } on FileSystemException {
          // Not shown; tried again at the next start.
        }
      }
    }
    return _index = out;
  }

  // Deletes [f] if what it holds is this store's by [own], and it still holds
  // that when it goes. Anything else may be another program's, and stays.
  Future<void> _drop(File f, bool Function(List<int> bytes) own) async {
    try {
      final bytes = await f.readAsBytes();
      if (!own(bytes)) return;
      await deleteFileIfMatches(f.path, bytes: bytes);
    } on PathNotFoundException {
      return;
    } on Object catch (e) {
      debugPrint('Deleting a history record failed: ${e.runtimeType}');
    }
  }

  static bool _sameRecord(StewardHistoryEntry? a, StewardHistoryEntry b) =>
      a != null && a.pageId == b.pageId && a.boxId == b.boxId && a.at == b.at;

  // Deletes the record [e], if its file is still that record. One that can't be
  // deleted now stays in the index, so the next call tries it again.
  Future<void> _delete(Map<String, StewardHistoryEntry> index, StewardHistoryEntry e) async {
    final f = _file(e.id);
    try {
      final bytes = await f.readAsBytes();
      if (!_sameRecord(_parse(e.id, bytes)?.entry, e)) {
        index.remove(e.id);
        return;
      }
      final r = await deleteFileIfMatches(f.path, bytes: bytes);
      if (r.outcome == DeleteOutcome.deleted || r.outcome == DeleteOutcome.absent) index.remove(e.id);
    } on PathNotFoundException {
      index.remove(e.id);
    } on Object catch (x) {
      debugPrint('Deleting a history record failed: ${x.runtimeType}');
    }
  }

  @override
  Future<String?> keep({
    required String binderId,
    required String pageId,
    required String boxId,
    required String beforeRevision,
    required String afterRevision,
    required Map<String, Object?> document,
    String by = '',
  }) => _serial(() async {
    final id = newId();
    final target = _file(id);
    final tmp = File('${target.path}.tmp');
    List<int>? bytes;
    // What this call wrote, whole or cut short. A write cut short counts only
    // from the binder's id on: an empty file, or the few bytes every record
    // begins with, is not shown to be this one.
    final least = utf8.encode(jsonEncode({'format': stewardHistoryFormat, 'binderId': binderId})).length - 1;
    bool own(List<int> found) =>
        found.length >= least && found.length <= bytes!.length && listEquals(found, bytes.sublist(0, found.length));
    try {
      final index = await _load();
      bytes = utf8.encode(
        jsonEncode({
          'format': stewardHistoryFormat,
          'binderId': binderId,
          'pageId': pageId,
          'boxId': boxId,
          'at': clock().toUtc().toIso8601String(),
          'beforeRevision': beforeRevision,
          'afterRevision': afterRevision,
          'by': by,
          'document': document,
        }),
      );
      await directory.create(recursive: true);
      await tmp.writeAsBytes(bytes, flush: true);
      await hook?.call('written', tmp);
      if (!listEquals(await tmp.readAsBytes(), bytes) || !await publishExclusive(tmp, target.path)) {
        await _drop(tmp, own);
        return null;
      }
      await hook?.call('published', target);
      final kept = _parse(id, bytes);
      if (kept == null || !listEquals(await target.readAsBytes(), bytes)) {
        await _drop(target, own);
        return null;
      }
      index[id] = kept.entry;
      return id;
    } on Object catch (e) {
      debugPrint('Keeping a history record failed: ${e.runtimeType}');
      if (bytes != null) {
        await _drop(tmp, own);
        await _drop(target, own);
      }
      return null;
    }
  });

  @override
  Future<List<StewardHistoryEntry>> listFor(String pageId, String boxId) async {
    if (_nothing) return const [];
    return _serial(() async {
      final index = await _load();
      return [
        for (final e in index.values)
          if (e.pageId == pageId && e.boxId == boxId && !_expired(e)) e,
      ]..sort((a, b) => b.at.compareTo(a.at));
    });
  }

  @override
  Future<Map<String, Object?>?> read(String id) => _serial(() async {
    final e = (await _load())[id];
    if (e == null || _expired(e)) return null;
    try {
      // The file as it is now: still the record that was listed, or nothing.
      final now = _parse(id, await _file(id).readAsBytes());
      return _sameRecord(now?.entry, e) ? now!.document : null;
    } on FileSystemException {
      return null;
    }
  });

  @override
  Future<void> forget(String pageId, String boxId, {String? id}) async {
    if (_nothing) return;
    await _serial(() async {
      final index = await _load();
      for (final e in index.values.toList()) {
        if (e.pageId == pageId && e.boxId == boxId && (id == null || e.id == id)) await _delete(index, e);
      }
    });
  }

  @override
  Future<void> expire() async {
    if (_nothing) return;
    await _serial(() async {
      final index = await _load();
      for (final e in index.values.toList()) {
        if (_expired(e)) await _delete(index, e);
      }
    });
  }
}

/// The kept texts of one notebook, and the timer that deletes old ones.
class StewardHistoryWatch {
  StewardHistoryWatch(this.history);

  final StewardHistory history;
  Timer? _daily;

  // What is too old is deleted now and once a day, whatever pages are read.
  void start() {
    if (_daily != null) return;
    _daily = Timer.periodic(const Duration(days: 1), (_) => unawaited(_quiet(history.expire())));
    unawaited(_quiet(history.expire()));
  }

  void stop() => _daily?.cancel();

  // Every page read, written, installed or merged on the screen comes by here:
  // what was kept of a box that is encrypted or sealed now is deleted at once.
  void saw(NotedPage p) {
    for (final n in p.nodes) {
      if (n is BoxRecord && (n.isSealed || isEncryptedBox(n))) {
        unawaited(_quiet(history.forget(p.id, n.id)));
      }
    }
  }

  static Future<void> _quiet(Future<void> job) async {
    try {
      await job;
    } on Object catch (e) {
      debugPrint('Deleting kept texts failed: ${e.runtimeType}');
    }
  }
}
