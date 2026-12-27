// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:noted_box_sheet/sheet_model.dart';

import 'excel_number_format.dart';
import 'import_limits.dart';
import 'mini_xml.dart';
import 'xlsx_package.dart';
import 'xlsx_styles.dart';

/// The most cells with a format and no value that are kept: enough for a form,
/// not for a file that formats whole empty columns cell by cell.
const int maxFormattedBlanks = 20000;

/// How far 1904-01-01, day 0 of the other date system, is in the 1900 one.
const int _days1904 = 1462;

/// Reads the sheets of an `.xlsx` for a Sheet box. What the box doesn't have
/// goes in the report of the result. Throws an [ImportException] for a file
/// that can't be read.
SheetBuild xlsxToSheet(Uint8List bytes, ImportLimits limits, {SheetLimits caps = const SheetLimits()}) {
  final package = XlsxPackage(bytes, limits);
  final path =
      package.relationsOf('').where((relation) => relation.type == 'officeDocument').firstOrNull?.target ??
      'xl/workbook.xml';
  final workbook = package.tree(path);
  if (workbook == null || workbook.name != 'workbook') throw const ImportException('is not an Excel workbook');
  final folder = path.substring(0, path.lastIndexOf('/') + 1);
  final relations = {for (final relation in package.relationsOf(path)) relation.id: relation};
  final read = {path};

  String partOf(String type, String name) {
    final found = relations.values.where((relation) => relation.type == type).firstOrNull;
    final part = found?.target ?? '$folder$name';
    read.add(part);
    return part;
  }

  final styles = XlsxStyles(), strings = XlsxStrings();
  package
    ..parse(partOf('styles', 'styles.xml'), styles)
    ..parse(partOf('sharedStrings', 'sharedStrings.xml'), strings);

  final entries = [
    for (final entry in workbook.child('sheets')?.elements ?? const <XmlElement>[])
      if (entry.name == 'sheet') entry,
  ];
  if (entries.isEmpty) throw const ImportException('has no sheets to import');
  if (entries.length > limits.entries) throw const ImportException('has too many parts to import');

  // Everything about the whole file is reported before the first sheet, so
  // what the sheets name is looked at first.
  final whole = <XlsxLoss>[..._workbookLosses(workbook)];
  final covered = <String>{};
  final sheets = <_Sheet>[];
  for (final (i, entry) in entries.indexed) {
    // The builder refuses one sheet more than it holds.
    if (sheets.length > caps.sheets) break;
    final name = excelText(entry.attributes['name'] ?? 'Sheet ${i + 1}');
    final relation = relations[entry.attributes['id']];
    final part = relation?.target ?? '${folder}worksheets/sheet${i + 1}.xml';
    if (!package.names.contains(part)) {
      whole.add(_fileLoss('Sheets the file doesn\'t have: $name'));
      continue;
    }
    read.add(part);
    final sheet = _Sheet(name, part, isHidden: const {'hidden', 'veryHidden'}.contains(entry.attributes['state']));
    _readNamed(package, sheet, folder, read, covered);
    switch (relation?.type) {
      case 'chartsheet':
        whole
          ..add(_fileLoss('Chart sheets'))
          ..addAll([for (final loss in sheet.losses) (kind: loss.kind, name: loss.name, row: null, column: null)]);
      case 'dialogsheet':
        whole.add(_fileLoss('Dialog sheets'));
      case 'xlMacrosheet' || 'xlIntlMacrosheet':
        whole.add((kind: SheetLoss.macros, name: null, row: null, column: null));
      default:
        sheets.add(sheet);
    }
  }
  if (sheets.isEmpty) throw const ImportException('has no sheets to import');
  whole.addAll(unreadParts(package.names, folder: folder, read: read, covered: covered));

  final date1904 = xmlFlag(workbook.child('workbookPr')?.attributes['date1904']);
  final builder = SheetBuilder(limits: caps, dateOffset: date1904 ? _days1904 : 0);
  for (final loss in whole) {
    builder.lose(loss.kind, name: loss.name);
  }
  try {
    var blanks = 0;
    for (final sheet in sheets) {
      final reader = _WorksheetReader(builder, sheet, styles, strings, date1904: date1904, blanks: blanks);
      package.parse(sheet.part, reader);
      reader.finish();
      blanks = reader.blanks;
    }
  } on _Full {
    // The builder says why.
  }
  return builder.finish();
}

