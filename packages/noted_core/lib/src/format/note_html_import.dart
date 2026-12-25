// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'note_blocks_build.dart';
import 'note_markdown_import.dart' show isImportLink;

// HTML from another program's clipboard, as note blocks.
//
// The HTML is input from outside. It is read once from start to end by the
// scanner below, so the time is in step with its size, and it builds no tree:
// what is open is a stack of at most [_maxOpen] elements. Nothing in it is
// fetched or run: a script, a style sheet and a comment are skipped, a picture
// is its alternative text, and a link keeps its address by the import's rule
// ([isImportLink]).

/// The most characters read; the rest is left out.
const int maxPasteHtmlChars = 5 * 1000 * 1000;

/// The most blocks made; null is returned for more.
const int _maxBlocks = 20000;

/// The most open elements kept; deeper ones only pass their text on.
const int _maxOpen = 100;

/// The deepest list level.
const int _maxListDepth = 8;

/// The most columns of a table; a wider one becomes lines with tabs.
const int _maxColumns = 100;

/// The most cells of all tables; past it they become lines with tabs.
const int _maxCells = 10000;

/// Turns [html] (a page, a fragment, or the "HTML Format" of the Windows
/// clipboard with its header) into the top-level blocks of a note document, as
/// `markdownToNoteBlocks` does: headings, paragraphs with bold, italic,
/// underline, strikethrough, code and links, bulleted, numbered and check
/// lists, quotes, dividers and tables. Anything else becomes its text. Empty
/// if there is none; null if it would be more blocks than a note should get.
List<Map<String, Object?>>? htmlToNoteBlocks(String html) {
  var text = html;
  if (text.length > maxPasteHtmlChars) text = text.substring(0, maxPasteHtmlChars);
  final end = text.indexOf('\u0000');
  if (end >= 0) text = text.substring(0, end);
  if (text.startsWith('Version:')) {
    final start = text.indexOf('<');
    text = start < 0 ? '' : text.substring(start);
  }
  final builder = _Builder(waitForFragment: text.contains('<!--StartFragment-->'));
  _scan(text, builder);
  return builder.finish();
}

/// How much text [blocks] hold: the characters that are not white space.
int noteBlocksTextLength(List<Object?> blocks) {
  var n = 0;
  final todo = [...blocks];
  while (todo.isNotEmpty) {
    final block = todo.removeLast();
    if (block is! Map) continue;
    final data = block['data'];
    final delta = data is Map ? data['delta'] : null;
    if (delta is List) {
      for (final op in delta) {
        final s = op is Map ? op['insert'] : null;
        if (s is String) n += _solid(s);
      }
    }
    final kids = block['children'];
    if (kids is List) todo.addAll(kids);
  }
  return n;
}

/// How much text a program's plain copy holds, for a comparison with
/// [noteBlocksTextLength]: without the bullets, numbers and rules that a
/// program writes out and the blocks have as their type.
int plainCopyTextLength(String text) {
  var n = 0;
  for (final line in text.split(_lineBreak)) {
    if (_rule.hasMatch(line)) continue;
    final marker = _listMarker.matchAsPrefix(line);
    n += _solid(marker == null ? line : line.substring(marker.end));
  }
  return n;
}

final RegExp _lineBreak = RegExp(r'\r\n|\r|\n');
final RegExp _rule = RegExp(r'^\s*[-_*]{3,}\s*$');
final RegExp _listMarker = RegExp(
  r'\s*(?:[·•◦▪‣⁃●○■□§*+-]|\(?(?:\d{1,4}|[a-zA-Z]|[ivxlcIVXLC]{1,6})[.)]|o(?=\t)|\[[ xX]\])[ \t\u00A0]+',
);

int _solid(String s) {
  var n = 0;
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (!_isSpace(c) && c != 0xA0 && c != 0x200B) n++;
  }
  return n;
}

bool _isSpace(int c) => c == 0x20 || (c >= 0x09 && c <= 0x0D);

// ---- Tab-separated text ---------------------------------------------------

