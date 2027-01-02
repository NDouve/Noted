// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'ai_code_format.dart' show aiKeyHash;

/// The name of the app's log of `entry_id` appends, beside `ai-activity.json`
/// in its data folder (run 2026-12-13-02, task 1): one JSON object per line
/// ([AiEntryRow]). Only the app writes it; the MCP server reads it. Local to
/// the device: never synced. The server's own rows are extra keys on lines of
/// its access log, with the operation [aiEntryLogOp].
const String aiEntriesFileName = 'ai-entries.jsonl';

/// The `op` of an access-log line that carries an [AiEntryRow].
const String aiEntryLogOp = 'write_entry';

/// How long an `entry_id` is remembered, from a row's time. Later the same id
/// counts as new.
const Duration aiEntryWindow = Duration(hours: 24);

/// Whether [id] may be an `entry_id`: 1 to 64 letters, digits, `-` and `_`.
bool isAiEntryId(String id) => RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(id);

/// What a row holds of the markdown written: the first 16 hex characters of
/// its SHA-256, never the text.
String aiEntryContentHash(String content) => aiKeyHash(content).substring(0, 16);

/// How far one try of an entry got.
enum AiEntryState {
  /// About to be written. Alone it says nothing about the file: a crash may
  /// have come before or after the publish ([settleAiEntry]).
  started('started'),

  /// In the page file.
  landed('landed'),

  /// Not in the file, but the app holds it on screen or in recovery.
  kept('kept'),

  /// Nothing was published, for certain.
  voided('void');

  const AiEntryState(this.wire);

  /// The value in the log.
  final String wire;

  static AiEntryState? fromWire(Object? wire) {
    for (final s in values) {
      if (s.wire == wire) return s;
    }
    return null;
  }
}

/// One row of the log: ids, hashes and revisions only, never content.
final class AiEntryRow {
  const AiEntryRow({
    required this.time,
    required this.code,
    required this.box,
    required this.entry,
    required this.content,
    required this.attempt,
    required this.state,
    this.before,
    this.saved,
    this.after,
    this.page,
  });

  final DateTime time;

  /// The code's id, the box's id and the `entry_id`: together they name the
  /// entry.
  final String code;
  final String box;
  final String entry;

  /// [aiEntryContentHash] of the markdown.
  final String content;

  /// The random id of one try; a retry has another.
  final String attempt;
  final AiEntryState state;

  /// The box's content revision before the write; for an open page [before] is
  /// the box on screen and [saved] the one in the file.
  final String? before;
  final String? saved;

  /// The revision with the entry in: on a `started` row the one expected, on a
  /// `landed` row that of the content the write made.
  final String? after;

  /// The id of the page the box was on, which a rename or a move of the page
  /// keeps. Null in a row written before rows had it.
  final String? page;

  /// This try in another state, at [time].
  AiEntryRow to(AiEntryState state, DateTime time, {String? after}) => AiEntryRow(
    time: time,
    code: code,
    box: box,
    entry: entry,
    content: content,
    attempt: attempt,
    state: state,
    before: before,
    saved: saved,
    after: after ?? this.after,
    page: page,
  );

  /// Whether this row still counts at [now].
  bool inWindow(DateTime now) => now.difference(time) < aiEntryWindow;

  static AiEntryRow? fromJson(Object? json) {
    if (json is! Map) return null;
    final t = json['t'];
    final time = t is String ? DateTime.tryParse(t) : null;
    final state = AiEntryState.fromWire(json['state']);
    if (time == null || state == null) return null;
    final names = [for (final k in const ['code', 'box', 'entry', 'content', 'attempt']) json[k]];
    if (names.any((v) => v is! String || v.isEmpty)) return null;
    String? revision(String key) => json[key] is String ? json[key] as String : null;
    final page = revision('page');
    return AiEntryRow(
      time: time.toUtc(),
      code: names[0]! as String,
      box: names[1]! as String,
      entry: names[2]! as String,
      content: names[3]! as String,
      attempt: names[4]! as String,
      state: state,
      before: revision('before'),
      saved: revision('saved'),
      after: revision('after'),
      page: page == null || page.isEmpty ? null : page,
    );
  }