XlsxLoss _fileLoss(String name) => (kind: SheetLoss.other, name: name, row: null, column: null);

/// The builder takes no more: the file is over a cap.
final class _Full implements Exception {
  const _Full();
}

/// A sheet of the workbook, and what the parts it names have.
final class _Sheet {
  _Sheet(this.name, this.part, {required this.isHidden});

  final String name;
  final String part;
  final bool isHidden;
  final List<XlsxLoss> losses = [];

  /// The kinds of the parts it names.
  final Set<String> types = {};
}

/// Reads what the parts [sheet] names have, and marks them as [read] or their
/// kind as [covered] by a line in the report.
void _readNamed(XlsxPackage package, _Sheet sheet, String folder, Set<String> read, Set<String> covered) {
  final relations = package.relationsOf(sheet.part);
  sheet.types.addAll(relations.map((relation) => relation.type));
  void lose(SheetLoss kind, [String? name]) => sheet.losses.add((kind: kind, name: name, row: null, column: null));
  for (final (:type, :target, id: _) in relations) {
    final kind = xlsxPartKind(folder, target);
    switch (type) {
      case 'drawing':
        final drawing = XlsxDrawing();
        if (!package.parse(target, drawing)) {
          lose(SheetLoss.other, 'drawing');
          continue;
        }
        read.add(target);
        sheet.losses.addAll(drawing.losses);
        if (drawing.losses.isNotEmpty) {
          for (final part in package.relationsOf(target)) {
            covered.add(xlsxPartKind(folder, part.target));
          }
        }
      case 'comments' || 'threadedComment':
        // Excel writes a threaded comment as a plain one too.
        if (type == 'threadedComment' && sheet.types.contains('comments')) {
          covered.add(kind);
          continue;
        }
        final comments = XlsxComments();
        if (!package.parse(target, comments)) continue;
        read.add(target);
        covered.add(kind);
        sheet.losses.addAll(comments.losses);
      case 'pivotTable':
        lose(SheetLoss.pivotTables);
        covered.add(kind);
      case 'table':
        lose(SheetLoss.other, 'Tables, their cells kept');
        covered.add(kind);
      case 'slicer':
        lose(SheetLoss.other, 'Slicers');
        covered.addAll([kind, 'slicerCaches']);
      case 'timeline':
        lose(SheetLoss.other, 'Timelines');
        covered.addAll([kind, 'timelineCaches']);
      case 'vmlDrawing':
        // Where the older way keeps the shapes of comments and controls.
        if (sheet.types.any(const {'comments', 'ctrlProp', 'control', 'oleObject', 'package'}.contains)) {
          read.add(target);
        }
    }
  }
}

const String _printSettings = 'Print settings';
const String _filters = 'Sorting and filters';
const String _customViews = 'Custom views';

List<XlsxLoss> _workbookLosses(XmlElement workbook) {
  final losses = <XlsxLoss>[];
  void visit(XmlElement part) {
    switch (part.name) {
      // What the reader uses, and what Excel keeps for itself.
      case 'sheets' || 'workbookPr' || 'fileVersion' || 'fileSharing' || 'bookViews' || 'fileRecoveryPr':
      case 'revisionPtr' || 'absPath' || 'pivotCaches' || 'externalReferences' || 'Fallback' || 'calcFeatures':
      case 'slicerCaches' || 'timelineCacheRefs' || 'pivotTableReferences':
        break;
      case 'AlternateContent' || 'Choice' || 'extLst' || 'ext':
        part.elements.forEach(visit);
      case 'definedNames':
        for (final name in part.elements) {
          switch (name.attributes['name']) {
            case '_xlnm.Print_Area' || '_xlnm.Print_Titles':
              losses.add(_fileLoss(_printSettings));
            // The filter itself is on its sheet.
            case '_xlnm._FilterDatabase':
              break;
            default:
              losses.add((kind: SheetLoss.definedNames, name: null, row: null, column: null));
          }
        }
      case 'calcPr':
        if (xmlFlag(part.attributes['iterate'])) losses.add(_fileLoss('Iterative calculation'));
      case 'workbookProtection':
        losses.add(_fileLoss('Workbook protection'));
      case 'customWorkbookViews':
        losses.add(_fileLoss(_customViews));
      default:
        losses.add(_fileLoss(part.name));
    }
  }

  workbook.elements.forEach(visit);
  return losses;
}

