// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_core/noted_core.dart';

import 'import_limits.dart';
import 'import_result.dart';
import 'mini_xml.dart';
import 'zip_reader.dart';

/// The most columns of a Word table that are kept.
const int docxMaxColumns = 50;

/// The note blocks of a `.docx`: headings, paragraphs, bulleted and numbered
/// list items (by their own numbering or their style's), bold and italic text,
/// line breaks and tabs, and tables (cell text only, at most [docxMaxColumns]
/// columns). A text box follows the paragraph it is in; footnotes and endnotes
/// are paragraphs at the end that start with their number. An image leaves its
/// description as `[image: …]`. Tracked deletions are dropped, tracked
/// insertions kept. Whatever else is left out is in the notices.
BlocksResult docxToBlocks(Uint8List bytes, ImportLimits limits, String fileName) {
  final zip = ZipReader(bytes, limits);
  final doc = zip.read('word/document.xml');
  if (doc == null) throw const ImportException('is not a Word document');
  final numbering = zip.read('word/numbering.xml');
  final lists = numbering == null ? _Numbering() : _readNumbering(_decode(numbering), limits);
  final body = parseXmlTree(_decode(doc), maxDepth: limits.xmlDepth).child('body');
  if (body == null) throw const ImportException('is not a Word document');
  final left = <_Left>{};

  // A part the text can do without, by its path. One that can't be read
  // doesn't refuse the file.
  XmlElement? part(String path) {
    try {
      final bytes = zip.read(path);
      return bytes == null ? null : parseXmlTree(_decode(bytes), maxDepth: limits.xmlDepth);
    } on ImportException {
      left.add(_Left.other);
      return null;
    }
  }

  final read = _DocxReader(limits, _Lists(part('word/styles.xml'), lists), left)..walk(body);
  read.addNotes((name) => part('word/$name.xml'));
  final aside = RegExp(r'^word/(?:header|footer)\d*\.xml$');
  if (zip.names.where(aside.hasMatch).toList().any((path) => _hasText(part(path)))) left.add(_Left.headers);
  return BlocksResult(read.blocks, [
    if (left.isNotEmpty)
      leftOutNotice(fileName, [
        for (final l in _Left.values)
          if (left.contains(l))
            l != _Left.images
                ? l.phrase
                : read.pictures == 1
                ? 'one picture'
                : '${read.pictures} pictures',
      ]),
    if (read.described > 0)
      switch ((read.described, read.pictures)) {
        (1, 1) => 'The description of the picture was kept.',
        (1, _) => 'The description of one picture was kept.',
        (final n, final all) when n == all => 'The descriptions of the pictures were kept.',
        (final n, _) => 'The descriptions of $n pictures were kept.',
      },
    if (read.cutColumns) '"$fileName": table columns past $docxMaxColumns were left out.',
    if (read.longCells) '"$fileName": long cells were shortened.',
  ]);
}

String _decode(Uint8List b) => utf8.decode(b, allowMalformed: true);

bool _hasText(XmlElement? e) =>
    e != null && ((e.name == 't' && e.text.trim().isNotEmpty) || e.elements.any(_hasText));

/// The elements called [name] under [e], not those inside another of them or
/// inside a text box.
Iterable<XmlElement> _under(XmlElement e, String name) sync* {
  for (final c in e.elements) {
    if (c.name == name) {
      yield c;
    } else if (c.name != 'txbxContent') {
      yield* _under(c, name);
    }
  }
}

/// What a note leaves out of a Word document, in the order it is told.
enum _Left {
  images('pictures'),
  objects('embedded objects'),
  equations('the layout of equations'),
  symbols('characters of a symbol font'),
  addresses('link addresses'),
  comments('comments'),
  headers('headers and footers'),
  other('parts that can’t be read');

  const _Left(this.phrase);

  final String phrase;
}

// ---- Lists --------------------------------------------------------------

class _Numbering {
  /// numId to abstractNumId.
  final Map<String, String> numToAbstract = {};

  /// abstractNumId to the number format of each level.
  final Map<String, Map<int, String>> formats = {};

  /// abstractNumId to the level of each paragraph style that names one.
  final Map<String, Map<String, int>> styleLevels = {};

