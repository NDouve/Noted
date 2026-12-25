// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'map_limits.dart';

/// The text of [html] without its tags, scripts and styles. Entities are
/// resolved once, so an escaped `&amp;lt;b>` stays text. Its own line breaks and
/// those of its block tags are kept, with at most one empty line between.
///
/// What isn't quite HTML is text: `a < b` stays. Each character is looked at a
/// fixed number of times, whatever is left open.
String textOfHtml(String html, {MapReadMeter? meter}) {
  final out = _Lines();
  var i = 0;
  // Once a quote or a tag was found to have no end, none after it has: looking
  // again from every tag would take the square of the length.
  var quotes = true;
  while (i < html.length) {
    final open = _find(_less, html, i, html.length, meter);
    _resolveInto(out, html, i, open, meter);
    if (open == html.length) break;
    final name = _tagName.matchAsPrefix(html, open);
    if (name == null) {
      out.add('<');
      i = open + 1;
      continue;
    }
    if (html.startsWith('<!--', open)) {
      final end = html.indexOf('-->', open + 4);
      meter?.steps += (end < 0 ? html.length : end) - open;
      if (end < 0) break;
      i = end + 3;
      continue;
    }
    var close = html.length;
    if (quotes) {
      close = _tagEnd(html, name.end, meter);
      quotes = close < html.length;
    }
    if (close == html.length) close = _find(_greater, html, name.end, html.length, meter);
    if (close == html.length) {
      // No tag ends any more.
      _resolveInto(out, html, open, html.length, meter);
      break;
    }
    i = close + 1;
    final tag = name[1]!.toLowerCase();
    if (tag == 'script' || tag == 'style') {
      final end = (tag == 'script' ? _scriptEnd : _styleEnd).allMatches(html, i).firstOrNull;
      meter?.steps += (end?.start ?? html.length) - i;
      if (end == null) break;
      i = end.start;
    } else if (_lineTags.contains(tag.startsWith('/') ? tag.substring(1) : tag)) {
      out.add('\n');
    } else if (tag == '/td' || tag == '/th') {
      out.add(' ');
    }
  }
  return out.toString();
}

/// `<b`, `</b`, `<!--`, `<!DOCTYPE`, `<?xml`.
final RegExp _tagName = RegExp('<(/?[A-Za-z][A-Za-z0-9]*|!|[?])');
final RegExp _scriptEnd = RegExp('</script', caseSensitive: false);
final RegExp _styleEnd = RegExp('</style', caseSensitive: false);

const Set<String> _lineTags = {
  'br', 'p', 'div', 'tr', 'li', 'ul', 'ol', 'dl', 'dt', 'dd', 'table', 'hr', 'pre', 'blockquote', //
  'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'section', 'article', 'header', 'footer', 'title',
};

const int _less = 0x3C;
const int _greater = 0x3E;
const int _ampersand = 0x26;

/// The first [unit] from [from] and before [to], or [to] without one. Unlike
/// `indexOf`, it doesn't look on past [to], and it counts what it looks at.
int _find(int unit, String html, int from, int to, MapReadMeter? meter) {
  var i = from;
  while (i < to && html.codeUnitAt(i) != unit) {
    i++;
  }
  meter?.steps += i - from + 1;
  return i;
}

/// The `>` that ends a tag, not one inside a quoted value; the length without
/// one.
int _tagEnd(String html, int from, MapReadMeter? meter) {
  var quote = 0;
  var i = from;
  for (; i < html.length; i++) {
    final unit = html.codeUnitAt(i);
    if (quote != 0) {
      if (unit == quote) quote = 0;
    } else if (unit == _greater) {
      break;
    } else if (unit == 0x22 || unit == 0x27) {
      quote = unit;
    }
  }
  meter?.steps += i - from + 1;
  return i;
}

void _resolveInto(_Lines out, String html, int from, int to, MapReadMeter? meter) {
  var i = from;
  while (i < to) {
    final amp = _find(_ampersand, html, i, to, meter);
    if (amp == to) break;
    final match = _entity.matchAsPrefix(html, amp);
    final resolved = match == null || match.end > to ? null : _character(match[1]!);
    out.add(html.substring(i, amp));
    out.add(resolved ?? '&');
    i = resolved == null ? amp + 1 : match!.end;
  }
  out.add(html.substring(i, to));
}

final RegExp _entity = RegExp('&(#[0-9]{1,7}|#[xX][0-9A-Fa-f]{1,6}|[A-Za-z][A-Za-z0-9]{1,8});');

/// What an entity stands for, or null for one this doesn't know.
String? _character(String entity) {
  if (!entity.startsWith('#')) {
    final latin = _latinEntities.indexOf(entity);
    return latin < 0 ? _entities[entity] : String.fromCharCode(0xA0 + latin);
  }
  final hex = entity[1] == 'x' || entity[1] == 'X';
  final code = int.parse(entity.substring(hex ? 2 : 1), radix: hex ? 16 : 10);
  if (code == 0 || code > 0x10FFFF || (code >= 0xD800 && code < 0xE000)) return '\uFFFD';
  return String.fromCharCode(code);
}

const Map<String, String> _entities = {
  'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'", //
  'ndash': '–', 'mdash': '—', 'lsquo': '‘', 'rsquo': '’', 'sbquo': '‚', 'ldquo': '“', 'rdquo': '”', 'bdquo': '„',
  'bull': '•', 'hellip': '…', 'prime': '′', 'Prime': '″', 'euro': '€', 'trade': '™', 'minus': '−',
  'le': '≤', 'ge': '≥', 'ne': '≠', 'asymp': '≈', 'larr': '←', 'uarr': '↑', 'rarr': '→', 'darr': '↓',
  'OElig': 'Œ', 'oelig': 'œ', 'Scaron': 'Š', 'scaron': 'š', 'Yuml': 'Ÿ', 'ensp': ' ', 'emsp': ' ', 'thinsp': ' ',
};

/// U+00A0 to U+00FF, in order.
final List<String> _latinEntities =
    ('nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr '
            'deg plusmn sup2 sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest '
            'Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml '
            'ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig '
            'agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml '
            'eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml')
        .split(' ');

/// Text with one space where there were several, none at a line's ends, and at
/// most one empty line.
final class _Lines {
  final StringBuffer _out = StringBuffer();
  int _breaks = 0;
  bool _space = false;

  void add(String text) {
    var from = -1;
    for (var i = 0; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (unit > 0x20 && unit != 0xA0 && (unit < 0x7F || unit >= 0xA0)) {
        if (from < 0) {
          from = i;
          _gap();
        }
        continue;
      }
      if (from >= 0) _out.write(text.substring(from, i));
      from = -1;
      if (unit == 0x0A) {
        _breaks++;
      } else {
        _space = true;
      }
    }
    if (from >= 0) _out.write(text.substring(from));
  }

  void _gap() {
    if (_out.isNotEmpty) {
      if (_breaks > 0) {
        _out.write(_breaks > 1 ? '\n\n' : '\n');
      } else if (_space) {
        _out.write(' ');
      }
    }
    _breaks = 0;
    _space = false;
  }

  @override
  String toString() => _out.toString();
}
