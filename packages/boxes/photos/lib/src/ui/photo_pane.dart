// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

import '../../photos_model.dart';
import 'photo_viewport.dart';
import 'photos_look.dart';

// Sizes on the screen, whatever the zoom.
const double _stroke = 3;
const double _edge = 1.5;
const double _pinRadius = 11;
const double _arrowHead = 14;
const double _widestTag = 220;

/// What is drawn of a mark: one of the box, or one that isn't written yet.
@immutable
final class MarkShape {
  const MarkShape(
    this.kind,
    this.points, {
    this.color = MarkColor.red,
    this.isClosed = false,
    this.number = 0,
    this.tag = '',
    this.isDashed = false,
  });

  /// [mark] of [photo], with its label and its length. [points] are where it is
  /// dragged to.
  factory MarkShape.of(
    PhotoMark mark,
    Photo photo,
    PhotosUnit unit, {
    List<PhotoPoint>? points,
    bool isDashed = false,
  }) {
    final length = points == null
        ? photo.lengthOf(mark)
        : PhotoLength(pathLength(points, closed: mark.isClosed), photo.scale?.metersPerPixel);
    return MarkShape(
      mark.kind,
      points ?? mark.points,
      color: mark.color,
      isClosed: mark.isClosed,
      number: mark.number,
      isDashed: isDashed,
      tag: [
        oneLine(mark.label, PhotosLimits.labelLength),
        if (mark.kind.isMeasured) lengthTag(length, unit),
      ].where((part) => part.isNotEmpty).join(' · '),
    );
  }

  final MarkKind kind;

  /// In the photo's pixels.
  final List<PhotoPoint> points;
  final MarkColor color;
  final bool isClosed;
  final int number;

  /// The words beside it.
  final String tag;
  final bool isDashed;
}

/// A length as it is said: `12.30 cm`, or `123.0 (No scale)`.
String lengthTag(PhotoLength length, PhotosUnit unit) =>
    length.isScaled ? length.text(unit) : '${length.text(unit)} ($noScaleText)';

/// The laid out texts of one view.
final class PhotoTexts {
  /// Every mark of a photo has one, and what is dragged a few.
  static const int limit = 2 * PhotosLimits.marksOnPhoto;

  final Map<(String, Color), TextPainter> _kept = {};
  PhotosLook? _look;
  double _room = 0;

