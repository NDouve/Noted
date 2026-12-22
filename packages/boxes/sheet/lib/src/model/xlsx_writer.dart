// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:math' as math;

import '../engine/address.dart';
import '../engine/calculation.dart';
import '../engine/decimal.dart';
import '../engine/formula.dart';
import '../engine/rewrite.dart';
import '../engine/text.dart';
import '../engine/value.dart';
import 'csv_writer.dart' show SheetExport;
import 'excel_formula.dart';
import 'json_value.dart';
import 'sheet_cell.dart';
import 'sheet_data.dart';
import 'sheet_edit.dart';
import 'sheet_limits.dart';
import 'sheet_names.dart';
import 'sheet_rows.dart';
import 'sheet_style.dart';
import 'zip_writer.dart';

/// The most characters Excel reads in a cell, and in a number format.
const int _excelText = 32767;
const int _excelFormat = 255;

/// A column width in Excel's unit (digits of its default font) for [units].
double excelColumnWidth(double units) => math.min(255, math.max(0, (units - 5) / 7));

/// The width in page units of an Excel column of [width].
double columnUnits(double width) => width * 7 + 5;

/// Whether an Excel number format shows dates or times.
bool isExcelDateFormat(String code) => code
    .replaceAll(RegExp(r'"[^"]*"|\\.|_.|\*.|\[(?!h+\]|m+\]|s+\])[^\]]*\]', caseSensitive: false), '')
    .contains(RegExp('[ymdhs]', caseSensitive: false));

/// The whole box as an `.xlsx` file, with [results] as its formulas' values;
/// null when they are over the work limit, and Excel calculates them.
///
/// A formula goes out as text when Noted doesn't support it, so nothing from
/// an imported file comes alive again, and when Excel couldn't read it.
SheetExport sheetToXlsx(SheetData data, CalculationResult? results) {
  var box = data;
  // Excel keeps this name for itself and calls a file with it damaged.
  final history = box.sheets.indexWhere((sheet) => foldText(sheet.name) == 'history');
  if (history >= 0) {
    final name = freeSheetName('History_', box.sheets.map((sheet) => sheet.name));
    box = _renamed(box, history, name);
  }
  final writer = _Writer(box, results);
  final parts = <String, String>{
    for (var i = 0; i < box.sheets.length; i++) 'xl/worksheets/sheet${i + 1}.xml': writer.sheet(i),
  };
  parts
    ..['xl/styles.xml'] = writer.styles()
    ..['xl/workbook.xml'] = writer.workbook()
    ..['xl/_rels/workbook.xml.rels'] = _relations([
      for (var i = 1; i <= box.sheets.length; i++) ('worksheet', 'worksheets/sheet$i.xml'),
      ('styles', 'styles.xml'),
    ])
    ..['_rels/.rels'] = _relations([('officeDocument', 'xl/workbook.xml')])
    ..['[Content_Types].xml'] = _contentTypes(box.sheets.length);
  final order = parts.keys.toList().reversed;
  return SheetExport(
    storedZip({for (final name in order) name: utf8.encode(parts[name]!)}),
    writer.notice(renamed: history >= 0 ? (data.sheets[history].name, box.sheets[history].name) : null),
  );
}

/// [data] with the sheet at [index] named [name], whatever the caps: the box
/// is only written. A formula this makes too long goes out as text.
SheetData _renamed(SheetData data, int index, String name) {
  final edit = SheetRenamed(data.sheets[index].name, name);
  return SheetEdit([
    for (final sheet in data.sheets)
      PutCells(sheet.id, {
        for (final (place, cell, source) in _formulasOf(sheet))
          place: cell.withRewritten(rewriteFormula(source, edit, home: sheet.name)),
      }),
    SetSheet(data.sheets[index].id, name: name),
  ]).applyTo(data).$1;
}

List<(int, SheetCell, String)> _formulasOf(Worksheet sheet) {
  final formulas = <(int, SheetCell, String)>[];
  sheet.visitStored((row, column, cell) {
    if (cell.content case FormulaContent(:final source)) formulas.add((placeOf(row, column), cell, source));
  });
  return formulas;
}

const String _head = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n';
const String _main = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
const String _officeRelations = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const String _packageRelations = 'http://schemas.openxmlformats.org/package/2006/relationships';

String _relations(List<(String, String)> targets) => [
  '$_head<Relationships xmlns="$_packageRelations">',
  for (final (i, (type, target)) in targets.indexed)
    '<Relationship Id="rId${i + 1}" Type="$_officeRelations/$type" Target="$target"/>',
  '</Relationships>',
].join();

String _contentTypes(int sheets) {
  const type = 'application/vnd.openxmlformats-officedocument.spreadsheetml';
  return [
    '$_head<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">',
    '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>',
    '<Default Extension="xml" ContentType="application/xml"/>',
    '<Override PartName="/xl/workbook.xml" ContentType="$type.sheet.main+xml"/>',
    '<Override PartName="/xl/styles.xml" ContentType="$type.styles+xml"/>',
    for (var i = 1; i <= sheets; i++)
      '<Override PartName="/xl/worksheets/sheet$i.xml" ContentType="$type.worksheet+xml"/>',
    '</Types>',
  ].join();
}

