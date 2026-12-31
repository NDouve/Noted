// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:typed_data';

import 'package:noted_core/noted_core_read.dart' show InboxFile, InboxFileProblem, inboxFormatVersion, inboxNewFileBytes;

import 'inbox_append.dart';

// The loop around [nextInboxStep] that every server files by, whatever its
// inboxes are kept in. Nothing here reads or writes a file.

/// The receipts of the filings, which outlast a restart.
abstract interface class InboxReceipts {
  /// The one of the connection's [entryId].
  InboxReceipt? of(String connectionId, String entryId);

  /// Every other one, of every connection.
  Iterable<InboxReceipt> others(String connectionId, String entryId);

  /// Keeps [receipt]; it is on the disk when this returns. Throws when it can't be
  /// kept. A connection that is gone has no receipts: a first write for it can't
  /// be kept, and what became of an earlier one needn't be.
  void keep(String connectionId, String entryId, InboxReceipt receipt);
}

typedef FilingAnswer = ({InboxOutcome outcome, String? why});

/// What an [InboxPlace] shows of the inbox now.
sealed class InboxLook {
  const InboxLook();
}

/// The file, whole.
class InboxSeen extends InboxLook {
  const InboxSeen(this.contents);

  final InboxContents contents;
}

/// There is no inbox yet, and one can be made.
final class InboxAbsent extends InboxLook {
  const InboxAbsent();
}

/// What is there can't be an inbox, because of [why].
final class InboxUnfit extends InboxLook {
  const InboxUnfit(this.why);

  final String why;
}

/// It can't be read now, because of [why]. Null: it changed while it was read, so
/// it is worth another look.
final class InboxUnread extends InboxLook {
  const InboxUnread(this.why);

  final String? why;
}

/// How far one conditional write came.
enum InboxSent {
  /// The storage confirmed it. It is looked for in the file before it counts.
  landed,

  /// It may have landed.
  unsure,

  /// Not sent, or refused for certain.
  not,
}

/// Where one try files to: an inbox, with everything the call was allowed by.
abstract interface class InboxPlace {
  /// Whether the call may still file here, asked after each look.
  bool mayGo();

  Future<InboxLook> look();

  /// Makes a missing inbox holding [header] alone. Returns why there can be none;
  /// null also when another program made one first.
  Future<String?> make(Uint8List header);

  /// Replaces the inbox by [bytes] if it is still as [found]. With
  /// [InboxSent.not], `why` ends the filing; without one it is tried again.
  Future<({InboxSent sent, String? why})> replace(InboxSeen found, Uint8List bytes);
}

/// Files entries by what [nextInboxStep] decides: every try looks at the inbox
/// anew, keeps the receipt, and sends one conditional write. An entry counts as
/// filed once it is seen in the file.
///
/// The caller lets one filing run at a time for each folder.
final class InboxFiler {
  const InboxFiler({required this._receipts, required this._now, required this._lost});

  final InboxReceipts _receipts;
  final DateTime Function() _now;

  // What the AI is told when a write may have landed.
  final String _lost;

  /// How often a filing is tried while others change the inbox.
  static const int tries = 5;

  static const String withdrawn = 'What this server may do changed before the entry was sent, so it wasn\'t sent. Call again.';
  static const String changing = 'The inbox kept changing while the entry was to be added. Call again with the same entry_id.';
  static const String notFound =
      'An earlier call may have added this entry, but the inbox has changed since and doesn\'t show it. '
      'Ask the user to look in the inbox before anything is filed again.';
  static const String usedId = 'This entry_id was already used for another text or binder.';
  static const String notChosen = 'The binder\'s Inbox.md isn\'t set up as its inbox: it has no Noted header. The user can choose it in Noted.';
  static const String newer = 'The binder\'s inbox was made by a newer version of Noted, so this server doesn\'t change it.';
  static const String notUtf8 = 'The binder\'s Inbox.md holds bytes that aren\'t UTF-8 text, so this server doesn\'t change it.';
  static const String tooLarge = 'The binder\'s inbox is too large. The user has to clear it first.';
  static const String notAFile = 'What is named Inbox.md in the binder\'s folder isn\'t a file this server can read.';
  static const String otherCase = 'The binder\'s inbox must be one file named exactly Inbox.md.';
  static const String noFit = 'The entry can\'t be added to the inbox as it is now.';

  /// Whether an earlier call with [entryId] may have put its entry in an inbox.
  bool mayHold(String connectionId, String entryId) => switch (_receipts.of(connectionId, entryId)?.progress) {
    InboxProgress.pending || InboxProgress.landed => true,
    InboxProgress.refused || null => false,
  };

  InboxReceipt? _receiptOf(InboxRequest r) => _receipts.of(r.connectionId, r.entryId);

  void _keep(InboxRequest r, InboxReceipt receipt) => _receipts.keep(r.connectionId, r.entryId, receipt);

