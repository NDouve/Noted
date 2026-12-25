// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/painting.dart';

import '../data/chart_query.dart';
import '../data/data_field.dart';
import '../data/data_value.dart';
import 'chart_format.dart';
import 'chart_labels.dart';
import 'chart_look.dart';
import 'date_ticks.dart';
import 'plot_layout.dart';
import 'value_scale.dart';

/// The points of a line that show in pixels [step] wide: the first, the
/// highest, the lowest and the last in each. The points go from left to right.
List<Offset> thinLine(List<Offset> points, {double step = 1}) {
  final kept = <Offset>[];
  for (var from = 0; from < points.length;) {
    final column = (points[from].dx / step).floor();
    var end = from + 1, high = from, low = from;
    while (end < points.length && (points[end].dx / step).floor() == column) {
      if (points[end].dy < points[high].dy) high = end;
      if (points[end].dy > points[low].dy) low = end;
      end++;
    }
    for (final i in {from, math.min(high, low), math.max(high, low), end - 1}) {
      kept.add(points[i]);
    }
    from = end;
  }
  return kept;
}

/// Bars, columns, lines, areas or points between two axes.
///
/// "Along" is the axis of the categories, or of the first numbers of a scatter
/// chart; "up" is the one of the values. In a bar chart they change places.
final class AxisPlot extends PlotLayout {
  AxisPlot(super.data, super.size, super.look, this._texts) {
    _place();
    switch (data.kind) {
      case ChartKind.bar || ChartKind.column:
        _placeBars();
      case ChartKind.scatter:
        for (final point in data.points) {
          _spots.add(Offset(plot.left + _alongScale!.at(point.x!) * plot.width, _up(point.value!)));
        }
      default:
        _placeLines();
    }
  }

  /// The least a plot keeps before it gives up its labels.
  static const double leastWidth = 64;
  static const double leastHeight = 40;

  /// The widest bar.
  static const double widestBar = 44;

  final ChartLabels _texts;

  /// The area between the axes.
  late final Rect plot;
  late final ValueScale scale;
  ValueScale? _alongScale;

  /// The ticks that have a label, and so a line.
  final List<double> _shownTicks = [];
  final List<double> _shownAlongTicks = [];

  /// The bars; null where there is no value.
  final List<Rect?> _bars = [];

  /// Where each point is; where it would be on the lowest line when it has no
  /// value.
  final List<Offset> _spots = [];

  /// The parts of each line between its gaps, thinned.
  final List<List<List<Offset>>> runs = [];

  /// The points of each line that have a marker, and its size.
  final List<List<Offset>> markers = [];
  final List<double> _markerRadius = [];
  static const double _marker = 3.5;

  bool get _isBar => data.kind == ChartKind.bar;
  bool get _isScatter => data.kind == ChartKind.scatter;

  double get _alongStart => _isBar ? plot.top : plot.left;
  double get _alongLength => _isBar ? plot.height : plot.width;
  double get _band => _alongLength / math.max(1, data.categoryCount);

  /// The place of a value on the axis of the values.
  double _up(double value) =>
      _isBar ? plot.left + scale.at(value) * plot.width : plot.bottom - scale.at(value) * plot.height;

  // The axes.

