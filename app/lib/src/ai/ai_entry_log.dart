// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:noted_core/noted_core.dart';

/// The app's log of `entry_id` appends ([aiEntriesFileName], run 2026-12-13-02,
/// task 1), read together with the rows the MCP server left on its own access
/// log while Noted was closed. Ids, hashes and revisions only, never content.
///
/// A log that is there but can't be read is never taken as empty: [rows] is
/// then null, and the caller writes nothing.
class AiEntryLog {
  AiEntryLog(this.file, {required this.serverLog});

  /// The app's own file: only the app writes it.
  final File file;

  /// The server's access log: read only here.
  final File serverLog;

  /// How long a file that can't be read, written or locked is tried again.
  static const Duration patience = Duration(seconds: 1);

  /// How many rows are appended before the old ones are dropped again.
  static const int trimEvery = 500;

  /// The clock (a test moves it).
  @visibleForTesting
  DateTime Function() clock = DateTime.now;

  DateTime get now => clock().toUtc();

  // The rows of [file], once read: they are used before the file, so a later
  // row that couldn't be written still counts in this session.
  List<AiEntryRow>? _own;
  int _appended = 0;

  // The rows of [f]: none when it isn't there, null when it can't be read.
  static List<AiEntryRow>? _read(File f) {
    try {
      // As bytes, decoded leniently: a character cut by a crash must not hide
      // the other rows.
      return parseAiEntryRows(utf8.decode(f.readAsBytesSync(), allowMalformed: true));
    } on Object {
      return FileSystemEntity.typeSync(f.path) == FileSystemEntityType.notFound ? const [] : null;
    }
  }

  /// Every row of both logs, now; null when one can't be read.
  List<AiEntryRow>? rows() {
    final own = _own ??= switch (_read(file)) {
      final r? => [...r],
      null => null,
    };
    final server = _read(serverLog);
    return own == null || server == null ? null : [...own, ...server];
  }

  /// Waits until both logs can be read, up to [patience]. False: they can't.
  Future<bool> ready() => _retry(() => rows() != null);

  /// Appends [row]. Returns false when it couldn't be written within
  /// [patience]: a `started` row then doesn't count, and nothing may be
  /// written; any other row still counts until the app closes.
  Future<bool> append(AiEntryRow row) async {
    final started = row.state == AiEntryState.started;
    if (!started) _own?.add(row);
    final done = await _retry(() => _write(row));
    if (done && started) _own?.add(row);
    if (done && ++_appended >= trimEvery) trim();
    return done;
  }

  static Future<bool> _retry(bool Function() once) async {
    final until = DateTime.now().add(patience);
    while (!once()) {
      if (DateTime.now().isAfter(until)) return false;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return true;
  }

  bool _write(AiEntryRow row) {
    try {
      withFileLock(file, () {
        final raf = file.openSync(mode: FileMode.append);
        try {
          // A last line cut short by a crash has no newline: this row starts a
          // line of its own.
          final length = raf.lengthSync();
          var lead = '';
          if (length > 0) {
            raf.setPositionSync(length - 1);
            if (raf.readByteSync() != 0x0A) lead = '\n';
            raf.setPositionSync(length);
          }
          raf.writeStringSync('$lead${jsonEncode(row.toJson())}\n');
          raf.flushSync();
        } finally {
          raf.closeSync();
        }
      }, timeout: Duration.zero);
      return true;
    } on Object {
      return false;
    }
  }

  /// Drops the rows that are older than the window. A file that can't be
  /// locked, read or written stays as it is until the next time.
  void trim() {
    _appended = 0;
    final at = now;
    _own?.removeWhere((r) => !r.inWindow(at));
    try {
      if (!file.existsSync()) return;
      withFileLock(file, () {
        final lines = const LineSplitter().convert(utf8.decode(file.readAsBytesSync(), allowMalformed: true));
        final kept = [
          for (final line in lines)
            if (parseAiEntryRow(line)?.inWindow(at) ?? false) line,
        ];
        if (kept.length == lines.length) return;
        writeFileAtomically(file, kept.isEmpty ? '' : '${kept.join('\n')}\n');
      }, timeout: const Duration(milliseconds: 200));
    } on Object {
      // Nothing is lost: old rows don't count anyway.
    }
  }
}
