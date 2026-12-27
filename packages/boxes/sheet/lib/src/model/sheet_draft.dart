// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' show newId;

import '../engine/address.dart';
import '../engine/value.dart';

import 'sheet_cell.dart';
import 'sheet_commands.dart';
import 'sheet_data.dart';
import 'sheet_edit.dart';
import 'sheet_names.dart';
import 'sheet_rows.dart';
import 'typed_input.dart';

/// The name of the sheet that takes a draft whose cell is gone.
const String recoveredSheetName = 'Recovered text';

/// Where a draft was begun: its cell, and the cells its row had then. The text
/// itself is the editor's.
final class SheetDraft {
  SheetDraft._(this.sheet, this.row, this.column, this._cells, this._alone, this.startText, this.typedOver);

  /// A draft over the cell at [at].
  factory SheetDraft.begin(SheetData data, CellAddress at, {bool typedOver = false}) {
    final sheet = data.sheets[at.sheet];
    final cells = sheet.rowAt(at.row);
    final alone = cells != null && _onlyRow(sheet, cells) != null;
    return SheetDraft._(sheet.id, at.row, at.column, cells, alone, editTextOf(cells?[at.column]), typedOver);
  }

  /// The sheet's id.
  final String sheet;
  final int row;
  final int column;
  final SheetRow? _cells;

  // Whether no other row had the same cells then. A blank row is like every
  // other one.
  final bool _alone;

  /// The text of the cell when the draft was begun.
  final String startText;

  /// Whether typing began it, so its text isn't an edit of [startText].
  final bool typedOver;

  /// [data], a new box, with [text] as it was typed in the first cell of its
  /// sheet, which is named [recoveredSheetName].
  static SheetData recovered(SheetData data, String text) =>
      data.withSheets([_sheetOf(text, data.sheets.first.id, recoveredSheetName)]);

  static Worksheet _sheetOf(String text, String id, String name) => Worksheet(
    id: id,
    name: name,
    chunks: ChunkBuilder.change(const [], {0: SheetCell.of(content: TextValue(text))}),
  );

  /// The draft's cell in [data]: the one it was begun on if its row is the
  /// same, else that column of the only row with the same cells, if it was the
  /// only one then too. Null when there is none, so the draft never goes over a
  /// cell it wasn't typed over.
  CellAddress? locate(SheetData data) {
    final at = data.indexOf(sheet);
    if (at < 0) return null;
    final target = data.sheets[at];
    if (target.rowAt(row) == _cells) return CellAddress(at, row, column);
    final found = _alone ? _onlyRow(target, _cells!) : null;
    return found == null ? null : CellAddress(at, found, column);
  }

  // The row of [sheet] with [cells], or null when there is none or several.
  static int? _onlyRow(Worksheet sheet, SheetRow cells) {
    int? found;
    var several = false;
    sheet.visitRows(0, maxRows - 1, (row, other) {
      if (other != cells) return true;
      several = found != null;
      found = row;
      return !several;
    });
    return several ? null : found;
  }

  /// Writes the draft's [text] to its cell in [data].
  ///
  /// With its cell gone the text goes, as it was typed, to the first cell of a
  /// new sheet named [recoveredSheetName], whatever the caps. [forced] is as
  /// for [SheetCommands.commitText].
  SheetOutcome commitDraft(SheetCommands commands, String text, {bool forced = false}) {
    if (text == startText) return const SheetUnchanged();
    final data = commands.data;
    if (locate(data) case final at?) return commands.commitText(at, text, forced: forced, edited: !typedOver);
    // An emptied cell leaves no text to keep.
    if (text.isEmpty) return const SheetUnchanged();
    final name = freeSheetName(recoveredSheetName, data.sheets.map((sheet) => sheet.name));
    final recovered = _sheetOf(text, newId(), name);
    final (after, undo) = SheetEdit([PutSheet(data.sheets.length, recovered)]).applyTo(data);
    return SheetChanged(after, undo, at: CellAddress(data.sheets.length, 0, 0));
  }
}