  void _place() {
    final s = look.scale, line = look.line;
    final hasTitles = size.height >= 130 * s && size.width >= 130;
    // Half of the highest tick's label is above the plot.
    final top = !_isBar && hasTitles && data.valueTitle.isNotEmpty ? line * 1.5 + 2 : math.min(8.0, size.height / 8);
    final bottomTitle = _isBar ? data.valueTitle : data.xTitle;
    final titleHeight = hasTitles && bottomTitle.isNotEmpty ? line + 2 : 0.0;

    final range = data.range ?? (min: 0, max: 1);
    // Half of the lowest tick's label is below the plot.
    final gap = line / 2, rowHeight = line + gap;
    final rough = _isBar ? (size.width * 0.75 / (72 * s)) : ((size.height - top - titleHeight - rowHeight) / (38 * s));
    scale = ValueScale.nice(
      range,
      intervals: rough.floor().clamp(1, _isBar ? 6 : 8),
      fromZero: data.kind != ChartKind.line && !_isScatter,
      isWhole: data.isValueWhole,
    );

    // What is beside the plot.
    var left = 2.0, right = size.width - 4;
    final hasBottom = size.height - top - rowHeight - titleHeight >= leastHeight;
    final tickLabels = <double, TextPainter>{};
    if (_isBar) {
      final widest = _barLabelWidth(size.height - top - (hasBottom ? rowHeight + titleHeight : 0));
      if (widest > 0 && size.width - widest - 8 >= leastWidth) left = widest + 8;
    } else {
      for (final tick in data.range == null ? const <double>[] : scale.ticks) {
        tickLabels[tick] = _texts.of(tickText(tick, scale.step, scale.largest, isName: data.isYears), look);
      }
      final widest = tickLabels.values.fold(0.0, (most, label) => math.max(most, label.width));
      if (widest > 0 && size.width - widest - 12 >= leastWidth) {
        left = widest + 8;
      } else {
        tickLabels.clear();
      }
    }

    // What is below it.
    var bottom = size.height - 4;
    final below = <PlacedLabel>[];
    if (hasBottom) {
      if (_isBar) {
        right = size.width - 10 * s;
        below.addAll(_numbersBelow(scale, left, right, _shownTicks));
      } else if (_isScatter) {
        right = size.width - 10 * s;
        _alongScale = _alongOf(right - left);
        below.addAll(_numbersBelow(_alongScale!, left, right, _shownAlongTicks));
      } else {
        below.addAll(data.isOnScale ? _scaleBelow(left, right) : _categoriesBelow(left, right));
      }
      final height = below.fold(0.0, (most, label) => math.max(most, _bottomOf(label)));
      if (below.isNotEmpty) bottom = size.height - height - gap - titleHeight;
    } else if (_isScatter) {
      _alongScale = _alongOf(right - left);
    }
    plot = Rect.fromLTRB(left, top, math.max(left + 1, right), math.max(top + 1, bottom));
    for (final label in below) {
      labels.add(PlacedLabel(label.painter, label.at + Offset(0, plot.bottom + gap), isTurned: label.isTurned));
    }

    if (tickLabels.isNotEmpty) {
      // Every tick, or every second, and so on, counted from zero.
      final gap = plot.height / math.max(1, scale.ticks.length - 1);
      final every = math.max(1, (line * 1.25 / gap).ceil());
      for (final MapEntry(key: tick, value: label) in tickLabels.entries) {
        if ((tick / scale.step).round() % every != 0) continue;
        _shownTicks.add(tick);
        final y = _within(_up(tick) - label.height / 2, size.height - label.height);
        labels.add(PlacedLabel(label, Offset(left - 8 - label.width, y)));
      }
    }
    if (_isBar && left > 2) _barLabels(left - 8);
    // In a wider box a title that fits isn't laid out again.
    TextPainter titled(String text) {
      final title = _texts.of(text, look);
      return title.width <= size.width ? title : _texts.of(text, look, maxWidth: size.width);
    }

    if (top > line) labels.add(PlacedLabel(titled(data.valueTitle), Offset.zero));
    if (titleHeight > 0 && below.isNotEmpty) {
      final title = titled(bottomTitle);
      labels.add(PlacedLabel(title, Offset(math.max(0, right - title.width), size.height - title.height)));
    }
  }

  ValueScale _alongOf(double width) => ValueScale.nice(
    data.xRange ?? (min: 0, max: 1),
    intervals: (width / (72 * look.scale)).floor().clamp(1, 8),
    isWhole: data.isXWhole,
  );

  static double _bottomOf(PlacedLabel label) => label.isTurned
      ? (label.painter.width + label.painter.height) * math.sin(PlacedLabel.angle)
      : label.at.dy + label.painter.height;

  // Labels below the plot, counted from its lower edge.

  /// The labels of [entries] that have room, each in the middle of its place.
  List<PlacedLabel> _level(Iterable<(double, TextPainter)> entries, {List<double>? kept, List<double>? places}) {
    final placed = <PlacedLabel>[];
    var end = double.negativeInfinity;
    for (final (i, (at, painter)) in entries.indexed) {
      final x = _within(at - painter.width / 2, size.width - painter.width);
      if (x < end + 8 || painter.width > size.width) continue;
      end = x + painter.width;
      placed.add(PlacedLabel(painter, Offset(x, 0)));
      if (kept != null) kept.add(places![i]);
    }
    return placed;
  }