/// The parts of a worksheet that need no line of their own: the reader uses
/// them, or they hold nothing of the user's.
const Set<String> _quiet = {
  'sheetPr', 'dimension', 'sheetViews', 'sheetFormatPr', 'cols', 'sheetData', 'sheetCalcPr', 'mergeCells', //
  'phoneticPr', 'pageMargins', 'ignoredErrors', 'conditionalFormatting', 'dataValidations', 'hyperlinks',
  'legacyDrawing', 'drawing', 'extLst', 'oleObjects', 'controls', 'tableParts',
};

/// Parts of a worksheet with a line that says it better than their name.
const Map<String, String> _named = {
  'sheetProtection': 'Sheet protection',
  'protectedRanges': 'Sheet protection',
  'autoFilter': _filters,
  'sortState': _filters,
  'scenarios': 'Scenarios',
  'customSheetViews': _customViews,
  'printOptions': _printSettings,
  'pageSetup': _printSettings,
  'rowBreaks': _printSettings,
  'colBreaks': _printSettings,
  'headerFooter': 'Headers and footers',
  'legacyDrawingHF': 'Headers and footers',
};

typedef _Columns = ({int first, int last, double? units, bool isSet});

typedef _Shared = ({String source, bool isBroken, int row, int column});

/// One worksheet: its cells go to the builder, the rest to the report.
final class _WorksheetReader implements XmlHandler {
  _WorksheetReader(
    this._builder,
    this._sheet,
    this._styles,
    this._strings, {
    required this.date1904,
    required this.blanks,
  });

  final SheetBuilder _builder;
  final _Sheet _sheet;
  final XlsxStyles _styles;
  final XlsxStrings _strings;
  final bool date1904;

  /// The cells with only a format that were kept, all sheets together.
  int blanks;

  final List<String> _path = [];
  bool _isWorksheet = false;
  final Set<String> _said = {};

  int _row = -1, _column = -1;
  int _lastColumn = -1;
  bool _firstView = true;
  int _topRow = 0;
  final List<_Columns> _columns = [];
  final Map<String, _Shared> _shared = {};
  final Set<int> _filled = {};

  // The cell being read.
  String _type = 'n';
  XlsxStyle? _style;
  String? _formulaType, _formulaIndex;
  bool _hasFormula = false, _hasValue = false, _hasInline = false;
  final StringBuffer _value = StringBuffer(), _formula = StringBuffer(), _inline = StringBuffer();
  bool _isRich = false, _hasPhonetic = false;

  /// Reports something once for the sheet.
  void _say(String name) {
    if (_said.add(name)) _builder.lose(SheetLoss.other, name: name);
  }

  void _loseAt(SheetLoss kind, String? reference, {String? name}) {
    final cell = xlsxCell(reference);
    _builder.lose(kind, row: cell?.row, column: cell?.column, name: name);
  }

  void _loseCell(String name) => _builder.lose(SheetLoss.other, row: _row, column: _column, name: name);

