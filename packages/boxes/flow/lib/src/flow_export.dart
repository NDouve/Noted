// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

/// The faithful export: a `.noted-flow.json` file (id `json`).
const ExportFormat flowJsonExportFormat = ExportFormat('json', 'Flow file (.noted-flow.json)', 'noted-flow.json');

/// The lossy CSV export, with the columns it carries ([flowCsvColumns]) in its
/// label (0245).
final ExportFormat flowCsvExportFormat = ExportFormat(
  'csv',
  'Spreadsheet (.csv), lossy. Columns: ${flowCsvColumns.map(_columnName).join(', ')}. '
      'No notes, colours, shapes or layout',
  'csv',
);

/// The flows whose picture leaves some of them out.
final Expando<bool> _cut = Expando('flow picture cut');

/// Told by each view while it is drawn for a picture: whether some of the flow
/// is outside it. The views pan by themselves, so the host can't see it.
void noteFlowPicture(BoxContext<FlowData> box, bool Function() isCut) {
  if (box.offscreen) _cut[box.data] = isCut();
}

/// Said of a picture that doesn't hold the whole flow.
const String flowPictureCut = 'The picture shows only the part of the flow that is in view.';

/// A CSV column as a person reads it.
String _columnName(String column) => column == 'id' ? 'ID' : column.replaceAll('_', ' ');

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
      _cut[data] = null;
      final png = await context.renderView();
      return png == null ? null : ExportedFile('', png, notice: _cut[data] == true ? flowPictureCut : null);
  }
  return null;
}
