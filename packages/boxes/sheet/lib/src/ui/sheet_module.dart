// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../sheet_model.dart';
import 'sheet_box_view.dart';
import 'sheet_calculator.dart';
import 'sheet_geometry.dart';
import 'sheet_tabs.dart' show sheetTabsHeight;
import 'sheet_tools.dart';

/// The size of a new Sheet box, in page units.
const Size newSheetBoxSize = Size(640, 360);

/// The Excel workbook format.
// after merge: ExportFormat.xlsx
const ExportFormat sheetXlsxFormat = ExportFormat('xlsx', 'Excel workbook (.xlsx)', 'xlsx');

// after merge: ExportedFile('', bytes, notice: notice)
ExportedFile _exported(Uint8List bytes, String? notice) => ExportedFile('', bytes);

/// The Sheet box module (`noted.sheet`): a narrow spreadsheet. On by default
/// and switchable, like drawing.
final class SheetModule extends BoxModule<SheetData> {
  SheetModule({this.clock = DateTime.now, @visibleForTesting this.codec = const SheetCodec()});

  @override
  final BoxCodec<SheetData> codec;

  /// The time `TODAY` and `NOW` read.
  final DateTime Function() clock;

  /// The Sheet box that is worked in, for the commands.
  final ActiveSheet active = ActiveSheet();

  /// The cells copied last, with their formulas and styles. A Sheet can't be in
  /// an encrypted box, so they are never encrypted content.
  SheetClip? clip;

  /// Drafts whose editor went while the page couldn't be written, by box id. The
  /// box's next editor opens them again; they are for this session only.
  final Map<String, (SheetDraft, String)> heldDrafts = {};

  // The sheet each box shows, by box id, the one shown last at the end. For
  // this session only.
  final Map<String, String> _shown = {};

  /// Box [boxId] shows [sheetId] now.
  void showsSheet(String boxId, String sheetId) {
    _shown.remove(boxId);
    _shown[boxId] = sheetId;
  }

  /// The place of the sheet box [boxId] shows, or else of the one of [data]
  /// shown last; the first when none was.
  int shownSheet(SheetData data, [String? boxId]) {
    for (final id in [?_shown[boxId], ..._shown.values.toList().reversed]) {
      final at = data.indexOf(id);
      if (at >= 0) return at;
    }
    return 0;
  }

  /// A `.noted-sheet.json` file: above the file module (1).
  @override
  int fileAffinity(IncomingFile file) => isSheetFileName(file.name) ? 2 : 0;

  @override
  Future<(SheetData, Size)?> createFromFile(IncomingFile file, AttachmentStore store) async {
    if (!isSheetFileName(file.name)) return null;
    switch (decodeSheetFile(file.bytes)) {
      case SheetFileOk(:final data):
        return (data, newSheetBoxSize);
      case SheetFileRefused(:final reason):
        store.notify('"${file.name}" $reason${reason.endsWith('.') ? '' : '.'}');
        return null;
    }
  }

  static const Size minTemplateSize = Size(320, 200);
  static const Size maxTemplateSize = Size(960, 640);

  /// The used range of the first sheet.
  @override
  Size? templateSize(SheetData data, Size current) {
    final sheet = data.sheets.first;
    final width = SheetGeometry.headingWidth(sheet.usedRows) + SheetGeometry(sheet).left(sheet.usedColumns);
    final height = (sheet.usedRows + 1) * sheetRowHeight + (data.sheets.length > 1 ? sheetTabsHeight : 0);
    return Size(
      width.clamp(minTemplateSize.width, maxTemplateSize.width),
      height.clamp(minTemplateSize.height, maxTemplateSize.height),
    );
  }

  @override
  List<Command> commands(CommandHost host) => sheetCommands(this, host);

  @override
  Widget buildEditor(BuildContext context, BoxContext<SheetData> box) =>
      SheetBoxView(module: this, box: box, editable: true);

  @override
  Widget buildView(BuildContext context, BoxContext<SheetData> box) =>
      SheetBoxView(module: this, box: box, editable: false);

  @override
  List<ExportFormat> exportFormats(SheetData data) => const [ExportFormat.png, ExportFormat.csv, sheetXlsxFormat];

  /// PNG: the part of the shown sheet that fits the box. CSV: that sheet. xlsx:
  /// the whole box.
  @override
  Future<ExportedFile?> export(SheetData data, ExportFormat format, ExportContext context) async {
    final sheet = shownSheet(data);
    if (format == ExportFormat.png) {
      if (evaluateWindow(data, windowFormulas(data, sheet, context.size), clock: clock) == null) {
        throw const ExportRefused('The formulas take too many calculations, so there is no image.');
      }
      final bytes = await context.renderView();
      return bytes == null ? null : _exported(bytes, null);
    }
    if (format != ExportFormat.csv && format != sheetXlsxFormat) return null;
    final results = await _calculate(data);
    final made = format == ExportFormat.csv ? sheetToCsv(data, sheet, results) : sheetToXlsx(data, results);
    final bytes = made.bytes;
    if (bytes == null) throw ExportRefused(made.notice ?? "This box can't be exported.");
    return _exported(bytes, made.notice);
  }

  // All results, or null over the limit; other work runs between the slices.
  Future<CalculationResult?> _calculate(SheetData data) async {
    final calculation = SheetCalculation(data, clock: clock);
    while (calculation.step(SheetCalculator.slice) == CalculationStatus.running) {
      await Future<void>.delayed(Duration.zero);
    }
    return calculation.result;
  }
}

/// The formula cells of [sheet] that a grid of [size] shows from its start.
List<CellAddress> windowFormulas(SheetData data, int sheet, Size size) {
  final source = data.sheets[sheet];
  final window = GridWindow(SheetGeometry(source), size, maxRows, maxColumns, Offset.zero);
  return [
    for (var row = 0; row <= window.lastRow; row++)
      for (var column = window.firstColumn; column <= window.lastColumn; column++)
        if (source.cellAt(row, column)?.content is FormulaContent) CellAddress(sheet, row, column),
  ];
}