  @override
  void start(String name, Map<String, String> attributes) {
    _path.add(name);
    if (_path.length == 1) {
      _isWorksheet = name == 'worksheet';
      if (!_isWorksheet) {
        _builder.lose(SheetLoss.other, name: name);
      } else if (!_builder.startSheet(_sheet.name)) {
        throw const _Full();
      } else if (_sheet.isHidden) {
        _builder.lose(SheetLoss.hiddenSheets);
      }
      return;
    }
    if (!_isWorksheet) return;
    final section = _path[1], depth = _path.length;
    if (depth == 2) {
      _startSection(name, attributes);
      return;
    }
    switch (section) {
      case 'sheetData':
        _startData(name, attributes, depth);
      case 'sheetViews':
        _startView(name, attributes);
      case 'cols' when depth == 3 && name == 'col':
        _startColumns(attributes);
      case 'mergeCells' when depth == 3:
        _loseAt(SheetLoss.mergedCells, attributes['ref']);
      case 'hyperlinks' when depth == 3:
        _loseAt(SheetLoss.links, attributes['ref']);
      case 'dataValidations' when depth == 3:
        _loseAt(SheetLoss.validation, attributes['sqref']);
      case 'sheetPr' when name == 'tabColor':
        _say('Tab colours');
      case 'oleObjects' when name == 'oleObject':
        _builder.lose(SheetLoss.other, name: 'Embedded objects');
      case 'controls' when name == 'control':
        _builder.lose(SheetLoss.other, name: 'Form controls');
      case 'extLst' when depth == 4:
        if (name != 'conditionalFormattings' && name != 'dataValidations') {
          // The parts of slicers have their own line.
          if (name != 'slicerList' && name != 'timelineRefs') _builder.lose(SheetLoss.other, name: name);
        }
      case 'extLst' when depth == 5 && name == 'conditionalFormatting':
        _builder.lose(SheetLoss.conditionalFormats);
      case 'extLst' when depth == 5 && name == 'dataValidation':
        _builder.lose(SheetLoss.validation);
    }
  }

  void _startSection(String name, Map<String, String> attributes) {
    switch (name) {
      case 'conditionalFormatting':
        _loseAt(SheetLoss.conditionalFormats, attributes['sqref']);
      case 'picture':
        _builder.lose(SheetLoss.images);
      case 'drawing' when !_sheet.types.contains('drawing'):
        _say('drawing');
      case 'tableParts' when !_sheet.types.contains('table') && attributes['count'] != '0':
        _say('Tables, their cells kept');
      case 'sheetFormatPr':
        if (attributes.containsKey('defaultColWidth')) _say('Default column width');
        if (xmlFlag(attributes['customHeight'])) _say('Row heights');
        if (xmlFlag(attributes['zeroHeight'])) _builder.lose(SheetLoss.hiddenRows);
      default:
        if (_named[name] case final label?) {
          _say(label);
        } else if (!_quiet.contains(name)) {
          _builder.lose(SheetLoss.other, name: name);
        }
    }
  }

  void _startView(String name, Map<String, String> attributes) {
    if (name == 'sheetView') {
      if (_path.length != 3) return;
      _firstView = _said.add('sheetView');
      if (!_firstView) return;
      if (xmlFlag(attributes['rightToLeft']) ||
          xmlFlag(attributes['showFormulas']) ||
          !xmlFlag(attributes['showGridLines'], absent: true) ||
          !xmlFlag(attributes['showZeros'], absent: true)) {
        _say('View settings');
      }
      _topRow = xlsxCell(attributes['topLeftCell'])?.row ?? 0;
    } else if (name == 'pane' && _firstView) {
      double split(String key) => double.tryParse(attributes[key] ?? '') ?? 0;
      final rows = split('ySplit'), columns = split('xSplit');
      final isFrozen = const {'frozen', 'frozenSplit'}.contains(attributes['state']);
      final isHeader = isFrozen && rows == 1 && _topRow == 0;
      if (isHeader) _builder.setHeader(header: true);
      if ((rows > 0 && !isHeader) || columns > 0) _say('Frozen or split panes, the first row aside');
    }
  }

