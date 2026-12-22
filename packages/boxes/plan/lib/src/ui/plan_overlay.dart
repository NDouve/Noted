// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/rendering.dart';

import '../../plan_model.dart';
import '../model/plan_geometry.dart' show normalizeAngle;
import 'active_plan.dart';
import 'plan_frame.dart';
import 'plan_hits.dart';
import 'plan_look.dart';
import 'plan_machine.dart';
import 'plan_preview.dart';
import 'plan_scene.dart';
import 'plan_strokes.dart';
import 'plan_symbols.dart';
import 'plan_viewport.dart';

/// Paints what follows the pointer over the plan: the item under it, the
/// handles, and the preview. The plan itself isn't painted for a move.
final class PlanOverlayPainter extends CustomPainter {
  PlanOverlayPainter(this.plan, this.frame, this.texts) : super(repaint: plan.input);

  /// How many were painted, for the tests that count work.
  static int paints = 0;

  static const double _line = 1.5;

  final ActivePlan plan;
  final PlanFrame frame;
  final PlanTexts texts;

  PlanLook get _look => frame.look;
  PlanViewport get _view => frame.viewport;

  @override
  void paint(Canvas canvas, Size size) {
    paints++;
    if (size.isEmpty) return;
    canvas
      ..save()
      ..clipRect(Offset.zero & size);
    final input = plan.input, preview = input.preview;
    if (preview is! DragPreview && preview is! MarqueePreview) {
      if (input.hovered case final shape? when !frame.marks.isSelected(shape)) _hover(canvas, shape);
      _handles(canvas);
    }
    if (preview != null) _preview(canvas, size, preview);
    canvas.restore();
  }

  Paint _stroke(Color color, double width) => Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;

  void _hover(Canvas canvas, PlanShape shape) {
    final pen = _stroke(_look.accent, _line), out = frame.wallWidth / 2 + 4;
    void around(PlanPoint from, PlanPoint to) {
      final area = Offset.zero & _view.size;
      final part = clipSegment(_view.toScreen(from), _view.toScreen(to), area.inflate(50));
      if (part == null) return;
      final all = _view.toScreen(to) - _view.toScreen(from);
      final a = _view.toScreen(from) + all * part.$1, along = all * (part.$2 - part.$1);
      canvas
        ..save()
        ..translate(a.dx, a.dy)
        ..rotate(along.direction)
        ..drawRRect(RRect.fromLTRBR(-out, -out, along.distance + out, out, Radius.circular(out)), pen)
        ..restore();
    }

    switch (shape) {
      case WallShape(:final wall):
        around(wall.a, wall.b);
      case OpeningShape(:final near, :final far):
        around(near, far);
      case SymbolShape():
        canvas.drawPath(
          Path()..addPolygon([
            for (final corner in const [Offset(-0.5, -0.5), Offset(0.5, -0.5), Offset(0.5, 0.5), Offset(-0.5, 0.5)])
              _view.toScreen(shape.at(corner)),
          ], true),
          _stroke(_look.accent, 3),
        );
      case RoomShape():
        for (final label in frame.labels) {
          if (identical(label.shape, shape)) canvas.drawRect(label.rect.inflate(2), pen);
        }
      case PinShape() || UnusableShape():
        canvas.drawRRect(RRect.fromRectAndRadius(frame.drawnRect(shape).inflate(3), const Radius.circular(4)), pen);
    }
  }

  void _handles(Canvas canvas) {
    final handles = plan.input.handles();
    if (handles.isEmpty) return;
    if (handles[PlanHandle.turn] case final turn?) {
      final box = frame.screenRect(plan.selectionBounds!);
      PlanStrokes(Offset.zero & _view.size)
        ..path([
          box.topLeft,
          box.topRight,
          box.bottomRight,
          box.bottomLeft,
          box.topLeft,
        ], PlanPen(_look.accent, 1, PlanPattern.dashed))
        ..line(turn.dy > box.bottom ? box.bottomCenter : box.topCenter, turn, PlanPen(_look.accent, 1))
        ..paint(canvas);
    }
    final size = plan.isTouch ? 16.0 : 10.0;
    handles.forEach((handle, at) {
      final fill = Paint()..color = _look.background, line = _stroke(_look.accent, 2);
      if (handle == PlanHandle.turn) {
        canvas
          ..drawCircle(at, size / 2 + 1, fill)
          ..drawCircle(at, size / 2 + 1, line);
      } else {
        final box = Rect.fromCenter(center: at, width: size, height: size);
        canvas
          ..drawRect(box, fill)
          ..drawRect(box, line);
      }
    });
  }

