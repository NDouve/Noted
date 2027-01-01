// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_core/noted_core_read.dart';

// Filing to a binder's inbox (`Inbox.md`): the entry's bytes, the append, and
// how a retried filing is told from a new one. Pure functions and the
// interface; nothing here reads or writes a file.

/// One filing, as a [RemoteTools] call asks for it.
final class InboxRequest {
  const InboxRequest({
    required this.connectionId,
    required this.binderId,
    required this.folderId,
    required this.revision,
    required this.entryId,
    required this.label,
    required this.text,
    this.title,
    this.adopted = false,
    this.binderFile,
  });

  final String connectionId;
  final String binderId;
  final String folderId;

  /// The revision of the grants the call was allowed by.
  final String revision;

  /// The caller's own id for the entry: the same id with the same text is the
  /// same filing.
  final String entryId;

  final String label;
  final String text;
  final String? title;

  /// Whether the user chose the binder's `Inbox.md` though it has no header
  /// line (the binder file's `inboxState`).
  final bool adopted;

  /// The binder file the call was decided by, as it was read.
  final List<int>? binderFile;
}

enum InboxOutcome {
  /// The entry is in the file.
  filed('filed'),

  /// An earlier call with this entry id had put it there.
  alreadyFiled('already_filed'),

  /// The entry is not in the file and won't appear by itself. Sending the call
  /// again may file it.
  notFiled('not_filed'),

  /// The write may have landed. The same call again never adds a second copy: it
  /// answers [alreadyFiled] when the entry is there, writes it when the file
  /// hasn't changed since, and answers this again when it can't be told.
  unknown('unknown');

  const InboxOutcome(this.wire);

  final String wire;
}

/// Where a connector files entries.
abstract interface class InboxStore {
  Future<InboxOutcome> append(InboxRequest request);
}

/// An [InboxStore] that says why an entry wasn't filed.
abstract interface class ExplainedInboxStore implements InboxStore {
  /// As [append]. `why` is a fixed sentence for the AI, or null when the outcome
  /// says it all.
  Future<({InboxOutcome outcome, String? why})> file(InboxRequest request);

  /// Whether an earlier call of the connection with [entryId] may have put its
  /// entry in an inbox. A call that never gets as far as [file] is then
  /// [InboxOutcome.unknown], and can't be called [InboxOutcome.notFiled].
  bool mayHold(String connectionId, String entryId);
}

/// Files nothing, for a connector without a store that can write.
final class NoInboxStore implements InboxStore {
  const NoInboxStore();

  @override
  Future<InboxOutcome> append(InboxRequest request) async => InboxOutcome.notFiled;
}

// NUL and the C0 and C1 controls except tab, LF and CR.
final RegExp _control = RegExp('[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F-\u009F]');
// What a heading or title line may not hold: also tab and every line break.
final RegExp _lineControl = RegExp('[\u0000-\u001F\u007F-\u009F\u2028\u2029]');

bool _wellFormed(String s) {
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (c < 0xD800 || c > 0xDFFF) continue;
    if (c > 0xDBFF || i + 1 == s.length) return false;
    final next = s.codeUnitAt(++i);
    if (next < 0xDC00 || next > 0xDFFF) return false;
  }
  return true;
}

/// Why [text] and [title] can't be an entry of a connection named [label], as a
/// fixed text that holds none of them, or null. The size is the whole entry's at
/// its longest: with its heading, its escapes and CRLF line ends.
String? inboxTextProblem(String text, String? title, {String label = ''}) {
  final problem = _characterProblem(text, title);
  if (problem != null) return problem;
  final longest = _entryBytes(time: _longestTime, label: label, text: text, title: title, eol: '\r\n');
  return longest.length > inboxEntryMaxBytes ? 'The entry is too large (32 KB at most, with its heading).' : null;
}

// A heading writes the microseconds only when there are any.
final DateTime _longestTime = DateTime.utc(2000, 1, 1, 0, 0, 0, 0, 1);

String? _characterProblem(String text, String? title) {
  if (text.trim().isEmpty) return 'text is empty.';
  if (!_wellFormed(text) || _control.hasMatch(text)) return 'text has characters an entry can\'t hold.';
  if (title != null && (!_wellFormed(title) || _lineControl.hasMatch(title))) return 'title must be one line of plain text.';
  return null;
}

