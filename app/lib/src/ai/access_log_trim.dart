// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:noted_core/noted_core.dart';

/// Shortens the MCP server's access log ([AiAccessService.trimMcpLog]).
///
/// The log is written over in place, under a lock on the file itself, so a
/// server appending at the same moment waits instead of being lost. Such an
/// overwrite can stop at any byte, and its parts can reach the disk in any
/// order. So the receipts of filings that still count are in a file beside the
/// log first ([inboxReceiptsFileSuffix]): without one, the entry could be filed
/// again. That file goes when the shortened log is on the disk; one that a stop
/// left is put back into the log by the next trim before anything else.
class AccessLogTrim {
  AccessLogTrim(this.log);

  final File log;

  /// The receipts beside the log.
  late final File beside = File('${log.path}$inboxReceiptsFileSuffix');

  static const int _newline = 0x0A;

  // A time at which no receipt is too old.
  static final DateTime _noneTooOld = DateTime.utc(1);

  /// Keeps the last [keep] lines and, of those before them, the ones that count
  /// at [now]. Returns whether it trimmed. A file that can't be opened, locked,
  /// read or copied is not touched.
  bool run({required int keep, required DateTime now}) {
    RandomAccessFile? raf;
    try {
      if (!log.existsSync()) return false;
      raf = log.openSync(mode: FileMode.append);
      // A short wait for the lock; if another process keeps it, leave the
      // file as it is (the next change tries again).
      final until = DateTime.now().add(const Duration(milliseconds: 500));
      while (true) {
        try {
          raf.lockSync(FileLock.exclusive);
          break;
        } on FileSystemException {
          if (DateTime.now().isAfter(until)) return false;
          sleep(const Duration(milliseconds: 20));
        }
      }
      try {
        return _trim(raf, keep, now);
      } finally {
        raf.unlockSync();
      }
    } on Object {
      return false;
    } finally {
      try {
        raf?.closeSync();
      } on Object {
        // Nothing to do.
      }
    }
  }

  bool _trim(RandomAccessFile raf, int keep, DateTime now) {
    var lines = _split(_read(raf));
    final had = beside.existsSync();
    if (had) {
      final kept = [for (final l in _split(beside.readAsBytesSync())) _text(l)];
      final missing = mergeInboxReceiptLines([for (final l in lines) _text(l)], kept, now).beside.toList()..sort();
      if (missing.isNotEmpty) {
        final torn = lines.isNotEmpty && lines.last.last != _newline;
        final back = [if (torn) '\n', for (final i in missing) '${kept[i]}\n'].join();
        raf.setPositionSync(raf.lengthSync());
        raf.writeFromSync(utf8.encode(back));
        lines = _split(_read(raf));
      }
      raf.flushSync();
    }
    final texts = [for (final l in lines) _text(l)];
    final receipts = inboxReceiptLinesToKeep(texts, now);
    final first = lines.length - keep;
    bool stays(int i) =>
        i >= first ||
        (isInboxReceiptLine(texts[i]) ? receipts.contains(i) : parseAiEntryRow(texts[i])?.inWindow(now) ?? false);
    if ([for (var i = 0; i < first; i++) i].every(stays)) {
      // The log holds what is beside it, on the disk.
      if (had) _dropBeside();
      return false;
    }
    // What is beside the log is older than what this trim drops, and would count
    // again without it.
    if (receipts.isEmpty && had && !_dropBeside()) return false;
    // Nor does a receipt stay that a later one of its entry replaced: a stop
    // could leave it without that one.
    final last = inboxReceiptLinesToKeep(texts, _noneTooOld);
    final out = (BytesBuilder()..add([
          for (final (i, l) in lines.indexed)
            if (stays(i) && (last.contains(i) || !isInboxReceiptLine(texts[i]))) ...l,
        ])).takeBytes();
    if (receipts.isNotEmpty) {
      final copy = [
        for (final (i, t) in texts.indexed)
          if (receipts.contains(i)) '$t\n',
      ].join();
      beside.writeAsStringSync(copy, flush: true);
    }
    if (last.isNotEmpty) {
      // The old receipts go first: the end of an old line after the start of a
      // new one could read as a receipt that never was. No part of a line with
      // these bytes in it is JSON. The last one of each entry goes after the
      // others are gone from the disk, or an older one could count again.
      for (final older in [true, false]) {
        var at = 0;
        for (final (i, l) in lines.indexed) {
          if (isInboxReceiptLine(texts[i]) && last.contains(i) != older) {
            overwrite(raf, at, Uint8List(l.last == _newline ? l.length - 1 : l.length));
          }
          at += l.length;
        }
        flush(raf);
      }
    }
    // Opened with FileMode.append, the file is still read-write: the lines that
    // stay are written over its start and only then is it shortened.
    overwrite(raf, 0, out);
    flush(raf);
    raf.truncateSync(out.length);
    flush(raf);
    if (receipts.isNotEmpty) _dropBeside();
    return true;
  }

  /// Writes [bytes] over the log at [at]; a test stops it part way.
  @protected
  void overwrite(RandomAccessFile raf, int at, List<int> bytes) {
    raf.setPositionSync(at);
    raf.writeFromSync(bytes);
  }

  /// Waits until what was written is on the disk; a test stops it there.
  @protected
  void flush(RandomAccessFile raf) => raf.flushSync();

  /// Deletes the receipts beside the log; a test stops before it.
  @protected
  void deleteBeside() => beside.deleteSync();

  // Emptied first: a delete the disk never saw leaves nothing in it. False: another
  // program holds it, and the next trim removes it.
  bool _dropBeside() {
    try {
      beside.writeAsStringSync('', flush: true);
      deleteBeside();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  static Uint8List _read(RandomAccessFile raf) {
    final length = raf.lengthSync();
    raf.setPositionSync(0);
    final bytes = raf.readSync(length);
    if (bytes.length != length) throw const FileSystemException('The access log changed');
    return bytes;
  }

  // The lines with their newline; a last line without one is a line being written.
  static List<Uint8List> _split(Uint8List bytes) {
    final out = <Uint8List>[];
    for (var start = 0; start < bytes.length;) {
      final end = bytes.indexOf(_newline, start);
      final next = end < 0 ? bytes.length : end + 1;
      out.add(Uint8List.sublistView(bytes, start, next));
      start = next;
    }
    return out;
  }

  static String _text(Uint8List line) =>
      utf8.decode(line.last == _newline ? Uint8List.sublistView(line, 0, line.length - 1) : line, allowMalformed: true);
}
