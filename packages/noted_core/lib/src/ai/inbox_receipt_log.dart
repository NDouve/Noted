// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'ai_code.dart';
import 'ai_mcp_log.dart';

// The receipts of the entries this computer's MCP servers file to a binder's
// `Inbox.md`: extra keys on lines of the access log. Pure functions: no file
// access, no clock.

/// The `op` of an access-log line that is an [InboxReceiptRow].
const String inboxReceiptOp = 'inbox_receipt';

/// How long a finished receipt is kept, from its time. Later the same
/// `entry_id` counts as new. An unfinished one is kept for good.
const Duration inboxReceiptKept = Duration(days: 90);

/// The connection of every AI app on this computer: they share their entry ids.
const String localConnectionId = 'local';

/// What is remembered of one filing: ids, hashes, and what the entry's bytes are
/// worked out from together with the text of a retry. Never the text or title.
///
/// The keys of an [AiEntryRow] are there too. An older Noted, which doesn't know
/// receipts, keeps such a line when it trims the log for as long as `t` isn't a
/// day ago: so `t` is the day the receipt may go, not the time of the row.
final class InboxReceiptRow {
  const InboxReceiptRow({
    required this.time,
    required this.connection,
    required this.binder,
    required this.folder,
    required this.entry,
    required this.content,
    required this.made,
    required this.label,
    required this.eol,
    required this.version,
    required this.state,
  });

  /// When this row was written.
  final DateTime time;
  final String connection;

  /// The binder's id and its folder's identity.
  final String binder;
  final String folder;

  /// The `entry_id`.
  final String entry;

  /// The hash of the title and text.
  final String content;

  /// The time and label in the entry's heading, and its line ending.
  final DateTime made;
  final String label;
  final String eol;

  /// The version of `Inbox.md` the write was for.
  final String version;

  /// [AiEntryState.started]: it may be in the file. Never [AiEntryState.kept].
  final AiEntryState state;

  bool get isFinished => state != AiEntryState.started;

  /// Whether the row still counts at [now].
  bool counts(DateTime now) => !isFinished || now.difference(time) < inboxReceiptKept;

  static final DateTime _never = DateTime.utc(9999);

  static const Map<String, String> _eols = {'lf': '\n', 'crlf': '\r\n', 'cr': '\r'};

  /// The row as one line of the access log, without the newline.
  String encode() => jsonEncode({
    ...AiMcpLogEntry(
      time: time,
      code: connection,
      target: AiCodeTarget.binder(binder),
      op: inboxReceiptOp,
      result: state.wire,
    ).toJson(),
    ...AiEntryRow(
      time: isFinished ? time.add(inboxReceiptKept) : _never,
      code: connection,
      box: binder,
      entry: entry,
      content: content,
      attempt: '-',
      state: state,
    ).toJson(),
    'folder': folder,
    'made': made.toUtc().toIso8601String(),
    'by': label,
    'eol': _eols.entries.firstWhere((e) => e.value == eol).key,
    'version': version,
  });

  static InboxReceiptRow? _of(Map<Object?, Object?> json) {
    final time = DateTime.tryParse('${json['time']}'), made = DateTime.tryParse('${json['made']}');
    final state = AiEntryState.fromWire(json['state']);
    final eol = _eols[json['eol']];
    if (time == null || made == null || state == null || state == AiEntryState.kept || eol == null) return null;
    final texts = [for (final k in const ['code', 'box', 'folder', 'entry', 'content', 'by', 'version']) json[k]];
    if (texts.any((v) => v is! String)) return null;
    final [connection, binder, folder, entry, content, label, version] = texts.cast<String>();
    return InboxReceiptRow(
      time: time.toUtc(),
      connection: connection,
      binder: binder,
      folder: folder,
      entry: entry,
      content: content,
      made: made.toUtc(),
      label: label,
      eol: eol,
      version: version,
      state: state,
    );
  }
}

/// The receipts in the text of the access log, by connection and entry id: the
/// last row of each. [unreadable] are the entries with a row this build can't
/// read (a newer format, say): what became of them can't be told.
typedef InboxReceiptRows = ({Map<(String, String), InboxReceiptRow> rows, Set<(String, String)> unreadable});

InboxReceiptRows parseInboxReceipts(String text) {
  final InboxReceiptRows out = (rows: {}, unreadable: {});
  for (final line in const LineSplitter().convert(text)) {
    if (_read(line) case (final key, final row)?) {
      if (row == null) {
        out.unreadable.add(key);
      } else {
        out.rows[key] = row;
      }
    }
  }
  return out;
}

/// Whether a line of the access log is a receipt, one this build can't read
/// included.
bool isInboxReceiptLine(String line) => _read(line) != null;

/// Which of the access log's [lines] (by index) must outlast a trim at [now]:
/// the last receipt of each entry while it counts, and every receipt this build
/// can't read.
Set<int> inboxReceiptLinesToKeep(List<String> lines, DateTime now) {
  final last = <(String, String), int>{}, keep = <int>{};
  final rows = <int, InboxReceiptRow>{};
  for (var i = 0; i < lines.length; i++) {
    if (_read(lines[i]) case (final key, final row)?) {
      if (row == null) {
        keep.add(i);
      } else {
        rows[last[key] = i] = row;
      }
    }
  }
  return keep..addAll([for (final i in last.values) if (rows[i]!.counts(now)) i]);
}

// The entry a line is a receipt of, with the receipt (null: it can't be read), or
// null for any other line. One cut short by a crash is no receipt: nothing is
// written before its row is whole on the disk.
((String, String), InboxReceiptRow?)? _read(String line) {
  if (!line.contains(inboxReceiptOp)) return null;
  final Object? json;
  try {
    json = jsonDecode(line);
  } on FormatException {
    return null;
  }
  if (json is! Map || json['op'] != inboxReceiptOp) return null;
  return (('${json['code']}', '${json['entry']}'), InboxReceiptRow._of(json));
}
