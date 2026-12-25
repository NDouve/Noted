// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'collection_cell.dart';
import 'collection_data.dart';
import 'csv_writer.dart' show guardedText;

/// The values of [records] in [fields], both by id and in the order given, as
/// tab-separated text for the clipboard, quoted as Excel does. Pasted into a
/// collection it gives the same values.
String copyValues(CollectionData data, List<String> records, List<String> fields) {
  final of = [for (final id in fields) ?data.field(id)];
  final text = StringBuffer();
  for (final id in records) {
    final record = data.record(id);
    if (record == null) continue;
    text
      ..write(of.map((field) => _quoted(guardedText(cellOf(field, record)))).join('\t'))
      ..write('\r\n');
  }
  return text.toString();
}

String _quoted(String text) =>
    text.startsWith('"') || text.contains(RegExp('[\t\r\n]')) ? '"${text.replaceAll('"', '""')}"' : text;

/// The rows and fields of tab-separated text.
///
/// A field in quotes may hold tabs, line breaks and doubled quotes. A quote
/// that nothing closes is an ordinary character, so it never takes the rest of
/// the text into its cell. One line break at the end starts no row.
List<List<String>> parseTabbedText(String text) {
  final rows = <List<String>>[];
  final quotes = _Quotes(text);
  var row = <String>[];
  var at = 0;
  while (true) {
    var end = -1;
    if (at < text.length && text.codeUnitAt(at) == 0x22) {
      final close = quotes.closing(at);
      if (close >= 0 && (close + 1 == text.length || _isBreak(text.codeUnitAt(close + 1)))) {
        row.add(text.substring(at + 1, close).replaceAll('""', '"'));
        end = close + 1;
      }
    }
    if (end < 0) {
      end = at;
      while (end < text.length && !_isBreak(text.codeUnitAt(end))) {
        end++;
      }
      row.add(text.substring(at, end));
    }
    if (end < text.length && text.codeUnitAt(end) == 0x09) {
      at = end + 1;
      continue;
    }
    rows.add(row);
    row = [];
    if (end < text.length && text.startsWith('\r\n', end)) end++;
    at = end + 1;
    if (at >= text.length) return rows;
  }
}

bool _isBreak(int unit) => unit == 0x09 || unit == 0x0a || unit == 0x0d;

/// Finds closing quotes in one pass over the text, however many opening ones
/// have none.
final class _Quotes {
  _Quotes(this._text);

  final String _text;

  /// The last quote of the first run of an odd number of quotes at or after
  /// some place already passed; the length of the text if there is none.
  int _next = -1;

  /// The quote that closes the one at [open], or -1.
  int closing(int open) {
    var end = open + 1;
    while (end < _text.length && _text.codeUnitAt(end) == 0x22) {
      end++;
    }
    if ((end - open).isEven) return end - 1;
    if (_next < end) _next = _oddRunFrom(end);
    return _next < _text.length ? _next : -1;
  }

  int _oddRunFrom(int start) {
    var at = start;
    while (true) {
      final first = _text.indexOf('"', at);
      if (first < 0) return _text.length;
      at = first;
      while (at < _text.length && _text.codeUnitAt(at) == 0x22) {
        at++;
      }
      if ((at - first).isOdd) return at - 1;
    }
  }
}