final RegExp _markup = RegExp('[&<>"\r\n\t]');

String _escapeMarkup(String text) => text.replaceAllMapped(
  _markup,
  (match) => switch (match[0]) {
    '&' => '&amp;',
    '<' => '&lt;',
    '>' => '&gt;',
    '"' => '&quot;',
    final other => '&#${other!.codeUnitAt(0)};',
  },
);

const String _unwritable =
    '[\u0000-\u0008\u000b-\u001f\ufffe\uffff]|[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]';

/// What XML can't hold, a CR (which a reader would drop), and a `_` that would
/// start an escape of its own, or would with the `_` of the next one.
final RegExp _escaped = RegExp('$_unwritable|_(?=x[0-9A-Fa-f]{4}(?:_|$_unwritable))');

/// [text] as an Excel string: such characters are `_xHHHH_`.
String excelString(String text) => _escapeMarkup(
  text.replaceAllMapped(
    _escaped,
    (match) => '_x${match[0]!.codeUnitAt(0).toRadixString(16).toUpperCase().padLeft(4, '0')}_',
  ),
);

/// What a cell format of the file has.
typedef _Format = ({bool bold, SheetAlignment? alignment, String? code, bool quoted});

final class _Writer {
  _Writer(this.data, this.results) : _names = {for (final sheet in data.sheets) foldText(sheet.name)};

  final SheetData data;
  final CalculationResult? results;
  final Set<String> _names;

  final Map<_Format, int> _formats = {(bold: false, alignment: null, code: null, quoted: false): 0};

  int _asText = 0;
  int _errors = 0;
  int _opaque = 0;
  int _cut = 0;
  bool _formulas = false;

  String sheet(int index) {
    final source = data.sheets[index];
    final xml = StringBuffer('$_head<worksheet xmlns="$_main"><sheetViews><sheetView ')
      ..write(index == 0 ? 'tabSelected="1" ' : '')
      ..write('workbookViewId="0"');
    if (source.header) {
      xml.write('><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView>');
    } else {
      xml.write('/>');
    }
    xml.write('</sheetViews><sheetFormatPr defaultRowHeight="15"/>');
    if (source.widths.isNotEmpty) {
      xml.write('<cols>');
      for (final column in source.widths.keys.toList()..sort()) {
        final width = excelColumnWidth(source.widths[column]!);
        xml.write('<col min="${column + 1}" max="${column + 1}" width="${shortestDecimal(width)}" customWidth="1"/>');
      }
      xml.write('</cols>');
    }
    xml.write('<sheetData>');
    source.visitRows(0, maxRows - 1, (row, cells) {
      xml.write('<row r="${row + 1}">');
      for (var i = 0; i < cells.length; i++) {
        _cell(xml, cells.cells[i], index, row, cells.columnAt(i));
      }
      xml.write('</row>');
      return true;
    });
    xml.write('</sheetData></worksheet>');
    return xml.toString();
  }

  void _cell(StringBuffer xml, SheetCell cell, int sheet, int row, int column) {
    final place = '${columnLetters(column)}${row + 1}';
    if (cell.isOpaque) _opaque++;
    void write(String type, String body, {CellValue? value, bool quoted = false}) {
      final format = _formatOf(cell.style, value, quoted: quoted);
      xml.write('<c r="$place"');
      if (format > 0) xml.write(' s="$format"');
      if (type.isNotEmpty) xml.write(' t="$type"');
      xml.write(body.isEmpty ? '/>' : '>$body</c>');
    }

    void text(String text) {
      var kept = text;
      if (text.length > _excelText) {
        _cut++;
        kept = cutText(text, _excelText);
      }
      // The mark keeps Excel from reading the text again as a formula.
      write('inlineStr', '<is><t xml:space="preserve">${excelString(kept)}</t></is>', quoted: text.startsWith('='));
    }

    void valued(String formula, CellValue? value) {
      final (type, stored) = switch (value) {
        null || BlankValue() => ('', ''),
        NumberValue(:final value) => ('', shortestDecimal(value)),
        DateValue(:final serial) => ('', shortestDecimal(serial)),
        BooleanValue(:final value) => ('b', value ? '1' : '0'),
        ErrorValue(:final error) => ('e', error.code),
        TextValue(:final value) => ('str', excelString(value)),
      };
      write(type, '$formula${value == null || value is BlankValue ? '' : '<v>$stored</v>'}', value: value);
    }

    switch (cell.content) {
      case null:
        if (cell.style != null) write('', '');
      case TextValue(:final value):
        text(value);
      case ErrorValue(:final error) when error == FormulaError.cycle || error == FormulaError.parse:
        _errors++;
        text(error.code);
      case final FormulaContent content:
        final formula = Formula.of(content);
        final value = results?.valueAt(sheet, row, column);
        final lost =
            !isSupportedFormula(formula, _names) ||
            !excelReads(formula) ||
            value == const ErrorValue(FormulaError.cycle) ||
            value == const ErrorValue(FormulaError.parse);
        if (lost) {
          _asText++;
          text(content.source);
        } else {
          _formulas = true;
          valued('<f xml:space="preserve">${_escapeMarkup(formulaToExcel(formula))}</f>', value);
        }
      case final CellValue value:
        valued('', value);
    }
  }

