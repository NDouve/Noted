// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import '../../map_model.dart';
import 'map_pins.dart';

/// The colors and the text size a map is painted with, over whatever is under
/// it: it paints no background.
final class MapLook {
  const MapLook({
    required this.text,
    required this.halo,
    required this.selection,
    this.scaler = TextScaler.noScaling,
    this.fontFamily,
    this.fontFamilyFallback,
  });

  /// Over imagery, whatever the theme.
  static const MapLook imagery = MapLook(
    text: Color(0xFFFFFFFF),
    halo: Color(0xE6000000),
    selection: Color(0xFFFFD43B),
  );

  /// A label's letters, and the edge around them that keeps them readable over
  /// lines and pictures.
  final Color text;
  final Color halo;
  final Color selection;
  final TextScaler scaler;

  /// The app's typeface; null for the system's.
  final String? fontFamily;
  final List<String>? fontFamilyFallback;

  @override
  bool operator ==(Object other) =>
      other is MapLook &&
      other.text == text &&
      other.halo == halo &&
      other.selection == selection &&
      other.scaler == scaler &&
      other.fontFamily == fontFamily;

  @override
  int get hashCode => Object.hash(text, halo, selection, scaler, fontFamily);
}

/// How wide the edge around a label's letters is, on each side.
const double mapHaloWidth = 2;

/// A label's letters laid out: their edge with [stroke], else the letters.
TextPainter mapLabelWords(String text, MapLook look, Paint? stroke) => TextPainter(
  text: TextSpan(
    text: text,
    style: TextStyle(
      fontSize: 12,
      fontFamily: look.fontFamily,
      fontFamilyFallback: look.fontFamilyFallback,
      color: stroke == null ? look.text : null,
      foreground: stroke,
    ),
  ),
  textDirection: TextDirection.ltr,
  textScaler: look.scaler,
  maxLines: 1,
)..layout();

/// The room a label takes, its edge with it.
({double width, double height}) measureMapLabel(String text, MapLook look) {
  final words = mapLabelWords(text, look, null);
  final size = (width: words.width + 2 * mapHaloWidth, height: words.height + 2 * mapHaloWidth);
  words.dispose();
  return size;
}

/// What a label's edge is stroked with.
Paint mapHaloPaint(MapLook look) => Paint()
  ..style = PaintingStyle.stroke
  ..strokeWidth = 2 * mapHaloWidth
  ..strokeJoin = StrokeJoin.round
  ..color = look.halo;

void paintMapLabels(Canvas canvas, List<MapLabel> labels, MapLook look) {
  final stroke = mapHaloPaint(look);
  for (final label in labels) {
    for (final edge in [stroke, null]) {
      final words = mapLabelWords(label.text, look, edge);
      words
        ..paint(canvas, Offset(label.x - words.width / 2, label.y - words.height / 2))
        ..dispose();
    }
  }
}

/// Paints what a [MapDrawJob] gives. A shape can reach it over several steps,
/// each with another [canvas]; [flush] ends a step.
final class MapCanvasSink implements MapDrawSink {
  MapCanvasSink([this.selection]);

  /// With a look, everything is painted as the selected feature, whatever its
  /// own style.
  final MapLook? selection;

  /// A selection is drawn in two passes over the feature, the fill and the halos
  /// first, so that no piece's halo covers another piece's stroke.
  bool isOver = false;

  Canvas? canvas;

  /// Calls made to a canvas, for the tests that count work.
  int calls = 0;

  Path? _path;
  late MapStyle _style;
  late MapFeatureKind _kind;
  bool _fillOnly = false;
  PathFillType _fillType = PathFillType.evenOdd;

  // How long the path is, and where it ends, to stroke a long line in pieces.
  int _points = 0;
  double _x = 0, _y = 0;

  /// The most points a path had, for the tests.
  int longest = 0;

  // Dots of one color and size go to the canvas together.
  static const int _most = 512;
  final Float32List _dots = Float32List(2 * _most);
  int _count = 0;
  int _color = 0;
  double _size = 0;

  @override
  void begin(MapStyle style, MapFeatureKind kind, {bool fillOnly = false, bool byWinding = false}) {
    flush();
    _style = style;
    _kind = kind;
    _fillOnly = fillOnly;
    _fillType = byWinding ? PathFillType.nonZero : PathFillType.evenOdd;
    _newPath();
  }

