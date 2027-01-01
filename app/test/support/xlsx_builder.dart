// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'zip_builder.dart';

const String _ns =
    'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
    'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
    'xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" '
    'xmlns:xdr="http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing" '
    'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"';

/// The attributes that name the parts' namespaces.
const String xlsxNamespaces = _ns;

/// The XML of a relations part: `(id, type, target)`, the type's last word.
String relationsXml(List<(String, String, String)> relations, {bool external = false}) => [
  '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">',
  for (final (id, type, target) in relations)
    '<Relationship Id="$id" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/$type" '
        'Target="$target"${external ? ' TargetMode="External"' : ''}/>',
  '</Relationships>',
].join();

/// A sheet for [buildWorkbook]: what stands in its `sheetData`, [before] and
/// [after] it, and the attributes of its entry in the workbook.
typedef SheetXml = ({String name, String data, String before, String after, String entry});

SheetXml sheetXml(String data, {String name = 'Main', String before = '', String after = '', String entry = ''}) =>
    (name: name, data: data, before: before, after: after, entry: entry);

/// An `.xlsx` of [sheets]. [styles] is what `styleSheet` holds, [workbook] what
/// follows its `sheets`, and [parts] are added or replaced by name.
Uint8List buildWorkbook(
  List<SheetXml> sheets, {
  List<String> strings = const [],
  String styles = '',
  String workbook = '',
  bool date1904 = false,
  Map<String, Object> parts = const {},
}) => buildZip({
  '_rels/.rels': relationsXml([('rId1', 'officeDocument', 'xl/workbook.xml')]),
  'xl/workbook.xml': [
    '<workbook $_ns>${date1904 ? '<workbookPr date1904="1"/>' : ''}<sheets>',
    for (final (i, sheet) in sheets.indexed)
      '<sheet name="${sheet.name}" sheetId="${i + 1}" r:id="rId${i + 1}" ${sheet.entry}/>',
    '</sheets>$workbook</workbook>',
  ].join(),
  'xl/_rels/workbook.xml.rels': relationsXml([
    for (var i = 1; i <= sheets.length; i++) ('rId$i', 'worksheet', 'worksheets/sheet$i.xml'),
    ('rIdS', 'styles', 'styles.xml'),
    ('rIdT', 'sharedStrings', '/xl/sharedStrings.xml'),
  ]),
  'xl/styles.xml': '<styleSheet $_ns>$styles</styleSheet>',
  'xl/sharedStrings.xml': '<sst $_ns>${strings.map((s) => '<si>$s</si>').join()}</sst>',
  for (final (i, sheet) in sheets.indexed)
    'xl/worksheets/sheet${i + 1}.xml':
        '<worksheet $_ns>${sheet.before}<sheetData>${sheet.data}</sheetData>${sheet.after}</worksheet>',
  ...parts,
});

/// A `styleSheet`'s content with one cell format for each of [codes], after a
/// plain one: the format 1 has the first code.
String stylesOf(List<String> codes) => [
  '<numFmts>',
  for (final (i, code) in codes.indexed)
    '<numFmt numFmtId="${200 + i}" formatCode="${code.replaceAll('&', '&amp;').replaceAll('"', '&quot;')}"/>',
  '</numFmts><fonts><font><sz val="11"/></font></fonts><fills><fill/></fills><borders><border/></borders>',
  '<cellXfs><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>',
  for (var i = 0; i < codes.length; i++) '<xf numFmtId="${200 + i}" fontId="0" fillId="0" borderId="0"/>',
  '</cellXfs>',
].join();