  /// abstractNumId to the numbering style that has its levels.
  final Map<String, String> links = {};
}

_Numbering _readNumbering(String xml, ImportLimits limits) {
  final root = parseXmlTree(xml, maxDepth: limits.xmlDepth);
  final out = _Numbering();
  for (final e in root.elements) {
    if (e.name == 'abstractNum') {
      final id = e.attributes['abstractNumId'];
      if (id == null) continue;
      final levels = out.formats[id] = {}, styles = out.styleLevels[id] = {};
      for (final l in e.elements) {
        if (l.name != 'lvl') continue;
        final fmt = l.child('numFmt')?.attributes['val'];
        final style = l.child('pStyle')?.attributes['val'];
        final level = int.tryParse(l.attributes['ilvl'] ?? '');
        if (level == null) continue;
        if (fmt != null) levels[level] = fmt;
        if (style != null) styles[style] = level;
      }
      final link = e.child('numStyleLink')?.attributes['val'];
      if (link != null) out.links[id] = link;
    } else if (e.name == 'num') {
      final id = e.attributes['numId'];
      final abs = e.child('abstractNumId')?.attributes['val'];
      if (id != null && abs != null) out.numToAbstract[id] = abs;
    }
  }
  return out;
}

/// Which paragraphs are list items: numbered by themselves or by their style
/// (`word/styles.xml`).
class _Lists {
  _Lists(XmlElement? styles, this._numbering) {
    for (final s in styles?.elements ?? const <XmlElement>[]) {
      final id = s.attributes['styleId'];
      if (s.name != 'style' || id == null) continue;
      final num = s.child('pPr')?.child('numPr');
      _styles[id] = (
        basedOn: s.child('basedOn')?.attributes['val'],
        numId: num?.child('numId')?.attributes['val'],
        level: int.tryParse(num?.child('ilvl')?.attributes['val'] ?? ''),
      );
    }
  }

  final _Numbering _numbering;
  final Map<String, ({String? basedOn, String? numId, int? level})> _styles = {};

  /// Whether the paragraph with the properties [props] is a numbered item, or
  /// a bulleted one; null if it isn't in a list.
  bool? numbered(XmlElement? props) {
    final own = props?.child('numPr');
    var numId = own?.child('numId')?.attributes['val'];
    var level = int.tryParse(own?.child('ilvl')?.attributes['val'] ?? '');
    if (numId == null) {
      final seen = <String>{};
      String? style = props?.child('pStyle')?.attributes['val'];
      while (style != null && seen.add(style)) {
        final s = _styles[style];
        numId = s?.numId;
        if (numId != null) {
          level ??= _numbering.styleLevels[_numbering.numToAbstract[numId]]?[style] ?? s?.level;
          break;
        }
        style = s?.basedOn;
      }
    }
    // Number 0 takes a paragraph out of the list of its style.
    if (numId == null || numId == '0') return null;
    final format = _formatOf(numId, level ?? 0);
    return format != null && format != 'bullet' && format != 'none';
  }

  String? _formatOf(String numId, int level) {
    var abstract = _numbering.numToAbstract[numId];
    final link = _styles[_numbering.links[abstract]]?.numId;
    if (link != null) abstract = _numbering.numToAbstract[link];
    final levels = _numbering.formats[abstract];
    return levels?[level] ?? levels?[0];
  }
}

// ---- Blocks -------------------------------------------------------------

bool _on(XmlElement? e) {
  if (e == null) return false;
  final v = e.attributes['val'];
  return v == null || !(v == '0' || v == 'false' || v == 'off');
}

/// The footnotes and endnotes a document refers to, by part and id, in the
/// order they are first named.
final class DocxNotes {
  /// [order] may be given to count what is read of it (tests).
  DocxNotes({List<(String, String)>? order}) : _order = order ?? [];

  final Map<(String, String), int> _numbers = {};
  final List<(String, String)> _order;

  /// The number of [note], from 1; a new one for a note not named before.
  int numberOf((String, String) note) => _numbers[note] ??= (_order..add(note)).length;

  /// The note with the number [number]; null past the last.
  (String, String)? at(int number) => number <= _order.length ? _order[number - 1] : null;
}