  void _startColumns(Map<String, String> attributes) {
    final first = int.tryParse(attributes['min'] ?? ''), last = int.tryParse(attributes['max'] ?? '');
    const unused = 'Column settings the box can\'t use';
    if (first == null || last == null || first < 1 || last < first || first > maxColumns) {
      _builder.lose(SheetLoss.other, name: unused);
      return;
    }
    final from = first - 1, to = math.min(last, maxColumns) - 1;
    final isHidden = xmlFlag(attributes['hidden']);
    if (isHidden) {
      _builder.lose(SheetLoss.hiddenColumns, row: 0, column: from, count: to - from + 1);
    }
    // They come in order; one that goes back over others is damage.
    if (_columns.isNotEmpty && from <= _columns.last.last) {
      _builder.lose(SheetLoss.other, row: 0, column: from, name: unused);
      return;
    }
    if ((int.tryParse(attributes['outlineLevel'] ?? '') ?? 0) > 0) _say('Row and column groups');
    _lineStyle(attributes['style'], 0, from);
    final width = double.tryParse(attributes['width'] ?? '');
    _columns.add((
      first: from,
      last: to,
      units: width == null || !(width >= 0) || (isHidden && width == 0) ? null : _units(width),
      isSet: xmlFlag(attributes['customWidth']),
    ));
  }

  /// Excel's columns are at most 255 wide. Thousandths undo the rounding of a
  /// width that Noted wrote.
  static double _units(double width) => (columnUnits(math.min(width, 255)) * 1000).round() / 1000;

  /// The format of a whole row or column: its cells have their own, so only
  /// the blank ones lose it.
  void _lineStyle(String? index, int row, int column) {
    final style = _styles.at(int.tryParse(index ?? '') ?? 0);
    if (style == null || (style.style == null && !style.hasMore)) return;
    _builder.lose(SheetLoss.other, row: row, column: column, name: 'Formats of whole rows and columns');
  }

  void _startData(String name, Map<String, String> attributes, int depth) {
    switch ((depth, name)) {
      case (3, 'row'):
        _startRow(attributes);
      case (4, 'c') when _path[2] == 'row':
        _startCell(attributes);
      case (5, 'f'):
        _hasFormula = true;
        _formulaType = attributes['t'];
        _formulaIndex = attributes['si'];
      case (5, 'v'):
        _hasValue = true;
      case (5, 'is'):
        _hasValue = _hasInline = true;
      case (6, 'r') when _path[4] == 'is':
        _isRich = true;
      case (6, 'rPh') when _path[4] == 'is':
        _hasPhonetic = true;
      case (3 || 4 || 5, _):
        _builder.lose(SheetLoss.other, name: name);
    }
  }

  void _startRow(Map<String, String> attributes) {
    final given = attributes['r'];
    if (given == null) {
      _row++;
    } else {
      final row = int.tryParse(given);
      if (row == null || row < 1) throw const ImportException('has a row number that can’t be read');
      _row = row - 1;
    }
    _column = -1;
    if (xmlFlag(attributes['hidden'])) _builder.lose(SheetLoss.hiddenRows, row: _row, column: 0);
    if (xmlFlag(attributes['customHeight'])) {
      _builder.lose(SheetLoss.other, row: _row, column: 0, name: 'Row heights');
    }
    if ((int.tryParse(attributes['outlineLevel'] ?? '') ?? 0) > 0) _say('Row and column groups');
    if (xmlFlag(attributes['customFormat'])) _lineStyle(attributes['s'], _row, 0);
  }

  void _startCell(Map<String, String> attributes) {
    final given = attributes['r'];
    if (given == null) {
      _column++;
    } else {
      final cell = xlsxCell(given);
      if (cell == null) throw const ImportException('has a cell reference that can’t be read');
      _row = cell.row;
      _column = cell.column;
    }
    _type = attributes['t'] ?? 'n';
    final index = attributes['s'];
    _style = _styles.at(int.tryParse(index ?? '0') ?? -1);
    if (_style == null && index != null) _loseCell('Formats the file doesn\'t have');
    if (attributes['vm'] != null) _loseCell('Data types and pictures in cells');
    _formulaType = _formulaIndex = null;
    _hasFormula = _hasValue = _hasInline = _isRich = _hasPhonetic = false;
    _value.clear();
    _formula.clear();
    _inline.clear();
  }

