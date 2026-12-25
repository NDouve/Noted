// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_box_sheet/sheet_model.dart' show Worksheet, columnLetters;
import 'package:noted_canvas/noted_canvas.dart' show PageBox;

import '../model/report_source.dart' show SheetArea;

/// What the picker of a source calls [sheet] of [box]: with the box's title, to
/// tell the boxes of a page apart.
///
/// The title holds text of the cells, so this is for the screen only. What is
/// stored or exported names a source by `VisualReady.sourceName`.
String sheetPickerLabel(PageBox box, Worksheet sheet) => '${sheet.name} · ${box.title}';

/// The first and the last cell of [area], such as `A1:B3`; empty for a whole
/// sheet.
String areaText(SheetArea? area) =>
    area == null ? '' : '${columnLetters(area.left)}${area.top + 1}:${columnLetters(area.right)}${area.bottom + 1}';
