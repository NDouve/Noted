// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../data/query.dart' show PickAll;
import '../model/report_box.dart';
import '../model/slicer_commands.dart';
import '../model/slicer_data.dart';
import '../model/visual_data.dart';
import '../model/visual_snapshot.dart';
import 'page_report.dart';
import 'visual_state.dart';

/// Decides when a Visual or a Slicer is written without the user having edited
/// it: its snapshot follows what it shows, but no device writes because it opened
/// a page or took in a change (0035), but once over a snapshot that says its
/// values aren't worked out.
///
/// Call it when the box's reader has told of a change or [VisualData] is another
/// object, never while a widget is built.
final class SnapshotKeeper {
  const SnapshotKeeper(this.report, this.boxId);

  final PageReport report;
  final String boxId;

  /// Keeps the rows of [settled] beside [data], and commits [data] again when
  /// its snapshot has to follow. Whether it did.
  ///
  /// [settled] is the reader's; [stored] is the snapshot in the page. [commit] is
  /// `BoxContext.commit`, which makes no undo step.
  bool settleVisual(
    VisualData data,
    VisualState? settled, {
    required String stored,
    required bool isReadOnly,
    required bool isSealed,
    required void Function(VisualData data) commit,
  }) {
    if (settled == null || !_isOnPage) return false;
    if (settled is VisualReady && !settled.data.asksTheSame(data)) return false;
    final rows = _rowsOf(settled);
    if (rows == SnapshotRows.keep) return false;
    keepResult(data, settled is VisualReady ? resultToKeep(data, settled.result, settled.sourceName) : null);
    if (isReadOnly || isSealed) return false;
    final isDue = isSnapshotDue(
      next: visualSnapshot(data, keptResult(data)),
      stored: stored,
      rows: rows,
      isEdited: report.isEditedSince(boxId),
      isEncrypted: settled is SourceEncrypted,
    );
    report.markSettled(boxId);
    if (isDue) report.commitSnapshot(() => commit(data));
    return isDue;
  }

  /// Clears the pick of a Slicer whose source is encrypted: it holds values of
  /// the source. Whether it did.
  bool settleSlicer(
    SlicerData data,
    SlicerState? settled, {
    required bool isReadOnly,
    required bool isSealed,
    required void Function(SlicerData data) commit,
  }) {
    if (settled is! SlicerBlocked || settled.why is! SourceEncrypted || !_isOnPage) return false;
    if (isReadOnly || isSealed || !data.holdsValues) return false;
    final next = SlicerCommands.pickAll(data);
    if (next.pick is! PickAll) return false;
    report.commitSnapshot(() => commit(next));
    return true;
  }

  /// A view can outlive its page for a frame, in which every source is gone.
  bool get _isOnPage => report.boxes?[boxId] != null;

  static SnapshotRows _rowsOf(VisualState state) => switch (state) {
    VisualReady() => SnapshotRows.shown,
    // Says something of this device only, or of a moment.
    SourceOff() ||
    SourceUnreadable() ||
    SourceSyncing() ||
    SourceDamaged() ||
    BadFile() ||
    NoSource() ||
    Calculating() ||
    ReadingFailed() ||
    CannotDraw(isOfDevice: true) => SnapshotRows.keep,
    SourceGone() ||
    SourceEncrypted() ||
    SourceNotAllowed() ||
    TooLarge() ||
    FieldMissing() ||
    CannotDraw() ||
    NothingMatches() => SnapshotRows.none,
  };
}

/// What a state means for the rows of a snapshot: it has some, it has none, or
/// it says nothing of them.
enum SnapshotRows { shown, none, keep }

/// Whether the snapshot [stored] in the page is replaced by [next]: when they
/// differ, and the user changed what the Visual shows since, [stored] says that its
/// values aren't worked out ([next] never does, so this ends), or it has rows that
/// every device agrees are gone. Of an encrypted source its name goes too (0275).
bool isSnapshotDue({
  required String next,
  required String stored,
  required SnapshotRows rows,
  required bool isEdited,
  required bool isEncrypted,
}) {
  if (rows == SnapshotRows.keep || next == stored) return false;
  if (isEdited || snapshotIsPending(stored)) return true;
  return rows == SnapshotRows.none && (snapshotHasRows(stored) || (isEncrypted && snapshotNamesSource(stored)));
}
