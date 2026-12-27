// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'package:noted_core/noted_core.dart';

import 'report_box.dart';
import 'visual_data.dart';
import 'visual_snapshot.dart';

/// The data side of the Visual box (`noted.visual`).
///
/// ```
/// {v: 1, title?, source?, fields?, chart?}
///
/// source  {kind: "sheet", box, sheet, range?: {top, left, bottom, right}, header}
///       | {kind: "file", format: "csv" | "json", delimiter?: "," | ";" | "\t", header,
///          file: {name, size, hash, file | data}}
/// fields  [{id, name, nth?, of?, unit?,
///           type: "text" | "number" | "integer" | "boolean" | "date" | "datetime"}]
/// chart   {kind: "bar" | "column" | "line" | "area" | "scatter" | "pie" | "donut" | "kpi"
///              | "table" | "matrix" | "histogram" | "combo",
///          mode?: "grouped" | "stacked",
///          dimension?, bucket?: "day" | "week" | "month" | "quarter", series?,
///          measures?: [{id, field?, name?, aggregation: "sum" | "average" | "min" | "max"
///                       | "median" | "count" | "distinctCount"}],
///          x?, y?, columns?: [field],
///          sort?: {by?, direction: "ascending" | "descending"},
///          top?: {n, measure}, bins?: [number], marks?: ["column" | "line"]}
/// ```
///
/// - `box` and `sheet` are ids; the edges of a range count from 0 and are in it.
/// - `file` is the attachment form of 0098. Without `delimiter` it is found
///   when the file is read.
/// - A chart names fields and measures by `id`, which is made once and never
///   used again. A field finds its column by `name` and `nth`, its place from 0
///   among the `of` columns that had the name when it was picked (1 when it
///   isn't there). With another number of them now it finds none. A measure
///   without `field` counts rows.
/// - `sort.by` is a measure, a field in a table of `columns`, or absent for the
///   dimension. `x` is also what a histogram counts; without `bins` its bins
///   follow the values.
/// - A key that isn't there has no value or its default: `grouped`, no `header`,
///   `ascending`. Every other key is kept as it is, at every level.
/// - No value of the source is stored.
final class VisualCodec extends BoxCodec<VisualData> {
  const VisualCodec();

  static const String id = 'noted.visual';

  @override
  String get typeId => id;

  @override
  int get dataVersion => 1;

  @override
  BoxApiVersion get apiVersion => boxApiVersion;

  @override
  BoxSizing get sizing => BoxSizing.fixed;

  @override
  VisualData create() => VisualData.empty();

  /// Throws a [FormatException] for data over [reportBoxBytes], and for data
  /// that isn't of the form above. A name this version doesn't know is read:
  /// see [ReportData.isNewer].
  @override
  VisualData decode(Object? json, int storedVersion) => VisualData.read(json);

  @override
  Object? encode(VisualData data) => data.json;

  /// Has rows only when a result is kept with [data] (`keepResult`).
  @override
  String snapshotText(VisualData data) => visualSnapshot(data, keptResult(data));

  /// Its rows are its source's, written by whichever device shows the chart.
  @override
  bool get savedTextIsDerived => true;

  /// The folder file of a Visual this version can't use too: what the page
  /// needs is copied and moved with it.
  @override
  List<String> folderFiles(VisualData data) => switch (data.json['source']) {
    {'file': {'file': final String file}} when file.isNotEmpty => [file],
    _ => const [],
  };

  /// The files as stored, also of what this version can't use.
  @override
  List<BoxAttachment> attachments(VisualData data) => attachmentsInJson(data.json);

  @override
  VisualData? embedAttachment(VisualData data, String hash, Uint8List bytes) {
    final next = embedInJson(data.json, hash, bytes);
    if (next == null) return null;
    try {
      final after = VisualData.read(next);
      carryResult(data, after);
      return after;
    } on FormatException {
      return null;
    }
  }

  /// Reads and writes the page's assets folder.
  @override
  Set<BoxPermission> get permissions => {const BoxPermission('attachments')};

  @override
  MergeResult<VisualData> merge(VisualData base, VisualData mine, VisualData theirs) =>
      mergeReports(base, mine, theirs);

  @override
  AiExposure aiExposure(VisualData data) => const AiPlaceholder('Chart');
}
