// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import '../merge/conflict_copy.dart';
import 'inbox_file.dart';
import 'inbox_state.dart';

// Merging the copies of `Inbox.md` and removing its handled entries (0279,
// design lane-binder-files-inbox): what a copy is, which entries are due, the
// one new text, and the proof every delete asks for. Pure functions over bytes:
// no file access, no clock. Not exported to the MCP server.

/// How long a handled entry stays in `Inbox.md`.
const Duration inboxHandledAge = Duration(days: 30);

/// How sure a file name says that the file is a conflict copy of `Inbox.md`.
enum InboxCopyKind {
  /// Noted's own label, or a provider's name that says conflict in words.
  /// Merged, and removed once nothing in it is needed.
  explicit,

  /// A computer name or a counter, which a user's own file may have too.
  /// Merged when it shares an entry with this inbox, never deleted.
  likely,

  /// Any other name the copy detection accepts: listed only, never read.
  other,
}

const String _inboxStem = 'Inbox', _inboxExtension = '.md';

final List<RegExp> _explicitSuffixes = [
  RegExp(r'^-(?:conflict|recovered|undo|remote|icloud|gdrive|NOTED-MCP)-[0-9a-f]{6,64}(?=$|[-_ ])'),
  RegExp(r'^ \(conflicted copy (?:[^()]+ )?\d{4}-\d{2}-\d{2} \d{6}\)'),
  RegExp(r'^_conflict-\d{8}-\d{6}'),
];
final RegExp _counterSuffix = RegExp(r'^(?: \([1-9]\d?\)| [1-9]\d?(?=$|[-_ ]))');
final RegExp _computerName = RegExp(r'^-(?=[0-9-]*[A-Z])[A-Z0-9][A-Z0-9-]*$');

/// The kind of copy of `Inbox.md` the file name [name] says it is, or null when
/// the copy detection ([conflictCopyOriginalNames]) doesn't trace it to exactly
/// `Inbox.md`. A name with several suffixes has the kind of the weakest.
InboxCopyKind? inboxCopyKindOf(String name) {
  if (!conflictCopyOriginalNames(name, extension: _inboxExtension).contains(inboxFileName)) return null;
  final seen = <String, InboxCopyKind>{};
  InboxCopyKind walk(String rest) {
    if (rest.isEmpty) return InboxCopyKind.explicit;
    final known = seen[rest];
    if (known != null) return known;
    var best = InboxCopyKind.other;
    void take(int end, InboxCopyKind kind) {
      final tail = walk(rest.substring(end));
      final weakest = tail.index > kind.index ? tail : kind;
      if (weakest.index < best.index) best = weakest;
    }

    for (final re in _explicitSuffixes) {
      final m = re.firstMatch(rest);
      if (m != null) take(m.end, InboxCopyKind.explicit);
    }
    final n = _counterSuffix.firstMatch(rest);
    if (n != null) take(n.end, InboxCopyKind.likely);
    for (var end = 2; end <= rest.length; end++) {
      if (end < rest.length && !const {'-', '_', ' '}.contains(rest[end])) continue;
      if (_computerName.hasMatch(rest.substring(0, end))) take(end, InboxCopyKind.likely);
    }
    return seen[rest] = best;
  }

  return walk(name.substring(_inboxStem.length, name.length - _inboxExtension.length));
}

/// What a copy is to this inbox.
enum InboxCopyVerdict {
  /// Its entries are, or may be, added to `Inbox.md`.
  mergeable,
  headerless,
  notUtf8,
  tooLarge,
  newer,

  /// It has text before its first entry that `Inbox.md` doesn't have.
  looseText,

  /// It may belong to another binder.
  foreign,

  /// Its name is no sync copy's.
  other,
}

