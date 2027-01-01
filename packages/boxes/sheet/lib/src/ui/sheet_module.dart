// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/widgets.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../sheet_model.dart';
import 'sheet_box_view.dart';
import 'sheet_calculator.dart';
import 'sheet_clipboard.dart';
import 'sheet_geometry.dart';
import 'sheet_scrollbar.dart' show sheetScrollbarSize;
import 'sheet_tabs.dart' show sheetTabsHeight;
import 'sheet_tools.dart';

/// The size of a new Sheet box, in page units.
const Size newSheetBoxSize = Size(640, 360);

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

  /// What is under way with the clipboard, and what waits for that.
  final ClipboardTurns turns = ClipboardTurns();

  // What a box made to keep a text has to say, by box id: the box the text was
  // typed in may not be on screen any more.
  final Map<String, String> _toTell = {};

  /// Box [boxId] says [notice] when it shows.
  void tell(String boxId, String notice) => _toTell[boxId] = notice;

  /// What box [boxId] has to say, once.
  String? told(String boxId) => _toTell.remove(boxId);

  // The sheet each box shows, by box id, the one shown last at the end. For
  // this session only.
  final Map<String, String> _shown = {};

  /// Box [boxId] shows [sheetId] now.
  void showsSheet(String boxId, String sheetId) {
    _shown.remove(boxId);
    _shown[boxId] = sheetId;
  }

  // What each box on screen holds and the sheet it shows, by box id, read from
  // its view.
  final Map<String, (Object, (SheetData, String) Function())> _open = {};

  // The same for a box whose view is gone, with the digest of what it held.
  final Map<String, (int, String)> _gone = {};

  /// Box [boxId] is on screen in [view]; [now] gives what it holds and the id
  /// of the sheet it shows.
  void opened(String boxId, Object view, (SheetData, String) Function() now) {
    _open[boxId] = (view, now);
    _gone.remove(boxId);
  }

  /// [view] of box [boxId] goes away; nothing if another one took its place.
  void closed(String boxId, Object view) {
    final (last, now) = _open[boxId] ?? (null, null);
    if (now == null || !identical(last, view)) return;
    _open.remove(boxId);
    final (data, sheetId) = now();
    if (data.sheets.length > 1) _gone[boxId] = (data.digest, sheetId);
  }

  // The place of the sheet to export of [data]. An export doesn't say its box,
  // so it is found by what it holds: of boxes with equal data, the one that
  // showed its sheet last.
  int _exported(SheetData data) {
    if (data.sheets.length == 1) return 0;
    for (final id in {..._shown.keys.toList().reversed, ..._open.keys, ..._gone.keys}) {
      final sheetId = switch ((_open[id], _gone[id])) {
        ((_, final now), _) when now().$1 == data => now().$2,
        (null, (final digest, final sheetId)) when digest == data.digest => sheetId,
        _ => null,
      };
      final at = sheetId == null ? -1 : data.indexOf(sheetId);
      if (at >= 0) return at;
    }
    return shownSheet(data);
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
    final width =
        SheetGeometry.headingWidth(sheet.usedRows) +
        SheetGeometry(sheet).left(sheet.usedColumns) +
        sheetScrollbarSize;
    final height =
        (sheet.usedRows + 1) * sheetRowHeight +
        sheetScrollbarSize +
        (data.sheets.length > 1 ? sheetTabsHeight : 0);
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
  List<ExportFormat> exportFormats(SheetData data) => const [ExportFormat.png, ExportFormat.csv, ExportFormat.xlsx];

  /// PNG: the part of the shown sheet that fits the box. CSV: that sheet. xlsx:
  /// the whole box.
  @override
  Future<ExportedFile?> export(SheetData data, ExportFormat format, ExportContext context) async {
    final sheet = _exported(data);
    if (format == ExportFormat.png) {
      if (evaluateWindow(data, windowFormulas(data, sheet, context.size), clock: clock) == null) {
        throw const ExportRefused('The formulas take too many calculations, so there is no image.');
      }
      final bytes = await context.renderView();
      return bytes == null ? null : ExportedFile('', bytes, notice: _pictureNotice(data, sheet, context.size));
    }
    if (format != ExportFormat.csv && format != ExportFormat.xlsx) return null;
    final results = await _calculate(data);
    final made = format == ExportFormat.csv ? sheetToCsv(data, sheet, results) : sheetToXlsx(data, results);
    final bytes = made.bytes;
    if (bytes == null) throw ExportRefused(made.notice ?? "This box can't be exported.");
    return ExportedFile('', bytes, notice: made.notice);
  }

  // What a picture of [sheet] in a box of [size] leaves out, or null. It starts
  // at A1 and has no scrollbars.
  static String? _pictureNotice(SheetData data, int sheet, Size size) {
    final shown = data.sheets[sheet];
    final tabs = data.sheets.length > 1 ? sheetTabsHeight : 0;
    final cut =
        SheetGeometry.headingWidth(shown.usedRows) + SheetGeometry(shown).left(shown.usedColumns) > size.width ||
        (shown.usedRows + 1) * sheetRowHeight + tabs > size.height;
    final others = [
      for (final (i, other) in data.sheets.indexed)
        if (i != sheet) other.name,
    ];
    final notices = [
      if (others.isNotEmpty) 'Only "${shown.name}" is in the picture. Left out: ${others.join(', ')}.',
      if (cut) 'Only the cells that fit in the box are in the picture.',
    ];
    return notices.isEmpty ? null : notices.join(' ');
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
