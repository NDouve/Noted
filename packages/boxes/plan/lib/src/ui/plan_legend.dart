// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/rendering.dart';

import '../../plan_model.dart';
import '../model/plan_limits.dart' show groupedCount;
import '../model/plan_units.dart' show fixed, metersPerFoot;
import 'plan_look.dart';
import 'plan_strokes.dart';

/// A layer and its name, or another text.
typedef _Entry = (PlanLayer?, TextPainter);

/// How much of the legend has room.
enum PlanLegendContent {
  all,

  /// Not the layers.
  scale,

  none,
}

/// A length for a scale bar, and its text: 1, 2 or 5 of a power of ten.
typedef PlanScaleBar = ({double meters, String text});

/// The longest bar of at most [most] meters.
PlanScaleBar scaleBar(double most, PlanUnits units) {
  final unit = units == PlanUnits.metric ? 1.0 : metersPerFoot;
  final power = (math.log(most / unit) / math.ln10).floor();
  final step = math.pow(10, power).toDouble();
  // The logarithm of a power of ten can be a hair short.
  final count = [10, 5, 2].map((count) => count * step).firstWhere((count) => count <= most / unit, orElse: () => step);
  final number = count < 1 ? fixed(count, -power) : groupedCount(count.round());
  return (meters: count * unit, text: '$number ${units == PlanUnits.metric ? 'm' : 'ft'}');
}

/// What the legend goes by in the drawing above it: its pixels to a meter,
/// whether it has an area, and the layers with something drawn in their pattern.
typedef PlanLegendView = ({double scale, bool showsAreas, Set<PlanLayer> patterned});

/// The lines under an exported plan: its scale, what its areas are, and the
/// layers it shows.
final class PlanLegend {
  /// In a picture of [size], of which it takes no more than half of the height,
  /// with something on [layers].
  PlanLegend(this._data, this._look, Size size, {required Set<PlanLayer> layers}) : _width = size.width - 2 * _side {
    // A room is smaller inside its walls.
    final hasAreas =
        _data.layer(PlanLayer.structure).visible && _data.analysis.faceOfRoom.values.any((face) => face.area != null);
    // Room for any text the bar can have: its length isn't known yet.
    final widest = _data.scaled ? _bar + _gap + _text('500,000 ft').width : _text(_unscaled).width;
    for (final content in PlanLegendContent.values) {
      if (content == PlanLegendContent.none) break;
      _entries = [
        if (hasAreas) (null, _text('Centerline areas')),
        if (content == PlanLegendContent.all)
          for (final layer in PlanLayer.values)
            if (layers.contains(layer)) (layer, _text('${layer.name[0].toUpperCase()}${layer.name.substring(1)}')),
      ];
      final widths = _widths(widest, _entries, PlanLayer.values.toSet());
      final height = _heightOf(widths);
      if (widths.any((width) => width > _width) || height > size.height / 2) continue;
      this.content = content;
      this.height = height;
      return;
    }
    content = PlanLegendContent.none;
    height = 0;
  }

  static const String _unscaled = 'Unscaled';

  static const double _side = 12;
  static const double _above = 6;
  static const double _between = 16;
  static const double _gap = 6;
  static const double _sample = 24;

  /// The longest a scale bar is.
  static const double _bar = 100;

  final PlanData _data;
  final PlanLook _look;
  final double _width;
  final List<TextPainter> _texts = [];
  List<_Entry> _entries = const [];

  late final PlanLegendContent content;

  /// The most it takes, whatever the drawing; 0 when nothing of it has room.
  late final double height;

  late final double _rowHeight = _text(_unscaled).height + 4;