  void _preview(Canvas canvas, Size size, PlanPreview preview) {
    final labels = plan.data.labels;
    switch (preview) {
      case SpotPreview(:final at):
        _spot(canvas, at);
        _bubble(canvas, size, _view.toScreen(at.point), [?snapName(at.kind)]);
      case LinePreview(:final from, :final to):
        _lineOf(canvas, preview);
        final typed = plan.input.typed;
        final end = to?.point ?? from, length = from.distanceTo(end);
        final angle = angleLabel(normalizeAngle(degreesOf(from, end)));
        final words = typed == null
            ? [if (length > 0) '${labels.length(length)} · $angle', if (to != null) ?snapName(to.kind)]
            : [
                _typed('Length', typed.length, labels.length(length), isOpen: !typed.isAngle),
                _typed('Angle', typed.angle, angle, isOpen: typed.isAngle),
              ];
        _bubble(canvas, size, _view.toScreen(end), words, isProblem: preview.isRefused);
      case OpeningPreview():
        _opening(canvas, preview);
        _bubble(canvas, size, _view.toScreen(preview.wall.pointAt(preview.offset + preview.kind.width / 2)), [
          if (preview.isPending)
            'Tap again to place'
          else if (preview.refusal == null)
            '${labels.length(preview.offset)} from the end'
          else
            'Doesn\'t fit here',
        ], isProblem: preview.refusal != null);
      case FacePreview(:final face):
        final path = Path()..addPolygon([for (final point in face.points) _view.toScreen(point)], true);
        canvas.drawPath(path, _stroke(_look.accent, 3));
        _bubble(canvas, size, _view.toScreen(face.labelPoint), [plan.metricsOf(face)], isProblem: face.ambiguous);
      case SymbolPreview(:final at):
        final path = Path();
        for (final line in symbolLines(preview.kind).outline) {
          path.addPolygon([for (final unit in line) _view.toScreen(preview.pointAt(unit))], false);
        }
        canvas.drawPath(path, _stroke(_look.accent, 2));
        _spot(canvas, at);
        _bubble(canvas, size, _view.toScreen(at.point), [?snapName(at.kind)]);
      case MarqueePreview(:final area):
        PlanStrokes(Offset.zero & _view.size)
          ..path([
            for (final (x, y) in [
              (area.left, area.top),
              (area.right, area.top),
              (area.right, area.bottom),
              (area.left, area.bottom),
              (area.left, area.top),
            ])
              _view.toScreen(PlanPoint(x, y)),
          ], PlanPen(_look.accent, _line, PlanPattern.dashed))
          ..paint(canvas);
      case DragPreview():
        _drag(canvas, size, preview);
    }
  }

  /// What is typed, with a caret; [now] while nothing is.
  static String _typed(String name, String text, String now, {required bool isOpen}) =>
      '$name: ${text.isEmpty && !isOpen ? now : text}${isOpen ? '|' : ''}';

  void _lineOf(Canvas canvas, LinePreview preview) {
    final from = _view.toScreen(preview.from), to = preview.to;
    if (to != null) {
      final end = _view.toScreen(to.point);
      final pen = preview.isRefused
          ? PlanPen(_look.error, 2.5, PlanPattern.problem)
          : PlanPen(_look.accent, preview.isMeasure ? 2 : frame.wallWidth);
      PlanStrokes(Offset.zero & _view.size)
        ..line(from, end, pen)
        ..paint(canvas);
    }
    canvas
      ..drawCircle(from, 5, Paint()..color = _look.background)
      ..drawCircle(from, 5, _stroke(_look.accent, 2));
    if (to != null) _spot(canvas, to);
  }

  void _opening(Canvas canvas, OpeningPreview preview) {
    final color = preview.refusal == null ? _look.accent : _look.error;
    final pen = PlanPen(
      color,
      preview.refusal == null ? 3 : 2.5,
      preview.refusal == null ? PlanPattern.solid : PlanPattern.problem,
    );
    final near = _view.toScreen(preview.near), far = _view.toScreen(preview.far), length = (far - near).distance;
    if (length == 0) return;
    final across = Offset(near.dy - far.dy, far.dx - near.dx) / length * (frame.wallWidth / 2 + 3);
    final strokes = PlanStrokes(Offset.zero & _view.size)
      ..path([near - across, far - across, far + across, near + across, near - across], pen);
    if (preview.leafEnd case final leafEnd?) {
      final open = _view.toScreen(leafEnd) - near, closed = far - near;
      strokes
        ..line(near, near + open, pen)
        ..path([
          for (var i = 0; i <= 16; i++)
            near + closed * math.cos(i / 16 * math.pi / 2) + open * math.sin(i / 16 * math.pi / 2),
        ], PlanPen(color, _line, pen.pattern));
    }
    strokes.paint(canvas);
  }