/// The bytes of one entry, its lines ended by [eol]: the heading, a blank line,
/// `### <title>` and a blank line when there is a [title], then [text]. A line
/// of the text that would read as an entry heading gets one backslash before
/// it, in fenced code too, so an entry is always one entry. Null when an entry
/// can't hold them.
Uint8List? inboxEntryBytes({required DateTime time, required String label, required String text, String? title, String eol = '\n'}) {
  if (_characterProblem(text, title) != null || !_wellFormed(label) || _lineControl.hasMatch(label)) return null;
  final bytes = _entryBytes(time: time, label: label, text: text, title: title, eol: eol);
  return bytes.length > inboxEntryMaxBytes ? null : bytes;
}

Uint8List _entryBytes({required DateTime time, required String label, required String text, required String? title, required String eol}) {
  final name = label.trim(), head = title?.trim() ?? '';
  final lines = [
    '## ${time.toUtc().toIso8601String()}${name.isEmpty ? '' : ' · $name'}',
    '',
    if (head.isNotEmpty) ...['### $head', ''],
    for (final line in text.split(RegExp('\r\n|\r|\n'))) isInboxHeading(line) ? '\\$line' : line,
  ];
  return Uint8List.fromList(utf8.encode('${lines.join(eol)}$eol'));
}

/// `Inbox.md` as read, with the storage's version of it. A version never comes
/// back for later contents, also when they are the same bytes again: a hash of
/// the bytes alone isn't one, an entity tag or a counter is.
typedef InboxContents = ({Uint8List bytes, String version});

/// How far a filing is known to have come.
enum InboxProgress {
  /// Its write may have landed, or may still land.
  pending,

  /// Its write went through.
  landed,

  /// Its only write was refused for certain: the storage answered that the file
  /// had changed, or the write was never sent.
  refused,
}

/// What a store remembers of one filing, by connection and entry id: kept
/// before the first write, and across a restart.
final class InboxReceipt {
  const InboxReceipt({
    required this.binderId,
    required this.folderId,
    required this.content,
    required this.entry,
    required this.version,
    this.progress = InboxProgress.pending,
  });

  final String binderId;

  /// The folder the entry is for: a copied folder can hold the same binder.
  final String folderId;

  /// The SHA-256 of the title and text ([inboxContentHash]).
  final String content;

  /// The entry exactly as sent, its heading time included.
  final Uint8List entry;

  /// The file version the write was conditional on.
  final String version;

  final InboxProgress progress;

  InboxReceipt withProgress(InboxProgress progress) =>
      InboxReceipt(binderId: binderId, folderId: folderId, content: content, entry: entry, version: version, progress: progress);
}

/// The SHA-256 of the JSON `[title, text]` of [request].
String inboxContentHash(InboxRequest request) => aiKeyHash(jsonEncode([request.title, request.text]));

/// What a store does next for a filing.
sealed class InboxStep {
  const InboxStep();
}

/// Nothing more to write. With [landed] the receipt is kept as
/// [InboxProgress.landed] first.
final class InboxDone extends InboxStep {
  const InboxDone(this.outcome, {this.landed = false});

  final InboxOutcome outcome;
  final bool landed;
}

/// One conditional write. The store keeps [receipt], and only once it is kept
/// replaces the file with [bytes] if the file is still at the receipt's version.
/// Then, by what the storage answered:
/// - it went through: keep [ifLanded], and the outcome is [InboxOutcome.filed].
///   Without it, an entry the user clears later answers unknown;
/// - refused for certain, because the file had changed, and the request went out
///   once (a client that resends by itself can be refused by its own first try):
///   keep [ifRefused], read the file and decide again. A store that stops trying after such a refusal
///   answers [InboxOutcome.notFiled] when [ifRefused] is refused, else
///   [InboxOutcome.unknown];
/// - anything else (no answer, a time-out, an error that doesn't say which): keep
///   the receipt as it is, and the outcome is [InboxOutcome.unknown]. Never
///   write again without deciding again.
///
/// A store that knows for certain that it never sent the request that changes the
/// file keeps [ifRefused] too: nothing of this write can land.
///
/// One filing is decided and written at a time for each folder, so the receipts
/// [nextInboxStep] is given are all there are.
final class InboxWrite extends InboxStep {
  const InboxWrite(this.receipt, this.bytes, {required this.ifRefused});

  final InboxReceipt receipt;
  final Uint8List bytes;

  InboxReceipt get ifLanded => receipt.withProgress(InboxProgress.landed);

  /// [receipt] as refused when this is its first write. A write that is sent
  /// again proves nothing about the one before it, which may be why the file
  /// changed: the receipt stays pending.
  final InboxReceipt ifRefused;
}

