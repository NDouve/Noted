// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show Listenable;
import 'package:flutter/rendering.dart';

import '../../plan_model.dart';
import '../model/plan_geometry.dart' show normalizeAngle;
import 'active_plan.dart';
import 'plan_frame.dart';
import 'plan_hits.dart';
import 'plan_look.dart';
import 'plan_machine.dart';
import 'plan_painter.dart' show paintPlanImage, planImageOutline;
import 'plan_preview.dart';
import 'plan_scene.dart';
import 'plan_strokes.dart';
import 'plan_symbols.dart';
import 'plan_viewport.dart';

/// Paints what follows the pointer over the plan: the item under it, the
/// handles, and the preview. The plan itself isn't painted for a move.
final class PlanOverlayPainter extends CustomPainter {
  PlanOverlayPainter(this.plan, this.frame, this.texts) : super(repaint: Listenable.merge([plan.input, plan]));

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
    if (preview is! DragPreview && preview is! MarqueePreview && preview is! ImagePreview) {
      if (input.hovered case final shape? when !frame.marks.isSelected(shape)) _hover(canvas, shape);
      _handles(canvas);
    }
    switch (input.refused) {
      case final OpeningPreview refused:
        _opening(canvas, refused, isRefused: true);
        // The notice says why it doesn't fit, here or a little beside it.
        if (preview is OpeningPreview && preview.refusal != null) return canvas.restore();
      case final LinePreview refused:
        _lineOf(canvas, refused);
      default:
        break;
    }
    if (preview != null) _preview(canvas, size, preview);
    canvas.restore();
  }

  // As the painter of the plan does it, over an image.
  Color? get _casing => frame.scene.image != null && plan.picture?.picture != null ? _look.background : null;

  PlanStrokes _strokes() => PlanStrokes(Offset.zero & _view.size, casing: _casing);

  void _accentLine(Canvas canvas, Path path, double width) {
    if (_casing case final casing?) canvas.drawPath(path, _stroke(casing, width + 3));
    canvas.drawPath(path, _stroke(_look.accent, width));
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
      _strokes()
        ..path([
          box.topLeft,
          box.topRight,
          box.bottomRight,
          box.bottomLeft,
          box.topLeft,
        ], PlanPen(_look.accent, 1, PlanPattern.dashed))
        ..line(turn.dy > box.bottom ? box.bottomCenter : box.topCenter, turn, PlanPen(_look.accent, 1))
        ..paintCasings(canvas)
        ..paint(canvas);
    }
    final size = plan.isTouch ? 16.0 : 10.0, radius = plan.input.turnRadius;
    handles.forEach((handle, at) {
      final fill = Paint()..color = _look.background, line = _stroke(_look.accent, 2);
      if (handle == PlanHandle.turn) {
        canvas
          ..drawCircle(at, radius, fill)
          ..drawCircle(at, radius, line);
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
        if (typed != null) {
          _fields(canvas, size, _view.toScreen(end), typed, labels.length(length), angle, isProblem: preview.isRefused);
          return;
        }
        _bubble(canvas, size, _view.toScreen(end), [
          if (length > 0) '${labels.length(length)} · $angle',
          if (to != null) ?snapName(to.kind),
        ], isProblem: preview.isRefused);
      case OpeningPreview():
        _opening(canvas, preview, isRefused: preview.refusal != null);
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
        _accentLine(canvas, path, 3);
        _bubble(canvas, size, _view.toScreen(face.labelPoint), [plan.metricsOf(face)], isProblem: face.ambiguous);
      case SymbolPreview(:final at):
        final path = Path();
        for (final line in symbolLines(preview.kind).outline) {
          path.addPolygon([for (final unit in line) _view.toScreen(preview.pointAt(unit))], false);
        }
        _accentLine(canvas, path, 2);
        _spot(canvas, at);
        _bubble(canvas, size, _view.toScreen(at.point), [?snapName(at.kind)]);
      case PinPreview(:final at):
        final (path, head: _, radius: _) = pinOutline(_view.toScreen(at.point), frame.pinHeight);
        _spot(canvas, at);
        canvas
          ..drawPath(path, Paint()..color = _look.background)
          ..drawPath(path, Paint()..color = _look.accent.withValues(alpha: 0.15))
          ..drawPath(path, _stroke(_look.accent, 2));
        _bubble(canvas, size, _view.toScreen(at.point), [?snapName(at.kind)]);
      case MarqueePreview(:final area):
        _strokes()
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
          ..paintCasings(canvas)
          ..paint(canvas);
      case DragPreview():
        _drag(canvas, size, preview);
      case ImagePreview(:final image, :final shift):
        final by = _view.toScreen(shift) - _view.toScreen(const PlanPoint(0, 0));
        final outline = planImageOutline(_view, image).shift(by);
        canvas
          ..save()
          ..translate(by.dx, by.dy);
        if (plan.picture?.picture case final picture?) {
          // Over the drawing, which must still be seen.
          paintPlanImage(canvas, _view, image, picture, opacity: math.min(image.opacity, PlanImage.newOpacity));
        }
        canvas.restore();
        _accentLine(canvas, outline, 2);
        _bubble(canvas, size, outline.getBounds().center, [labels.length(shift.length)]);
    }
  }

  void _lineOf(Canvas canvas, LinePreview preview) {
    final from = _view.toScreen(preview.from), to = preview.to;
    if (to != null) {
      final end = _view.toScreen(to.point);
      if (preview.isMeasure || preview.isRefused) {
        _strokes()
          ..line(
            from,
            end,
            preview.isRefused ? PlanPen(_look.error, 2.5, PlanPattern.problem) : PlanPen(_look.accent, 2),
          )
          ..paintCasings(canvas)
          ..paint(canvas);
      } else {
        _hollowWall(canvas, from, end);
      }
    }
    canvas
      ..drawCircle(from, 5, Paint()..color = _look.background)
      ..drawCircle(from, 5, _stroke(_look.accent, 2));
    if (to != null) _spot(canvas, to);
  }

  /// A wall that isn't there yet: its two sides, and no more than a tint of the
  /// accent between them.
  void _hollowWall(Canvas canvas, Offset from, Offset to) {
    final part = clipSegment(from, to, (Offset.zero & _view.size).inflate(50));
    if (part == null || from == to) return;
    final a = Offset.lerp(from, to, part.$1)!, b = Offset.lerp(from, to, part.$2)!;
    if (a == b) return;
    final along = b - a;
    final across = Offset(-along.dy, along.dx) / along.distance * (math.max(6, frame.wallWidth) / 2);
    final sides = Path()..addPolygon([a - across, b - across, b + across, a + across], true);
    canvas.drawPath(sides, Paint()..color = _look.accent.withValues(alpha: 0.15));
    _accentLine(canvas, sides, _line);
  }

  void _opening(Canvas canvas, OpeningPreview preview, {required bool isRefused}) {
    final color = isRefused ? _look.error : _look.accent;
    final pen = PlanPen(color, isRefused ? 2.5 : 3, isRefused ? PlanPattern.problem : PlanPattern.solid);
    final near = _view.toScreen(preview.near), far = _view.toScreen(preview.far), length = (far - near).distance;
    if (length == 0) return;
    final across = Offset(near.dy - far.dy, far.dx - near.dx) / length * (frame.wallWidth / 2 + 3);
    final strokes = _strokes()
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
    strokes
      ..paintCasings(canvas)
      ..paint(canvas);
  }

  void _drag(Canvas canvas, Size size, DragPreview preview) {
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
    _accentLine(canvas, preview.ghost.pathIn(_view), 2);
    canvas.restore();
    _accentLine(canvas, preview.ghost.slidIn(_view, preview.shift), 2);
    final lines = _strokes();
    for (final (:fixed, :moving) in preview.ghost.stretched) {
      lines.line(_view.toScreen(fixed), _view.toScreen(preview.moved(moving)), PlanPen(_look.accent, 2));
    }
    lines
      ..paintCasings(canvas)
      ..paint(canvas);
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
    final place = _beside(at, box, size), color = isProblem ? _look.error : _look.accent;
    _card(canvas, place & box, color);
    var y = place.dy + padding / 2;
    for (final line in lines) {
      line.paint(canvas, Offset(place.dx + padding, y));
      y += line.height;
    }
  }

  void _card(Canvas canvas, Rect rect, Color color) {
    final card = RRect.fromRectAndRadius(rect, const Radius.circular(4));
    canvas
      ..drawRRect(card, Paint()..color = _look.background)
      ..drawRRect(card, _stroke(color, 1));
  }

  /// The length and the angle that are typed: a field each, the open one with a
  /// caret.
  void _fields(
    Canvas canvas,
    Size size,
    Offset at,
    PlanTyped typed,
    String length,
    String angle, {
    required bool isProblem,
  }) {
    TextPainter text(String words, [PlanTone tone = PlanTone.normal]) =>
        texts.of(_look, PlanTextKind.measure, tone, words);
    final rows = [
      for (final (name, typed, now, unit, isOpen) in [
        ('Length', typed.length, length, typedLengthUnit(typed.length, plan.data), !typed.isAngle),
        ('Angle', typed.angle, angle, typed.angle.contains('°') ? '' : '°', typed.isAngle),
      ])
        (
          name: text(name, PlanTone.muted),
          value: text(typed.isEmpty && !isOpen ? now : typed),
          // The angle's sign is part of a number.
          unit: typed.isEmpty && !isOpen || unit.isEmpty ? null : text(unit, PlanTone.muted),
          isOpen: isOpen,
        ),
    ];
    const padding = 6.0, inner = 6.0, caret = 3.0;
    final names = rows.map((row) => row.name.width).reduce(math.max) + padding;
    final values = rows
        .map((row) => row.value.width + caret + (row.unit == null ? 0 : row.unit!.width + 2) + 2 * inner)
        .fold(72.0, math.max);
    final high = rows.first.name.height + 6;
    final box = Size(names + values + 2 * padding, rows.length * (high + 4) - 4 + 2 * padding);
    final place = _beside(at, box, size);
    _card(canvas, place & box, isProblem ? _look.error : _look.accent);
    for (final (i, row) in rows.indexed) {
      final top = place.dy + padding + i * (high + 4), left = place.dx + padding + names;
      row.name.paint(canvas, Offset(place.dx + padding, top + 3));
      canvas.drawRRect(
        RRect.fromLTRBR(left, top, left + values, top + high, const Radius.circular(3)),
        row.isOpen ? _stroke(isProblem ? _look.error : _look.accent, _line) : _stroke(_look.muted, 1),
      );
      if (row.isOpen && typed.isMarked) {
        canvas.drawRect(Offset(left + inner, top + 3) & row.value.size, Paint()..color = _look.accentSoft);
      }
      row.value.paint(canvas, Offset(left + inner, top + 3));
      final end = left + inner + row.value.width + 1;
      if (row.isOpen) canvas.drawLine(Offset(end, top + 4), Offset(end, top + high - 4), _stroke(_look.text, 1));
      row.unit?.paint(canvas, Offset(end + caret, top + 3));
    }
  }

  /// Where a card of the size [box] goes for the point [at].
  Offset _beside(Offset at, Size box, Size size) {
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
    return Offset(left, top);
  }

  @override
  bool shouldRepaint(PlanOverlayPainter oldDelegate) =>
      !identical(oldDelegate.plan, plan) || !identical(oldDelegate.frame, frame);
}

/// The unit a typed length is taken in when it has none of its own, for a plan
/// that shows units; empty when one is typed.
String typedLengthUnit(String typed, PlanData data) {
  if (!data.scaled || RegExp('[a-zA-Z\'"\u2018-\u201d\u2032\u2033]').hasMatch(typed)) return '';
  return data.units == PlanUnits.metric ? 'm' : 'ft';
}