  void _newPath() {
    _path = Path()..fillType = _fillType;
    _points = 0;
  }

  void _add(double x, double y) {
    _x = x;
    _y = y;
    if (++_points > longest) longest = _points;
  }

  @override
  void moveTo(double x, double y) {
    _path!.moveTo(x, y);
    _add(x, y);
  }

  @override
  void lineTo(double x, double y) {
    // Only a line can be cut in two: an area is filled whole.
    if (_kind == MapFeatureKind.line && _points >= mapPathMost) {
      final fromX = _x, fromY = _y;
      _draw();
      _newPath();
      moveTo(fromX, fromY);
    }
    _path!.lineTo(x, y);
    _add(x, y);
  }

  @override
  void close() => _path!.close();

  @override
  void end() {
    _draw();
    _path = null;
  }

  void _draw() {
    final path = _path!, canvas = this.canvas!;
    final area = _kind == MapFeatureKind.polygon;
    final selection = this.selection;
    if (selection != null) {
      if (area && !isOver) {
        canvas.drawPath(path, Paint()..color = selection.selection.withValues(alpha: 0.25));
        calls++;
      }
      if (_fillOnly) return;
      canvas.drawPath(
        path,
        isOver ? _stroke(selection.selection, _style.width + 2) : _stroke(selection.halo, _style.width + 6),
      );
      calls++;
      return;
    }
    if (area && _style.fill >> 24 != 0) {
      canvas.drawPath(path, Paint()..color = Color(_style.fill));
      calls++;
    }
    if (_fillOnly) return;
    if (_style.line >> 24 != 0) {
      canvas.drawPath(path, _stroke(Color(_style.line), _style.width));
      calls++;
    } else if (area && _style.fill >> 24 != 0 && path.getBounds().shortestSide < 1.5) {
      // Without an outline, an area as thin as this would not show at all.
      canvas.drawPath(path, _stroke(Color(0xFF000000 | _style.fill), 1));
      calls++;
    }
  }

  static Paint _stroke(Color color, double width) => Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeJoin = StrokeJoin.round
    ..strokeCap = StrokeCap.round;

  @override
  void dot(double x, double y, MapStyle style, MapFeatureKind kind) {
    // A shape too small to have one is no bigger than its line.
    final size = kind == MapFeatureKind.point ? math.max(6.0, 2 * style.width + 2) : math.max(2.0, style.width);
    final selection = this.selection;
    if (selection != null) {
      final at = Offset(x, y);
      canvas!.drawCircle(at, size / 2 + 3, isOver ? _stroke(selection.selection, 3) : _stroke(selection.halo, 5));
      calls++;
      return;
    }
    final color = MapSceneLayer.dotColor(style, kind);
    if (color == 0) return;
    if (_count == _most || color != _color || size != _size) flush();
    _color = color;
    _size = size;
    _dots[2 * _count] = x;
    _dots[2 * _count + 1] = y;
    _count++;
  }

  /// Paints the dots that wait.
  void flush() {
    if (_count == 0) return;
    canvas!.drawRawPoints(
      ui.PointMode.points,
      Float32List.sublistView(_dots, 0, 2 * _count),
      _stroke(Color(_color), _size),
    );
    calls++;
    _count = 0;
  }
}

/// Paints the whole view at once from what is held, the [pins] over the
/// layers, for a picture that is exported. Whether a label was left out for
/// want of room.
bool paintMapNow(
  Canvas canvas,
  MapCamera camera,
  List<MapSceneLayer> layers,
  MapLook look, {
  List<MapPin> pins = const [],
}) {
  if (camera.isEmpty) return false;
  canvas
    ..save()
    ..clipRect(Offset.zero & Size(camera.width, camera.height));
  final sink = MapCanvasSink()..canvas = canvas;
  final draw = MapDrawJob(camera, layers);
  while (!draw.step(1 << 30, sink)) {}
  sink.flush();
  final labels = MapLabelJob(camera, layers, (text) => measureMapLabel(text, look));
  while (!labels.step(1 << 30)) {}
  paintMapLabels(canvas, labels.placed, look);
  final words = MapPinWords();
  final isPinLeftOut = paintMapPins(canvas, camera, pins, look, words);
  words.dispose();
  canvas.restore();
  return labels.isLeftOut || isPinLeftOut;
}
