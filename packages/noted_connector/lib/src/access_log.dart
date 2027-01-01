// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:noted_core/noted_core_read.dart' show AiMcpLogEntry;
import 'package:noted_mcp/noted_mcp.dart' show AuditSink, RemoteTools;

import 'data_folder.dart';

/// The connector's access log, `access-log.jsonl` in its data folder: one line
/// for each binder a call reached, or one for a call that reached none, append
/// only.
///
/// `{"v":1,"time":...,"connection":...,"tool":name or null,"binder":id or null,"outcome":...}`:
/// ids and statuses, never a title, a text, a key or anything a client sent. A
/// change request's line has a `box` too, of a page that was read.
final class AccessLog implements AuditSink {
  AccessLog(this._files, this._clock, {this._requests = const {}});

  // The change requests' tools; none without the switch.
  final Set<String> _requests;

  static const String fileName = 'access-log.jsonl';

  final StoreFiles _files;
  final DateTime Function() _clock;

  @override
  Future<void> record(AiMcpLogEntry entry, {String? binderId}) async =>
      _write(entry.time, entry.code, tool: entry.op, binderId: binderId, outcome: entry.result);

  /// A call that never came to the tools. [tool] is what it named.
  void refused(String connectionId, Object? tool, String outcome) => _write(_clock(), connectionId, tool: tool, outcome: outcome);

  /// A change request's line: it names the box, where one was reached.
  void request(String connectionId, String tool, {String? box, String? binderId, required String outcome}) =>
      _write(_clock(), connectionId, tool: tool, box: box, binderId: binderId, outcome: outcome);

  void _write(DateTime time, String connectionId, {required Object? tool, String? box, String? binderId, required String outcome}) {
    final line = jsonEncode({
      'v': 1,
      'time': time.toUtc().toIso8601String(),
      'connection': connectionId,
      // A name that is no tool's is the client's text.
      'tool': RemoteTools.tools.any((t) => t.name == tool) || _requests.contains(tool) ? tool : null,
      'binder': binderId,
      'box': ?box,
      'outcome': outcome,
    });
    // A line that a stop left half written stays, and spoils no other.
    final last = _files.exists(fileName) ? _files.tail(fileName, 1).$2.firstOrNull : null;
    final torn = last != null && last != 0x0a;
    _files.append(fileName, utf8.encode('${torn ? '\n' : ''}$line\n'));
  }
}
