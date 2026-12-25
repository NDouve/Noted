// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

import '../../plan_model.dart';
import 'plan_frame.dart';
import 'plan_image_loader.dart';
import 'plan_look.dart';
import 'plan_scene.dart';
import 'plan_strokes.dart';
import 'plan_symbols.dart';
import 'plan_viewport.dart';

/// Lines of the grid closer than this are left out.
const double closestGridLines = 8;

/// Paints [picture] where [image] is in [view].
void paintPlanImage(Canvas canvas, PlanViewport view, PlanImage image, ui.Image picture, {double? opacity}) {
  final at = view.toScreen(image.at), pixel = image.metersPerPixel * view.scale;
  canvas
    ..save()
    ..translate(at.dx, at.dy)
    // Up on the screen is down on the plan.
    ..rotate(-image.angle * math.pi / 180)
    ..drawImageRect(
      picture,
      Rect.fromLTWH(0, 0, picture.width.toDouble(), picture.height.toDouble()),
      Rect.fromLTWH(0, 0, image.width * pixel, image.height * pixel),
      Paint()
        ..color = Color.fromRGBO(0, 0, 0, opacity ?? image.opacity)
        ..filterQuality = FilterQuality.medium,
    )
    ..restore();
}

/// The four sides of [image] in [view].
Path planImageOutline(PlanViewport view, PlanImage image) =>
    Path()..addPolygon([for (final corner in image.corners) view.toScreen(corner)], true);

/// How much of the grid shows over an image.
const double gridOverImage = 0.2;

/// Paints one view of a plan.
final class PlanPainter extends CustomPainter {
  PlanPainter(this.frame, {required this.showGrid, this.picture, this.pictureState = PlanImageState.none});

  /// How many items, and straight pieces of lines, the last paint drew, for the
  /// tests that count work.
  static int painted = 0;
  static int pieces = 0;

  static const double _line = 1.5;

  final PlanFrame frame;
  final bool showGrid;

  /// The picture of the tracing image, and why it is null.
  final ui.Image? picture;
  final PlanImageState pictureState;

  PlanLook get _look => frame.look;
  PlanViewport get _view => frame.viewport;