  List<PlacedLabel> _numbersBelow(ValueScale scale, double left, double right, List<double> shown) => _level(
    [
      for (final tick in scale.ticks)
        (
          left + scale.at(tick) * (right - left),
          _texts.of(tickText(tick, scale.step, scale.largest, isName: _isScatter ? data.isXYears : data.isYears), look),
        ),
    ],
    kept: shown,
    places: scale.ticks,
  );

  /// The place of a category on a scale. One without a place comes last, apart
  /// from the rest.
  double _onScale(int category, double left, double right) {
    final place = data.placeOf(category), hasRest = data.placeOf(data.categoryCount - 1) == null;
    final width = right - left, inset = math.min(10.0, width / 8);
    final end = hasRest && data.categoryCount > 1 ? right - math.max(inset * 2, width * 0.08) : right - inset;
    if (place == null) return data.categoryCount == 1 ? (left + right) / 2 : right - inset;
    final (low, high) = _ends;
    return low == high ? (left + end) / 2 : left + inset + _between(place, low, high) * (end - left - inset);
  }

  /// How far [at] is from [low] to [high]. Their distance can be past the last
  /// double there is, and then half of it isn't.
  static double _between(double at, double low, double high) =>
      (high - low).isFinite ? (at - low) / (high - low) : (at / 2 - low / 2) / (high / 2 - low / 2);

  /// The first and the last place on the scale.
  late final (double, double) _ends = () {
    final low = data.categoryCount == 0 ? null : data.placeOf(0);
    var last = data.categoryCount - 1;
    if (last > 0 && data.placeOf(last) == null) last--;
    return (low ?? 0.0, last < 0 ? 0.0 : data.placeOf(last) ?? low ?? 0.0);
  }();

  List<PlacedLabel> _scaleBelow(double left, double right) {
    if (data.categoryCount == 0) return const [];
    final (low, high) = _ends;
    final most = math.max(2, (right - left) ~/ (56 * look.scale));
    final field = data.dimension!, last = data.categoryCount - 1;
    final hasRest = data.placeOf(last) == null;
    double x(double place) {
      final first = _onScale(0, left, right), end = _onScale(math.max(0, hasRest ? last - 1 : last), left, right);
      return low == high ? first : first + _between(place, low, high) * (end - first);
    }

    final rest = hasRest ? _texts.of(data.categoryText(last), look, maxWidth: size.width / 3) : null;
    final restAt = hasRest ? _onScale(last, left, right) : 0.0;
    if (hasRest && last == 0) return _level([(restAt, rest!)]);

    var placed = <PlacedLabel>[];
    if (low < high && field.type.isNumeric) {
      final scale = ValueScale.nice((min: low, max: high), intervals: most, tight: true, isWhole: data.isPlaceWhole);
      placed = _level([
        for (final tick in scale.ticks)
          (x(tick), _texts.of(tickText(tick, scale.step, scale.largest, isName: true), look)),
      ]);
    } else if (low < high) {
      final ticks = dateTicks(
        low,
        high,
        most: most,
        bucket: data.query.bucket,
        hasTime: field.type == FieldType.datetime && data.query.bucket == null,
      );
      if (ticks.length > 1) placed = _dated([for (final tick in ticks) (x(tick.at), tick.text, tick.under)]);
    }
    if (placed.isEmpty) {
      final end = hasRest ? last - 1 : last;
      placed = _level([
        (_onScale(0, left, right), _texts.of(data.categoryText(0), look, maxWidth: size.width / 2)),
        if (end > 0) (_onScale(end, left, right), _texts.of(data.categoryText(end), look, maxWidth: size.width / 2)),
      ]);
    }
    if (rest != null) {
      final at = math.min(restAt - rest.width / 2, size.width - rest.width);
      placed.removeWhere((label) => label.rect.right + 8 > at);
      placed.add(PlacedLabel(rest, Offset(math.max(0, at), 0)));
    }
    return placed;
  }

