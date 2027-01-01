// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:noted_core/noted_core_read.dart';
import 'package:noted_core/sheet.dart' show SheetSearchCell, SheetSearchRow, SheetSearchTexts, sheetImportedMark;

/// The most places the search names in one box.
const int searchPlacesMax = 3;

/// Where a search found its words in a box: the first [searchPlacesMax] places,
/// each with a snippet, and how many more there are. A place is null when it has
/// no name.
typedef SearchPlaces = ({List<({String? place, String snippet})> shown, int more});

/// A part of a box's text, and what the search calls it.
typedef PlacedText = ({String? place, String text});

/// Where the words of [q] are in [parts]: those that hold every word, or, when
/// none does, those that hold one.
SearchPlaces placesIn(SearchQuery q, Iterable<PlacedText> parts) {
  final all = _First<PlacedText>(), any = _First<PlacedText>();
  for (final part in parts) {
    final folded = foldString(part.text);
    if (q.matchesFolded(folded)) {
      all.add(part);
    } else if (all.count == 0 && q.terms.any((t) => t.occursIn(folded))) {
      any.add(part);
    }
  }
  final found = all.count > 0 ? all : any;
  return (shown: [for (final part in found.items) (place: part.place, snippet: _snippet(q, part.text))], more: found.more);
}

/// Where the words of [q] are in a Sheet box, or null when the box doesn't hold
/// all of them: the cells that hold every word, else the rows that do, else the
/// cells that hold one. It reads every row, so [SheetSearchTexts.unfinished] and
/// [SheetSearchTexts.stoppedAt] are final after it.
SearchPlaces? sheetPlaces(SearchQuery q, SheetSearchTexts texts) {
  final cells = _First<SheetSearchCell>(), rows = _First<SheetSearchRow>(), any = _First<SheetSearchCell>();
  final words = q.terms.length;
  final held = _HeldTerms(q);
  final inBox = <int>{};
  for (final row in texts.rows) {
    final inRow = <int>{};
    for (final cell in row.cells) {
      final inCell = held.of(cell);
      inRow.addAll(inCell);
      if (inCell.length == words) {
        cells.add(cell);
      } else if (inCell.isNotEmpty) {
        any.add(cell);
      }
    }
    if (inRow.length == words) rows.add(row);
    inBox.addAll(inRow);
  }
  if (inBox.length < words) return null;
  if (cells.count == 0 && rows.count > 0) {
    return (shown: [for (final row in rows.items) (place: row.place, snippet: _rowSnippet(q, held, row))], more: rows.more);
  }
  final found = cells.count > 0 ? cells : any;
  return (shown: [for (final cell in found.items) (place: cell.place, snippet: _cellSnippet(q, cell))], more: found.more);
}

/// The lines of a code block's text for AI ([codeBlockAiText]), or null when
/// [text] isn't one. They count from the first line of the code.
Iterable<PlacedText>? codeLines(String text) => switch (fencedText(text)) {
  null => null,
  final code => LineSplitter.split(code).indexed.map((line) => (place: 'line ${line.$1 + 1}', text: line.$2)),
};

/// The name and the lines of a text file box's text for AI ([textFileAiText]),
/// or null when [text] isn't one.
Iterable<PlacedText>? textFileLines(String text) {
  const start = '[text file: ';
  final lines = codeLines(text);
  if (lines == null) return null;
  final name = text.substring(start.length, text.indexOf('\n') - 1);
  return <PlacedText>[(place: 'name', text: name)].followedBy(lines);
}

/// The lines of a Plan or a Map box's text for AI ([snapshotAiText]), each with the heading
/// it is under, or null when [text] isn't one.
Iterable<PlacedText>? snapshotLines(String text) => switch (fencedText(text)) {
  null => null,
  final snapshot => _underHeadings(snapshot),
};

// `Rooms (centerline area, perimeter):` or `Layers:`, then a line for each.
final RegExp _heading = RegExp(r'^([^\s:()-][^:()]{0,39}?)(?: \([^()]*\))?:$');

Iterable<PlacedText> _underHeadings(String snapshot) sync* {
  String? heading;
  for (final line in LineSplitter.split(snapshot)) {
    if (!line.startsWith('- ') && !line.startsWith('… ')) heading = _heading.firstMatch(line)?[1];
    yield (place: heading, text: line);
  }
}

/// What is inside the fence of [text], a box's text for AI, or null when it has
/// none. A box's own lines can't close it.
String? fencedText(String text) {
  final open = text.startsWith('```') ? 0 : text.indexOf('\n```') + 1;
  if (open == 0 && !text.startsWith('```')) return null;
  final fence = RegExp('`+').matchAsPrefix(text, open)![0]!;
  return text.substring(text.indexOf('\n', open) + 1, text.lastIndexOf('\n$fence'));
}

String _snippet(SearchQuery q, String text) => snippetOf(text, q.termRangesIn(text)).text.trim();

// An imported value is marked as read_box marks it. The value and the formula
// have a snippet each, so a long one can't cut the mark off.
String _cellSnippet(SearchQuery q, SheetSearchCell cell) => cell.imported
    ? '${_snippet(q, cell.value)} $sheetImportedMark ${_snippet(q, cell.formula ?? '')}'.trim()
    : _snippet(q, cell.text);

// The snippets of the first cell with each word.
String _rowSnippet(SearchQuery q, _HeldTerms held, SheetSearchRow row) {
  final left = {for (var i = 0; i < q.terms.length; i++) i};
  final out = <String>[];
  for (final cell in row.cells) {
    final before = left.length;
    left.removeAll(held.of(cell));
    if (left.length < before) out.add(_cellSnippet(q, cell));
    if (left.isEmpty) break;
  }
  return out.join(' … ');
}

/// Which terms of a query, by index, a cell holds. A term never runs over a line
/// break, so its value and its formula are looked at one by one, and a long text
/// that many cells show only once.
final class _HeldTerms {
  _HeldTerms(this._query);

  final SearchQuery _query;
  final Map<String, Set<int>> _ofText = {};

  Set<int> of(SheetSearchCell cell) => switch (cell.formula) {
    null => _of(cell.value),
    final formula => {..._of(cell.value), ..._of(formula)},
  };

  Set<int> _of(String text) => text.length < 64 ? _find(text) : _ofText[text] ??= _find(text);

  Set<int> _find(String text) {
    final folded = foldString(text);
    return {
      for (final (i, term) in _query.terms.indexed)
        if (term.occursIn(folded)) i,
    };
  }
}

final class _First<T> {
  final List<T> items = [];
  int count = 0;

  int get more => count - items.length;

  void add(T item) {
    if (count++ < searchPlacesMax) items.add(item);
  }
}