/// Reads a document's paragraphs and tables into [blocks]; what it leaves out
/// goes in [left].
class _DocxReader {
  _DocxReader(this._limits, this._lists, this.left);

  final ImportLimits _limits;
  final _Lists _lists;
  final Set<_Left> left;

  /// How many pictures were left out, and how many of them left a description.
  int pictures = 0, described = 0;

  final List<Map<String, Object?>> blocks = [];
  bool cutColumns = false;
  bool longCells = false;

  final DocxNotes _notes = DocxNotes();

  /// The number the next block starts with.
  String? _number;

  /// The text boxes of the block being read.
  List<XmlElement> _boxes = [];

  void walk(XmlElement parent) {
    for (final e in parent.elements) {
      switch (e.name) {
        case 'p':
          final b = _paragraph(e);
          if (b != null) blocks.add(b);
          _addBoxes();
        case 'tbl':
          _addNumber();
          _table(e);
          _addBoxes();
        case 'sdt' || 'sdtContent' || 'customXml' || 'ins' || 'moveTo':
          walk(e);
        case 'AlternateContent':
          // The other choices say the same.
          final choice = e.elements.firstOrNull;
          if (choice != null) walk(choice);
        case 'altChunk':
          left.add(_Left.objects);
        case 'del' || 'moveFrom':
          break;
        default:
          if (_hasText(e)) left.add(_Left.other);
      }
    }
  }

  void _addBoxes() {
    final boxes = _boxes;
    _boxes = [];
    boxes.forEach(walk);
  }

  void _addNumber() {
    final number = _number;
    if (number == null) return;
    _number = null;
    blocks.add(noteParagraph([NoteRun(number)]));
  }

  /// Adds the notes the text refers to, in its order. [part] reads the part of
  /// a kind.
  void addNotes(XmlElement? Function(String name) part) {
    final parts = <String, Map<String?, XmlElement>>{};
    // One note may refer to another, which is then added too.
    for (var n = 1; ; n++) {
      final named = _notes.at(n);
      if (named == null) break;
      final (kind, id) = named;
      final byId = parts[kind] ??= {
        for (final e in part(kind)?.elements ?? const <XmlElement>[]) e.attributes['id']: e,
      };
      final note = byId[id];
      if (note == null) {
        left.add(_Left.other);
        continue;
      }
      _number = '[$n] ';
      walk(note);
      _addNumber();
    }
  }

  Map<String, Object?>? _paragraph(XmlElement p) {
    final number = _number;
    _number = null;
    final runs = <NoteRun>[if (number != null) NoteRun(number)];
    _inline(p, runs, false, false);
    if (runs.every((r) => r.text.trim().isEmpty)) return null;
    final props = p.child('pPr');
    final style = (props?.child('pStyle')?.attributes['val'] ?? '').toLowerCase().replaceAll(' ', '');
    if (style == 'title') return noteHeading(1, runs);
    final heading = RegExp(r'^heading([1-9])$').firstMatch(style);
    if (heading != null) return noteHeading(int.parse(heading.group(1)!), runs);
    return switch (_lists.numbered(props)) {
      true => noteNumberedItem(runs),
      false => noteBulletedItem(runs),
      null => noteParagraph(runs),
    };
  }

  /// The text runs under [e]. A tracked deletion is skipped, an insertion kept.
  void _inline(XmlElement e, List<NoteRun> out, bool bold, bool italic) {
    for (final c in e.elements) {
      switch (c.name) {
        case 'r':
          final props = c.child('rPr');
          _run(c, out, bold || _on(props?.child('b')), italic || _on(props?.child('i')));
        case 'hyperlink':
          if (c.attributes.containsKey('id')) left.add(_Left.addresses);
          _inline(c, out, bold, italic);
        case 'ins' || 'smartTag' || 'fldSimple' || 'moveTo' || 'sdt' || 'sdtContent' || 'customXml' || 'dir' || 'bdo':
          _inline(c, out, bold, italic);
        case 'oMath' || 'oMathPara':
          left.add(_Left.equations);
          for (final t in _under(c, 't')) {
            out.add(NoteRun(t.text, bold: bold, italic: italic));
          }
        case 'del' || 'moveFrom':
          break;
        default:
          if (_hasText(c)) left.add(_Left.other);
      }
    }
  }