/// The rows of [text] if it is a grid of cells as a spreadsheet copies them:
/// at least two rows of the same number of cells, at least two, with a tab
/// between them. A cell with a line break or a quote is in quotes. Null for
/// any other text, also for lines that only begin with a tab (code).
List<List<String>>? tabSeparatedGrid(String text) {
  if (!text.contains('\t')) return null;
  final rows = <List<String>>[[]];
  var noClosing = false;
  var i = 0;
  while (true) {
    String cell;
    int? quoted;
    if (!noClosing && i < text.length && text[i] == '"') {
      quoted = _closingQuote(text, i + 1);
      noClosing = quoted == null;
    }
    if (quoted != null) {
      cell = text.substring(i + 1, quoted).replaceAll('""', '"').replaceAll(_lineBreak, '\n');
      i = quoted + 1;
    } else {
      final start = i;
      while (i < text.length && text[i] != '\t' && text[i] != '\n' && text[i] != '\r') {
        i++;
      }
      cell = text.substring(start, i);
    }
    rows.last.add(cell);
    if (i >= text.length) break;
    if (text[i] == '\t') {
      i++;
      continue;
    }
    i += text.startsWith('\r\n', i) ? 2 : 1;
    if (i >= text.length) break; // the last line's end
    if (rows.last.length != rows.first.length || rows.first.length < 2) return null;
    rows.add([]);
  }
  final columns = rows.first.length;
  if (rows.length < 2 || columns < 2 || rows.last.length != columns) return null;
  if (columns > _maxColumns || rows.length * columns > noteTableMaxCells) return null;
  if (rows.every((r) => r.first.trim().isEmpty)) return null;
  return rows;
}

/// The quote that ends the cell whose text starts at [i]: not doubled, and
/// followed by a tab, a line end or the end.
int? _closingQuote(String text, int i) {
  while (i < text.length) {
    if (text[i] == '"') {
      if (i + 1 < text.length && text[i + 1] == '"') {
        i += 2;
        continue;
      }
      final next = i + 1 < text.length ? text[i + 1] : '\n';
      if (next == '\t' || next == '\n' || next == '\r') return i;
    }
    i++;
  }
  return null;
}

// ---- Scanner --------------------------------------------------------------

// A comment, a quote or a script without its end takes the rest, so no search
// runs to the end twice.
void _scan(String s, _Builder out) {
  final n = s.length;
  var i = 0;
  while (i < n) {
    if (s.codeUnitAt(i) != 0x3C) {
      final next = s.indexOf('<', i);
      final end = next < 0 ? n : next;
      out.text(_decode(s.substring(i, end)));
      i = end;
      continue;
    }
    if (s.startsWith('<!--', i)) {
      final end = s.indexOf('-->', i + 4);
      out.comment(end < 0 ? '' : s.substring(i + 4, end < i + 40 ? end : i + 40));
      i = end < 0 ? n : end + 3;
      continue;
    }
    final c = i + 1 < n ? s.codeUnitAt(i + 1) : 0;
    if (c == 0x21 || c == 0x3F) {
      // <!DOCTYPE>, <![if …]>, <?xml …>
      final end = s.indexOf('>', i);
      i = end < 0 ? n : end + 1;
      continue;
    }
    final closing = c == 0x2F;
    var at = closing ? i + 2 : i + 1;
    if (at >= n || !_isLetter(s.codeUnitAt(at))) {
      out.text('<');
      i++;
      continue;
    }
    final nameStart = at;
    while (at < n && !_endsName(s.codeUnitAt(at))) {
      at++;
    }
    final name = at - nameStart > 40 ? '' : s.substring(nameStart, at).toLowerCase();
    final attributes = <String, String>{};
    at = _attributes(s, at, attributes);
    i = at;
    if (closing) {
      out.endTag(name);
      continue;
    }
    if (_skipped.contains(name)) {
      // Its content is no text. `</name` ends it, in any case.
      i = _endOfSkipped(s, i, name);
      continue;
    }
    out.startTag(name, attributes);
  }
}

const Set<String> _skipped = {'script', 'style', 'title', 'noscript', 'template', 'svg', 'iframe', 'object', 'xml'};

int _endOfSkipped(String s, int from, String name) {
  var i = from;
  while (true) {
    i = s.indexOf('</', i);
    if (i < 0) break;
    final end = i + 2 + name.length;
    if (end <= s.length && s.substring(i + 2, end).toLowerCase() == name) {
      final close = s.indexOf('>', end);
      return close < 0 ? s.length : close + 1;
    }
    i += 2;
  }
  // Never closed: it takes the rest, as in a browser.
  return s.length;
}