/// Judges [copy], a file whose name is of [kind]. [main] is `Inbox.md`, or null
/// when it can't be read as the inbox now; [state] is this binder's.
/// [mixedFolder]: the folder holds a binder file that isn't this binder's, or
/// one that can't be read.
InboxCopyVerdict judgeInboxCopy({
  required InboxCopyKind kind,
  required InboxFile copy,
  required InboxFile? main,
  required InboxState state,
  required bool mixedFolder,
}) {
  if (kind == InboxCopyKind.other) return InboxCopyVerdict.other;
  switch (copy.problem) {
    case InboxFileProblem.tooLarge:
      return InboxCopyVerdict.tooLarge;
    case InboxFileProblem.notUtf8:
      return InboxCopyVerdict.notUtf8;
    case InboxFileProblem.notIdentified:
      return InboxCopyVerdict.headerless;
    case null:
      if (!copy.hasHeader) return InboxCopyVerdict.headerless;
  }
  if (copy.version != inboxFormatVersion) return copy.newerVersion ? InboxCopyVerdict.newer : InboxCopyVerdict.headerless;
  if (mixedFolder) return InboxCopyVerdict.foreign;
  final have = main?.counts ?? const <String, int>{};
  if (kind == InboxCopyKind.likely) {
    final named = copy.entries.where((e) => !e.pseudo).toList();
    if (named.isNotEmpty && !named.any((e) => have.containsKey(e.hash) || state.entries.containsKey(e.hash))) {
      return InboxCopyVerdict.foreign;
    }
  }
  if (copy.entries.any((e) => e.pseudo && !have.containsKey(e.hash))) return InboxCopyVerdict.looseText;
  return InboxCopyVerdict.mergeable;
}

/// The hashes of [destroyed] that may go: entries the user handled at least
/// [inboxHandledAge] before [now].
///
/// [destroyed] is the file whose bytes the step at hand destroys, never the
/// current file: what a later file holds says nothing about them. [state] is
/// the main binder file's, and [filedBoxAt] the time of the entry's filed box on
/// a settled page (null: there is none, or it can't be said now); both are read
/// at the moment of the step.
///
/// An entry goes only when it occurs once and was handled once: a second
/// handling keeps the first one's date, so for a higher count the date of the
/// last is unknown.
Set<String> inboxDue({
  required InboxFile destroyed,
  required InboxState state,
  required DateTime now,
  required DateTime? Function(String hash, InboxRecord record) filedBoxAt,
}) {
  if (state.newerFormat) return const {};
  final limit = now.toUtc().subtract(inboxHandledAge);
  bool old(DateTime? t) => t != null && !t.isAfter(limit);
  final counts = destroyed.counts;
  final out = <String>{};
  for (final e in destroyed.entries) {
    // A heading as old as that: the same bytes written again later claim the
    // same time, so they are the old entry and not a new one.
    if (e.pseudo || counts[e.hash] != 1 || !old(e.time)) continue;
    final r = state.record(e.hash);
    if (r == null) continue;
    if (r.dismissedN == 1 && old(inboxHandledTime(r.dismissedAt))) {
      out.add(e.hash);
    } else if (r.filedN == 1 && old(inboxHandledTime(r.filedAt)) && old(filedBoxAt(e.hash, r))) {
      out.add(e.hash);
    }
  }
  return out;
}

/// The time [stored] in a record, or null when it doesn't name one moment (no
/// zone, or not a time).
DateTime? inboxHandledTime(String? stored) {
  final t = stored == null ? null : DateTime.tryParse(stored);
  return t != null && t.isUtc ? t : null;
}

/// Whether [now], the inbox as it is, or the user's handling ([due]) accounts for
/// every entry of [destroyed], occurrence by occurrence. The one proof before
/// any bytes of an inbox or a copy are let go.
bool inboxHolds({required InboxFile now, required InboxFile destroyed, required Set<String> due}) {
  if (now.problem != null || destroyed.problem != null) return false;
  final have = now.counts;
  for (final e in destroyed.counts.entries) {
    if (due.contains(e.key)) continue;
    if ((have[e.key] ?? 0) < e.value) return false;
  }
  return true;
}

/// How many entries of [copy] would be added to [main] (null: all of them), less
/// the [withheld].
int inboxMissingCount({required InboxFile? main, required InboxFile copy, required Set<String> withheld}) {
  final have = main?.counts ?? const <String, int>{};
  var n = 0;
  for (final e in copy.counts.entries) {
    final missing = e.value - (have[e.key] ?? 0);
    if (missing <= 0 || (e.value == 1 && withheld.contains(e.key))) continue;
    n += missing;
  }
  return n;
}