  @override
  void paint(Canvas canvas, Size size) {
    painted = pieces = 0;
    if (size.isEmpty) return;
    final area = Offset.zero & size;
    canvas
      ..save()
      ..clipRect(area)
      ..drawRect(area, Paint()..color = _look.background);
    final image = frame.scene.image, picture = this.picture;
    if (image != null && picture != null) paintPlanImage(canvas, _view, image, picture);
    final outline = image == null ? null : planImageOutline(_view, image);
    if (showGrid) _grid(canvas, size, picture == null ? null : outline);
    if (picture == null && outline != null && pictureState.text != null) {
      canvas.drawPath(
        outline,
        Paint()
          ..color = _look.muted
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
    }

    final hasPicture = image != null && picture != null;
    final marks = PlanStrokes(area), lines = PlanStrokes(area, casing: hasPicture ? _look.background : null);
    final pins = <PinShape>[];
    for (final shape in frame.shapes) {
      painted++;
      switch (shape) {
        case WallShape():
          _wall(lines, shape);
        case OpeningShape():
          _opening(lines, shape);
        case SymbolShape():
          _symbol(lines, shape);
        case UnusableShape():
          _unusable(lines, shape);
        case PinShape():
          pins.add(shape);
        case RoomShape():
          break;
      }
    }
    lines.paintCasings(canvas);
    for (final shape in frame.shapes) {
      if (frame.marks.isSelected(shape)) _mark(canvas, marks, shape);
    }
    marks.paint(canvas);
    lines.paint(canvas);
    for (final pin in pins) {
      _pin(canvas, pin, isCased: hasPicture);
    }
    for (final label in frame.labels) {
      _label(canvas, label);
    }
    for (final (:shape, :center) in frame.signs) {
      _sign(canvas, center, planSignSize, _color(shape), _look.background);
    }
    if (picture == null && outline != null) _whyNoPicture(canvas, area, outline);
    pieces += marks.pieces + lines.pieces;
    canvas.restore();
  }

  Color _color(PlanShape shape) => frame.marks.isSelected(shape)
      ? _look.accent
      : shape.needsRepair
      ? _look.error
      : _look.text;

  PlanPen _pen(PlanShape shape, double width, [PlanPattern pattern = PlanPattern.solid]) =>
      PlanPen(_color(shape), width, shape.needsRepair ? PlanPattern.problem : pattern);

  PlanPen _wallPen(PlanShape shape) =>
      PlanPen(_color(shape), frame.wallWidth, shape.needsRepair ? PlanPattern.problem : PlanPattern.solid, 2);

  /// Why an image has no picture, over everything, on the top edge of what shows
  /// of its [outline]: there it hides the least of the drawing.
  void _whyNoPicture(Canvas canvas, Rect area, Path outline) {
    final text = pictureState.text, shown = outline.getBounds().intersect(area);
    if (text == null) return;
    if (shown.width <= 0 || shown.height <= 0) return;
    final words = TextPainter(
      text: TextSpan(text: text, style: _look.style(PlanTextKind.note, PlanTone.muted)),
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.center,
      textScaler: _look.scaler,
    )..layout(maxWidth: math.max(0, area.width - 16));
    final room = area.deflate(4), half = Offset(words.width / 2, words.height / 2);
    if (room.width >= words.width && room.height >= words.height) {
      final at = Offset(
        shown.center.dx.clamp(room.left + half.dx, room.right - half.dx),
        (shown.top - half.dy - 8).clamp(room.top + half.dy, room.bottom - half.dy),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: at, width: words.width, height: words.height).inflate(3),
          const Radius.circular(4),
        ),
        Paint()..color = _look.background,
      );
      words.paint(canvas, at - half);
    }
    words.dispose();
  }

  /// The grid, which is fainter in [image] than around it.
  void _grid(Canvas canvas, Size size, Path? image) {
    final units = frame.scene.data.units;
    var step = units.grid;
    // To half a meter and a meter, or a foot and ten, and on.
    for (var i = 0; step * _view.scale < closestGridLines; i++) {
      step *= i.isEven == (units == PlanUnits.metric) ? 5 : 2;
    }
    final area = _view.planRect(Offset.zero & size);
    final lines = PlanStrokes(Offset.zero & size), pen = PlanPen(_look.grid, 1);
    for (var i = (area.left / step).ceil(); i * step <= area.right; i++) {
      final x = _view.toScreen(PlanPoint(i * step, 0)).dx;
      lines.line(Offset(x, 0), Offset(x, size.height), pen);
    }
    for (var i = (area.top / step).ceil(); i * step <= area.bottom; i++) {
      final y = _view.toScreen(PlanPoint(0, i * step)).dy;
      lines.line(Offset(0, y), Offset(size.width, y), pen);
    }
    pieces += lines.pieces;
    if (image == null) return lines.paint(canvas);
    canvas
      ..save()
      ..clipPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(Offset.zero & size)
          ..addPath(image, Offset.zero),
      );
    lines.paint(canvas);
    canvas
      ..restore()
      ..save()
      ..clipPath(image)
      ..saveLayer(Offset.zero & size, Paint()..color = const Color(0xFF000000).withValues(alpha: gridOverImage));
    lines.paint(canvas);
    canvas
      ..restore()
      ..restore();
  }

  /// Behind an item that is selected.
  void _mark(Canvas canvas, PlanStrokes lines, PlanShape shape) {
    void line(PlanPoint a, PlanPoint b, double width) =>
        lines.line(_view.toScreen(a), _view.toScreen(b), PlanPen(_look.accentSoft, width));
    switch (shape) {
      case WallShape(:final wall):
        line(wall.a, wall.b, frame.wallWidth + 10);
      case OpeningShape(:final near, :final far):
        line(near, far, frame.wallWidth + 10);
      case SymbolShape():
        final corners = [
          for (final corner in const [Offset(-0.5, -0.5), Offset(0.5, -0.5), Offset(0.5, 0.5), Offset(-0.5, 0.5)])
            _view.toScreen(shape.at(corner)),
        ];
        canvas
          ..drawPath(Path()..addPolygon(corners, true), Paint()..color = _look.accentSoft)
          ..drawPath(
            Path()..addPolygon(corners, true),
            Paint()
              ..color = _look.accentSoft
              ..style = PaintingStyle.stroke
              ..strokeWidth = 10
              ..strokeJoin = StrokeJoin.round,
          );
      case RoomShape(:final face?):
        canvas.drawPath(
          Path()..addPolygon([for (final point in face.points) _view.toScreen(point)], true),
          Paint()..color = _look.accentSoft,
        );
      case RoomShape():
        break;
      case PinShape(:final pin):
        canvas.drawCircle(
          _view.toScreen(pin.at) - Offset(0, frame.pinHeight * 0.65),
          frame.pinHeight * 0.65,
          Paint()..color = _look.accentSoft,
        );
      case UnusableShape(:final points):
        canvas.drawCircle(_view.toScreen(points.first), 14, Paint()..color = _look.accentSoft);
    }
  }

  void _wall(PlanStrokes lines, WallShape shape) {
    final wall = shape.wall, pen = _wallPen(shape);
    for (final (:from, :to) in shape.solid) {
      lines.line(_view.toScreen(wall.pointAt(from)), _view.toScreen(wall.pointAt(to)), pen);
    }
    // Round ends close the corners.
    if (shape.needsRepair) return;
    lines
      ..dot(_view.toScreen(wall.a), pen)
      ..dot(_view.toScreen(wall.b), pen);
  }

  void _opening(PlanStrokes lines, OpeningShape shape) {
    final near = _view.toScreen(shape.near), far = _view.toScreen(shape.far);
    final length = (far - near).distance;
    if (length == 0) return;
    final pen = _pen(shape, _line);
    final across = Offset(near.dy - far.dy, far.dx - near.dx) / length * (frame.wallWidth / 2);
    lines
      ..line(near - across, near + across, pen)
      ..line(far - across, far + across, pen);
    final leafEnd = shape.leafEnd;
    if (leafEnd == null) {
      // Two panes.
      lines
        ..line(near - across, far - across, pen)
        ..line(near + across, far + across, pen);
      return;
    }
    final hinge = _view.toScreen(shape.hinge), latch = _view.toScreen(shape.latch);
    final open = _view.toScreen(leafEnd) - hinge, closed = latch - hinge;
    // Within 0.05 pixels of round, and never without end.
    final steps = (2.5 * math.sqrt(length)).ceil().clamp(4, 96);
    lines
      ..line(hinge, hinge + open, _pen(shape, 2.5))
      ..path([
        for (var i = 0; i <= steps; i++)
          hinge + closed * math.cos(i / steps * math.pi / 2) + open * math.sin(i / steps * math.pi / 2),
      ], pen);
  }

  void _symbol(PlanStrokes lines, SymbolShape shape) {
    final size = math.max(shape.symbol.width, shape.symbol.height) * _view.scale;
    if (size < 2) return lines.dot(_view.toScreen(shape.symbol.at), PlanPen(_color(shape), 2));
    List<Offset> onScreen(List<Offset> line) => [for (final point in line) _view.toScreen(shape.at(point))];
    final shapeLines = symbolLines(shape.symbol.kind), pattern = frame.patternOf(shape);
    for (final line in shapeLines.outline) {
      lines.path(onScreen(line), _pen(shape, _line, pattern));
    }
    if (frame.isSmall(shape)) return;
    for (final line in shapeLines.details) {
      lines.path(onScreen(line), PlanPen(_color(shape), 1));
    }
  }

  /// A crossed square where the entry can be read, and the line of a wall.
  void _unusable(PlanStrokes lines, UnusableShape shape) {
    final points = [for (final point in shape.points) _view.toScreen(point)];
    // Without the mark it is as any other wall.
    if (!shape.needsRepair) {
      final pen = _wallPen(shape);
      lines.path(points, pen);
      for (final point in points) {
        lines.dot(point, pen);
      }
      return;
    }
    lines.path(points, _pen(shape, 2));
    final box = Rect.fromCenter(center: points.first, width: planMarkerSize, height: planMarkerSize);
    final pen = PlanPen(_color(shape), _line);
    lines
      ..path([box.topLeft, box.topRight, box.bottomRight, box.bottomLeft, box.topLeft], pen)
      ..line(box.topLeft, box.bottomRight, pen)
      ..line(box.topRight, box.bottomLeft, pen);
  }

  void _pin(Canvas canvas, PinShape shape, {required bool isCased}) {
    final tip = _view.toScreen(shape.pin.at);
    final height = frame.pinHeight;
    final (path, head: head, radius: radius) = pinOutline(tip, height);
    // Selected, it differs by more than its color.
    if (frame.marks.isSelected(shape)) {
      if (isCased) {
        canvas.drawCircle(
          head,
          radius + height / 16 + 2,
          Paint()
            ..color = _look.background
            ..style = PaintingStyle.stroke
            ..strokeWidth = 5,
        );
      }
      canvas.drawCircle(
        head,
        radius + height / 16 + 2,
        Paint()
          ..color = _look.accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }
    canvas
      ..drawPath(
        path,
        Paint()
          ..color = _look.background
          ..style = PaintingStyle.stroke
          ..strokeWidth = isCased ? math.max(3, height / 8) : height / 8,
      )
      ..drawPath(path, Paint()..color = _color(shape))
      ..drawCircle(head, radius * 0.4, Paint()..color = _look.background);
  }

  /// A triangle with an exclamation mark.
  void _sign(Canvas canvas, Offset center, double size, Color color, Color background) {
    final half = size / 2 - 1;
    final triangle = Path()
      ..moveTo(center.dx, center.dy - half)
      ..lineTo(center.dx + half, center.dy + half * 0.8)
      ..lineTo(center.dx - half, center.dy + half * 0.8)
      ..close();
    Paint stroke(Color color, double width) => Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    canvas
      ..drawPath(triangle, stroke(background, 5))
      ..drawPath(triangle, stroke(color, 2))
      ..drawPath(triangle, Paint()..color = color)
      ..drawLine(center + Offset(0, -half * 0.35), center + Offset(0, half * 0.15), stroke(background, size / 9))
      ..drawCircle(center + Offset(0, half * 0.55), size / 16, Paint()..color = background);
  }

  void _label(Canvas canvas, PlacedLabel label) {
    final background = label.isSelected ? _look.accentSoft : _look.background;
    canvas.drawRRect(RRect.fromRectAndRadius(label.rect, const Radius.circular(4)), Paint()..color = background);
    var y = label.rect.top;
    for (final (i, line) in label.lines.indexed) {
      final signWidth = i == 0 ? label.signWidth : 0.0;
      final left = label.rect.center.dx - (line.width + signWidth) / 2;
      if (signWidth > 0) {
        final color = line.text!.style!.color!;
        _sign(canvas, Offset(left + signWidth / 2 - 1.5, y + line.height / 2), signWidth * 0.8, color, background);
      }
      line.paint(canvas, Offset(left + signWidth, y));
      y += line.height;
    }
  }

  @override
  bool shouldRepaint(PlanPainter oldDelegate) =>
      !identical(oldDelegate.frame, frame) ||
      oldDelegate.showGrid != showGrid ||
      !identical(oldDelegate.picture, picture) ||
      oldDelegate.pictureState != pictureState;
}