  @override
  void text(String text) {
    if (_path.length < 5 || !_isWorksheet || _path[1] != 'sheetData' || _path[3] != 'c') return;
    switch (_path[4]) {
      case 'v' when _path.length == 5:
        _value.write(text);
      case 'f' when _path.length == 5:
        _formula.write(text);
      case 'is' when _path.last == 't' && _path[5] != 'rPh':
        _inline.write(text);
    }
  }

  @override
  void end(String name) {
    if (_isWorksheet && _path.length == 4 && _path[1] == 'sheetData' && _path[2] == 'row' && name == 'c') _endCell();
    _path.removeLast();
  }

  void _endCell() {
    // What the cell has decides, not only the type it says.
    if (_hasInline && _value.isNotEmpty) {
      _loseCell('Second values of a cell');
    } else if (_hasInline) {
      _type = 'inlineStr';
    } else if (_type == 'inlineStr') {
      _type = 'str';
    }
    final style = _style ?? const XlsxStyle();
    if (style.hasMore) _builder.lose(SheetLoss.cellStyles, row: _row, column: _column);
    if (_isRich) _builder.lose(SheetLoss.richText, row: _row, column: _column);
    if (_hasPhonetic) _loseCell('Phonetic text');

    final source = _hasFormula ? _source() : null;
    if (source != null) {
      if (!style.number.isShown) _builder.lose(SheetLoss.unsupportedFormats, row: _row, column: _column);
      if (!style.number.sameLayout) _loseLayout();
      _add(FormulaContent(source), style.style, cached: _shown(style.number));
      return;
    }
    final value = _content(style.number);
    if (value is NumberValue || value is DateValue) {
      if (!style.number.isShown) _builder.lose(SheetLoss.unsupportedFormats, row: _row, column: _column);
      if (!style.number.sameLayout) _loseLayout();
    }
    if (value != null) {
      _add(value, style.style);
    } else if (style.style != null) {
      if (blanks < maxFormattedBlanks) {
        blanks++;
        _add(null, style.style);
      } else {
        _loseCell('Formats of blank cells past the first 20,000');
      }
    }
  }

  void _loseLayout() => _loseCell('Date layouts, shown as 2024-02-29');

  void _add(CellContent? content, SheetStyle? style, {Object? cached}) {
    if (content != null && _row < maxRows && _column < maxColumns && !_filled.add(_row * maxColumns + _column)) {
      _loseCell('Cells the file has twice, the last one kept');
    }
    if (!_builder.addCell(_row, _column, content, style: style, cached: cached)) throw const _Full();
    _lastColumn = math.max(_lastColumn, _column);
  }

  /// The cell's formula; null when only its value can be kept.
  String? _source() {
    final written = '$_formula';
    switch (_formulaType) {
      case 'dataTable':
        _loseCell('Data tables, kept as values');
        return null;
      case 'shared' when written.trim().isEmpty:
        final shared = _shared[_formulaIndex];
        if (shared == null) break;
        final rows = _row - shared.row, columns = _column - shared.column;
        // The references of a formula the engine can't read can't be moved, and
        // unmoved they would name the wrong cells.
        if (shared.isBroken && (rows != 0 || columns != 0)) {
          _loseCell('Copied formulas Noted can\'t read, kept as values');
          return null;
        }
        return offsetFormula(shared.source, rows, columns);
      case _ when written.trim().isEmpty:
        break;
      default:
        final source = formulaFromExcel(written);
        if (_formulaType == 'array') {
          // The braces can take a formula Excel allows over the limit, and that
          // is no reason for the builder to refuse the file.
          if (source.length + 2 > FormulaLimits.formulaLength) {
            _loseCell('Array formulas too long for a cell, kept as values');
            return null;
          }
          _loseCell('Array formulas, kept in braces in their first cell');
          // The engine reads no braces, so it never gives such a formula the
          // value it would have as an ordinary one.
          return '={${source.substring(1)}}';
        }
        if (_formulaIndex case final index? when _formulaType == 'shared') {
          _shared[index] = (
            source: source,
            isBroken: Formula.parse(source).isBroken,
            row: _row,
            column: _column,
          );
        }
        return source;
    }
    _loseCell('Formulas the file doesn\'t have, kept as values');
    return null;
  }