bool _isLetter(int c) => (c >= 0x61 && c <= 0x7A) || (c >= 0x41 && c <= 0x5A);
bool _endsName(int c) => _isSpace(c) || c == 0x2F || c == 0x3E;

/// The attributes this needs; the others are passed over.
const Set<String> _wanted = {
  'href', 'style', 'class', 'alt', 'type', 'checked', 'role', 'aria-checked', 'colspan', 'rowspan', 'src', //
};

/// Reads the attributes from [i] into [out]; returns where the tag ends.
int _attributes(String s, int i, Map<String, String> out) {
  final n = s.length;
  while (i < n) {
    var c = s.codeUnitAt(i);
    if (c == 0x3E) return i + 1;
    if (_isSpace(c) || c == 0x2F) {
      i++;
      continue;
    }
    final start = i;
    while (i < n && (c = s.codeUnitAt(i)) != 0x3D && !_endsName(c)) {
      i++;
    }
    if (i == start) i++; // a stray "="
    final name = i - start > 40 ? '' : s.substring(start, i).toLowerCase();
    while (i < n && _isSpace(s.codeUnitAt(i))) {
      i++;
    }
    var value = '';
    if (i < n && s.codeUnitAt(i) == 0x3D) {
      i++;
      while (i < n && _isSpace(s.codeUnitAt(i))) {
        i++;
      }
      if (i < n && (s[i] == '"' || s[i] == "'")) {
        final end = s.indexOf(s[i], i + 1);
        if (end < 0) return n;
        value = s.substring(i + 1, end);
        i = end + 1;
      } else {
        final from = i;
        while (i < n && s.codeUnitAt(i) != 0x3E && !_isSpace(s.codeUnitAt(i))) {
          i++;
        }
        value = s.substring(from, i);
      }
    }
    if (_wanted.contains(name)) out.putIfAbsent(name, () => _decode(value));
  }
  return n;
}

final RegExp _entity = RegExp(r'&(?:#(\d{1,7})|#[xX]([0-9a-fA-F]{1,6})|([a-zA-Z][a-zA-Z0-9]{1,30}));?');

String _decode(String s) {
  if (!s.contains('&')) return s;
  return s.replaceAllMapped(_entity, (m) {
    final named = m.group(3);
    if (named != null) return _named[named] ?? m.group(0)!;
    final code = m.group(1) != null ? int.parse(m.group(1)!) : int.parse(m.group(2)!, radix: 16);
    if (code == 0 || code > 0x10FFFF || (code >= 0xD800 && code < 0xE000)) return '\uFFFD';
    // Word's quotes and dashes, written as Windows-1252.
    if (code >= 0x80 && code < 0xA0) return _windows1252[code - 0x80];
    return String.fromCharCode(code);
  });
}

const String _windows1252 =
    '\u20AC\u0081\u201A\u0192\u201E\u2026\u2020\u2021\u02C6\u2030\u0160\u2039\u0152\u008D\u017D\u008F'
    '\u0090\u2018\u2019\u201C\u201D\u2022\u2013\u2014\u02DC\u2122\u0161\u203A\u0153\u009D\u017E\u0178';

final Map<String, String> _named = () {
  const latin1 =
      'nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 '
      'acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc Atilde Auml '
      'Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde '
      'Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig agrave aacute acirc atilde auml aring aelig '
      'ccedil egrave eacute ecirc euml igrave iacute icirc iuml eth ntilde ograve oacute ocirc otilde ouml divide '
      'oslash ugrave uacute ucirc uuml yacute thorn yuml';
  final names = latin1.split(' ');
  return {
    for (var i = 0; i < names.length; i++) names[i]: String.fromCharCode(0xA0 + i),
    'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'", //
    'ndash': '–', 'mdash': '—', 'lsquo': '‘', 'rsquo': '’', 'sbquo': '‚', 'ldquo': '“', 'rdquo': '”',
    'bdquo': '„', 'bull': '•', 'hellip': '…', 'euro': '€', 'trade': '™', 'larr': '←', 'uarr': '↑',
    'rarr': '→', 'darr': '↓', 'harr': '↔', 'minus': '−', 'le': '≤', 'ge': '≥', 'ne': '≠', 'asymp': '≈',
    'ensp': '\u2002', 'emsp': '\u2003', 'thinsp': '\u2009', 'zwnj': '\u200C', 'zwj': '\u200D',
    'lsaquo': '‹', 'rsaquo': '›', 'oelig': 'œ', 'OElig': 'Œ', 'check': '✓', 'infin': '∞',
  };
}();

