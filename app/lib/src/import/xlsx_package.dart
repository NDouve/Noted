// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_box_sheet/sheet_model.dart' show SheetLoss;

import 'import_limits.dart';
import 'mini_xml.dart';
import 'zip_reader.dart';

/// The largest part read into a tree.
const int _treeBytes = 16 * 1024 * 1024;

/// How a part names another one.
typedef XlsxRelation = ({String id, String type, String target});

/// What a file has and a Sheet box doesn't, and where on its sheet.
typedef XlsxLoss = ({SheetLoss kind, String? name, int? row, int? column});

/// The parts of an `.xlsx`, read within [limits]. Nothing outside the file is
/// ever read: a relation to something external is left out.
final class XlsxPackage {
  XlsxPackage(Uint8List bytes, this.limits) : _zip = ZipReader(bytes, limits);

  final ImportLimits limits;
  final ZipReader _zip;

  Iterable<String> get names => _zip.names;

  /// Gives the part [name] to [handler]; false if there is none.
  bool parse(String name, XmlHandler handler) {
    final bytes = _zip.read(name);
    if (bytes == null) return false;
    parseXml(utf8.decode(bytes, allowMalformed: true), _Chosen(handler), maxDepth: limits.xmlDepth);
    return true;
  }

  /// The part [name] as a tree; null if there is none.
  XmlElement? tree(String name) {
    final bytes = _zip.read(name);
    if (bytes == null) return null;
    if (bytes.length > _treeBytes) throw const ImportException('is too large to import');
    return parseXmlTree(utf8.decode(bytes, allowMalformed: true), maxDepth: limits.xmlDepth);
  }

  /// The parts of this file that [part] names (the file's own for an empty
  /// name).
  List<XlsxRelation> relationsOf(String part) {
    final slash = part.lastIndexOf('/') + 1;
    final folder = part.substring(0, slash);
    final root = tree('${folder}_rels/${part.substring(slash)}.rels');
    return [
      for (final relation in root?.elements ?? const <XmlElement>[])
        if (relation.attributes case {'Id': final id, 'Target': final target} && final all)
          if (all['TargetMode'] != 'External')
            (id: id, type: (all['Type'] ?? '').split('/').last, target: _path(folder, target)),
    ];
  }

  static String _path(String folder, String target) {
    final parts = [
      if (!target.startsWith('/'))
        for (final part in folder.split('/'))
          if (part.isNotEmpty) part,
    ];
    for (final part in target.split('/')) {
      if (part == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else if (part.isNotEmpty && part != '.') {
        parts.add(part);
      }
    }
    return parts.join('/');
  }
}

/// Passes on what a reader that knows the newer way of an `AlternateContent`
/// sees: its first choice, without the elements around it.
final class _Chosen implements XmlHandler {
  _Chosen(this._to);

  final XmlHandler _to;

  /// For each open `AlternateContent`, whether its choice is taken.
  final List<bool> _taken = [];

  /// How many elements are open in one that is left out.
  int _out = 0;

  @override
  void start(String name, Map<String, String> attributes) {
    if (_out > 0) {
      _out++;
    } else if (name == 'AlternateContent') {
      _taken.add(false);
    } else if (_taken.isNotEmpty && name == 'Choice' && !_taken.last) {
      _taken.last = true;
    } else if (_taken.isNotEmpty && (name == 'Choice' || name == 'Fallback')) {
      _out = 1;
    } else {
      _to.start(name, attributes);
    }
  }

  @override
  void end(String name) {
    if (_out > 0) {
      _out--;
    } else if (name == 'AlternateContent') {
      _taken.removeLast();
    } else if (_taken.isEmpty || name != 'Choice') {
      _to.end(name);
    }
  }

  @override
  void text(String text) {
    if (_out == 0) _to.text(text);
  }
}

final RegExp _reference = RegExp(r'^\$?([A-Za-z]{1,3})\$?([0-9]{1,9})(?![A-Za-z0-9])');

/// The place of the first cell [reference] names (`B7`, `B7:C9 D1`), from 0;
/// null if it names none. It may lie outside a sheet.
({int row, int column})? xlsxCell(String? reference) {
  final match = reference == null ? null : _reference.firstMatch(reference);
  if (match == null) return null;
  final row = int.parse(match[2]!);
  if (row == 0) return null;
  final column = match[1]!.toUpperCase().codeUnits.fold(0, (sum, letter) => sum * 26 + letter - 0x40);
  return (row: row - 1, column: column - 1);
}

/// What a drawing has: charts, images and shapes, each at its cell.
final class XlsxDrawing implements XmlHandler {
  final List<XlsxLoss> losses = [];
  final List<String> _path = [];
  int? _row, _column;

  void _lose(SheetLoss kind, [String? name]) => losses.add((kind: kind, name: name, row: _row, column: _column));