  /// Dates in two lines, the second one only where it says something new.
  List<PlacedLabel> _dated(List<(double, String, String?)> ticks) {
    final placed = <PlacedLabel>[];
    final hasSecond = size.height >= 110 * look.scale;
    var end = double.negativeInfinity, secondEnd = double.negativeInfinity;
    for (final (at, text, under) in ticks) {
      final painter = _texts.of(text, look);
      final x = _within(at - painter.width / 2, size.width - painter.width);
      if (x < end + 8 || painter.width > size.width) continue;
      end = x + painter.width;
      placed.add(PlacedLabel(painter, Offset(x, 0)));
      if (under == null || !hasSecond) continue;
      final second = _texts.of(under, look);
      final below = _within(at - second.width / 2, size.width - second.width);
      if (below < secondEnd + 8 || second.width > size.width) continue;
      secondEnd = below + second.width;
      placed.add(PlacedLabel(second, Offset(below, painter.height)));
    }
    return placed;
  }

  /// The names of categories: level, shortened, turned or only some of them,
  /// by the room there is.
  List<PlacedLabel> _categoriesBelow(double left, double right) {
    final count = data.categoryCount;
    if (count == 0) return const [];
    final band = (right - left) / count, s = look.scale, line = look.line;
    double middle(int category) => left + (category + 0.5) * band;
    TextPainter name(int category, [double maxWidth = double.infinity]) =>
        _texts.of(data.categoryText(category), look, maxWidth: maxWidth);

    final type = data.dimension?.type;
    if (type != null && type != FieldType.text && type != FieldType.boolean) {
      final isDate = type == FieldType.date || data.query.bucket != null;
      ({String text, String under})? short(int category) =>
          isDate ? shortDate(data.categories[category]! as DataDate, data.query.bucket) : null;
      TextPainter label(int category) => isDate && data.categories[category] != null
          ? _texts.of(short(category)!.text, look)
          : name(category, size.width / 2);
      final every = math.max(1, ((math.max(label(0).width, label(count - 1).width) + 12) / band).ceil());
      final shown = [for (var i = 0; i < count; i += every) i];
      if (!isDate) return _level([for (final i in shown) (middle(i), label(i))]);
      String? before;
      return _dated([
        for (final i in shown)
          if (data.categories[i] == null)
            (middle(i), data.categoryText(i), null)
          else
            (middle(i), short(i)!.text, short(i)!.under == before ? null : before = short(i)!.under),
      ]);
    }

    if (band >= 12 * s) {
      final names = [for (var i = 0; i < count; i++) name(i)];
      if (names.every((painter) => painter.width <= band - 8)) {
        return [for (final (i, painter) in names.indexed) _centered(painter, middle(i))];
      }
    }
    final mostHeight = size.height * 0.35;
    if (band < 64 * s && mostHeight >= 44 * s) {
      final every = math.max(1, (line * 1.45 / band).ceil());
      final rooms = [
        for (var i = 0; i < count; i += every)
          (i, math.min(mostHeight, middle(i)) / math.sin(PlacedLabel.angle) - line),
      ]..removeWhere((name) => name.$2 < 20 * s);
      return [
        for (final (i, painter) in _names(rooms)) PlacedLabel(painter, Offset(middle(i), line * 0.35), isTurned: true),
      ];
    }
    final every = math.max(1, (64 * s / band).ceil());
    // Each stands for the middle one of so many, so the first has room too.
    final rooms = <(int, double)>[
      for (var i = math.min(count - 1, (every - 1) ~/ 2); i < count; i += every)
        (i, math.max(8.0, math.min(every * band - 8, 2 * math.min(middle(i), size.width - middle(i))))),
    ];
    return [for (final (i, painter) in _names(rooms)) _centered(painter, middle(i))];
  }

  /// The categories with the room their names have.
  Iterable<(int, TextPainter)> _names(List<(int, double)> rooms) {
    final painters = _texts.apart([for (final (i, room) in rooms) (data.categoryText(i), room)], look);
    return [for (final (at, (i, _)) in rooms.indexed) (i, painters[at])];
  }

