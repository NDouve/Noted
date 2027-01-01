// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

import 'json_value.dart';
import 'report_source.dart';

/// The most UTF-8 bytes of a Visual's or a Slicer's encoded data, without the
/// embedded file.
const int reportBoxBytes = 64 * 1024;

/// The data of a Visual or a Slicer: a view of its [json]. Immutable; an edit
/// makes the next one and keeps every key this version doesn't know.
abstract base class ReportData {
  const ReportData(this.json);

  /// The encoded data. Unmodifiable.
  final Map<String, Object?> json;

  /// Whether the data has a value that only a newer version knows. The box says
  /// so, keeps its data and takes no edit.
  bool get isNewer;

  String get title => json['title'] as String? ?? '';

  /// The same data as a new object, without a result.
  ReportData fresh();

  /// Whether a result of this is one of [other] too.
  bool asksTheSame(ReportData other);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ReportData && other.runtimeType == runtimeType && jsonEquals(json, other.json));

  @override
  int get hashCode => jsonHash(json);
}

/// The checked and frozen map in [source]. The size is looked at first, before
/// anything is built. Throws a [FormatException] for data this version can't
/// read at all.
Map<String, Object?> readReportJson(Object? source) {
  if (source is! Map) badData('The box holds an object.');
  if (boxBytes(source, reportBoxBytes) > reportBoxBytes) badData('The box holds too much data.');
  if (source['v'] != 1) badData('Not version 1.');
  final json = freezeJsonMap(source);
  textAt(json, 'title');
  return json;
}

/// An edit that is ready for `CanvasController.editBox`, or that is refused.
final class ReportChange<D extends ReportData> {
  const ReportChange._(this.data, this.undo, this.refusal);

  /// The step from [before] to [after]; null when they are equal, or [before]
  /// takes no edit. The one place that checks the size before a commit.
  static ReportChange<D>? of<D extends ReportData>(D before, D after) {
    if (before.isNewer || before == after) return null;
    if (boxBytes(after.json, reportBoxBytes) > reportBoxBytes) {
      return ReportChange._(
        before,
        null,
        'The settings of this box would take more than ${reportBoxBytes ~/ 1024} KB, so nothing was changed.',
      );
    }
    carryResult(before, after);
    return ReportChange._(after, ReportEdit(before: before, after: after), null);
  }

  /// The data to commit; the old data when the edit is refused.
  final D data;

  /// Null when the edit is refused.
  final BoxEdit? undo;

  /// Why nothing changes, for the user.
  final String? refusal;
}

/// The undoable change of a Visual or a Slicer: puts [before] back in place of
/// [after].
final class ReportEdit implements BoxEdit {
  ReportEdit({required ReportData before, required ReportData after}) : before = before.fresh(), after = after.fresh();

  /// Both without a result: page history mustn't keep values of a source, and
  /// an undo mustn't write old ones.
  final ReportData before;
  final ReportData after;

  /// Changes nothing when the box holds other data than [after]. Page history
  /// refuses a step over an outside change (0204), so that isn't reached in
  /// practice. History decodes the box again before a step, so this compares
  /// values.
  @override
  (Object?, BoxEdit) apply(Object? data) {
    final now = data! as ReportData;
    if (now != after) return (now, ReportEdit(before: now, after: now));
    final next = before.fresh();
    carryResult(now, next);
    return (next, ReportEdit(before: after, after: before));
  }
}

/// Equal data, or data that one side didn't change, isn't a conflict: a
/// snapshot can be written on two devices. Everything else is; two charts are
/// never mixed.
MergeResult<D> mergeReports<D extends ReportData>(D base, D mine, D theirs) {
  if (mine == theirs || theirs == base) return Merged(mine);
  if (mine == base) return Merged(theirs);
  return Conflicted();
}

/// The json of a box that reads [source] with the new id of its Sheet box in
/// [ids]; null when it reads no Sheet of these. Also of data a newer version
/// made, as long as its source reads here.
Map<String, Object?>? jsonWithBoxIds(ReportData data, ReportSource? source, Map<String, String> ids) {
  final box = source is SheetRef ? ids[source.box] : null;
  if (box == null) return null;
  return changedJson(data.json, {
    'source': changedJson(source!.json, {'box': box}),
  });
}

/// What a snapshot takes from a source: its name, and the first rows of the
/// result as shown.
final class KeptResult {
  const KeptResult({required this.sourceName, required this.lines, this.note});

  final String sourceName;

  /// The header and the rows.
  final List<String> lines;

  /// Says which values the rows leave out; null for none.
  final String? note;
}

final Expando<({KeptResult? result})> _kept = Expando();

/// Keeps [result] beside [data], never in it, so that its snapshot has the rows.
/// Null is a result too: worked out, and there are no rows.
void keepResult(ReportData data, KeptResult? result) => _kept[data] = (result: result);

/// The result kept beside [data].
KeptResult? keptResult(ReportData data) => _kept[data]?.result;

/// Whether a result of [data] was worked out, rows or none.
bool isWorkedOut(ReportData data) => _kept[data] != null;

/// Hands the result of [from] on to [to], when it is a result of [to] too.
void carryResult(ReportData from, ReportData to) {
  final kept = _kept[from];
  if (kept != null && from.asksTheSame(to)) _kept[to] = kept;
}
