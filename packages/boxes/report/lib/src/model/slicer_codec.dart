// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

import 'report_box.dart';
import 'slicer_data.dart';

/// The data side of the Slicer box (`noted.slicer`).
///
/// ```
/// {v: 1, title?, source?, field?, pick?}
///
/// source  {kind: "sheet", box, sheet, range?: {top, left, bottom, right}, header}
///       | {kind: "file", hash}
/// field   {name, nth?, of?,
///          type: "text" | "number" | "integer" | "boolean" | "date" | "datetime"}
/// pick    {mode: "all" | "none"} | {mode: "values", values: [value]}
///       | {mode: "range", min?, max?}
/// ```
///
/// - A sheet source and a field are as in `VisualCodec`. A file is named by its content only:
///   a Visual on the page owns it.
/// - A value is a text, a number, true, false, or null for a missing one; a date
///   is its ISO text. The bounds of a range are in it, and one that isn't there
///   is open.
/// - Without `pick`, and with no `values`, nothing is filtered. Every key this
///   version doesn't know is kept as it is, at every level.
final class SlicerCodec extends BoxCodec<SlicerData> {
  const SlicerCodec();

  static const String id = 'noted.slicer';

  @override
  String get typeId => id;

  @override
  int get dataVersion => 1;

  @override
  BoxApiVersion get apiVersion => boxApiVersion;

  @override
  BoxSizing get sizing => BoxSizing.fixed;

  @override
  SlicerData create() => SlicerData.empty();

  /// Throws a [FormatException] for data over [reportBoxBytes], and for data
  /// that isn't of the form above. A name this version doesn't know is read:
  /// see [ReportData.isNewer].
  @override
  SlicerData decode(Object? json, int storedVersion) => SlicerData.read(json);

  @override
  Object? encode(SlicerData data) => data.json;

  @override
  String snapshotText(SlicerData data) => slicerSnapshot(data);

  @override
  SlicerData? withBoxIds(SlicerData data, Map<String, String> ids) => switch (jsonWithBoxIds(data, data.source, ids)) {
    null => null,
    final json => SlicerData.ofJson(json),
  };

  @override
  MergeResult<SlicerData> merge(SlicerData base, SlicerData mine, SlicerData theirs) =>
      mergeReports(base, mine, theirs);

  @override
  AiExposure aiExposure(SlicerData data) => const AiPlaceholder('Chart filter');
}
