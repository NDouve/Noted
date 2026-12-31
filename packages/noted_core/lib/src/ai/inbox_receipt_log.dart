// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'ai_code.dart';
import 'ai_mcp_log.dart';

// The receipts of the entries this computer's MCP servers file to a binder's
// `Inbox.md`: extra keys on lines of the access log, and while Noted shortens the
// log also in a file beside it. Pure functions: no file access, no clock.

/// The `op` of an access-log line that is an [InboxReceiptRow].
const String inboxReceiptOp = 'inbox_receipt';

/// What the path of the access log ends with for the file of its receipts: the
/// lines Noted keeps there, in the log's form, before it writes over the log.
/// Only Noted writes and deletes it, while it holds the log's lock; the server
/// reads it.
const String inboxReceiptsFileSuffix = '.receipts';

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
/// row of each that counts ([mergeInboxReceiptLines]). [unreadable] are the entries with a row this build can't
/// read (a newer format, say): what became of them can't be told.
typedef InboxReceiptRows = ({Map<(String, String), InboxReceiptRow> rows, Set<(String, String)> unreadable});

/// The receipts in [text], the log's, and in [beside], that of the file of its
/// receipts ([inboxReceiptsFileSuffix]).
InboxReceiptRows parseInboxReceipts(String text, {String beside = ''}) {
  final found = _counting(const LineSplitter().convert(text), const LineSplitter().convert(beside));
  return (
    rows: {for (final MapEntry(:key, :value) in found.rows.entries) key: value.row},
    unreadable: {for (final (:key, line: _, isBeside: _) in found.unreadable) key},
  );
}

/// Whether a line of the access log is a receipt, one this build can't read
/// included.
bool isInboxReceiptLine(String line) => _read(line) != null;

/// Which of the access log's [lines] (by index) must outlast a trim at [now]:
/// the last receipt of each entry while it counts, and every receipt this build
/// can't read.
Set<int> inboxReceiptLinesToKeep(List<String> lines, DateTime now) => mergeInboxReceiptLines(lines, const [], now).log;

/// Which lines, by index, are the receipts that count at [now]: of [log], the
/// access log's, and of [beside], those of the file of its receipts
/// ([inboxReceiptsFileSuffix]). In one file the last row of an entry counts,
/// whatever its time: the clock may have been set back. Between the last row in the
/// log and the last one beside it, the newer by its time; of one time, the log's.
/// Every receipt this build can't read counts too. No receipt is in both sets:
/// those of `beside` are missing from the log.
({Set<int> log, Set<int> beside}) mergeInboxReceiptLines(List<String> log, List<String> beside, DateTime now) {
  final found = _counting(log, beside);
  final ({Set<int> log, Set<int> beside}) out = (log: {}, beside: {});
  void add(int line, bool isBeside) => (isBeside ? out.beside : out.log).add(line);
  for (final (:row, :line, :isBeside) in found.rows.values) {
    if (row.counts(now)) add(line, isBeside);
  }
  final inLog = {for (final r in found.unreadable) if (!r.isBeside) log[r.line]};
  for (final r in found.unreadable) {
    if (!r.isBeside || inLog.add(beside[r.line])) add(r.line, r.isBeside);
  }
  return out;
}

typedef _Placed = ({InboxReceiptRow row, int line, bool isBeside});

// The row of each entry that counts. A stopped trim leaves a row in the log that
// is older than the last one beside it, so between the files the time decides.
({Map<(String, String), _Placed> rows, List<({(String, String) key, int line, bool isBeside})> unreadable}) _counting(
  List<String> log,
  List<String> beside,
) {
  final unreadable = <({(String, String) key, int line, bool isBeside})>[];
  Map<(String, String), _Placed> lastOf(List<String> lines, {required bool isBeside}) {
    final rows = <(String, String), _Placed>{};
    for (var i = 0; i < lines.length; i++) {
      if (_read(lines[i]) case (final key, final row)?) {
        if (row == null) {
          unreadable.add((key: key, line: i, isBeside: isBeside));
        } else {
          rows[key] = (row: row, line: i, isBeside: isBeside);
        }
      }
    }
    return rows;
  }

  final rows = lastOf(beside, isBeside: true);
  for (final MapEntry(:key, :value) in lastOf(log, isBeside: false).entries) {
    if (!(rows[key]?.row.time.isAfter(value.row.time) ?? false)) rows[key] = value;
  }
  return (rows: rows, unreadable: unreadable);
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
