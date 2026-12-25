// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';

import 'package:noted_core/noted_core_read.dart' show AiCodeTarget, AiCodeTargetKind, AiMcpLogEntry;
import 'package:noted_mcp/noted_mcp.dart';

import 'data_folder.dart';

/// The connector's access log, `access-log.jsonl` in its data folder: one line
/// for each thing a call reached, append only.
///
/// `{"v":1,"time":...,"connection":...,"tool":...,"binder":id or null,"outcome":...}`:
/// ids and statuses, never a title, a text or a key.
final class AccessLog {
  AccessLog(this._files, this._folders);

  static const String fileName = 'access-log.jsonl';

  final StoreFiles _files;
  final FolderSource _folders;

  // The folders the call in this zone has read.
  static const Symbol _reads = #notedConnectorReads;

  /// The folders, for the tools: what a call reads is kept until it ends, so its
  /// lines can name the binder a page is in.
  late final FolderSource folders = _Folders(this);

  /// Where the tools log.
  late final AuditSink sink = _Sink(this);

  /// Runs a call whose lines are written here.
  Future<T> during<T>(Future<T> Function() call) => runZoned(call, zoneValues: {_reads: <BinderFolder>[]});

  void _write(AiMcpLogEntry e) {
    final line = jsonEncode({
      'v': 1,
      'time': e.time.toUtc().toIso8601String(),
      'connection': e.code,
      'tool': e.op,
      'binder': _binderOf(e.target),
      'outcome': e.result,
    });
    // A line that a stop left half written stays, and spoils no other.
    final last = _files.exists(fileName) ? _files.tail(fileName, 1).$2.firstOrNull : null;
    final torn = last != null && last != 0x0a;
    _files.append(fileName, utf8.encode('${torn ? '\n' : ''}$line\n'));
  }

  static String? _binderOf(AiCodeTarget target) {
    if (target.kind == AiCodeTargetKind.binder) return target.id == '-' ? null : target.id;
    final page = target.kind == AiCodeTargetKind.page ? target.id : target.page;
    if (page == null) return null;
    final read = Zone.current[_reads] as List<BinderFolder>? ?? const [];
    for (final f in read) {
      if (f.granted && f.files.containsKey('$page.canvas')) return f.binderId;
    }
    // A page file can have another name than its id.
    for (final f in read) {
      if (f.granted && NotedLibrary.fromFolders([f]).page(page) != null) return f.binderId;
    }
    return null;
  }
}

final class _Folders implements FolderSource {
  _Folders(this._log);

  final AccessLog _log;

  @override
  Future<List<BinderFolder>> read(List<Grant> grants) async {
    final out = await _log._folders.read(grants);
    (Zone.current[AccessLog._reads] as List<BinderFolder>?)
      ?..clear()
      ..addAll(out);
    return out;
  }
}

final class _Sink implements AuditSink {
  _Sink(this._log);

  final AccessLog _log;

  @override
  Future<void> record(AiMcpLogEntry entry) async => _log._write(entry);
}
