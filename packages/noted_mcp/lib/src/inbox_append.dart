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
}

enum InboxOutcome {
  /// The entry is in the file.
  filed('filed'),

  /// An earlier call with this entry id had put it there.
  alreadyFiled('already_filed'),

  /// The entry is not in the file and won't appear.
  notFiled('not_filed'),

  /// The write may have landed. The same call again settles it.
  unknown('unknown');

  const InboxOutcome(this.wire);

  final String wire;
}

/// Where a connector files entries.
abstract interface class InboxStore {
  Future<InboxOutcome> append(InboxRequest request);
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

/// Why [text] and [title] can't be an entry, as a fixed text that holds
/// neither, or null.
String? inboxTextProblem(String text, String? title) {
  if (text.trim().isEmpty) return 'text is empty.';
  if (!_wellFormed(text) || _control.hasMatch(text)) return 'text has characters an entry can\'t hold.';
  if (title != null && (!_wellFormed(title) || _lineControl.hasMatch(title))) return 'title must be one line of plain text.';
  if (utf8.encode(text).length + utf8.encode(title ?? '').length > inboxEntryMaxBytes) return 'The entry is too large (32 KB at most).';
  return null;
}

/// The bytes of one entry, its lines ended by [eol]: the heading, a blank line,
/// `### <title>` and a blank line when there is a [title], then [text]. A line
/// of the text that would read as an entry heading gets one backslash before
/// it, in fenced code too, so an entry is always one entry. Null when an entry
/// can't hold them.
Uint8List? inboxEntryBytes({required DateTime time, required String label, required String text, String? title, String eol = '\n'}) {
  if (inboxTextProblem(text, title) != null || !_wellFormed(label) || _lineControl.hasMatch(label)) return null;
  final name = label.trim(), head = title?.trim() ?? '';
  final lines = [
    '## ${time.toUtc().toIso8601String()}${name.isEmpty ? '' : ' · $name'}',
    '',
    if (head.isNotEmpty) ...['### $head', ''],
    for (final line in text.split(RegExp('\r\n|\r|\n'))) isInboxHeading(line) ? '\\$line' : line,
  ];
  final bytes = Uint8List.fromList(utf8.encode('${lines.join(eol)}$eol'));
  return bytes.length > inboxEntryMaxBytes ? null : bytes;
}

/// `Inbox.md` as read, with the storage's version of it.
typedef InboxContents = ({Uint8List bytes, String version});

/// What a store remembers of one filing, by connection and entry id: kept
/// before the first write, and across a restart.
final class InboxReceipt {
  const InboxReceipt({required this.binderId, required this.content, required this.entry, required this.version, this.landed = false});

  final String binderId;

  /// The SHA-256 of the title and text ([inboxContentHash]).
  final String content;

  /// The entry exactly as sent, its heading time included.
  final Uint8List entry;

  /// The file version the write was conditional on.
  final String version;

  final bool landed;

  InboxReceipt asLanded() => InboxReceipt(binderId: binderId, content: content, entry: entry, version: version, landed: true);
}

/// The SHA-256 of the JSON `[title, text]` of [request].
String inboxContentHash(InboxRequest request) => aiKeyHash(jsonEncode([request.title, request.text]));

/// What a store does next for a filing.
sealed class InboxStep {
  const InboxStep();
}

/// Nothing more to write. With [landed] the receipt is marked so first.
final class InboxDone extends InboxStep {
  const InboxDone(this.outcome, {this.landed = false});

  final InboxOutcome outcome;
  final bool landed;
}

/// Keep [receipt], then replace the file with [bytes] only if it is still at
/// the receipt's version. If it isn't, decide again; if the answer is lost,
/// the outcome is unknown.
final class InboxWrite extends InboxStep {
  const InboxWrite(this.receipt, this.bytes);

  final InboxReceipt receipt;
  final Uint8List bytes;
}

/// The next step for [request], from the [receipt] kept for it (null: none) and
/// the file as it is [now] (null: missing, or it can't be read).
InboxStep nextInboxStep(InboxRequest request, {required InboxReceipt? receipt, required InboxContents? current, required DateTime now}) {
  const refused = InboxDone(InboxOutcome.notFiled);
  final content = inboxContentHash(request);
  if (receipt != null) {
    if (receipt.binderId != request.binderId || receipt.content != content) return refused;
    if (receipt.landed) return const InboxDone(InboxOutcome.alreadyFiled);
  }
  final file = current == null ? null : InboxFile.parse(current.bytes, adopted: request.adopted);
  if (current == null || file == null || file.problem != null) {
    // An earlier write may be in there.
    return receipt == null ? refused : const InboxDone(InboxOutcome.unknown);
  }
  if (receipt != null && _holds(file, receipt.entry)) return const InboxDone(InboxOutcome.alreadyFiled, landed: true);
  if (file.hasHeader && file.version != inboxFormatVersion) return refused;
  if (receipt != null && receipt.version == current.version) {
    // The same conditional write again: it lands once, whichever try does.
    final bytes = _appended(current.bytes, file, receipt.entry, request.adopted);
    return bytes == null ? refused : InboxWrite(receipt, bytes);
  }
  final headings = {for (final e in file.entries) e.heading.trimRight()};
  for (var time = now.toUtc(); ; time = time.add(const Duration(milliseconds: 1))) {
    final entry = inboxEntryBytes(time: time, label: request.label, text: request.text, title: request.title, eol: _eolOf(current.bytes));
    if (entry == null) return refused;
    if (headings.contains(_split(entry).heading)) continue;
    final bytes = _appended(current.bytes, file, entry, request.adopted);
    if (bytes == null) return refused;
    return InboxWrite(InboxReceipt(binderId: request.binderId, content: content, entry: entry, version: current.version), bytes);
  }
}

// Whether [entry] is in [file]: an entry starts at its heading line and goes on
// with its text. What follows, up to the next heading, was added by someone
// else later.
bool _holds(InboxFile file, Uint8List entry) {
  final ours = _split(entry);
  return file.entries.any((e) => !e.pseudo && e.heading.trimRight() == ours.heading && _lf(e.body).startsWith(ours.body));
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