  /// Nothing was sent now, because of [why]. An earlier write may still be there.
  FilingAnswer unsent(InboxRequest r, String why) =>
      (outcome: mayHold(r.connectionId, r.entryId) ? InboxOutcome.unknown : InboxOutcome.notFiled, why: why);

  InboxStep _decide(InboxRequest r, InboxReceipt? receipt, InboxContents? current) => nextInboxStep(
    r,
    receipt: receipt,
    others: _receipts.others(r.connectionId, r.entryId),
    current: current,
    now: _now(),
  );

  /// Files [r]. [whyNot] says why this server files nothing at all; [placeNow]
  /// gives, for each try anew, where the entry goes, or why it may not go
  /// anywhere.
  Future<FilingAnswer> file(
    InboxRequest r, {
    String? Function()? whyNot,
    required FutureOr<({InboxPlace? place, String why})> Function() placeNow,
  }) async {
    final kept = _receiptOf(r);
    if (kept != null) {
      if (kept.binderId != r.binderId || kept.folderId != r.folderId || kept.content != inboxContentHash(r)) {
        return (outcome: InboxOutcome.notFiled, why: usedId);
      }
      if (kept.progress == InboxProgress.landed) return (outcome: InboxOutcome.alreadyFiled, why: null);
    }
    if (whyNot?.call() case final why?) return unsent(r, why);
    for (var i = 0; i < tries; i++) {
      final (:place, :why) = await placeNow();
      if (place == null) return unsent(r, why);
      final found = await place.look();
      if (found case InboxUnread(:final why)) {
        if (why == null) continue;
        return unsent(r, why);
      }
      if (!place.mayGo()) return unsent(r, withdrawn);
      // Decided and kept in one step with that.
      final receipt = _receiptOf(r);
      final step = _decide(r, receipt, switch (found) {
        InboxSeen(:final contents) => contents,
        // What it would be decided for in a new one. No store has this version.
        InboxAbsent() => (bytes: inboxNewFileBytes(), version: ''),
        InboxUnfit() || InboxUnread() => null,
      });
      switch (step) {
        case InboxDone(:final outcome, :final landed):
          if (landed) _keep(r, receipt!.withProgress(InboxProgress.landed));
          return (
            outcome: outcome,
            why: switch (outcome) {
              InboxOutcome.notFiled => _whyUnfit(r, found),
              InboxOutcome.unknown => notFound,
              _ => null,
            },
          );
        case final InboxWrite write when found is InboxSeen:
          final done = await _write(r, place, found, write);
          if (done != null) return done;
        case InboxWrite():
          // Without an entry, so the entry is added at a version like every other.
          // Whether it was this server that made it doesn't matter: the next try
          // looks.
          final why = await place.make(inboxNewFileBytes());
          if (why != null) return unsent(r, why);
      }
    }
    return unsent(r, changing);
  }

  // One conditional write. Null when the inbox had changed and nothing landed.
  Future<FilingAnswer?> _write(InboxRequest r, InboxPlace place, InboxSeen found, InboxWrite write) async {
    _keep(r, write.receipt);
    final (:sent, :why) = await place.replace(found, write.bytes);
    switch (sent) {
      case InboxSent.landed:
        return await _isThere(r, write.receipt, place)
            ? (outcome: InboxOutcome.filed, why: null)
            : (outcome: InboxOutcome.unknown, why: _lost);
      case InboxSent.unsure:
        return (outcome: InboxOutcome.unknown, why: _lost);
      case InboxSent.not:
        _keep(r, write.ifRefused);
        return why == null ? null : unsent(r, why);
    }
  }

  // Whether the inbox shows the entry the store has confirmed.
  Future<bool> _isThere(InboxRequest r, InboxReceipt sent, InboxPlace place) async {
    for (var i = 0; i < tries; i++) {
      final found = await place.look();
      if (found is InboxUnread && found.why == null) continue;
      if (found is! InboxSeen) return false;
      final step = _decide(r, sent, found.contents);
      if (step is! InboxDone || !step.landed) return false;
      _keep(r, sent.withProgress(InboxProgress.landed));
      return true;
    }
    return false;
  }

  static String _whyUnfit(InboxRequest r, InboxLook found) {
    switch (found) {
      case InboxUnfit(:final why):
        return why;
      case InboxAbsent() || InboxUnread():
        return noFit;
      case InboxSeen(:final contents):
        final file = InboxFile.parse(contents.bytes, adopted: r.adopted);
        return switch (file.problem) {
          InboxFileProblem.notIdentified => notChosen,
          InboxFileProblem.notUtf8 => notUtf8,
          InboxFileProblem.tooLarge => tooLarge,
          null when file.hasHeader && file.version != inboxFormatVersion => newer,
          null => noFit,
        };
    }
  }
}