/// The one new text of an inbox.
final class InboxTidyPlan {
  const InboxTidyPlan(this.bytes, {required this.removed, required this.added});

  final Uint8List bytes;

  /// The hashes that left.
  final Set<String> removed;

  /// How many entries were added.
  final int added;

  bool get changes => removed.isNotEmpty || added > 0;
}

/// [main] without its [due] entries, followed by what the [copies] have and it
/// lacks: for each hash up to the largest count in any one file, as the bytes
/// are in the first copy that has them. A due entry that a copy holds twice
/// stays, and one that isn't in [main] is not added when it is [withheld] (due,
/// or handled as long ago with a box that can't be judged now).
///
/// [adopted]: `Inbox.md` may lack its header, and so may a copy, which the caller
/// knows to be an older text of it.
///
/// The bytes main keeps are its own, in their order. Null when a file can't be
/// read as an inbox, or the result would pass [inboxFileMaxBytes] or wouldn't read
/// as exactly the entries kept and added.
InboxTidyPlan? planInboxTidy({
  required Uint8List main,
  required List<Uint8List> copies,
  required Set<String> due,
  required Set<String> withheld,
  bool adopted = false,
}) {
  final file = InboxFile.parse(main, adopted: adopted);
  if (file.problem != null || (file.hasHeader && file.version != inboxFormatVersion)) return null;
  final parsed = [for (final c in copies) InboxFile.parse(c, adopted: adopted)];
  if (parsed.any((c) => c.problem != null)) return null;
  final want = <String, int>{...file.counts};
  for (final c in parsed) {
    for (final e in c.counts.entries) {
      if (e.value > (want[e.key] ?? 0)) want[e.key] = e.value;
    }
  }
  final have = file.counts;
  final removed = {
    for (final h in have.keys)
      if (due.contains(h) && want[h] == 1) h,
  };
  final out = BytesBuilder(copy: false);
  final expect = <String>[];
  var from = 0;
  for (final e in file.entries) {
    if (!removed.contains(e.hash)) {
      expect.add(e.hash);
      continue;
    }
    out.add(Uint8List.sublistView(main, from, e.start));
    from = e.end;
  }
  out.add(Uint8List.sublistView(main, from));
  final eol = _eolOf(main);
  // The last byte written so far; an entry must start on its own line.
  var last = out.isEmpty ? -1 : _lastByte(main, file, removed);
  var added = 0;
  for (var c = 0; c < copies.length; c++) {
    for (final e in parsed[c].entries) {
      if (e.pseudo || removed.contains(e.hash) || (have[e.hash] ?? 0) >= want[e.hash]!) continue;
      if (want[e.hash] == 1 && withheld.contains(e.hash)) continue;
      if (last != 0x0A && last != 0x0D && last != -1) out.add(eol);
      out.add(Uint8List.sublistView(copies[c], e.start, e.end));
      last = copies[c][e.end - 1];
      have[e.hash] = (have[e.hash] ?? 0) + 1;
      expect.add(e.hash);
      added++;
    }
  }
  final bytes = out.takeBytes();
  final read = InboxFile.parse(bytes, adopted: adopted);
  if (read.problem != null || read.hasHeader != file.hasHeader || read.entries.length != expect.length) return null;
  for (var i = 0; i < expect.length; i++) {
    if (read.entries[i].hash != expect[i]) return null;
  }
  return InboxTidyPlan(bytes, removed: removed, added: added);
}

// The last byte of [main] once the [removed] entries are cut, or -1 when nothing
// is left.
int _lastByte(Uint8List main, InboxFile file, Set<String> removed) {
  var end = main.length;
  for (final e in file.entries.reversed) {
    if (e.end != end || !removed.contains(e.hash)) break;
    end = e.start;
  }
  return end == 0 ? -1 : main[end - 1];
}

// The file's first line ending, or LF.
Uint8List _eolOf(Uint8List bytes) {
  final at = bytes.indexWhere((b) => b == 0x0A || b == 0x0D);
  if (at < 0 || bytes[at] == 0x0A) return Uint8List.fromList(const [0x0A]);
  return Uint8List.fromList(at + 1 < bytes.length && bytes[at + 1] == 0x0A ? const [0x0D, 0x0A] : const [0x0D]);
}