/// The next step for [request], from the [receipt] kept for it (null: none) and
/// the file as it is [now] (null: missing, or it can't be read). [others] are the
/// other receipts the store keeps, of every connection: the headings of those
/// still pending for the folder are not used again.
///
/// An entry that may have landed is never written on a guess: when it isn't in
/// a file that has changed since, the user may have edited or cleared it.
InboxStep nextInboxStep(
  InboxRequest request, {
  required InboxReceipt? receipt,
  required Iterable<InboxReceipt> others,
  required InboxContents? current,
  required DateTime now,
}) {
  const refused = InboxDone(InboxOutcome.notFiled);
  const unknown = InboxDone(InboxOutcome.unknown);
  final content = inboxContentHash(request);
  if (receipt != null) {
    if (receipt.binderId != request.binderId || receipt.folderId != request.folderId || receipt.content != content) return refused;
    if (receipt.progress == InboxProgress.landed) return const InboxDone(InboxOutcome.alreadyFiled);
  }
  final pending = receipt?.progress == InboxProgress.pending ? receipt : null;
  final file = current == null ? null : InboxFile.parse(current.bytes, adopted: request.adopted);
  if (current == null || file == null || file.problem != null) {
    // An earlier write may be in there.
    return pending == null ? refused : unknown;
  }
  if (pending != null) {
    if (_holds(file, pending.entry)) return const InboxDone(InboxOutcome.alreadyFiled, landed: true);
    if (pending.version != current.version) return unknown;
    // The same conditional write again: it lands once, whichever try does.
    final bytes = _appended(current.bytes, file, pending.entry, request.adopted);
    return bytes == null ? unknown : InboxWrite(pending, bytes, ifRefused: pending);
  }
  if (file.hasHeader && file.version != inboxFormatVersion) return refused;
  final headings = {
    for (final e in file.entries) e.heading.trimRight(),
    for (final o in others)
      if (o.progress == InboxProgress.pending && o.folderId == request.folderId) _split(o.entry).heading,
  };
  for (var time = now.toUtc(); ; time = time.add(const Duration(milliseconds: 1))) {
    final entry = inboxEntryBytes(time: time, label: request.label, text: request.text, title: request.title, eol: _eolOf(current.bytes));
    if (entry == null) return refused;
    if (headings.contains(_split(entry).heading)) continue;
    final bytes = _appended(current.bytes, file, entry, request.adopted);
    if (bytes == null) return refused;
    final made = InboxReceipt(
      binderId: request.binderId,
      folderId: request.folderId,
      content: content,
      entry: entry,
      version: current.version,
    );
    return InboxWrite(made, bytes, ifRefused: made.withProgress(InboxProgress.refused));
  }
}

// Whether [entry] is in [file]: an entry starts at its heading line and goes on
// with its text, in whole lines. What follows, up to the next heading, was added
// by someone else later.
bool _holds(InboxFile file, Uint8List entry) {
  final ours = _split(entry);
  return file.entries.any((e) {
    if (e.pseudo || e.heading.trimRight() != ours.heading) return false;
    final body = _lf(e.body);
    // Only spaces may be left on our last line, as [_split] leaves them out.
    return body.startsWith(ours.body) && body.substring(ours.body.length).split('\n').first.trim().isEmpty;
  });
}

// The heading line and the rest of an entry's bytes, without trailing space,
// its line endings as LF.
({String heading, String body}) _split(Uint8List entry) {
  final text = _lf(utf8.decode(entry));
  final cut = text.indexOf('\n');
  return (heading: text.substring(0, cut).trimRight(), body: text.substring(cut + 1).trimRight());
}

String _lf(String s) => s.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

// The file's first line ending, or LF.
String _eolOf(Uint8List bytes) {
  for (var i = 0; i < bytes.length; i++) {
    if (bytes[i] == 0x0A) return '\n';
    if (bytes[i] == 0x0D) return i + 1 < bytes.length && bytes[i + 1] == 0x0A ? '\r\n' : '\r';
  }
  return '\n';
}

// [before] with [entry] after it, every byte of it kept, or null when the
// result wouldn't read as the same entries and exactly this one more.
Uint8List? _appended(Uint8List before, InboxFile file, Uint8List entry, bool adopted) {
  final hasText = before.length > file.headerEnd || file.hasHeader;
  final open = hasText && before.last != 0x0A && before.last != 0x0D;
  final after = Uint8List.fromList([...before, if (open) ...utf8.encode(_eolOf(before)), ...entry]);
  final read = InboxFile.parse(after, adopted: adopted);
  if (read.problem != null || read.entries.length != file.entries.length + 1) return null;
  for (var i = 0; i < file.entries.length; i++) {
    if (read.entries[i].hash != file.entries[i].hash) return null;
  }
  return read.entries.last.pseudo || read.entries.last.hash != inboxEntryHash(entry) ? null : after;
}