  PlacedLabel _centered(TextPainter painter, double x) =>
      PlacedLabel(painter, Offset(_within(x - painter.width / 2, size.width - painter.width), 0));

  /// [at], but not past [most] or below zero.
  static double _within(double at, double most) => math.max(0, math.min(at, most));

  // The names at the left of bars.

  /// The bars that have a name: all, or the middle one of every so many.
  final List<(int, TextPainter)> _namedBars = [];

  double _barLabelWidth(double height) {
    final count = data.categoryCount, every = math.max(1, (look.line * 1.1 * count / math.max(1, height)).ceil());
    if (size.height < look.line) return 0;
    final room = math.min(size.width * 0.35, 220 * look.scale);
    _namedBars.addAll(
      _names([for (var i = math.min(count - 1, (every - 1) ~/ 2); i < count && i >= 0; i += every) (i, room)]),
    );
    return _namedBars.fold(0, (widest, bar) => math.max(widest, bar.$2.width));
  }

  void _barLabels(double right) {
    var end = double.negativeInfinity;
    for (final (i, label) in _namedBars) {
      final y = _within(plot.top + (i + 0.5) * _band - label.height / 2, size.height - label.height);
      if (y < end) continue;
      end = y + label.height;
      labels.add(PlacedLabel(label, Offset(right - label.width, y)));
    }
  }

  // The marks.

  /// Zero, or the end of the axis that is nearest to it.
  double get baseline => _up(0).clamp(_isBar ? plot.left : plot.top, _isBar ? plot.right : plot.bottom);

  void _placeBars() {
    final inGroup = data.isStacked ? 1 : data.series.length;
    final group = math.min(_band * (_band < 8 ? 0.9 : 0.72), widestBar * inGroup), width = group / inGroup;
    final gap = !data.isStacked && inGroup > 1 && width > 6 ? 1.0 : 0.0;
    for (var category = 0; category < data.categoryCount; category++) {
      final (first, end) = data.pointsIn(category);
      final start = _alongStart + (category + 0.5) * _band - group / 2;
      var above = 0.0, below = 0.0;
      for (var i = first; i < end; i++) {
        final point = data.points[i], value = point.value;
        final slot = start + (data.isStacked ? 0 : point.series * width);
        final from = value == null ? 0.0 : (data.isStacked ? (value < 0 ? below : above) : 0.0);
        final to = from + (value ?? 0);
        if (value != null && value < 0) below = to;
        if (value != null && value >= 0) above = to;
        var low = _up(from), high = _up(to);
        // A value that is there always shows, also zero.
        final least = data.isStacked ? 0.0 : 1.5;
        if ((high - low).abs() < least) high = low + (_isBar == ((value ?? 0) >= 0) ? least : -least);
        // Thinner than a pixel it wouldn't be seen.
        final thick = math.max(1.0, width - gap);
        final rect = _isBar
            ? Rect.fromLTRB(math.min(low, high), slot, math.max(low, high), slot + thick)
            : Rect.fromLTRB(slot, math.min(low, high), slot + thick, math.max(low, high));
        _bars.add(value == null ? null : rect);
        _spots.add(rect.center);
      }
    }
  }

  void _placeLines() {
    final xs = [
      for (var i = 0; i < data.categoryCount; i++)
        data.isOnScale ? _onScale(i, plot.left, plot.right) : plot.left + (i + 0.5) * _band,
    ];
    for (final point in data.points) {
      _spots.add(Offset(xs[point.category], point.value == null ? baseline : _up(point.value!)));
    }
    for (final (series, indexes) in data.seriesPoints.indexed) {
      final parts = <List<Offset>>[];
      var isOpen = false;
      for (final i in indexes) {
        final point = data.points[i];
        // Only a value that is missing is a gap; a series that has no row here
        // goes on.
        if (point.value == null) {
          isOpen = false;
          continue;
        }
        if (data.isLastApart && point.category == data.categoryCount - 1) isOpen = false;
        if (!isOpen) parts.add([]);
        isOpen = true;
        parts.last.add(_spots[i]);
      }
      // A place without a row has no marker, so then all rows have one; small
      // ones, that leave the place free, and one for each pixel.
      final hasSkips = data.hasSkips(series);
      final markers = <Offset>[];
      var radius = _marker;
      for (final part in parts) {
        final between = part.length == 1 ? double.infinity : (part.last.dx - part.first.dx) / (part.length - 1);
        final isSparse = between >= 14;
        if (!isSparse && !hasSkips && data.series.length == 1) continue;
        if (hasSkips) radius = math.min(radius, math.max(1.5, between / 4));
        var before = double.negativeInfinity;
        for (final spot in part) {
          if (!isSparse && spot.dx < before + (hasSkips ? 1 : 56)) continue;
          before = spot.dx;
          markers.add(spot);
        }
      }
      runs.add([for (final part in parts) thinLine(part)]);
      this.markers.add(markers);
      _markerRadius.add(radius);
    }
  }