  void _drag(Canvas canvas, Size size, DragPreview preview) {
    final pen = _stroke(_look.accent, 2);
    final shift = _view.toScreen(preview.shift) - _view.toScreen(const PlanPoint(0, 0));
    canvas.save();
    if (preview.center case final center?) {
      final at = _view.toScreen(center);
      canvas
        ..translate(at.dx, at.dy)
        // The screen's y runs down.
        ..rotate(-preview.turn * math.pi / 180)
        ..translate(-at.dx, -at.dy);
    } else {
      canvas.translate(shift.dx, shift.dy);
    }
    canvas
      ..drawPath(preview.ghost.pathIn(_view), pen)
      ..restore()
      ..drawPath(preview.ghost.slidIn(_view, preview.shift), pen);
    final lines = PlanStrokes(Offset.zero & _view.size);
    for (final (:fixed, :moving) in preview.ghost.stretched) {
      lines.line(_view.toScreen(fixed), _view.toScreen(preview.moved(moving)), PlanPen(_look.accent, 2));
    }
    lines.paint(canvas);
    if (preview.snap case final snap?) _spot(canvas, snap);
    final labels = plan.data.labels;
    final words = switch (preview) {
      DragPreview(:final end?, :final snap?) => [
        '${labels.length(end.distanceTo(snap.point))} · ${angleLabel(normalizeAngle(degreesOf(end, snap.point)))}',
        ?snapName(snap.kind),
      ],
      DragPreview(center: _?) => [angleLabel(preview.turn)],
      _ => [labels.length(preview.shift.length), if (preview.snap != null) ?snapName(preview.snap!.kind)],
    };
    final bounds = plan.selectionBounds;
    final at = preview.snap != null
        ? _view.toScreen(preview.snap!.point)
        : preview.center != null
        ? _view.toScreen(preview.center!)
        : bounds == null
        ? size.center(Offset.zero)
        : _view.toScreen(PlanPoint(bounds.center.dx, bounds.center.dy)) + shift;
    _bubble(canvas, size, at, words);
  }

  /// The place a point is at, and by its form what set it.
  void _spot(Canvas canvas, PlanSnap snap) {
    final at = _view.toScreen(snap.point);
    const half = 6.0;
    final path = Path();
    switch (snap.kind) {
      case PlanSnapKind.endpoint:
        path.addRect(Rect.fromCircle(center: at, radius: half));
      case PlanSnapKind.midpoint:
        path.addPolygon([
          at + const Offset(0, -half - 1),
          at + const Offset(half + 1, half),
          at + const Offset(-half - 1, half),
        ], true);
      case PlanSnapKind.perpendicular:
        path
          ..addPolygon([
            at + const Offset(-half, -half),
            at + const Offset(-half, half),
            at + const Offset(half, half),
          ], false)
          ..addPolygon([at + const Offset(-half, 0), at, at + const Offset(0, half)], false);
      case PlanSnapKind.wall:
        path
          ..addPolygon([at + const Offset(-half, -half), at + const Offset(half, half)], false)
          ..addPolygon([at + const Offset(half, -half), at + const Offset(-half, half)], false);
      case PlanSnapKind.angle:
        path
          ..addPolygon([
            at + const Offset(half, half),
            at + const Offset(-half, half),
            at + const Offset(half, -half),
          ], false)
          ..addArc(
            Rect.fromCircle(center: at + const Offset(-half, half), radius: half + 2),
            -math.pi / 4,
            math.pi / 4,
          );
      case PlanSnapKind.grid || PlanSnapKind.typed || PlanSnapKind.none:
        path
          ..addPolygon([at + const Offset(-half, 0), at + const Offset(half, 0)], false)
          ..addPolygon([at + const Offset(0, -half), at + const Offset(0, half)], false);
    }
    canvas
      ..drawPath(path, _stroke(_look.background, 5))
      ..drawPath(path, _stroke(_look.accent, 2));
  }

  /// [words] beside [at]: above it for a finger, which is over what is below.
  void _bubble(Canvas canvas, Size size, Offset at, List<String> words, {bool isProblem = false}) {
    if (words.isEmpty) return;
    final lines = [
      for (final line in words)
        texts.of(_look, PlanTextKind.measure, isProblem ? PlanTone.error : PlanTone.normal, line),
    ];
    const padding = 6.0;
    final box = Size(
      lines.map((line) => line.width).reduce(math.max) + 2 * padding,
      lines.fold(0.0, (sum, line) => sum + line.height) + padding,
    );
    final wanted = plan.input.aim == PlanAim.coarse
        ? at + Offset(-box.width / 2, -box.height - 48)
        : at + const Offset(16, 16);
    // On the other side rather than over the point.
    var left = wanted.dx, top = wanted.dy;
    if (left + box.width > size.width - 4) left = at.dx - 16 - box.width;
    if (top + box.height > size.height - 4) top = at.dy - 16 - box.height;
    if (top < 4) top = at.dy + 24;
    left = left.clamp(4.0, math.max(4.0, size.width - box.width - 4));
    top = top.clamp(4.0, math.max(4.0, size.height - box.height - 4));
    final rect = RRect.fromRectAndRadius(Offset(left, top) & box, const Radius.circular(4));
    canvas
      ..drawRRect(rect, Paint()..color = _look.background)
      ..drawRRect(rect, _stroke(isProblem ? _look.error : _look.accent, 1));
    var y = top + padding / 2;
    for (final line in lines) {
      line.paint(canvas, Offset(left + padding, y));
      y += line.height;
    }
  }

  @override
  bool shouldRepaint(PlanOverlayPainter oldDelegate) =>
      !identical(oldDelegate.plan, plan) || !identical(oldDelegate.frame, frame);
}