// ---- Builder --------------------------------------------------------------

/// The marks of a stretch of text.
class _Style {
  const _Style({
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.strike = false,
    this.code = false,
    this.href,
    this.pre = false,
    this.marker = false,
  });

  final bool bold, italic, underline, strike, code;
  final String? href;

  /// White space stays as it is.
  final bool pre;

  /// This is the bullet or number Word writes out before an item.
  final bool marker;

  _Style with_({
    bool? bold,
    bool? italic,
    bool? underline,
    bool? strike,
    bool? code,
    String? href,
    bool? pre,
    bool? marker,
  }) => _Style(
    bold: bold ?? this.bold,
    italic: italic ?? this.italic,
    underline: underline ?? this.underline,
    strike: strike ?? this.strike,
    code: code ?? this.code,
    href: href ?? this.href,
    pre: pre ?? this.pre,
    marker: marker ?? this.marker,
  );

  bool sameMarks(_Style o) =>
      bold == o.bold &&
      italic == o.italic &&
      underline == o.underline &&
      strike == o.strike &&
      code == o.code &&
      href == o.href;

  Map<String, Object?> attributes({required bool heading}) => {
    if (bold && !heading) 'bold': true,
    if (italic) 'italic': true,
    if (underline && href == null) 'underline': true,
    if (strike) 'strikethrough': true,
    if (code) 'code': true,
    'href': ?href,
  };
}

/// An open element.
class _Open {
  _Open(this.tag, this.style);
  final String tag;
  final _Style style;
}

/// The text of one block, as it comes.
class _Text {
  final List<(StringBuffer, _Style)> runs = [];

  // A space (or a line break) seen and not yet written: none is at the start or
  // the end of a block, and one is enough between two words.
  bool _space = false;
  int _breaks = 0;
  _Style _spaceStyle = const _Style();

  bool get isEmpty => runs.isEmpty;

  void _write(String s, _Style style) {
    if (runs.isNotEmpty && runs.last.$2.sameMarks(style)) {
      runs.last.$1.write(s);
    } else {
      runs.add((StringBuffer(s), style));
    }
  }

  void _pending() {
    if (runs.isNotEmpty) {
      if (_breaks > 0) {
        _write('\n' * _breaks, runs.last.$2);
      } else if (_space) {
        _write(' ', _spaceStyle);
      }
    }
    _breaks = 0;
    _space = false;
  }

  void add(String s, _Style style) {
    if (style.pre) {
      if (s.isEmpty) return;
      _pending();
      _write(s.replaceAll(_lineBreak, '\n').replaceAll('\u00A0', ' '), style);
      return;
    }
    var i = 0;
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (_isSpace(c)) {
        if (!_space) _spaceStyle = style;
        _space = true;
        i++;
        continue;
      }
      final start = i;
      while (i < s.length && !_isSpace(s.codeUnitAt(i))) {
        i++;
      }
      final word = s.substring(start, i).replaceAll('\u00A0', ' ');
      if (runs.isEmpty && word.trim().isEmpty) continue;
      _pending();
      _write(word, style);
    }
  }

  void lineBreak() => _breaks++;

  /// One line break, unless there is one: another block in the same item.
  void newLine() {
    if (_breaks == 0) _breaks = 1;
  }

  List<Map<String, Object?>> delta({bool heading = false}) {
    final out = <Map<String, Object?>>[];
    for (var i = 0; i < runs.length; i++) {
      var text = '${runs[i].$1}';
      if (i == runs.length - 1) text = text.trimRight();
      if (text.isEmpty) continue;
      final attributes = runs[i].$2.attributes(heading: heading);
      out.add({'insert': text, if (attributes.isNotEmpty) 'attributes': attributes});
    }
    return out;
  }
}