  /// [text] laid out in up to [room] pixels.
  TextPainter of(PhotosLook look, String text, Color color, double room) {
    final width = math.max(0.0, math.min(look.scaler.scale(_widestTag), room));
    // A shown view may still have the dropped ones, so nothing is disposed here.
    if (look != _look || width != _room || _kept.length > limit) {
      _kept.clear();
      _look = look;
      _room = width;
    }
    return _kept[(text, color)] ??= TextPainter(
      text: TextSpan(
        text: text,
        style: look.small.copyWith(
          color: color,
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      textDirection: TextDirection.ltr,
      textScaler: look.scaler,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: width);
  }
}

/// A [MarkShape] with its places on the screen.
final class LaidMark {
  LaidMark(PhotoPane pane, MarkShape shape, {PhotoMark? mark, PhotoTexts? texts})
    : this._(pane, shape, mark, texts ?? pane.texts, pane.viewport.size.width - 2 * pane.look.scaler.scale(6) - 2);

  LaidMark._(PhotoPane pane, this.shape, this.mark, PhotoTexts texts, double room)
    : points = [for (final point in shape.points) _bounded(pane.toScreen(point))],
      number = shape.kind == MarkKind.pin
          ? texts.of(pane.look, '${shape.number}', shape.color.edge, room)
          : null,
      tag = shape.tag.isEmpty ? null : texts.of(pane.look, shape.tag, shape.color.edge, room),
      _corner = Offset(pane.look.scaler.scale(6), pane.look.scaler.scale(2)),
      _view = Offset.zero & pane.viewport.size {
    made++;
  }

  /// How many were laid out, for the tests that count work.
  @visibleForTesting
  static int made = 0;

  final MarkShape shape;

  /// The mark of the box it is; null for a preview.
  final PhotoMark? mark;
  final List<Offset> points;

  /// The laid out number of a pin.
  final TextPainter? number;

  /// The laid out words beside it.
  final TextPainter? tag;

  // From the corner of the plate to its words.
  final Offset _corner;

  final Rect _view;

  // A stored place can be anywhere.
  static Offset _bounded(Offset at) => Offset(at.dx.clamp(-1e7, 1e7), at.dy.clamp(-1e7, 1e7));

  /// Of a pin, else 0.
  late final double radius = number == null ? 0 : math.max(_pinRadius, math.max(number!.width, number!.height) / 2 + 3);

  /// Around the words beside it; null without any.
  Rect? get tagArea => _tag;
  late Rect? _tag = _tagArea();

  /// Has the words go above or below what is [taken], when they would cover it,
  /// there is room near, and they aren't the mark itself.
  void moveTagOff(List<Rect> taken) {
    final area = _tag;
    if (area == null || shape.kind == MarkKind.text || !_view.overlaps(area)) return;
    // With the dashes around them.
    bool isFree(Rect place) => !taken.any((shape.isDashed ? place.inflate(4) : place).overlaps);
    if (isFree(area)) return;
    final step = area.height / 2 + 2;
    for (var by = 1; by <= 6; by++) {
      for (final place in [area.translate(0, -by * step), area.translate(0, by * step)]) {
        if (place.top < 0 || place.bottom > _view.height || !isFree(place)) continue;
        _tag = place;
        return;
      }
    }
  }

  Rect? _tagArea() {
    final text = tag;
    if (text == null) return null;
    final size = Size(text.width + 2 * _corner.dx, text.height + 2 * _corner.dy), first = points.first;
    final middle = switch (shape.kind) {
      MarkKind.text => first,
      MarkKind.pin => first + Offset(radius + _edge + 4 + size.width / 2, 0),
      // Behind its tail.
      MarkKind.arrow => _beside(first, first - points.last, size),
      MarkKind.line => _beside((first + points.last) / 2, _normalOf(points.last - first), size),
      MarkKind.outline => _beside(points.reduce((a, b) => b.dy < a.dy ? b : a), const Offset(0, -1), size),
    };
    final area = Rect.fromCenter(center: middle, width: size.width, height: size.height);
    // Beside a mark at the edge of the view it stays in it.
    if (!_view.overlaps(area) || !_view.contains(first)) return area;
    double shift(double low, double high, double room) => high - low > room
        ? 0
        : low < 0
        ? -low
        : math.min(0, room - high);
    return area.shift(
      Offset(shift(area.left, area.right, _view.width), shift(area.top, area.bottom, _view.height)),
    );
  }

  /// Where the middle of a tag of [size] is, that is [direction] from [at].
  static Offset _beside(Offset at, Offset direction, Size size) {
    final length = direction.distance;
    final to = length < 1e-6 ? const Offset(0, -1) : direction / length;
    final reach = to.dx.abs() * size.width / 2 + to.dy.abs() * size.height / 2 + _stroke + _edge + 3;
    return at + to * reach;
  }

  /// Across a line, to its upper side.
  static Offset _normalOf(Offset line) {
    final normal = Offset(-line.dy, line.dx);
    return normal.dy > 0 || normal.dy == 0 && normal.dx < 0 ? -normal : normal;
  }

  /// How far [at] is from it: 0 on its words or its pin.
  double distanceTo(Offset at) {
    if (tagArea?.contains(at) ?? false) return 0;
    if (points.length == 1) return math.max(0, (at - points.first).distance - radius);
    var least = double.infinity;
    for (var i = 1; i < points.length; i++) {
      least = math.min(least, _toSegment(at, points[i - 1], points[i]));
    }
    return shape.isClosed ? math.min(least, _toSegment(at, points.last, points.first)) : least;
  }

  static double _toSegment(Offset at, Offset a, Offset b) {
    final line = b - a, size = line.distanceSquared;
    if (size == 0) return (at - a).distance;
    final share = (((at.dx - a.dx) * line.dx + (at.dy - a.dy) * line.dy) / size).clamp(0.0, 1.0);
    return (at - a - line * share).distance;
  }

  /// Around all of it.
  Rect get bounds {
    var area = Rect.fromCircle(center: points.first, radius: radius);
    for (final point in points) {
      area = area.expandToInclude(Rect.fromCircle(center: point, radius: _stroke));
    }
    return tagArea == null ? area : area.expandToInclude(tagArea!);
  }

  Path _path() {
    final path = Path()..addPolygon(points, shape.isClosed);
    if (shape.kind != MarkKind.arrow) return path;
    final to = points.last, back = points.first - to;
    if (back.distance < 1e-6) return path;
    final along = back / back.distance * math.min(_arrowHead, back.distance),
        across = Offset(-along.dy, along.dx) * 0.5;
    return path
      ..moveTo(to.dx + along.dx + across.dx, to.dy + along.dy + across.dy)
      ..lineTo(to.dx, to.dy)
      ..lineTo(to.dx + along.dx - across.dx, to.dy + along.dy - across.dy);
  }

  /// Draws it, and with a [halo] what shows that it is selected or under the
  /// pointer.
  void paint(Canvas canvas, PhotosLook look, {Color? halo}) {
    paintShape(canvas, look, halo: halo);
    paintTag(canvas, look, halo: halo);
  }

  static Paint _line(Color color, double width) => Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;

  /// The mark without its words.
  void paintShape(Canvas canvas, PhotosLook look, {Color? halo}) {
    final fill = shape.color.fill, edge = shape.color.edge;
    if (shape.kind == MarkKind.pin) {
      if (halo != null) canvas.drawCircle(points.first, radius + _edge + 3, Paint()..color = halo);
      canvas
        ..drawCircle(points.first, radius + _edge, Paint()..color = edge)
        ..drawCircle(points.first, radius, Paint()..color = fill);
      if (shape.isDashed) {
        final ring = Path()..addOval(Rect.fromCircle(center: points.first, radius: radius + 3));
        canvas
          ..drawPath(_dashed(ring), _line(edge, 4))
          ..drawPath(_dashed(ring), _line(fill, 2));
      }
      final text = number!;
      text.paint(canvas, points.first - Offset(text.width / 2, text.height / 2));
    } else if (shape.kind != MarkKind.text) {
      final path = shape.isDashed ? _dashed(_path()) : _path();
      if (halo != null) canvas.drawPath(path, _line(halo, _stroke + 2 * _edge + 6));
      canvas
        ..drawPath(path, _line(edge, _stroke + 2 * _edge))
        ..drawPath(path, _line(fill, _stroke));
    }
  }

  /// The words of the mark.
  void paintTag(Canvas canvas, PhotosLook look, {Color? halo}) {
    final fill = shape.color.fill, edge = shape.color.edge;
    if (tagArea case final area?) {
      final corner = Radius.circular(look.scaler.scale(4));
      void plate(double around, Color color) =>
          canvas.drawRRect(RRect.fromRectAndRadius(area.inflate(around), corner), Paint()..color = color);
      if (halo != null) plate(_edge + 3, halo);
      plate(1, edge);
      plate(0, fill);
      // The scale's line is dashed too, and is no mark.
      if (shape.isDashed && mark != null) {
        final around = Path()..addRRect(RRect.fromRectAndRadius(area.inflate(2), corner));
        canvas
          ..drawPath(_dashed(around), _line(edge, 4))
          ..drawPath(_dashed(around), _line(fill, 2));
      }
      tag!.paint(canvas, area.topLeft + _corner);
    }
  }

  static Path _dashed(Path path) {
    final dashes = Path();
    for (final part in path.computeMetrics()) {
      // Zoomed in, most of a long line is outside the view.
      final step = math.max(12.0, part.length / 500);
      for (var from = 0.0; from < part.length; from += step) {
        dashes.addPath(part.extractPath(from, from + step * 2 / 3), Offset.zero);
      }
    }
    return dashes;
  }
}

/// One photo with its marks in a view: all a painter and a press need. A
/// comparison has two of them: beside each other, or one over the other.
@immutable
final class PhotoPane {
  PhotoPane({
    required this.photo,
    required this.marks,
    required this.unit,
    required this.viewport,
    required this.look,
    required this.texts,
    this.place = PhotoTransform.identity,
    this.isDashed = false,
    this.over,
  });

  final Photo photo;

  /// The marks to show.
  final List<PhotoMark> marks;
  final PhotosUnit unit;
  final PhotoViewport viewport;
  final PhotosLook look;
  final PhotoTexts texts;

  /// Where the photo is on the surface of [viewport]: at its corner, or for one
  /// that is lined up in the frame, where its line-up puts it.
  final PhotoTransform place;

  /// Its marks are told apart from those of the photo over it.
  final bool isDashed;

  /// The pane whose marks are drawn over these; null for none. The words of these
  /// make way for them.
  final PhotoPane? over;

  /// The marks with their places on the screen, the topmost last.
  late final List<LaidMark> laid = List.unmodifiable(_lay());

  /// The most marks whose words make way for each other.
  static const int _mostApart = 60;

  List<LaidMark> _lay() {
    final laid = [for (final mark in marks) LaidMark(this, MarkShape.of(mark, photo, unit, isDashed: isDashed), mark: mark)];
    final view = Offset.zero & viewport.size;
    final shown = [
      for (final mark in laid)
        if (mark.tagArea?.overlaps(view) ?? mark.number != null) mark,
    ];
    if (shown.length > _mostApart) return laid;
    final taken = [
      for (final mark in (over?.laid ?? const <LaidMark>[]).take(_mostApart)) ...[
        if (mark.number != null) Rect.fromCircle(center: mark.points.first, radius: mark.radius),
        ?mark.tagArea,
      ],
      for (final mark in shown)
        if (mark.shape.kind == MarkKind.text)
          mark.tagArea!
        else if (mark.number != null)
          Rect.fromCircle(center: mark.points.first, radius: mark.radius),
    ];
    for (final mark in shown) {
      mark.moveTagOff(taken);
      if (mark.shape.kind != MarkKind.text && mark.tagArea != null) taken.add(mark.tagArea!);
    }
    return laid;
  }

  /// Logical pixels to a pixel of the photo.
  double get scale => viewport.scale * place.scale;

  Offset toScreen(PhotoPoint point) => viewport.toScreen(place.apply(point));
  PhotoPoint toPhoto(Offset at) => place.inverse.apply(viewport.toSurface(at));

  /// How many physical pixels the photo's longer side takes.
  int longSide(double pixelRatio) => (math.max(photo.width, photo.height) * scale * pixelRatio).ceil();

  /// The topmost mark within [reach] pixels of [at].
  LaidMark? markAt(Offset at, double reach) {
    LaidMark? best;
    var least = reach;
    for (final mark in laid.reversed) {
      final distance = mark.distanceTo(at);
      if (distance > least || distance == least && best != null) continue;
      best = mark;
      least = distance;
    }
    return best;
  }

  /// Whether [other] looks the same.
  bool isLike(PhotoPane other) =>
      identical(this, other) ||
      // An edit makes every photo anew, of the same data where it changed nothing.
      identical(photo.json, other.photo.json) &&
          listEquals(marks, other.marks) &&
          unit == other.unit &&
          viewport == other.viewport &&
          look == other.look &&
          isDashed == other.isDashed &&
          identical(over, other.over) &&
          place.offset == other.place.offset &&
          place.turn == other.place.turn &&
          place.scale == other.place.scale;
}

/// The picture of a photo now.
typedef PhotoPictureOf = ui.Image? Function(String photoId);

/// What of a [PhotoPane] is drawn: where one photo is over another, the shapes of
/// both are over both pictures, and the tags of both over those.
enum PhotoLayer { all, picture, shapes, tags }

/// Draws a [PhotoPane]: the picture, and the marks on it.
final class PhotoPanePainter extends CustomPainter {
  /// [pictures] tells when a picture came. It is asked for one while it is
  /// drawn, so a picture that was freed is never used.
  PhotoPanePainter(this.pane, this.picture, {Listenable? pictures, this.layer = PhotoLayer.all})
    : super(repaint: layer == PhotoLayer.all || layer == PhotoLayer.picture ? pictures : null);

  final PhotoPane pane;
  final PhotoPictureOf picture;
  final PhotoLayer layer;

  /// How often one was drawn, for the tests that count work.
  @visibleForTesting
  static int paints = 0;

  @override
  void paint(Canvas canvas, Size size) {
    paints++;
    canvas
      ..save()
      ..clipRect(Offset.zero & size);
    if (layer == PhotoLayer.all || layer == PhotoLayer.picture) paintPhoto(canvas, pane, picture(pane.photo.id));
    for (final mark in pane.laid) {
      switch (layer) {
        case PhotoLayer.all:
          mark.paint(canvas, pane.look);
        case PhotoLayer.shapes:
          mark.paintShape(canvas, pane.look);
        case PhotoLayer.tags:
          mark.paintTag(canvas, pane.look);
        case PhotoLayer.picture:
          break;
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(PhotoPanePainter oldDelegate) => !identical(oldDelegate.pane, pane) || oldDelegate.layer != layer;

  @override
  bool? hitTest(Offset position) => null;
}

/// Draws the photo of [pane] where it is in its view, or what stands for it
/// while there is no [image].
void paintPhoto(Canvas canvas, PhotoPane pane, ui.Image? image) {
  final view = pane.viewport, photo = pane.photo;
  final area = Rect.fromLTWH(0, 0, photo.width.toDouble(), photo.height.toDouble());
  canvas
    ..save()
    ..translate(view.size.width / 2, view.size.height / 2)
    ..scale(view.scale)
    ..translate(pane.place.offset.x - view.center.x, pane.place.offset.y - view.center.y)
    ..rotate(pane.place.turn)
    ..scale(pane.place.scale);
  if (image == null) {
    canvas.drawRect(area, Paint()..color = pane.look.empty);
  } else {
    canvas.drawImageRect(
      image,
      Offset.zero & Size(image.width.toDouble(), image.height.toDouble()),
      area,
      Paint()..filterQuality = FilterQuality.medium,
    );
  }
  canvas.restore();
}