  // Painting.

  @override
  void paint(Canvas canvas) {
    final grid = Paint()
      ..color = look.grid
      ..strokeWidth = 1;
    for (final tick in _shownTicks) {
      final at = _crisp(_up(tick));
      _isBar
          ? canvas.drawLine(Offset(at, plot.top), Offset(at, plot.bottom), grid)
          : canvas.drawLine(Offset(plot.left, at), Offset(plot.right, at), grid);
    }
    for (final tick in _shownAlongTicks) {
      final at = _crisp(plot.left + _alongScale!.at(tick) * plot.width);
      canvas.drawLine(Offset(at, plot.top), Offset(at, plot.bottom), grid);
    }
    switch (data.kind) {
      case ChartKind.bar || ChartKind.column:
        _paintBars(canvas);
      case ChartKind.scatter:
        _paintSpots(canvas);
      default:
        _paintLines(canvas);
    }
    if (!_isScatter && (data.kind != ChartKind.line || scale.spansZero)) {
      final zero = Paint()
        ..color = look.muted
        ..strokeWidth = 1;
      final at = _crisp(baseline);
      _isBar
          ? canvas.drawLine(Offset(at, plot.top), Offset(at, plot.bottom), zero)
          : canvas.drawLine(Offset(plot.left, at), Offset(plot.right, at), zero);
    }
    paintLabels(canvas);
  }

  static double _crisp(double at) => at.floorToDouble() + 0.5;

  void _paintBars(Canvas canvas) {
    for (final (i, rect) in _bars.indexed) {
      if (rect == null || rect.isEmpty) continue;
      final point = data.points[i], style = data.styleOf(point);
      if (data.isStacked) {
        paintFill(canvas, Path()..addRect(rect), rect, style, look);
        final length = _isBar ? rect.width : rect.height;
        if (length < 4) continue;
        final gap = Paint()
          ..color = look.surface
          ..strokeWidth = 1;
        _isBar
            ? canvas.drawLine(rect.topRight, rect.bottomRight, gap)
            : canvas.drawLine(rect.topLeft, rect.topRight, gap);
        continue;
      }
      final round = Radius.circular(math.min(3, math.min(rect.width, rect.height) / 3));
      final isUp = point.value! >= 0;
      paintFill(
        canvas,
        Path()..addRRect(
          _isBar
              ? RRect.fromRectAndCorners(
                  rect,
                  topRight: isUp ? round : Radius.zero,
                  bottomRight: isUp ? round : Radius.zero,
                  topLeft: isUp ? Radius.zero : round,
                  bottomLeft: isUp ? Radius.zero : round,
                )
              : RRect.fromRectAndCorners(
                  rect,
                  topLeft: isUp ? round : Radius.zero,
                  topRight: isUp ? round : Radius.zero,
                  bottomLeft: isUp ? Radius.zero : round,
                  bottomRight: isUp ? Radius.zero : round,
                ),
        ),
        rect,
        style,
        look,
      );
    }
  }