/// An open table: its cells by row, and the ones a cell above reaches into.
class _Table {
  final List<List<_Text>> rows = [];
  final Map<int, int> _reach = {};
  _Text? cell;

  /// How many empty cells the spans may still make: a short tag can ask for
  /// very many.
  int _spare = _maxCells;

  void row() {
    cell = null;
    rows.add([]);
    _covered();
  }

  // Cells that a cell of an earlier row covers.
  void _covered() {
    final row = rows.last;
    while (row.length < _maxColumns && (_reach[row.length] ?? 0) > 0 && _spare-- > 0) {
      _reach[row.length] = _reach[row.length]! - 1;
      row.add(_Text());
    }
  }

  void addCell(int columns, int depth) {
    if (rows.isEmpty) row();
    final row_ = rows.last;
    final text = _Text();
    for (var i = 0; i < columns; i++) {
      if (depth > 1) _reach[row_.length] = depth - 1;
      row_.add(i == 0 ? text : _Text());
      if (row_.length >= _maxColumns || _spare-- <= 0) break;
    }
    _covered();
    cell = text;
  }
}

class _Builder {
  _Builder({required bool waitForFragment}) : _listening = !waitForFragment;

  bool _listening;
  final List<Map<String, Object?>> _blocks = [];

  /// The list items open to take a nested item, by depth.
  final List<Map<String, Object?>> _items = [];

  final List<_Open> _stack = [];
  // Elements past [_maxOpen], whose end tags are to be passed over.
  int _deeper = 0;

  _Text _text = _Text();

  /// What the block being written is.
  String? _kind;
  Map<String, Object?> _data = const {};
  int _depth = 0;

  /// The lists that are open: true for a numbered one.
  final List<bool> _lists = [];
  int _quotes = 0;

  _Table? _table;
  // Tables inside a cell: only their text is taken.
  int _innerTables = 0;
  int _cells = 0;

  StringBuffer? _marker;
  String? _picture;
  bool _tooMany = false;

  _Style get _style => _stack.isEmpty ? const _Style() : _stack.last.style;

  void comment(String s) {
    if (s == 'StartFragment') {
      _listening = true;
    } else if (s == 'EndFragment') {
      _listening = false;
    }
  }

  void text(String s) {
    if (!_listening || s.isEmpty) return;
    final style = _style;
    if (style.marker) {
      _marker?.write(s);
      return;
    }
    final table = _table;
    if (table != null && table.cell == null) return; // between two cells
    (table?.cell ?? _text).add(s, style);
  }

  // The end of a line of text, wherever it is.
  void _blockEdge() {
    final cell = _table?.cell;
    if (cell != null) {
      cell.newLine();
    } else if (_table == null) {
      if (_lists.isNotEmpty && _kind != null || _inPre) {
        // More of the same item.
        _text.newLine();
      } else {
        _flush();
      }
    }
  }

  bool get _inPre => _stack.any((e) => e.tag == 'pre');

  void _flush() {
    final heading = _kind == 'heading';
    final delta = _text.delta(heading: heading);
    final marker = _marker;
    var kind = _kind ?? (_quotes > 0 ? 'quote' : 'paragraph');
    if (marker != null && kind == 'bulleted_list' && _numbered.hasMatch('$marker'.trim())) kind = 'numbered_list';
    _marker = null;
    _text = _Text();
    final data = _data;
    final depth = _depth;
    _kind = null;
    _data = const {};
    if (delta.isEmpty) return;
    final block = <String, Object?>{
      'type': kind,
      'data': <String, Object?>{'delta': delta, ...data},
    };
    if (!kind.endsWith('_list')) return _add(block);
    // An item goes into the last one that is less deep.
    final at = depth < _items.length ? depth : _items.length;
    _items.length = at;
    _count();
    if (at == 0) {
      _blocks.add(block);
    } else {
      (_items.last.putIfAbsent('children', () => <Object?>[])! as List<Object?>).add(block);
    }
    _items.add(block);
  }

  static final RegExp _numbered = RegExp(r'^\(?(\d+|[a-zA-Z]|[ivxlcIVXLC]+)[.)]');

