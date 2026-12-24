// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The pins over a map's layers: their marks, the same size at every zoom, and
/// their names beside them.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/rendering.dart' show CustomPainter;

import '../../map_model.dart';
import 'map_painting.dart';

/// A pin that is being moved, where it is now.
typedef MapPinDrag = ({String pin, double longitude, double latitude});

/// The widest a name is, past the left of the view, where its mark is off it.
const double _widestName = 300;

/// The names of pins, laid out once: a map that pans or zooms measures none
/// again.
final class MapPinWords {
  MapLook? _look;
  final Map<String, ({TextPainter edge, TextPainter letters})> _words = {};

  /// Names laid out, for the tests that count work.
  int laidOut = 0;

  ({TextPainter edge, TextPainter letters}) _of(String text, MapLook look) {
    if (look != _look) {
      dispose();
      _look = look;
    }
    return _words[text] ??= () {
      // Names that were changed or removed leave theirs behind.
      if (_words.length >= 2 * MapDataLimits.pins) dispose();
      laidOut++;
      return (edge: mapLabelWords(text, look, mapHaloPaint(look)), letters: mapLabelWords(text, look, null));
    }();
  }

  void dispose() {
    for (final words in _words.values) {
      words.edge.dispose();
      words.letters.dispose();
    }
    _words.clear();
  }
}

/// Paints [pins], the last on top, and over them all their names, the
/// [selected] one first and then the topmost, none over another. Whether a name
/// was left out for want of room.
bool paintMapPins(
  Canvas canvas,
  MapCamera camera,
  List<MapPin> pins,
  MapLook look,
  MapPinWords words, {
  String? selected,
  MapPinDrag? dragged,
}) {
  if (camera.isEmpty || pins.isEmpty) return false;
  final shown = <({MapPin pin, double x, double y})>[];
  ({MapPin pin, double x, double y})? chosen;
  for (final pin in pins) {
    final at = dragged != null && dragged.pin == pin.id
        ? camera.toScreen(dragged.longitude, dragged.latitude)
        : camera.toScreen(pin.longitude, pin.latitude);
    if (at.x < -_widestName || at.x > camera.width + mapPinHeadRadius) continue;
    if (at.y < -mapPinHeadRadius || at.y > camera.height + mapPinHeadRise + mapPinHeadRadius) continue;
    final entry = (pin: pin, x: at.x, y: at.y);
    if (pin.id == selected) {
      chosen = entry;
    } else {
      shown.add(entry);
    }
  }
  if (chosen != null) shown.add(chosen);

  for (final (:pin, :x, :y) in shown) {
    _paintMark(canvas, Offset(x, y), look, isSelected: pin.id == selected);
  }

  final taken = <Rect>[];
  var isLeftOut = false;
  for (final (:pin, :x, :y) in shown.reversed) {
    final name = mapLabelText(pin.name);
    if (name.isEmpty) continue;
    if (taken.length >= mapMostLabels) return true;
    final left = x + mapPinHeadRadius + 3, middle = y - mapPinHeadRise;
    // Under one already: its text isn't even laid out.
    if (taken.any((other) => other.contains(Offset(left + 1, middle)))) {
      isLeftOut = true;
      continue;
    }
    final (:edge, :letters) = words._of(name, look);
    final box = Rect.fromLTWH(
      left,
      middle - letters.height / 2 - mapHaloWidth,
      letters.width + 2 * mapHaloWidth,
      letters.height + 2 * mapHaloWidth,
    );
    if (box.right < 0) continue;
    if (taken.any(box.overlaps)) {
      isLeftOut = true;
      continue;
    }
    taken.add(box);
    final origin = Offset(box.left + mapHaloWidth, box.top + mapHaloWidth);
    edge.paint(canvas, origin);
    letters.paint(canvas, origin);
  }
  return isLeftOut;
}

/// A drop with its tip at [tip].
void _paintMark(Canvas canvas, Offset tip, MapLook look, {required bool isSelected}) {
  final head = tip - const Offset(0, mapPinHeadRise);
  // Where the sides leave the head, to meet at the tip.
  final half = math.acos(mapPinHeadRadius / mapPinHeadRise);
  final path = ui.Path()
    ..moveTo(tip.dx, tip.dy)
    ..arcTo(Rect.fromCircle(center: head, radius: mapPinHeadRadius), math.pi / 2 + half, 2 * (math.pi - half), false)
    ..close();
  canvas
    ..drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = isSelected ? 7 : 3
        ..strokeJoin = StrokeJoin.round
        ..color = look.halo,
    )
    ..drawPath(path, Paint()..color = isSelected ? look.selection : look.text)
    ..drawCircle(head, mapPinHeadRadius / 3, Paint()..color = look.halo);
  if (!isSelected) return;
  // A ring too, so that the selected pin doesn't differ by color alone.
  canvas.drawCircle(
    head,
    mapPinHeadRadius + 5,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = look.selection,
  );
}

/// Paints a map's pins for [camera].
class MapPinPainter extends CustomPainter {
  MapPinPainter(this.pins, this.camera, this.look, this.words, {this.selected, this.dragged})
    : super(repaint: dragged);

  final List<MapPin> pins;
  final MapCamera camera;
  final MapLook look;
  final MapPinWords words;
  final String? selected;

  /// The pin that is being moved, or null.
  final ValueListenable<MapPinDrag?>? dragged;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..clipRect(Offset.zero & size);
    paintMapPins(canvas, camera, pins, look, words, selected: selected, dragged: dragged?.value);
    canvas.restore();
  }

  @override
  bool shouldRepaint(MapPinPainter oldDelegate) =>
      !identical(oldDelegate.pins, pins) ||
      oldDelegate.camera != camera ||
      oldDelegate.look != look ||
      oldDelegate.selected != selected;
}
