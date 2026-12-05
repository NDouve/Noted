// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

/// The page AI's help with a conflict (run 2026-11-01-04).
///
/// The canvas only asks; the app decides whether a page AI is connected and
/// how the request reaches it. A null [PageAiMerge] on the canvas means the
/// option is never shown.
abstract interface class PageAiMerge {
  /// Whether a page AI can be asked to merge [boxId]'s conflict on [pageId] now
  /// (only note and AI boxes; access Open/Privileged; a connected page code).
  bool available(String pageId, String boxId);

  /// Asks the page AI. Completes with its proposal, or with an error
  /// (timeout after 10 minutes, cancelled, or the AI declined).
  Future<AiMergeProposal> ask(String pageId, String boxId);

  /// Withdraws a pending request (the user chose something else or closed).
  void cancel(String pageId, String boxId);
}

/// What the page AI proposed for a conflicted box. Nothing changes until the
/// user accepts it.
final class AiMergeProposal {
  const AiMergeProposal({
    required this.markdown,
    required this.data,
    required this.dataVersion,
    required this.source,
    this.by,
  });

  /// The label of the AI connection that answered, if known.
  final String? by;

  /// What the AI proposed, as markdown (shown beside both versions).
  final String markdown;

  /// The box's new data if accepted: the typed data of the box's codec (what
  /// `codec.decode` returns), ready to be committed through it.
  final Object? data;
  final int dataVersion;

  /// The two versions this proposal was built from. Accepting is refused if
  /// the box or the recorded other version is no longer exactly these.
  final MergeSource source;
}

/// The identity of the two versions a merge was made from: for each, the data
/// version, the content revision and the raw data as saved.
final class MergeSource {
  const MergeSource({
    required this.mineVersion,
    required this.mineRev,
    required this.mineData,
    required this.theirsVersion,
    required this.theirsRev,
    required this.theirsData,
  });

  /// The identity of [mine] (the box) and [theirs] (the recorded other node).
  factory MergeSource.of(BoxRecord mine, BoxRecord theirs) => MergeSource(
    mineVersion: mine.dataVersion,
    mineRev: mine.rev,
    mineData: mine.data?.text,
    theirsVersion: theirs.dataVersion,
    theirsRev: theirs.rev,
    theirsData: theirs.data?.text,
  );

  /// The identity of a conflicted [box] and its first recorded other version.
  /// Throws if there is none, or it isn't a Noted box.
  factory MergeSource.ofConflicted(BoxRecord box) {
    final raw = box.conflicts.first.node!;
    return MergeSource.of(box, readNode(raw, fallbackId: box.id) as BoxRecord);
  }

  final int mineVersion;
  final String? mineRev;
  final String? mineData;
  final int theirsVersion;
  final String? theirsRev;
  final String? theirsData;

  /// Whether [mine] and [theirs] are exactly the versions this was made from.
  bool matches(BoxRecord mine, BoxRecord theirs) =>
      mine.dataVersion == mineVersion &&
      mine.rev == mineRev &&
      mine.data?.text == mineData &&
      theirs.dataVersion == theirsVersion &&
      theirs.rev == theirsRev &&
      theirs.data?.text == theirsData;
}