  int _made = 0;
  void _count() {
    if (++_made > _maxBlocks) _tooMany = true;
  }

  void _add(Map<String, Object?> block) {
    _items.clear();
    if (_tooMany) return;
    _count();
    _blocks.add(block);
  }

  void startTag(String tag, Map<String, String> a) {
    if (_tooMany) return;
    final css = a['style'] ?? '';
    switch (tag) {
      case 'br':
        if (_listening && !(_table != null && _table!.cell == null)) (_table?.cell ?? _text).lineBreak();
        return;
      case 'hr':
        if (_listening && _table == null) {
          _flush();
          _add({'type': 'divider'});
        }
        return;
      case 'img':
        final alt = (a['alt'] ?? '').trim();
        if (alt.isNotEmpty) text(alt);
        if (_listening && isImportLink(a['src'])) _picture ??= a['src']!.trim();
        return;
      case 'input':
        if ((a['type'] ?? '').toLowerCase() == 'checkbox' && _table == null) _check(a.containsKey('checked'));
        return;
      case 'wbr' || 'col' || 'meta' || 'link' || 'base' || 'source' || 'area' || 'embed' || 'param' || 'track':
        return;
    }

    if (_isBlock(tag)) _closeImplied(tag);
    var style = _marks(tag, a, css);
    switch (tag) {
      case 'table':
        if (_table == null) {
          _endItem();
          _table = _Table();
        } else {
          _innerTables++;
        }
      case 'tr' || 'td' || 'th':
        _cellTag(tag, a);
      case 'ul' || 'ol' || 'menu' || 'dir':
        if (_table != null) {
          _blockEdge();
        } else {
          _flush();
          _lists.add(tag == 'ol');
        }
      case 'li':
        if (_table != null) {
          _blockEdge();
        } else {
          _flush();
          _item(numbered: _lists.isNotEmpty && _lists.last, level: _lists.length);
          if (a['role'] == 'checkbox') _check(a['aria-checked'] == 'true');
        }
      case 'blockquote':
        _blockEdge();
        if (_table == null) _quotes++;
      case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
        _blockEdge();
        if (_table == null && _lists.isEmpty) _heading(int.parse(tag[1]));
      case 'pre':
        _blockEdge();
      default:
        if (_isBlock(tag)) {
          _blockEdge();
          if (css.contains('mso-list') && _table == null) {
            final level = _wordLevel.firstMatch(css);
            if (level != null) {
              _item(numbered: false, level: int.parse(level.group(1)!));
              _marker = StringBuffer();
            }
          } else if (_table == null && _lists.isEmpty && a['class'] == 'MsoTitle') {
            _heading(1);
          }
        }
    }
    if (_stack.length >= _maxOpen) {
      _deeper++;
      return;
    }
    // A code editor's copy: lines of its own in a block that keeps the spaces.
    final pre = tag == 'pre' || (_isBlock(tag) && _pre.hasMatch(css));
    if (pre) style = style.with_(pre: true, code: true);
    _stack.add(_Open(pre ? 'pre' : tag, style));
    if (pre && tag != 'pre') _aliases.add(tag);
  }

  // The real tags of the blocks taken as `pre`, innermost last.
  final List<String> _aliases = [];

  static final RegExp _wordLevel = RegExp(r'mso-list:[^;]*\blevel(\d)');
  static final RegExp _pre = RegExp(r'white-space:\s*pre\s*(;|$)');

  void _heading(int level) {
    _kind = 'heading';
    _data = {'level': level};
  }

  void _item({required bool numbered, required int level}) {
    _kind = numbered ? 'numbered_list' : 'bulleted_list';
    _data = const {};
    _depth = level.clamp(1, _maxListDepth) - 1;
  }

  // The item (or paragraph) being written is one to tick off.
  void _check(bool checked) {
    if (!_text.isEmpty) return;
    if (_kind == null) _depth = 0;
    _kind = 'todo_list';
    _data = {'checked': checked};
  }

  void _endItem() {
    _flush();
    _items.clear();
  }