  int _formatOf(SheetStyle? style, CellValue? value, {required bool quoted}) => _formats.putIfAbsent((
    bold: style?.bold ?? false,
    alignment: style?.alignment,
    code: _codeOf(style?.format, value),
    quoted: quoted,
  ), () => _formats.length);

  static String? _codeOf(SheetNumberFormat? format, CellValue? value) {
    final isDate = value is DateValue;
    final raw = format?.excelCode;
    final whole = format != null && format.grouping ? '#,##0' : '0';
    String places(int count) => count == 0 ? '' : '.${'0' * count}';
    switch (format?.kind) {
      case SheetFormatKind.number:
        final decimals = format!.decimals;
        if (decimals == null) return format.grouping ? '#,##0.###' : (isDate ? '0.###' : null);
        return '$whole${places(decimals)}';
      case SheetFormatKind.percent:
        return '$whole${places(format!.decimals ?? 2)}%';
      case SheetFormatKind.currency:
        // Each character of the symbol stands for itself.
        final symbol = (format!.currency ?? '').runes.map((rune) => '\\${String.fromCharCode(rune)}').join();
        return '$symbol$whole${places(format.decimals ?? 2)}';
      case SheetFormatKind.date:
        return 'yyyy-mm-dd';
      case SheetFormatKind.datetime:
        return 'yyyy-mm-dd hh:mm:ss';
      case null:
        if (raw != null && raw.isNotEmpty && raw.length <= _excelFormat && (!isDate || isExcelDateFormat(raw))) {
          return raw;
        }
        if (!isDate) return null;
        return value.second == null ? 'yyyy-mm-dd' : 'yyyy-mm-dd hh:mm:ss';
    }
  }

  String styles() {
    final codes = <String, int>{};
    final formats = StringBuffer();
    for (final format in _formats.keys) {
      final code = format.code == null ? 0 : codes[format.code!] ??= 164 + codes.length;
      formats
        ..write('<xf numFmtId="$code" fontId="${format.bold ? 1 : 0}" fillId="0" borderId="0" xfId="0"')
        ..write(code > 0 ? ' applyNumberFormat="1"' : '')
        ..write(format.bold ? ' applyFont="1"' : '')
        ..write(format.quoted ? ' quotePrefix="1"' : '')
        ..write(
          format.alignment == null
              ? '/>'
              : ' applyAlignment="1"><alignment horizontal="${format.alignment!.name}"/></xf>',
        );
    }
    const font = '<sz val="11"/><name val="Calibri"/><family val="2"/>';
    return [
      '$_head<styleSheet xmlns="$_main">',
      if (codes.isNotEmpty) ...[
        '<numFmts count="${codes.length}">',
        for (final MapEntry(key: code, value: id) in codes.entries)
          '<numFmt numFmtId="$id" formatCode="${excelString(code)}"/>',
        '</numFmts>',
      ],
      '<fonts count="2"><font>$font</font><font><b/>$font</font></fonts>',
      '<fills count="2"><fill><patternFill patternType="none"/></fill>',
      '<fill><patternFill patternType="gray125"/></fill></fills>',
      '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>',
      '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>',
      '<cellXfs count="${_formats.length}">$formats</cellXfs>',
      '<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>',
      '</styleSheet>',
    ].join();
  }

  String workbook() => [
    '$_head<workbook xmlns="$_main" xmlns:r="$_officeRelations"><bookViews><workbookView/></bookViews><sheets>',
    for (final (i, sheet) in data.sheets.indexed)
      '<sheet name="${excelString(sheet.name)}" sheetId="${i + 1}" r:id="rId${i + 1}"/>',
    '</sheets><calcPr calcId="191029" fullCalcOnLoad="1"/></workbook>',
  ].join();

  String? notice({(String, String)? renamed}) {
    String counted(int count, String one, String many) => count == 1 ? '1 $one' : '${groupedCount(count)} $many';
    final notices = [
      if (_asText > 0)
        '${counted(_asText, 'formula is', 'formulas are')} text in the file, because Noted doesn\'t calculate '
            '${_asText == 1 ? 'it' : 'them'} or Excel can\'t read ${_asText == 1 ? 'it' : 'them'}.',
      if (_errors > 0) '${counted(_errors, 'error value is', 'error values are')} text in the file.',
      if (_opaque > 0) '${counted(_opaque, 'cell', 'cells')} from a newer version of Noted left blank.',
      if (_cut > 0) '${counted(_cut, 'text', 'texts')} cut to the 32,767 characters Excel holds.',
      if (renamed case (final old, final name)?)
        'The sheet "$old" is named "$name", because Excel keeps that name for itself.',
      if (results == null && _formulas)
        'The formulas have no values yet. Excel calculates them when it opens the file.',
    ];
    return notices.isEmpty ? null : notices.join(' ');
  }
}