  void _run(XmlElement run, List<NoteRun> out, bool bold, bool italic) {
    void add(String text) => out.add(NoteRun(text, bold: bold, italic: italic));
    for (final x in run.elements) {
      switch (x.name) {
        case 't':
          add(x.text);
        case 'tab' || 'ptab':
          add('\t');
        case 'br':
          if (x.attributes['type'] != 'page') add('\n');
        case 'cr':
          add('\n');
        case 'noBreakHyphen':
          add('-');
        case 'drawing' || 'pict':
          _drawing(x, add);
        case 'AlternateContent':
          final choice = x.elements.firstOrNull;
          if (choice != null) _run(choice, out, bold, italic);
        case 'object':
          left.add(_Left.objects);
        case 'sym':
          left.add(_Left.symbols);
        case 'footnoteReference' || 'endnoteReference':
          final id = x.attributes['id'];
          if (id == null) break;
          final kind = x.name == 'footnoteReference' ? 'footnotes' : 'endnotes';
          add('[${_notes.numberOf((kind, id))}]');
        case 'commentReference':
          left.add(_Left.comments);
        case 'instrText':
          if (x.text.contains('HYPERLINK')) left.add(_Left.addresses);
        default:
          if (_hasText(x)) left.add(_Left.other);
      }
    }
  }

  /// An image, or a shape: one with text is only that text.
  void _drawing(XmlElement e, void Function(String) add) {
    final boxes = _under(e, 'txbxContent').toList();
    _boxes.addAll(boxes);
    if (boxes.isNotEmpty && _under(e, 'blip').isEmpty && _under(e, 'imagedata').isEmpty) return;
    left.add(_Left.images);
    pictures++;
    String? said;
    for (final (name, attribute) in const [('docPr', 'descr'), ('docPr', 'title'), ('shape', 'alt')]) {
      for (final p in _under(e, name)) {
        final text = p.attributes[attribute]?.trim() ?? '';
        if (text.isNotEmpty) said ??= text;
      }
    }
    if (said != null) described++;
    add(said == null ? '[image]' : '[image: $said]');
  }

  // ---- Tables -----------------------------------------------------------

  void _table(XmlElement tbl) {
    final rows = _tableRows(tbl);
    if (rows.isEmpty) return;
    var cols = 0;
    for (final r in rows) {
      if (r.length > cols) cols = r.length;
    }
    if (cols > docxMaxColumns) {
      cutColumns = true;
      for (var i = 0; i < rows.length; i++) {
        if (rows[i].length > docxMaxColumns) rows[i] = rows[i].sublist(0, docxMaxColumns);
      }
    }
    longCells = longCells || rows.any((r) => r.any((c) => utf8.encode(c).length > noteCellMaxBytes));
    blocks.addAll(noteTables(rows, maxCells: _limits.noteCells, maxBytes: _limits.noteBytes));
  }

  /// The elements called [name] in [parent] or in what may wrap them.
  Iterable<XmlElement> _parts(XmlElement parent, String name) sync* {
    for (final e in parent.elements) {
      if (e.name == name) {
        yield e;
      } else if (const {'sdt', 'sdtContent', 'customXml'}.contains(e.name)) {
        yield* _parts(e, name);
      } else if (_hasText(e)) {
        left.add(_Left.other);
      }
    }
  }

  List<List<String>> _tableRows(XmlElement tbl) => [
    for (final tr in _parts(tbl, 'tr')) [for (final tc in _parts(tr, 'tc')) _cellText(tc)],
  ];

  String _cellText(XmlElement tc) {
    final lines = <String>[];
    void walk(XmlElement e) {
      for (final c in e.elements) {
        if (c.name == 'p') {
          final runs = <NoteRun>[];
          _inline(c, runs, false, false);
          lines.add(runs.map((r) => r.text).join());
        } else if (const {'tbl', 'tr', 'tc', 'sdt', 'sdtContent', 'customXml'}.contains(c.name)) {
          walk(c);
        } else if (_hasText(c)) {
          left.add(_Left.other);
        }
      }
    }

    walk(tc);
    while (lines.isNotEmpty && lines.last.trim().isEmpty) {
      lines.removeLast();
    }
    return lines.join('\n');
  }
}