  void _cellTag(String tag, Map<String, String> a) {
    if (_innerTables > 0) {
      _table!.cell?.newLine();
      return;
    }
    if (_table == null) {
      _endItem();
      _table = _Table();
    }
    final table = _table!;
    if (tag == 'tr') {
      table.row();
      return;
    }
    int span(String name) => (int.tryParse(a[name] ?? '') ?? 1).clamp(1, _maxColumns);
    if (table.rows.isNotEmpty && table.rows.last.length >= _maxColumns) {
      // Wider than a table gets: more text of the last cell.
      table.cell?.newLine();
      return;
    }
    table.addCell(span('colspan'), span('rowspan'));
  }

  void endTag(String tag) {
    if (_tooMany) return;
    if (tag == 'br') return startTag('br', const {});
    if (tag == 'p' && !_stack.any((e) => e.tag == 'p')) return _blockEdge();
    if (_deeper > 0) {
      _deeper--;
      if (_isBlock(tag)) _blockEdge();
      return;
    }
    var at = _stack.length - 1;
    var alias = _aliases.length - 1;
    while (at >= 0) {
      final open = _stack[at].tag;
      if (open == tag) break;
      if (open == 'pre') {
        if (alias >= 0 && _aliases[alias] == tag) break;
        alias--;
      }
      // A cell's content can't close what is around the table.
      if ((open == 'td' || open == 'th') && !_isTablePart(tag)) return;
      at--;
    }
    if (at < 0) return;
    if (_isBlock(tag)) _endOf(tag);
    while (_stack.length > at) {
      final gone = _stack.removeLast();
      if (gone.tag == 'pre' && _aliases.isNotEmpty) _aliases.removeLast();
      if (gone.tag != tag) _left(gone.tag);
    }
    _left(tag);
    if (tag == 'pre') _blockEdge();
  }

  // The text before the end tag [tag] is a block of its own.
  void _endOf(String tag) {
    if (tag == 'table') return;
    if (tag == 'td' || tag == 'th' || tag == 'tr') return;
    if (tag == 'li' && _table == null) {
      _flush();
    } else {
      _blockEdge();
    }
  }

  // The element [tag] is no longer open.
  void _left(String tag) {
    switch (tag) {
      case 'table':
        if (_innerTables > 0) {
          _innerTables--;
          _table?.cell?.newLine();
        } else {
          _endTable();
        }
      case 'td' || 'th':
        if (_innerTables == 0) _table?.cell = null;
      case 'ul' || 'ol' || 'menu' || 'dir':
        if (_table == null && _lists.isNotEmpty) {
          _flush();
          _lists.removeLast();
        }
      case 'blockquote':
        if (_table == null && _quotes > 0) _quotes--;
    }
  }

  // Closes what an opening [tag] ends without an end tag of its own.
  void _closeImplied(String tag) {
    Set<String> ends;
    Set<String> stops;
    if (tag == 'li') {
      ends = const {'li'};
      stops = const {'ul', 'ol', 'menu', 'dir', 'table', 'td', 'th'};
    } else if (tag == 'tr') {
      ends = const {'tr', 'td', 'th'};
      stops = const {'table'};
    } else if (tag == 'td' || tag == 'th') {
      ends = const {'td', 'th'};
      stops = const {'table', 'tr'};
    } else {
      ends = const {'p'};
      stops = const {'li', 'td', 'th', 'table', 'div', 'blockquote', 'body'};
    }
    var cut = -1;
    for (var i = _stack.length - 1; i >= 0; i--) {
      if (stops.contains(_stack[i].tag)) break;
      if (ends.contains(_stack[i].tag)) cut = i;
    }
    if (cut < 0) return;
    if (tag != 'tr' && tag != 'td' && tag != 'th') _blockEdge();
    while (_stack.length > cut) {
      final gone = _stack.removeLast().tag;
      if (gone == 'pre' && _aliases.isNotEmpty) _aliases.removeLast();
      _left(gone);
    }
  }

