// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

/// Makes a flow box's export: `png` is the host's raster of the read view,
/// `text` the snapshot. Null for any other format.
Future<ExportedFile?> exportFlow(FlowData data, ExportFormat format, ExportContext context) async {
  switch (format.id) {
    case 'text':
      return ExportedFile('', utf8.encode(flowSnapshot(data)));
    case 'png':
      final png = await context.renderView();
      return png == null ? null : ExportedFile('', png);
  }
  return null;
}