  @override
  void start(String name, Map<String, String> attributes) {
    _path.add(name);
    if (_path.length == 2) _row = _column = null;
    switch (name) {
      case 'pic':
        _lose(SheetLoss.images);
      case 'sp' || 'cxnSp':
        _lose(SheetLoss.other, 'Shapes and text boxes');
      case 'contentPart':
        _lose(SheetLoss.other, 'Ink');
      case 'graphicData':
        final what = (attributes['uri'] ?? '').split('/').last;
        switch (what) {
          case 'chart' || 'chartex':
            _lose(SheetLoss.charts);
          case 'diagram':
            _lose(SheetLoss.other, 'Diagrams');
          case 'slicer':
            _lose(SheetLoss.other, 'Slicers');
          default:
            _lose(SheetLoss.other, what.isEmpty ? 'graphicFrame' : what);
        }
    }
  }

  @override
  void end(String name) => _path.removeLast();

  @override
  void text(String text) {
    if (_path.length != 4 || _path[2] != 'from') return;
    final at = int.tryParse(text.trim());
    if (at == null || at < 0 || at > 1 << 20) return;
    if (_path[3] == 'row') _row = at;
    if (_path[3] == 'col') _column = at;
  }
}

/// The cells that have a comment.
final class XlsxComments implements XmlHandler {
  final List<XlsxLoss> losses = [];

  @override
  void start(String name, Map<String, String> attributes) {
    if (name != 'comment' && name != 'threadedComment') return;
    final cell = xlsxCell(attributes['ref']);
    losses.add((kind: SheetLoss.comments, name: null, row: cell?.row, column: cell?.column));
  }

  @override
  void end(String name) {}

  @override
  void text(String text) {}
}

/// Kinds of parts a workbook may have that no sheet named, by the folder or
/// file under the workbook's own. Null: nothing of the user's is in it.
const Map<String, (SheetLoss, String?)?> _parts = {
  'theme': null,
  'printerSettings': null,
  'calcChain.xml': null,
  'metadata.xml': null,
  'persons': null,
  'pivotCache': null,
  'charts': (SheetLoss.charts, null),
  'media': (SheetLoss.images, null),
  'comments': (SheetLoss.comments, null),
  'threadedComments': (SheetLoss.comments, null),
  'pivotTables': (SheetLoss.pivotTables, null),
  'vbaProject.bin': (SheetLoss.macros, null),
  'vbaData.xml': null,
  'vbaProjectSignature.bin': null,
  'macrosheets': (SheetLoss.macros, null),
  'externalLinks': (SheetLoss.other, 'Links to other workbooks'),
  'connections.xml': (SheetLoss.other, 'Data connections'),
  'queryTables': (SheetLoss.other, 'Data connections'),
  'embeddings': (SheetLoss.other, 'Embedded objects'),
  'ctrlProps': (SheetLoss.other, 'Form controls'),
  'activeX': (SheetLoss.other, 'Form controls'),
  'tables': (SheetLoss.other, 'Tables, their cells kept'),
  'slicers': (SheetLoss.other, 'Slicers'),
  'slicerCaches': (SheetLoss.other, 'Slicers'),
  'timelines': (SheetLoss.other, 'Timelines'),
  'timelineCaches': (SheetLoss.other, 'Timelines'),
};

/// What `name` is filed under: `charts` for `xl/charts/chart1.xml`, and
/// `comments` for `xl/comments1.xml`, in the workbook's [folder] (`xl/`).
String xlsxPartKind(String folder, String name) {
  if (!name.startsWith(folder)) return name;
  final rest = name.substring(folder.length);
  if (RegExp(r'^comments\d*\.xml$').hasMatch(rest)) return 'comments';
  final slash = rest.indexOf('/');
  return slash < 0 ? rest : rest.substring(0, slash);
}

/// The parts of [names] that are nowhere else in the report: not [read], and
/// of no kind in [covered]. A part of an unknown kind is listed by its name.
List<XlsxLoss> unreadParts(
  Iterable<String> names, {
  required String folder,
  required Set<String> read,
  required Set<String> covered,
}) {
  final losses = <XlsxLoss>[];
  for (final name in names) {
    if (name.endsWith('/') || read.contains(name) || name == '[Content_Types].xml') continue;
    if (name.startsWith('_rels/') || name.contains('/_rels/')) continue;
    if (const {'docProps/core.xml', 'docProps/app.xml'}.contains(name) || name.startsWith('docProps/thumbnail.')) {
      continue;
    }
    final kind = xlsxPartKind(folder, name);
    if (covered.contains(kind)) continue;
    if (kind == 'charts' && !RegExp(r'/chart(?:Ex)?\d*\.xml$').hasMatch(name)) continue;
    if (!_parts.containsKey(kind)) {
      losses.add((kind: SheetLoss.other, name: name, row: null, column: null));
    } else if (_parts[kind] case (final loss, final label)) {
      losses.add((kind: loss, name: label, row: null, column: null));
    }
  }
  return losses;
}