  _Style _marks(String tag, Map<String, String> a, String css) {
    var s = switch (tag) {
      'b' || 'strong' => _style.with_(bold: true),
      'i' || 'em' || 'cite' || 'dfn' || 'var' => _style.with_(italic: true),
      'u' || 'ins' => _style.with_(underline: true),
      's' || 'strike' || 'del' => _style.with_(strike: true),
      'code' || 'kbd' || 'samp' || 'tt' => _style.with_(code: true),
      'a' when isImportLink(a['href']) => _style.with_(href: a['href']!.trim()),
      _ => _style,
    };
    if (css.isEmpty) return s;
    for (final part in css.split(';')) {
      final colon = part.indexOf(':');
      if (colon < 0) continue;
      final value = part.substring(colon + 1).trim().toLowerCase();
      switch (part.substring(0, colon).trim().toLowerCase()) {
        case 'font-weight':
          final weight = int.tryParse(value);
          s = s.with_(bold: value.startsWith('bold') || (weight != null && weight >= 600));
        case 'font-style':
          s = s.with_(italic: value == 'italic' || value == 'oblique');
        case 'text-decoration' || 'text-decoration-line':
          if (value.contains('underline')) s = s.with_(underline: true);
          if (value.contains('line-through')) s = s.with_(strike: true);
        case 'mso-list' when value == 'ignore':
          s = s.with_(marker: true);
      }
    }
    return s;
  }

  void _endTable() {
    final table = _table;
    _table = null;
    if (table == null) return;
    final rows = [
      for (final r in table.rows)
        if (r.isNotEmpty) r,
    ];
    var columns = 0;
    for (final r in rows) {
      var width = r.length;
      while (width > 0 && r[width - 1].isEmpty) {
        width--;
      }
      if (width > columns) columns = width;
    }
    while (rows.isNotEmpty && rows.last.every((c) => c.isEmpty)) {
      rows.removeLast();
    }
    if (rows.isEmpty || columns == 0) return;
    _cells += rows.length * columns;
    if ((rows.length == 1 && columns == 1) || _cells > _maxCells) {
      // A frame around a text, or more than a note should get as tables.
      for (final r in rows) {
        final line = <Map<String, Object?>>[];
        for (var c = 0; c < columns && c < r.length; c++) {
          if (c > 0) line.add({'insert': '\t'});
          line.addAll(r[c].delta());
        }
        if (line.any((op) => _solid(op['insert']! as String) > 0)) {
          _add({
            'type': 'paragraph',
            'data': <String, Object?>{'delta': line},
          });
        }
      }
      return;
    }
    final grid = noteTable([for (final _ in rows) List.filled(columns, '')]);
    // Column by column, as noteTable makes them.
    final cells = grid['children']! as List<Object?>;
    for (var c = 0; c < columns; c++) {
      for (var r = 0; r < rows.length; r++) {
        if (c >= rows[r].length) continue;
        final delta = rows[r][c].delta();
        if (delta.isEmpty) continue;
        final first = delta.first;
        // Text, not a formula of the note's own ([tableCellText]).
        if ((first['insert']! as String).startsWith('=')) first['insert'] = '\u200B${first['insert']}';
        final cell = cells[c * rows.length + r]! as Map<String, Object?>;
        final paragraph = (cell['children']! as List<Object?>).first! as Map<String, Object?>;
        paragraph['data'] = <String, Object?>{'delta': delta};
      }
    }
    splitNoteTable(grid).forEach(_add);
  }

  List<Map<String, Object?>>? finish() {
    if (_table != null) _endTable();
    _flush();
    if (_tooMany) return null;
    final picture = _picture;
    if (_blocks.isEmpty && picture != null) {
      // Only a picture without a description: its address, not fetched.
      return [
        {
          'type': 'paragraph',
          'data': <String, Object?>{
            'delta': [
              {
                'insert': picture,
                'attributes': <String, Object?>{'href': picture},
              },
            ],
          },
        },
      ];
    }
    return _blocks;
  }
}

bool _isTablePart(String tag) => const {'table', 'tbody', 'thead', 'tfoot', 'tr', 'td', 'th', 'caption'}.contains(tag);

bool _isBlock(String tag) => const {
  'p', 'div', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'ul', 'ol', 'menu', 'dir', 'li', 'blockquote', 'pre', 'table', //
  'tr', 'td', 'th', 'tbody', 'thead', 'tfoot', 'caption', 'section', 'article', 'header', 'footer', 'main', 'nav',
  'aside', 'address', 'figure', 'figcaption', 'dl', 'dt', 'dd', 'form', 'fieldset', 'details', 'summary', 'center',
}.contains(tag);
