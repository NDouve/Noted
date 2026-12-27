// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

/// The narrowest a card gets, unless the box is narrower.
const double collectionCardWidth = 200;

/// The space between cards, and around them.
const double collectionCardGap = 8;

/// The most fields under a card's name.
const int collectionCardFields = 4;

/// The space inside a card's border.
const double collectionCardPadding = 10;

/// The heights in a view of cards, which follow the text size and touch.
typedef CardSizes = ({
  /// The narrowest a card gets.
  double least,
  double card,

  /// A group's heading, and the line that adds a record.
  double line,
});

/// A line of a view of cards.
sealed class CardLine {
  const CardLine();
}

/// The heading of a group, by its place.
final class GroupLine extends CardLine {
  const GroupLine(this.group);

  final int group;
}

/// Cards side by side: the shown records from [first] on.
final class CardsLine extends CardLine {
  const CardsLine(this.first, this.count);

  final int first;
  final int count;
}

final class NoMatchLine extends CardLine {
  const NoMatchLine();
}

final class AddLine extends CardLine {
  const AddLine();
}

/// Where the cards of a view are. The records of the groups follow each other,
/// and every card has the same size, so a place is known without building what
/// is above it.
final class CardGeometry {
  CardGeometry({
    required List<int> groups,
    required bool hasHeadings,
    required this.width,
    required this.sizes,
    bool isNoMatch = false,
    bool canAdd = false,
  }) : columns = math.max(
         1,
         (width - collectionCardGap) ~/ (sizes.least + collectionCardGap),
       ) {
    var first = 0;
    for (final (i, count) in groups.indexed) {
      if (hasHeadings) _add(GroupLine(i), sizes.line);
      for (var at = 0; at < count; at += columns) {
        _lineOf.addAll(List.filled(math.min(columns, count - at), lines.length));
        _add(CardsLine(first + at, math.min(columns, count - at)), sizes.card + collectionCardGap);
      }
      first += count;
    }
    if (isNoMatch) _add(const NoMatchLine(), sizes.line);
    if (canAdd) _add(const AddLine(), sizes.line);
    height = _tops.isEmpty ? 0 : _tops.last + _extents.last + collectionCardGap;
  }

  final double width;
  final CardSizes sizes;

  /// How many cards are side by side.
  final int columns;

  final List<CardLine> lines = [];
  final List<double> _tops = [];
  final List<double> _extents = [];

  // The line of each shown record.
  final List<int> _lineOf = [];

  /// The height of all lines, with the space around them.
  late final double height;

  void _add(CardLine line, double extent) {
    _tops.add(_tops.isEmpty ? collectionCardGap : _tops.last + _extents.last);
    lines.add(line);
    _extents.add(extent);
  }

  double extentOf(int line) => _extents[line];

  /// The width of a card.
  double get cardWidth => math.max(0, (width - collectionCardGap) / columns - collectionCardGap);

  /// The shown record that an arrow goes to from [row]: [step] lines on, at
  /// the same place across, or the last card of a shorter line.
  int beside(int row, int step) {
    if (row < 0 || row >= _lineOf.length) return 0;
    final from = lines[_lineOf[row]] as CardsLine, across = row - from.first;
    var at = _lineOf[row], left = step.abs();
    var to = row;
    while (left > 0) {
      at += step.sign;
      if (at < 0 || at >= lines.length) break;
      if (lines[at] case CardsLine(:final first, :final count)) {
        to = first + math.min(across, count - 1);
        left--;
      }
    }
    return to;
  }

  /// How many lines of cards fit in [view], at least one.
  int linesIn(double view) => math.max(1, view ~/ (sizes.card + collectionCardGap));

  /// The nearest place to [scroll] that is within the lines.
  double clamp(double scroll, double view) => scroll.clamp(0.0, math.max(0.0, height - view));

  /// The place to scroll to from [scroll] so that the record at [row] shows,
  /// under its group's heading when it is in the first line.
  double showing(int row, double scroll, double view) {
    if (row >= 0 && row < _lineOf.length) {
      final line = _lineOf[row], bottom = _tops[line] + sizes.card + collectionCardGap;
      final top = line > 0 && lines[line - 1] is GroupLine ? _tops[line - 1] : _tops[line];
      if (bottom > scroll + view) scroll = bottom - view;
      // The start wins where not all fits.
      if (_tops[line] - collectionCardGap < scroll) scroll = _tops[line] - collectionCardGap;
      if (top - collectionCardGap < scroll && bottom - top + collectionCardGap <= view) scroll = top - collectionCardGap;
    }
    return clamp(scroll, view);
  }
}