  TextPainter _text(String text) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: _look.style(PlanTextKind.note, PlanTone.normal)),
      textDirection: TextDirection.ltr,
      textScaler: _look.scaler,
      maxLines: 1,
    )..layout();
    _texts.add(painter);
    return painter;
  }

  static List<double> _widths(double scale, List<_Entry> entries, Set<PlanLayer> patterned) => [
    scale,
    for (final (layer, text) in entries) (patterned.contains(layer) ? _sample + _gap : 0) + text.width,
  ];

  double _heightOf(List<double> widths) => _places(widths).last.dy + _rowHeight + 2 * _above;

  /// Where each entry starts, from left to right and then in the next row.
  List<Offset> _places(List<double> widths) {
    final places = <Offset>[];
    var x = 0.0, y = 0.0;
    for (final width in widths) {
      if (x > 0 && x + width > _width) {
        x = 0;
        y += _rowHeight;
      }
      places.add(Offset(x, y));
      x += width + _between;
    }
    return places;
  }

  /// The bar for a plan at [scale] pixels to a meter; null without a scale.
  PlanScaleBar? barAt(double scale) => _data.scaled ? scaleBar(_bar / scale, _data.units) : null;

  List<_Entry> _entriesIn(PlanLegendView view) => [
    for (final entry in _entries)
      if (view.showsAreas || entry.$1 != null) entry,
  ];

  double _barWidth(PlanScaleBar? bar, double scale) => bar == null ? 0 : bar.meters * scale + _gap;

  /// What it takes under [view].
  double heightIn(PlanLegendView view) {
    if (content == PlanLegendContent.none) return 0;
    final bar = barAt(view.scale), text = _text(bar?.text ?? _unscaled);
    return _heightOf(_widths(_barWidth(bar, view.scale) + text.width, _entriesIn(view), view.patterned));
  }

  /// What it says under [view].
  List<String> textsIn(PlanLegendView view) => [
    if (content != PlanLegendContent.none) ...[
      barAt(view.scale)?.text ?? _unscaled,
      for (final (_, text) in _entriesIn(view)) text.plainText,
    ],
  ];

  void paint(Canvas canvas, Size size, PlanLegendView view) {
    canvas.drawRect(Offset.zero & size, Paint()..color = _look.background);
    if (content == PlanLegendContent.none) return;
    final bar = barAt(view.scale), text = _text(bar?.text ?? _unscaled), entries = _entriesIn(view);
    final before = _barWidth(bar, view.scale);
    final strokes = PlanStrokes(Offset.zero & size), pen = PlanPen(_look.text, 1.5);
    void write(TextPainter text, Offset middle) => text.paint(canvas, middle - Offset(0, text.height / 2));

    final places = _places(_widths(before + text.width, entries, view.patterned));
    Offset at(int entry) => places[entry] + Offset(_side, _above + _rowHeight / 2);
    if (bar != null) {
      final length = before - _gap;
      strokes.line(at(0), at(0) + Offset(length, 0), pen);
      for (final end in [at(0), at(0) + Offset(length, 0)]) {
        strokes.line(end - const Offset(0, 4), end + const Offset(0, 4), pen);
      }
    }
    write(text, at(0) + Offset(before, 0));
    for (final (i, (layer, text)) in entries.indexed) {
      final start = at(i + 1), hasSample = view.patterned.contains(layer);
      if (layer != null && hasSample) {
        final width = layer == PlanLayer.structure ? 4.0 : 1.5;
        strokes.line(start, start + const Offset(_sample, 0), PlanPen(_look.text, width, PlanPattern.of(layer)));
      }
      write(text, start + Offset(hasSample ? _sample + _gap : 0, 0));
    }
    strokes.paint(canvas);
  }

  void dispose() {
    for (final text in _texts) {
      text.dispose();
    }
    _texts.clear();
  }
}

final class PlanLegendPainter extends CustomPainter {
  const PlanLegendPainter(this.legend, this.view);

  final PlanLegend legend;

  final PlanLegendView view;

  @override
  void paint(Canvas canvas, Size size) => legend.paint(canvas, size, view);

  @override
  bool shouldRepaint(PlanLegendPainter oldDelegate) =>
      !identical(oldDelegate.legend, legend) || oldDelegate.view != view;
}
