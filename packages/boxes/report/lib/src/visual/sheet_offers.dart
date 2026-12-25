// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../data/refusal.dart' show ReportRefusal;
import '../model/report_source.dart';
import '../source/source_label.dart';

/// A sheet of the page that a Visual can read: [name] tells it from the others,
/// and [size] says how much is in it.
typedef SheetOffer = ({SheetRef source, String name, String size});

/// The sheets of the Sheet boxes in [boxes] that can be read here, in the
/// page's order. They are for the screen only: [SheetOffer.name] can have text of
/// the cells.
List<SheetOffer> sheetOffers(PageBoxes boxes) {
  final offers = <SheetOffer>[], taken = <String, int>{};
  for (final box in boxes.ofType(SheetCodec.id)) {
    final data = box.data;
    if (data is! SheetData) continue;
    for (final sheet in data.sheets) {
      final label = sheetPickerLabel(box, sheet), nth = taken[label] = (taken[label] ?? 0) + 1;
      offers.add((
        source: SheetRef(box: box.id, sheet: sheet.id, header: hasHeaderRow(sheet)),
        name: nth == 1 ? label : '$label ($nth)',
        size: sheet.filled == 0 ? 'Empty' : '${_count(sheet.usedRows, 'row')}, ${_count(sheet.usedColumns, 'column')}',
      ));
    }
  }
  return offers;
}

/// Whether [boxes] has a Sheet box that can't be read here.
bool hasClosedSheet(PageBoxes boxes) => boxes.ofType(SheetCodec.id).any((box) => box.state != PageBoxState.live);

String _count(int count, String what) => '$count $what${count == 1 ? '' : 's'}';

/// Whether the first row of [sheet] names its columns: the user marked it so, or
/// it is all text over a row that isn't.
bool hasHeaderRow(Worksheet sheet) {
  if (sheet.header) return true;
  final width = sheet.usedColumns;
  if (width == 0 || width > 200 || sheet.usedRows < 2) return false;
  bool isText(int row, int column) => sheet.cellAt(row, column)?.content is TextValue;
  var hasOther = false;
  for (var column = 0; column < width; column++) {
    if (!isText(0, column)) return false;
    hasOther |= sheet.cellAt(1, column)?.content != null && !isText(1, column);
  }
  return hasOther;
}

/// The cells in [text], such as `A1:D20`; null when it is blank, for the whole
/// sheet. Throws a [ReportRefusal] for anything else.
SheetArea? readArea(String text) {
  final typed = text.replaceAll(RegExp(r'[\s$]'), '').toUpperCase();
  if (typed.isEmpty) return null;
  final match = RegExp(r'^([A-Z]{1,3})([0-9]{1,7}):([A-Z]{1,3})([0-9]{1,7})$').firstMatch(typed);
  if (match == null) throw const ReportRefusal.query('Type the first and the last cell, such as A1:D20.');
  int column(String letters) => letters.codeUnits.fold(0, (sum, letter) => sum * 26 + letter - 0x40) - 1;
  final (a, b) = (column(match[1]!), column(match[3]!));
  final (c, d) = (int.parse(match[2]!) - 1, int.parse(match[4]!) - 1);
  final area = (top: c < d ? c : d, left: a < b ? a : b, bottom: c < d ? d : c, right: a < b ? b : a);
  if (area.top < 0 || area.bottom >= maxRows || area.right >= maxColumns) {
    throw const ReportRefusal.query('A sheet has no such cells.');
  }
  return area;
}

/// [area] as [readArea] reads it; empty for a whole sheet.
String areaText(SheetArea? area) =>
    area == null ? '' : '${columnLetters(area.left)}${area.top + 1}:${columnLetters(area.right)}${area.bottom + 1}';