  Map<String, Object?> toJson() => {
    't': time.toUtc().toIso8601String(),
    'code': code,
    'box': box,
    'entry': entry,
    'content': content,
    'attempt': attempt,
    'state': state.wire,
    if (before != null) 'before': before,
    if (saved != null) 'saved': saved,
    if (after != null) 'after': after,
    if (page != null) 'page': page,
  };
}

/// The row on one line of either log, or null: a line that isn't JSON (cut
/// short by a crash) and any other kind of line have none.
AiEntryRow? parseAiEntryRow(String line) {
  try {
    return AiEntryRow.fromJson(jsonDecode(line));
  } on FormatException {
    return null;
  }
}

/// The rows in the text of either log, in file order.
List<AiEntryRow> parseAiEntryRows(String text) => [
  for (final line in const LineSplitter().convert(text.startsWith('\uFEFF') ? text.substring(1) : text))
    if (line.trim().isNotEmpty) ?parseAiEntryRow(line),
];

/// What the logs say about an entry ([aiEntryStanding]).
enum AiEntryStanding {
  /// Never tried, or every try was void: write it.
  none,

  /// In the file: [AiEntryView.row] is its `landed` row.
  landed,

  /// Held by the app: not to be written again.
  kept,

  /// Only tries that never said how they ended ([AiEntryView.unfinished]):
  /// [settleAiEntry] decides.
  unfinished,

  /// The id was used with other content.
  otherContent,
}

/// An entry's standing, with the rows behind it.
typedef AiEntryView = ({AiEntryStanding standing, AiEntryRow? row, List<AiEntryRow> unfinished});

/// The standing of the entry ([code], [box], [entry]) with [content] (its hash)
/// in [rows] at [now], over all its tries in the window: any landed, else any
/// kept, else any that is only started, else none. A void row cancels its own
/// try and no other. The rows of [except], the try that asks, don't count.
AiEntryView aiEntryStanding(
  Iterable<AiEntryRow> rows, {
  required String code,
  required String box,
  required String entry,
  required String content,
  required DateTime now,
  String? except,
}) {
  final mine = [
    for (final r in rows)
      if (r.code == code && r.box == box && r.entry == entry && r.attempt != except && r.inWindow(now)) r,
  ];
  AiEntryView view(AiEntryStanding s, [AiEntryRow? row, List<AiEntryRow> unfinished = const []]) =>
      (standing: s, row: row, unfinished: unfinished);
  if (mine.any((r) => r.content != content)) return view(AiEntryStanding.otherContent);
  for (final (state, standing) in const [
    (AiEntryState.landed, AiEntryStanding.landed),
    (AiEntryState.kept, AiEntryStanding.kept),
  ]) {
    for (final r in mine) {
      if (r.state == state) return view(standing, r);
    }
  }
  final voided = {for (final r in mine) if (r.state == AiEntryState.voided) r.attempt};
  final unfinished = [for (final r in mine) if (!voided.contains(r.attempt)) r];
  return unfinished.isEmpty ? view(AiEntryStanding.none) : view(AiEntryStanding.unfinished, null, unfinished);
}

/// What the box in the file says about tries that never said how they ended.
enum AiEntryOutcome { landed, notLanded, unknown }

/// Settles the [unfinished] tries by [onFile], the content revision of the box as the
/// file of page [page] holds it: at the `after` of one it landed ([row]); at the
/// `before` of one, with nothing of the page [held] in recovery, it did not;
/// anything else can't be told, and is never guessed. A try for another page is
/// not settled here, and while there is one nothing counts as not landed: that
/// page may hold it. A row that names no page counts for any.
({AiEntryOutcome outcome, AiEntryRow? row}) settleAiEntry(
  List<AiEntryRow> unfinished,
  String? onFile, {
  required String page,
  required bool held,
}) {
  if (onFile == null) return (outcome: AiEntryOutcome.unknown, row: null);
  for (final r in unfinished) {
    if (r.after == onFile && (r.page ?? page) == page) return (outcome: AiEntryOutcome.landed, row: r);
  }
  final here = unfinished.every((r) => (r.page ?? page) == page);
  final at = unfinished.any((r) => r.before == onFile || r.saved == onFile);
  return (outcome: here && at && !held ? AiEntryOutcome.notLanded : AiEntryOutcome.unknown, row: null);
}
