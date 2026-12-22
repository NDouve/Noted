// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_box_sheet/src/model/zip_writer.dart' show crc32;

/// The parts of a zip whose entries are stored, checked against its directory.
/// Only for the tests of the writer.
Map<String, Uint8List> readStoredZip(Uint8List zip) {
  final data = ByteData.sublistView(zip);
  int u16(int at) => data.getUint16(at, Endian.little);
  int u32(int at) => data.getUint32(at, Endian.little);
  Never bad(String what) => throw FormatException(what);
  final end = zip.length - 22;
  if (u32(end) != 0x06054b50) bad('No end record.');
  final parts = <String, Uint8List>{};
  var at = u32(end + 16);
  if (at + u32(end + 12) != end) bad('The directory has another size.');
  for (var i = 0; i < u16(end + 10); i++) {
    if (u32(at) != 0x02014b50) bad('No directory entry.');
    final size = u32(at + 24), nameLength = u16(at + 28), local = u32(at + 42);
    final name = ascii.decode(zip.sublist(at + 46, at + 46 + nameLength));
    if (u32(local) != 0x04034b50 || u16(local + 26) != nameLength) bad('No local entry.');
    // Version to CRC and sizes are the same in both.
    for (var field = 0; field < 22; field++) {
      if (zip[at + 6 + field] != zip[local + 4 + field]) bad('The two entries of $name differ.');
    }
    if (u16(at + 10) != 0 || u32(at + 20) != size) bad('$name is not stored.');
    final start = local + 30 + nameLength;
    final bytes = Uint8List.sublistView(zip, start, start + size);
    if (crc32(bytes) != u32(at + 16)) bad('$name has another CRC.');
    parts[name] = bytes;
    at += 46 + nameLength;
  }
  return parts;
}

/// An element, its attributes and its text and elements.
final class Xml {
  Xml(this.name, this.attributes);

  final String name;
  final Map<String, String> attributes;
  final List<Xml> children = [];
  String text = '';

  Xml? child(String name) => children.where((child) => child.name == name).firstOrNull;

  Iterable<Xml> all(String name) => children.where((child) => child.name == name);
}

final RegExp _token = RegExp(r'<\?[^>]*\?>|<(/?)([\w:]+)((?:\s+[\w:]+="[^"<]*")*)\s*(/?)>|([^<]+)');
final RegExp _attribute = RegExp(r'([\w:]+)="([^"]*)"');

/// Reads the XML the writer makes; anything else throws.
Xml readXml(Uint8List bytes) {
  final source = utf8.decode(bytes);
  final root = Xml('', {});
  final open = [root];
  var at = 0;
  while (at < source.length) {
    final match = _token.matchAsPrefix(source, at) ?? (throw FormatException('Not XML', source, at));
    at = match.end;
    if (match[5] case final text?) {
      if (RegExp('[\u0000-\u0008\u000b-\u001f\ufffe\uffff]').hasMatch(text))
      if (RegExp('[\u0000-\u0008\u000b-\u001f\ufffe\uffff]').hasMatch(text)) {
      open.last.text += _unescaped(text);
      }
    } else if (match[2] case final name?) {
      if (match[1] == '/') {
        if (open.removeLast().name != name) throw FormatException('$name closes another element.');
        continue;
      }
      final element = Xml(name, {
        for (final attribute in _attribute.allMatches(match[3]!)) attribute[1]!: _unescaped(attribute[2]!),
      });
      open.last.children.add(element);
      if (match[4]!.isEmpty) open.add(element);
    }
  }
  if (open.length != 1) throw const FormatException('An element stays open.');
  return root.children.single;
}

String _unescaped(String text) => text.replaceAllMapped(RegExp('&([^;]*);|&'), (match) {
  final name = match[1] ?? (throw const FormatException('A bare &.'));
  if (name.startsWith('#')) return String.fromCharCode(int.parse(name.substring(1)));
  return const {'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"'}[name]!;
});

/// Text as Excel reads it: `_xHHHH_` is that character.
String excelText(String text) => text.replaceAllMapped(
  RegExp('_x([0-9A-Fa-f]{4})_'),
  (match) => String.fromCharCode(int.parse(match[1]!, radix: 16)),
);

/// A cell of the file: its type, value, formula and format.
typedef FileCell = ({
  String type,
  String? value,
  String? formula,
  String code,
  bool bold,
  String? alignment,
  bool quoted,
});

final class FileSheet {
  FileSheet(this.name, this.xml, this.cells);

  final String name;
  final Xml xml;
  final Map<String, FileCell> cells;
}

/// The sheets of an `.xlsx` the writer made.
List<FileSheet> readXlsx(Uint8List bytes) {
  final parts = readStoredZip(bytes);
  final documents = parts.map((name, bytes) => MapEntry(name, readXml(bytes)));
  // Every part has a content type, and every relation its part.
  final types = documents['[Content_Types].xml']!.all('Override').map((type) => type.attributes['PartName']);
  for (final name in parts.keys.where((name) => name.startsWith('xl/') && !name.contains('_rels'))) {
    if (!types.contains('/$name')) throw FormatException('$name has no type.');
  }
  final targets = {
    for (final relation in documents['xl/_rels/workbook.xml.rels']!.children)
      relation.attributes['Id']: 'xl/${relation.attributes['Target']}',
  };
  final styles = documents['xl/styles.xml']!;
  final codes = {
    for (final format in styles.child('numFmts')?.children ?? const <Xml>[])
      format.attributes['numFmtId']!: excelText(format.attributes['formatCode']!),
  };
  final fonts = styles.child('fonts')!.children;
  final formats = styles.child('cellXfs')!.children;
  return [
    for (final sheet in documents['xl/workbook.xml']!.child('sheets')!.children)
      () {
        final xml = documents[targets[sheet.attributes['r:id']]]!;
        final cells = <String, FileCell>{};
        for (final row in xml.child('sheetData')!.children) {
          for (final cell in row.children) {
            final place = cell.attributes['r']!;
            if (!place.endsWith(row.attributes['r']!)) throw FormatException('$place is in another row.');
            final format = formats[int.parse(cell.attributes['s'] ?? '0')];
            final type = cell.attributes['t'] ?? 'n';
            final value = type == 'inlineStr' ? cell.child('is')!.child('t')!.text : cell.child('v')?.text;
            cells[place] = (
              type: type,
              value: value == null || type == 'n' ? value : excelText(value),
              formula: cell.child('f')?.text,
              code: codes[format.attributes['numFmtId']] ?? '',
              bold: fonts[int.parse(format.attributes['fontId']!)].child('b') != null,
              alignment: format.child('alignment')?.attributes['horizontal'],
              quoted: format.attributes['quotePrefix'] == '1',
            );
          }
        }
        return FileSheet(excelText(sheet.attributes['name']!), xml, cells);
      }(),
  ];
}