  /// What the file showed for a formula.
  Object? _shown(ExcelNumberFormat number) {
    if (!_hasValue) return null;
    final text = '$_value';
    switch (_type) {
      case 'e':
        final error = FormulaError.tryParse(text);
        return error == null ? text : ErrorValue(error);
      case 'n':
        final value = text.trim().isEmpty ? null : SheetBuilder.importedNumber(text);
        return value is NumberValue && number.isDate ? (DateValue.fromSerial(_serial(value)) ?? value) : value;
      default:
        return _text(text);
    }
  }

  double _serial(NumberValue number) => number.value + (date1904 ? _days1904 : 0);

  /// The value of a text, a boolean or a date the file spells out.
  CellValue? _text(String text) {
    switch (_type) {
      case 's':
        final string = _strings.at(int.tryParse(text.trim()) ?? -1);
        if (string == null) {
          _loseCell('Texts the file doesn\'t have');
          return null;
        }
        if (string.isRich) _builder.lose(SheetLoss.richText, row: _row, column: _column);
        if (string.hasPhonetic) _loseCell('Phonetic text');
        return TextValue(string.text);
      case 'inlineStr':
        return TextValue(excelText('$_inline'));
      case 'b':
        return switch (text.trim()) {
          '1' || 'true' => const BooleanValue(true),
          '0' || 'false' => const BooleanValue(false),
          final other => TextValue(other),
        };
      case 'd':
        final date = DateValue.tryParse(text.trim().replaceFirst(_secondFraction, ''));
        if (date == null) _loseCell('Dates that can\'t be read, kept as text');
        return date ?? TextValue(text);
      default:
        return TextValue(excelText(text));
    }
  }

  /// What Noted leaves out at the end of a date the file spells out.
  static final RegExp _secondFraction = RegExp(r'(\.\d+)?Z?$');

  CellValue? _content(ExcelNumberFormat number) {
    if (!_hasValue) return null;
    final text = '$_value';
    if (_type == 'e') return text.isEmpty ? null : _builder.importedError(text, _row, _column);
    if (_type != 'n') {
      final value = _text(text);
      // The same as for a number that is a date, below.
      if (_type == 'd' && value is DateValue) {
        final fraction = _secondFraction.firstMatch(text.trim())?[1];
        if (fraction != null && double.parse(fraction) > 0.002) _loseCell('Fractions of a second');
      }
      return value;
    }
    if (text.trim().isEmpty) return null;
    final value = SheetBuilder.importedNumber(text);
    if (value is! NumberValue) {
      _loseCell('Numbers that can\'t be read, kept as text');
      return value;
    }
    if (!number.isDate) return value;
    final serial = _serial(value);
    final date = DateValue.fromSerial(serial);
    if (date == null) {
      _loseCell('Dates Noted doesn\'t have, kept as numbers');
      return NumberValue(serial);
    }
    if ((date.serial - serial).abs() * 86400 > 0.002) _loseCell('Fractions of a second');
    return date;
  }

  /// Sets the widths, and reports what the parts the sheet names have.
  void finish() {
    if (!_isWorksheet) return;
    for (final (:first, :last, :units, :isSet) in _columns) {
      if (units == null) continue;
      // One width for a long run of columns says little about the blank ones
      // past the cells, and each would be stored.
      final end = last - first < 64 ? last : math.min(last, math.max(first - 1, _lastColumn));
      for (var column = first; column <= end; column++) {
        _builder.setWidth(column, units);
      }
      if (end < last && isSet) {
        _builder.lose(SheetLoss.other, row: 0, column: end + 1, name: 'Widths of blank columns');
      }
    }
    for (final loss in _sheet.losses) {
      _builder.lose(loss.kind, row: loss.row, column: loss.column, name: loss.name);
    }
  }
}
