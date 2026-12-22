// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../engine/limits.dart';

/// Every cap of a Sheet box, its formulas' own ([FormulaLimits]) aside.
///
/// The rows and columns of a sheet are `maxRows` and `maxColumns`: addresses,
/// not caps, because empty space costs nothing.
final class SheetLimits {
  const SheetLimits({
    this.encodedBytes = 2 * 1024 * 1024,
    this.cells = 120000,
    this.sheets = 50,
    this.textLength = 32767,
    this.styles = 1000,
  });

  /// The most UTF-8 bytes of the box's encoded data.
  final int encodedBytes;

  /// The most filled cells, all sheets together. It is also the most cells one
  /// command can style.
  final int cells;

  final int sheets;

  /// The most characters (UTF-16 code units) in a cell's text.
  final int textLength;

  final int styles;

  /// The most characters in a sheet's name.
  static const int nameLength = 31;
}

/// `120,000`.
String groupedCount(int count) => count.toString().replaceAllMapped(RegExp(r'(?<=\d)(?=(\d{3})+$)'), (_) => ',');

/// What stopped a command.
enum SheetRefusalReason {
  tooLarge,
  tooManyCells,
  tooManySheets,
  tooManyStyles,
  textTooLong,
  formulaTooLong,

  /// Filled rows or columns would leave the sheet.
  outsideSheet,
  selectionTooLarge,
  badName,
  nameTaken,
  lastSheet,

  /// The sort column has formulas without results.
  notCalculated,
}

/// The notice for [reason], naming the limit.
String refusalMessage(SheetRefusalReason reason, SheetLimits limits) => switch (reason) {
  SheetRefusalReason.tooLarge => 'A Sheet box holds ${_size(limits.encodedBytes)} of data.',
  SheetRefusalReason.tooManyCells => 'A Sheet box holds ${groupedCount(limits.cells)} filled cells.',
  SheetRefusalReason.tooManySheets => 'A Sheet box holds ${limits.sheets} sheets.',
  SheetRefusalReason.tooManyStyles => 'A Sheet box holds ${groupedCount(limits.styles)} cell styles.',
  SheetRefusalReason.textTooLong => 'A cell holds ${groupedCount(limits.textLength)} characters.',
  SheetRefusalReason.formulaTooLong => 'A formula holds ${groupedCount(FormulaLimits.formulaLength)} characters.',
  SheetRefusalReason.outsideSheet => 'That would push cells past the edge of the sheet.',
  SheetRefusalReason.selectionTooLarge => 'Select at most ${groupedCount(limits.cells)} cells.',
  SheetRefusalReason.badName =>
    'A sheet name has 1 to ${SheetLimits.nameLength} characters, none of []:*?/\\, and no \' at its ends.',
  SheetRefusalReason.nameTaken => 'Another sheet has that name.',
  SheetRefusalReason.lastSheet => 'A Sheet box keeps at least one sheet.',
  SheetRefusalReason.notCalculated => 'The formulas in that column have no results to sort by.',
};

String _size(int bytes) => bytes % (1024 * 1024) == 0 ? '${bytes ~/ (1024 * 1024)} MB' : '${groupedCount(bytes)} bytes';
