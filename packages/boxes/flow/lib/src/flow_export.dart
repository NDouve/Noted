// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

/// The faithful export: a `.noted-flow.json` file (id `json`).
const ExportFormat flowJsonExportFormat = ExportFormat('json', 'Flow file (.noted-flow.json)', 'noted-flow.json');

/// The lossy CSV export, with the columns it carries in its label.
const ExportFormat flowCsvExportFormat = ExportFormat(
  'csv',
  'Spreadsheet (.csv), lossy: no notes, colours, shapes or layout',
  'csv',
);

/// Makes a flow box's export: `png` is the host's raster of the read view,
/// `text` the snapshot, `csv` the lossy table ([flowToCsv]) and `json` the
/// faithful flow file ([encodeFlowFile]). Null for any other format.
Future<ExportedFile?> exportFlow(FlowData data, ExportFormat format, ExportContext context) async {
  switch (format.id) {
    case 'text':
      return ExportedFile('', utf8.encode(flowSnapshot(data)));
    case 'csv':
      return ExportedFile('', utf8.encode(flowToCsv(data)));
    case 'json':
      return ExportedFile('', encodeFlowFile(data));
    case 'png':
      final png = await context.renderView();
      return png == null ? null : ExportedFile('', png);
  }
  return null;
}
