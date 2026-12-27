// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_box_sheet/sheet_model.dart' show SheetCodec, columnLetters;
import 'package:noted_canvas/noted_canvas.dart' show PageBoxes;

import '../model/report_source.dart' show SheetArea;

/// What tells the Sheet box [id] from another one, where two sheets would read
/// the same: its place among those of the page. A sheet is called by its name; a
/// text of the cells is no name.
String sheetBoxPlace(PageBoxes boxes, String id) {
  final nth = boxes.ofType(SheetCodec.id).indexWhere((box) => box.id == id) + 1;
  final ending = switch ((nth % 100, nth % 10)) {
    (11 || 12 || 13, _) => 'th',
    (_, 1) => 'st',
    (_, 2) => 'nd',
    (_, 3) => 'rd',
    _ => 'th',
  };
  return '$nth$ending Sheet on the page';
}

/// The first and the last cell of [area], such as `A1:B3`; empty for a whole
/// sheet.
String areaText(SheetArea? area) =>
    area == null ? '' : '${columnLetters(area.left)}${area.top + 1}:${columnLetters(area.right)}${area.bottom + 1}';