  void _paintLines(Canvas canvas) {
    if (data.kind == ChartKind.area) {
      for (final (i, parts) in runs.indexed) {
        final fill = Path();
        for (final part in parts) {
          fill.addPolygon([Offset(part.first.dx, baseline), ...part, Offset(part.last.dx, baseline)], true);
        }
        canvas.drawPath(fill, Paint()..color = look.colorOf(data.series[i].style).withValues(alpha: 0.16));
      }
    }
    for (final (i, parts) in runs.indexed) {
      paintLines(canvas, parts.where((part) => part.length > 1), data.series[i].style, look);
    }
    final gap = Paint()
      ..color = look.surface
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final (i, spots) in markers.indexed) {
      final style = data.series[i].style, fill = Paint()..color = look.colorOf(style);
      for (final spot in spots) {
        final path = markerPath(style.marker, spot, _markerRadius[i]);
        // Around small markers it would hide the line.
        if (_markerRadius[i] == _marker) canvas.drawPath(path, gap);
        canvas.drawPath(path, fill);
      }
    }
  }

  void _paintSpots(Canvas canvas) {
    final radius = data.points.length > 1000 ? 2.5 : 4.0;
    for (final (i, spot) in _spots.indexed) {
      final style = data.styleOf(data.points[i]), color = look.colorOf(style);
      final path = markerPath(style.marker, spot, radius);
      canvas
        ..drawPath(path, Paint()..color = color.withValues(alpha: 0.45))
        ..drawPath(
          path,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.25,
        );
    }
  }

  // Pointing.

  @override
  int? hit(Offset at) {
    if (data.points.isEmpty || !plot.inflate(8).contains(at)) return null;
    if (_isScatter) {
      var best = -1, distance = 24.0;
      for (final (i, spot) in _spots.indexed) {
        if ((spot - at).distance < distance) (best, distance) = (i, (spot - at).distance);
      }
      return best < 0 ? null : best;
    }
    final along = _isBar ? at.dy : at.dx;
    final isBars = _bars.isNotEmpty;
    var category = ((along - _alongStart) / _band).floor().clamp(0, data.categoryCount - 1);
    if (!isBars && data.isOnScale) {
      var low = 0, high = data.categoryCount - 1;
      while (low < high) {
        final middle = (low + high) ~/ 2;
        _placeAlong(middle) < along ? low = middle + 1 : high = middle;
      }
      category = low > 0 && along - _placeAlong(low - 1) < _placeAlong(low) - along ? low - 1 : low;
    }
    final (first, end) = data.pointsIn(category);
    var best = first, distance = double.infinity;
    for (var i = first; i < end; i++) {
      final spot = _spots[i];
      // Grouped bars are side by side, all others above each other.
      final double by;
      if (isBars && !data.isStacked) {
        by = (_isBar ? spot.dy - at.dy : spot.dx - at.dx).abs();
      } else {
        final rect = isBars ? _bars[i] : Rect.fromCenter(center: spot, width: 0, height: 0);
        by = rect == null || data.points[i].value == null
            ? double.maxFinite
            : _isBar
            ? math.max(0, math.max(rect.left - at.dx, at.dx - rect.right))
            : math.max(0, math.max(rect.top - at.dy, at.dy - rect.bottom));
      }
      if (by < distance) (best, distance) = (i, by);
    }
    return best;
  }

  double _placeAlong(int category) => _spots[data.pointsIn(category).$1].dx;

  @override
  Rect anchorOf(int point) =>
      _bars.isNotEmpty && _bars[point] != null ? _bars[point]! : Rect.fromCircle(center: _spots[point], radius: 4);

  @override
  Path ringOf(int point) => _bars.isNotEmpty
      ? (Path()..addRRect(RRect.fromRectAndRadius(anchorOf(point).inflate(3), const Radius.circular(4))))
      : (Path()..addOval(Rect.fromCircle(center: _spots[point], radius: 7)));

  @override
  Rect get frame => plot.inflate(4).intersect(super.frame);

  @override
  Rect areaOf(int category) {
    if (_isScatter) return Rect.fromCircle(center: _spots[category], radius: 6);
    if (_bars.isEmpty) {
      return Rect.fromLTRB(_placeAlong(category) - 4, plot.top, _placeAlong(category) + 4, plot.bottom);
    }
    final from = _alongStart + category * _band;
    return _isBar
        ? Rect.fromLTRB(plot.left, from, plot.right, from + _band)
        : Rect.fromLTRB(from, plot.top, from + _band, plot.bottom);
  }
}
